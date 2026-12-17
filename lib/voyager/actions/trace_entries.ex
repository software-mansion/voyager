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

  @blank_session_event Map.new(TraceSessionEvent.__schema__(:fields) -- [:id], &{&1, nil})

  @type prepared :: %{trace: [map()], session: [map()]}

  @doc """
  Inserts the entries. A trace's `search_text` has its terms inspected, with pids
  in the traced node's `<0.X.Y>` form. Returns the bytes stored plus a fixed cost per row.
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
  Keeps every session row and, in order, the trace rows that fit with them in `room` bytes as
  `insert_prepared/1` counts them, cutting every trace after `cut_seq` until a run starts.
  Returns the chunks, the seqs of the trace rows it cut and the `cut_seq` for the next call.
  """
  @spec fit([prepared()], integer(), non_neg_integer() | nil) ::
          {[prepared()], [non_neg_integer()], non_neg_integer() | nil}
  def fit(chunks, room, cut_seq) do
    session_rows = for chunk <- chunks, row <- chunk.session, do: row
    room = room - Enum.sum_by(session_rows, &row_bytes/1)
    starts = for %{kind: :started, seq: seq} <- session_rows, do: seq

    {chunks, {_room, cut}} =
      Enum.map_reduce(chunks, {room, List.wrap(cut_seq)}, fn chunk, acc ->
        {rows, acc} = Enum.flat_map_reduce(chunk.trace, acc, &fit_row(&1, &2, starts))
        {%{chunk | trace: rows}, acc}
      end)

    last = List.first(cut)
    {chunks, cut -- List.wrap(cut_seq), if(last && Enum.all?(starts, &(&1 < last)), do: last)}
  end

  # Once a row is cut, so is every later one until a run starts, so a run's saved traces stay a prefix.
  defp fit_row(row, {room, cut}, starts) do
    bytes = row_bytes(row)
    open? = cut == [] or Enum.any?(starts, &(&1 > hd(cut) and &1 < row.seq))

    if open? and bytes <= room,
      do: {[row], {room - bytes, cut}},
      else: {[], {room, [row.seq | cut]}}
  end

  @doc """
  Lowers the saved `:stopped` entry at `seq` to count only its run's saved traces, and the rest
  as dropped, as the Writer can cut traces the Tracer already counted for the run.
  """
  @spec settle_stopped(integer(), non_neg_integer()) :: :ok
  def settle_stopped(session_id, seq) do
    saved = TraceEntryQueries.run_traces(session_id, seq)

    # Only lowers: a `:started` entry lost to a failed write widens the run to the one before.
    from(e in TraceSessionEvent,
      where: e.session_id == ^session_id and e.seq == ^seq and e.traces > ^saved,
      update: [set: [traces: ^saved, dropped: e.dropped + e.traces - ^saved]]
    )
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
    row
    |> Map.values()
    |> Enum.filter(&is_binary/1)
    |> Enum.reduce(@row_overhead_bytes + config_bytes(row), &(byte_size(&1) + &2))
  end

  defp config_bytes(%{config: config}) when is_map(config), do: :erlang.external_size(config)
  defp config_bytes(_row), do: 0
end
