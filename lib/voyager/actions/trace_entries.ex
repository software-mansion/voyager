defmodule Voyager.Actions.TraceEntries do
  @moduledoc """
  Writes `Voyager.Services.Tracer` log entries of a saved session: `:trace` entries
  as `Voyager.Schemas.TraceEvent` rows, the rest as `Voyager.Schemas.TraceSessionEvent` rows.
  """

  import Ecto.Query

  alias Voyager.Queries.TraceEntries, as: TraceEntryQueries
  alias Voyager.Repo
  alias Voyager.Schemas.TraceEvent
  alias Voyager.Schemas.TraceSessionEvent
  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.Tracer.Search
  alias Voyager.StoredTerm

  # Measured on SQLite: id, session_id, seq, `at` as ISO text, kind, flags and the seq index.
  @row_overhead_bytes 64
  # SQLite's default page and its file format's overflow rule: a row past `@max_local` keeps a
  # head in its leaf page and spills the rest to whole overflow pages.
  @page_bytes 4_096
  @max_local @page_bytes - 35
  @min_local div((@page_bytes - 12) * 32, 255) - 23
  @overflow_bytes @page_bytes - 4
  @leaf_header_bytes 8
  @cell_overhead_bytes 10

  @blank_session_event Map.new(TraceSessionEvent.__schema__(:fields) -- [:id], &{&1, nil})

  @type prepared :: %{trace: [map()], session: [map()]}

  @doc """
  Inserts the entries. A trace's `search_text` has its terms inspected, with pids
  in the traced node's `<0.X.Y>` form. Returns the bytes the rows take in SQLite pages.
  """
  @spec insert_all(integer(), [map()]) :: non_neg_integer()
  def insert_all(session_id, entries),
    do: session_id |> prepare(entries) |> insert_prepared()

  @doc "Encodes the entries into rows without touching the database, so it can run in parallel."
  @spec prepare(integer(), [map()]) :: prepared()
  def prepare(session_id, entries) do
    {traces, session_events} = Enum.split_with(entries, &(&1.kind == :trace))

    %{
      trace: Enum.map(traces, &trace_row(session_id, &1)),
      session: Enum.map(session_events, &session_event_row(session_id, &1))
    }
  end

  @doc "What `insert_all/2` counts for trace event `event`, encoded but not saved."
  @spec trace_bytes(map()) :: non_neg_integer()
  def trace_bytes(event), do: row_bytes(trace_row(0, Map.put_new(event, :seq, 0)))

  @doc "Inserts rows from `prepare/2`; returns what `insert_all/2` does."
  @spec insert_prepared(prepared()) :: non_neg_integer()
  def insert_prepared(%{trace: traces, session: session_events}),
    do: insert(TraceEvent, traces) + insert(TraceSessionEvent, session_events)

  @doc """
  Keeps every session row and, in order, the trace rows that fit with them in `room` bytes.
  Returns the chunks, the bytes the kept rows take, and the seqs of the trace rows it cut.
  """
  @spec fit([prepared()], integer()) :: {[prepared()], non_neg_integer(), [non_neg_integer()]}
  def fit(chunks, room) do
    session = Enum.sum(for chunk <- chunks, row <- chunk.session, do: row_bytes(row))

    {chunks, {stored, _free, cut_seqs}} =
      Enum.map_reduce(chunks, {session, 0, []}, fn chunk, acc ->
        {rows, acc} = Enum.flat_map_reduce(chunk.trace, acc, &fit_row(&1, &2, room))
        {%{chunk | trace: rows}, acc}
      end)

    {chunks, stored, cut_seqs}
  end

  # SQLite appends a row to the table's last leaf page while its cell fits, else opens a new page
  # and leaves the rest of the last one unused. Once a row is cut, so is every later one. The
  # table's last page before the flush is unknown, so the Writer's measured floor charges its gap.
  defp fit_row(row, {stored, free, cut_seqs}, room) do
    {cell, overflow} = row |> payload_bytes() |> cell_bytes()

    {bytes, left} =
      if cell <= free,
        do: {cell, free - cell},
        else: {free + @leaf_header_bytes + cell, @page_bytes - @leaf_header_bytes - cell}

    if cut_seqs == [] and stored + bytes + overflow <= room,
      do: {[row], {stored + bytes + overflow, left, cut_seqs}},
      else: {[], {stored, free, [row.seq | cut_seqs]}}
  end

  @doc """
  Lowers the saved `:stopped` row at `seq` to count its run's saved traces, and the rest of what
  the run received as dropped, so traces cut after the Tracer logged the stop leave it true.
  """
  @spec settle_stopped(integer(), non_neg_integer()) :: :ok
  def settle_stopped(session_id, seq) do
    saved = TraceEntryQueries.stopped_run_traces(session_id, seq)

    # Only lowers: after an interrupted run, which has no stop row, a lost `:started` widens the count.
    from(e in TraceSessionEvent,
      where: e.session_id == ^session_id and e.seq == ^seq and e.traces > ^saved
    )
    |> update([e], set: [traces: ^saved, dropped: e.traces + e.dropped - ^saved])
    |> Repo.update_all([])

    :ok
  end

  defp insert(_schema, []), do: 0

  defp insert(schema, rows) do
    Repo.insert_all(schema, rows)
    rows |> Enum.map(&row_bytes/1) |> Enum.sum()
  end

  defp session_event_row(session_id, entry) do
    @blank_session_event
    |> Map.merge(base(session_id, entry))
    |> Map.put(:kind, entry.kind)
    |> Map.merge(session_event_fields(entry))
  end

  defp session_event_fields(%{kind: :configured} = entry) do
    %{
      origin: entry.origin,
      node: Atom.to_string(entry.node),
      config: Config.to_stored(entry.config)
    }
  end

  defp session_event_fields(%{kind: :started} = entry), do: %{origin: entry.origin}

  defp session_event_fields(%{kind: :stopped} = entry) do
    %{
      origin: entry.origin,
      reason: StoredTerm.encode(entry.reason),
      traces: entry.traces,
      dropped: entry.dropped
    }
  end

  defp session_event_fields(%{kind: :dropped} = entry), do: %{dropped: entry.count}

  defp trace_row(session_id, %{mfa: {m, f, a}} = entry) do
    Map.merge(base(session_id, entry), %{
      type: entry.type,
      pid: StoredTerm.encode(entry.pid),
      process: StoredTerm.encode(entry.process),
      module: Atom.to_string(m),
      function: Atom.to_string(f),
      arity: a,
      args: if(Map.has_key?(entry, :args), do: StoredTerm.encode(entry.args)),
      value: if(Map.has_key?(entry, :value), do: StoredTerm.encode(entry.value)),
      message: if(Map.has_key?(entry, :message), do: StoredTerm.encode(entry.message)),
      truncated: entry[:truncated],
      duration_us: entry[:duration_us],
      returns: entry[:returns],
      search_text: Search.text(entry)
    })
  end

  defp base(session_id, entry),
    do: %{session_id: session_id, seq: entry.seq, at: DateTime.from_unix!(entry.at, :microsecond)}

  defp row_bytes(row) do
    {cell, overflow} = row |> payload_bytes() |> cell_bytes()
    div(@page_bytes, div(@page_bytes - @leaf_header_bytes, cell)) + overflow
  end

  defp payload_bytes(row) do
    row
    |> Map.values()
    |> Enum.filter(&is_binary/1)
    |> Enum.reduce(@row_overhead_bytes + config_bytes(row), &(byte_size(&1) + &2))
  end

  # The row's cell in its leaf page, and the bytes of its whole overflow pages.
  defp cell_bytes(payload) do
    local = local_bytes(payload)
    overflow = div(payload - local + @overflow_bytes - 1, @overflow_bytes) * @page_bytes
    {local + @cell_overhead_bytes, overflow}
  end

  defp local_bytes(payload) when payload <= @max_local, do: payload

  defp local_bytes(payload) do
    local = @min_local + rem(payload - @min_local, @overflow_bytes)
    if local <= @max_local, do: local, else: @min_local
  end

  defp config_bytes(%{config: config}) when is_map(config), do: :erlang.external_size(config)
  defp config_bytes(_row), do: 0
end
