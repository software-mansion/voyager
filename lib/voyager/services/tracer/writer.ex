defmodule Voyager.Services.Tracer.Writer do
  @moduledoc """
  Saves the entries of a saved `Voyager.Services.Tracer` session, so encoding and
  database writes never run in the Tracer's mailbox. Appends are coalesced into one
  transaction per flush interval, which saves only the traces that fit the session's
  `storage_limit`. After each flush the Tracer gets `{:trace_written, session_id, bytes, size,
  cut}`, with the session's new total, the `append/3` size of the entries flushed and the seqs of
  the traces it cut, or `{:trace_write_failed, session_id, size}` with the size of the entries it
  dropped.
  """

  use GenServer

  alias Voyager.Actions.TraceEntries, as: TraceEntryActions
  alias Voyager.Actions.TraceSessions, as: TraceSessionActions
  alias Voyager.Queries.TraceEntries, as: TraceEntryQueries
  alias Voyager.Queries.TraceSessions, as: TraceSessionQueries
  alias Voyager.Repo
  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.Entry
  alias Voyager.Services.Tracer.Session

  require Logger

  @flush_ms 200
  # 500 rows of ~14 columns stay far below SQLite's bound-variable limit.
  @chunk_rows 500
  @flush_rows 2_000
  @max_pending 10_000
  # Bounds a backlog of large terms, which the entry count alone lets grow to hundreds of MB.
  @max_memory 96_000_000
  @pending_key {__MODULE__, :pending}

  defstruct [:counter, :totals, :cut_seq, :session, :timer, pending: [], count: 0, size: 0]

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Queues numbered `entries`; `session` is its state after them and `size` the term bytes of their
  traces, which the Writer reports back once they are saved.
  """
  @spec append(Session.t(), [Entry.t()], non_neg_integer()) :: :ok
  def append(session, entries, size) do
    counter = :persistent_term.get(@pending_key)
    :counters.add(counter, 1, length(entries))
    :counters.add(counter, 2, size)
    GenServer.cast(__MODULE__, {:append, session, entries, size})
  end

  @doc "Blocks until everything appended so far is in the database."
  @spec flush(timeout()) :: :ok
  def flush(timeout \\ 5_000), do: GenServer.call(__MODULE__, :flush, timeout)

  @doc """
  True while too many entries wait to be saved, or the Writer holds too much memory with the appends
  it has not received yet, so the caller sheds instead of queueing more.
  """
  @spec overloaded?() :: boolean()
  def overloaded? do
    case :persistent_term.get(@pending_key, nil) do
      nil ->
        false

      counter ->
        :counters.get(counter, 1) > @max_pending or
          memory(Process.whereis(__MODULE__)) + :counters.get(counter, 2) > @max_memory
    end
  end

  # `:memory` leaves out refc binaries, which traced strings and binaries mostly are, and messages
  # not yet received while the Writer waits on its encoders or the database.
  defp memory(pid) do
    case pid && Process.info(pid, [:memory, :binary]) do
      [memory: heap, binary: binaries] ->
        heap + Enum.sum(for {_id, size, _refs} <- binaries, do: size)

      nil ->
        0
    end
  end

  @impl true
  def init(nil) do
    counter = :counters.new(2, [:atomics])
    :persistent_term.put(@pending_key, counter)
    Process.flag(:trap_exit, true)
    {:ok, %__MODULE__{counter: counter}}
  end

  @impl true
  def terminate(_reason, state) do
    flush_pending(state)
    :ok
  end

  @impl true
  def handle_cast({:append, session, entries, size}, state) do
    :counters.sub(state.counter, 2, size)

    state =
      if state.session && state.session.id != session.id, do: flush_pending(state), else: state

    state = %{state | session: session, pending: [entries | state.pending]}
    state = %{state | count: state.count + length(entries), size: state.size + size}

    # Until a save gives the Tracer the session's stored-to-term ratio, it admits traces by an
    # estimate that leaves out SQLite's page overhead, so they are saved at once.
    if state.count >= @flush_rows or session.ratio == nil,
      do: {:noreply, flush_pending(state), :hibernate},
      else: {:noreply, schedule_flush(state)}
  end

  # Hibernating after a flush drops the garbage of encoding it, which an idle Writer never collects.
  @impl true
  def handle_call(:flush, _from, state), do: {:reply, :ok, flush_pending(state), :hibernate}

  @impl true
  def handle_info(:flush, state),
    do: {:noreply, flush_pending(%{state | timer: nil}), :hibernate}

  defp schedule_flush(%{timer: nil} = state),
    do: %{state | timer: Process.send_after(self(), :flush, @flush_ms)}

  defp schedule_flush(state), do: state

  defp flush_pending(%{pending: []} = state), do: state

  defp flush_pending(%{session: session, pending: pending} = state) do
    entries = pending |> Enum.reverse() |> Enum.concat()

    # A session's totals start over at its first entry too, as a rolled-back test session's id comes back.
    {totals, cut_seq} =
      case {state.totals, entries} do
        {{id, _estimated, _measured} = totals, [%{seq: seq} | _]}
        when id == session.id and seq > 0 ->
          # A reload numbers from the last saved seq, below a cut whose run saved nothing after it.
          {totals, if(state.cut_seq && seq > state.cut_seq, do: state.cut_seq)}

        _new ->
          {{session.id, 0, 0}, nil}
      end

    {totals, cut_seq} =
      case guarded(fn -> write(session, entries, totals, cut_seq) end) do
        {:ok, {bytes, totals, cut, cut_seq}} ->
          notify({:trace_written, session.id, bytes, state.size, cut})
          {totals, cut_seq}

        {:error, reason} ->
          Logger.error("Saving trace session #{session.id} failed: #{inspect(reason)}")
          notify({:trace_write_failed, session.id, state.size})
          {totals, cut_seq}
      end

    :counters.sub(state.counter, 1, length(entries))
    %{state | pending: [], count: 0, size: 0, totals: totals, cut_seq: cut_seq}
  end

  # The Tracer is already stopped when the Writer drains on shutdown.
  defp notify(message) do
    if pid = Process.whereis(Tracer), do: send(pid, message)
  end

  defp write(session, entries, {id, estimated, measured}, cut_seq) do
    prepared =
      entries
      |> Enum.chunk_every(@chunk_rows)
      |> prepared_chunks(session.id)
      |> Enum.to_list()

    # Immediate, as a deferred transaction that reads the page count first fails as locked once
    # another connection writes in between.
    Repo.transact(
      fn ->
        used = TraceEntryQueries.used_bytes()
        row = TraceSessionQueries.get(session.id)

        {prepared, cut, cut_seq} =
          TraceEntryActions.fit(prepared, Tracer.storage_limit(session.id) - row.bytes, cut_seq)

        more_estimated = prepared |> Enum.map(&TraceEntryActions.insert_prepared/1) |> Enum.sum()
        more_measured = TraceEntryQueries.used_bytes() - used

        for %{kind: :stopped, seq: seq} <- entries,
            do: TraceEntryActions.settle_stopped(session.id, seq)

        totals = {id, estimated + more_estimated, measured + more_measured}
        traces = row.traces + Enum.sum_by(prepared, &length(&1.trace))
        bytes = TraceSessionActions.sync(session, charge(totals, estimated, measured), traces)
        {:ok, {bytes, totals, cut, cut_seq}}
      end,
      mode: :immediate
    )
    |> elem(1)
  end

  # The pages a flush takes leave out rows that fit in a page an earlier one took, and the row
  # estimate leaves out SQLite's page overhead, so a session is charged the larger running total.
  defp charge({_id, estimated, measured}, before_estimated, before_measured),
    do: max(estimated, measured) - max(before_estimated, before_measured)

  # Encoding is most of the CPU cost and the insert stays serial, so rows are built ahead in parallel.
  defp prepared_chunks(chunks, session_id) do
    Voyager.TaskSupervisor
    |> Task.Supervisor.async_stream_nolink(
      chunks,
      &TraceEntryActions.prepare(session_id, &1),
      max_concurrency: max(div(System.schedulers_online(), 2), 1),
      timeout: :infinity
    )
    |> Stream.map(fn
      {:ok, prepared} -> prepared
      {:exit, reason} -> exit(reason)
    end)
  end

  defp guarded(fun) do
    {:ok, fun.()}
  rescue
    error -> {:error, error}
  catch
    :exit, reason -> {:error, reason}
  end
end
