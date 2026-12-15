defmodule Voyager.Services.Tracer.Writer do
  @moduledoc """
  Saves the entries of a saved `Voyager.Services.Tracer` session, so encoding and
  database writes never run in the Tracer's mailbox. Appends are coalesced into one
  transaction per flush interval, which saves only the traces that fit the session's
  `storage_limit`. After each flush the Tracer gets `{:trace_written, session_id, bytes,
  external, cut_seqs}`, with the session's new total, the `append/2` bytes of the entries flushed
  and the seqs of the traces cut, or `{:trace_write_failed, session_id, external}` with the
  `append/2` bytes of the entries it dropped.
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
  @max_pending_bytes 64_000_000
  @pending_key {__MODULE__, :pending}

  defstruct [
    :counter,
    pending: [],
    count: 0,
    bytes: 0,
    held: 0,
    growth: {nil, 0, 0},
    session: nil,
    timer: nil
  ]

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Queues numbered `entries`; `session` is its state after them. Returns their
  `:erlang.external_size/1`.
  """
  @spec append(Session.t(), [Entry.t()]) :: non_neg_integer()
  def append(session, entries) do
    counter = :persistent_term.get(@pending_key)
    bytes = :erlang.external_size(entries)
    # A byte list is 1 byte per element external but 16 on the heap; the bound counts the larger.
    held = max(bytes, :erts_debug.flat_size(entries) * :erlang.system_info(:wordsize))
    :counters.add(counter, 1, length(entries))
    :counters.add(counter, 2, held)
    GenServer.cast(__MODULE__, {:append, session, entries, bytes, held})
    bytes
  end

  @doc "Blocks until everything appended so far is in the database."
  @spec flush(timeout()) :: :ok
  def flush(timeout \\ 5_000), do: GenServer.call(__MODULE__, :flush, timeout)

  @doc "True while too many entries, or too many bytes of them, wait to be saved, so the caller sheds instead of queueing more."
  @spec overloaded?() :: boolean()
  def overloaded? do
    case :persistent_term.get(@pending_key, nil) do
      nil ->
        false

      counter ->
        :counters.get(counter, 1) > @max_pending or :counters.get(counter, 2) > @max_pending_bytes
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
  def handle_cast({:append, session, entries, bytes, held}, state) do
    state =
      if state.session && state.session.id != session.id, do: flush_pending(state), else: state

    state = %{state | session: session, pending: [entries | state.pending]}
    state = %{state | count: state.count + length(entries), bytes: state.bytes + bytes}
    state = %{state | held: state.held + held}

    if state.count >= @flush_rows,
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

    growth =
      case guarded(fn -> write(session, entries, state.growth) end) do
        {:ok, {bytes, cut_seqs, growth}} ->
          notify({:trace_written, session.id, bytes, state.bytes, cut_seqs})
          growth

        {:error, reason} ->
          Logger.error("Saving trace session #{session.id} failed: #{inspect(reason)}")
          notify({:trace_write_failed, session.id, state.bytes})
          state.growth
      end

    :counters.sub(state.counter, 1, length(entries))
    :counters.sub(state.counter, 2, state.held)
    %{state | pending: [], count: 0, bytes: 0, held: 0, growth: growth}
  end

  # The Tracer is already stopped when the Writer drains on shutdown.
  defp notify(message) do
    if pid = Process.whereis(Tracer), do: send(pid, message)
  end

  defp write(session, entries, growth) do
    prepared =
      entries
      |> Enum.chunk_every(@chunk_rows)
      |> prepared_chunks(session.id)
      |> Enum.to_list()

    recorded = TraceSessionQueries.get(session.id).bytes
    room = Tracer.storage_limit(session.id) - recorded
    {prepared, simulated, cut_seqs} = TraceEntryActions.fit(prepared, room)
    saved_traces = prepared |> Enum.map(&length(&1.trace)) |> Enum.sum()

    # A deferred transaction that reads the page count first fails its insert as locked when
    # another connection wrote in between, which SQLite's busy timeout does not wait out.
    {:ok, {bytes, growth}} =
      Repo.transact(
        fn ->
          used = TraceEntryQueries.used_bytes()
          Enum.each(prepared, &TraceEntryActions.insert_prepared/1)

          for %{kind: :stopped, seq: seq} <- entries,
              do: TraceEntryActions.settle_stopped(session.id, seq)

          measured = TraceEntryQueries.used_bytes() - used

          {stored, simulated, measured} =
            grow(growth, {session.id, recorded}, simulated, measured)

          bytes = TraceSessionActions.sync(session, stored, saved_traces)
          {:ok, {bytes, {{session.id, bytes}, simulated, measured}}}
        end,
        mode: :immediate
      )

    {bytes, cut_seqs, growth}
  end

  # The fill model leaves out SQLite's index and interior pages, so a session is charged the pages
  # it really took whenever they outgrow the model's total since the Writer started on its row.
  defp grow({row, simulated, measured}, row, more_simulated, more_measured) do
    {all_simulated, all_measured} = {simulated + more_simulated, measured + more_measured}
    {max(all_simulated, all_measured) - max(simulated, measured), all_simulated, all_measured}
  end

  defp grow(_other, row, simulated, measured), do: grow({row, 0, 0}, row, simulated, measured)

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
