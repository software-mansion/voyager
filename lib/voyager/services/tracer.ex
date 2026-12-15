defmodule Voyager.Services.Tracer do
  @moduledoc """
  Owns the active tracing session of this Voyager instance; the UI and MCP both go through it.

  A session is created, configured, then switched on and off with `start/1` and
  `stop/1`; starting a stopped session resumes it. The tracer on the remote node
  pushes event batches straight to this process. With `return_trace`, returns and
  exceptions get their call's `duration_us`.

  A session is a log of entries numbered by `seq`: `:configured`, `:started`,
  `:stopped`, `:trace` (a trace event) and `:dropped` (how many events were lost
  since the previous entry). A `:configured` entry's `previous` is the config it
  replaced, nil for the first. The configured, started and stopped entries and the
  newest trace and dropped entries are kept in memory while a session is unsaved;
  saved sessions are read from the database. Broadcasts on `topic/0` are
  `{:session_activated, session}`, `{:session_closed, id}` (id nil when the Tracer restarts),
  `{:session_deleted, id}` for a saved session that was not active, `{:session_written, id}`
  once the Writer saves entries of a session that is no longer active,
  `{:session_entries, session, entries}` with the entries just appended, oldest first, or
  none when only a saved session's `bytes` or `storage_limit` changed, and
  `{:storage_limit_changed, mb}` once the storage limit is saved.
  `session_topic/0` carries only `{:session_updated, session | nil}`, alongside each of those
  but the last.

  A session created with `save: true` gets a `Voyager.Schemas.TraceSession` row and
  every entry is handed to `Writer` as it is appended; `load/1` makes it active again later.
  Saved sessions share the `:trace_storage_limit_mb` setting as a total budget: a run
  gets what is left after the other saved sessions and stops with `:storage_limit`
  once that runs out.
  """

  use GenServer

  alias Voyager.Actions.TraceEntries, as: TraceEntryActions
  alias Voyager.Actions.TraceSessions, as: TraceSessionActions
  alias Voyager.Agent
  alias Voyager.Queries.TraceEntries, as: TraceEntryQueries
  alias Voyager.Queries.TraceSessions, as: TraceSessionQueries
  alias Voyager.Services.TermSyntax
  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.Tracer.Entry
  alias Voyager.Services.Tracer.MemoryLog
  alias Voyager.Services.Tracer.Overview
  alias Voyager.Services.Tracer.Run
  alias Voyager.Services.Tracer.Search
  alias Voyager.Services.Tracer.Session
  alias Voyager.Services.Tracer.Summary
  alias Voyager.Services.Tracer.Writer
  alias Voyager.Settings

  require Logger

  @topic "tracing"
  @session_topic "tracing:session"
  @max_mailbox 1_000
  @call_timeout Agent.default_timeout() + 1_000
  @default_storage_limit_mb 100
  @kept_traces MemoryLog.kept_traces()

  @type origin :: :ui | :mcp

  @type stop_reason ::
          :stopped
          | :disconnected
          | :event_limit
          | :rate_limit
          | :time_limit
          | :mailbox_limit
          | :storage_limit
          | :write_failed
          | :interrupted
          | :node_down
          | {:tracer_down, term()}

  @type call :: %{
          call_event: Entry.t() | nil,
          outcome: Entry.t() | nil,
          config: Config.t() | nil
        }

  defstruct session: nil, run: nil, log: %MemoryLog{}

  @typep state :: %__MODULE__{
           session: Session.t() | nil,
           run: Run.t() | nil,
           log: MemoryLog.t()
         }

  defguardp is_session_change(request)
            when is_tuple(request) and
                   elem(request, 0) in [
                     :create,
                     :create_configured,
                     :create_and_start,
                     :load,
                     :close,
                     :configure,
                     :start
                   ]

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @spec topic() :: String.t()
  def topic, do: @topic

  @spec session_topic() :: String.t()
  def session_topic, do: @session_topic

  @doc "Replaces the active session with a new, unconfigured one. Returns `{:error, :busy}` while it runs."
  @spec create(origin(), save: boolean()) :: {:ok, Session.t()} | {:error, :busy}
  def create(origin, opts \\ []) when origin in [:ui, :mcp],
    do: GenServer.call(__MODULE__, {:create, origin, Keyword.get(opts, :save, false)})

  @doc """
  Replaces the active session with a new one set to trace `node` with `attrs`, not started;
  unsaved unless `save: true`. Selected pids are resolved on `node` in the caller. On any
  failure the previous session stays active. Returns `{:error, :busy}` while one runs.
  """
  @spec create_configured(node(), map(), origin(), save: boolean()) ::
          {:ok, Session.t()} | {:error, :busy | Ecto.Changeset.t() | term()}
  def create_configured(node, attrs, origin, opts) when origin in [:ui, :mcp] do
    with {:ok, config} <- attrs |> Config.changeset() |> Ecto.Changeset.apply_action(:validate),
         {:ok, _pids} <- resolve_pids(node, config) do
      save = Keyword.get(opts, :save, false)
      GenServer.call(__MODULE__, {:create_configured, origin, save, node, config})
    end
  end

  @doc """
  Replaces the active session with a new one tracing `node` with `attrs`, started; unsaved
  unless `save: true`. On any failure the previous session stays active.
  Returns `{:error, :busy}` while one runs.
  """
  @spec create_and_start(node(), map(), origin(), save: boolean()) ::
          {:ok, Session.t()} | {:error, :busy | Ecto.Changeset.t() | term()}
  def create_and_start(node, attrs, origin, opts \\ []) when origin in [:ui, :mcp] do
    with {:ok, config} <- attrs |> Config.changeset() |> Ecto.Changeset.apply_action(:validate),
         {:ok, pids} <- resolve_pids(node, config) do
      args = Config.to_agent(config, pids)
      save = Keyword.get(opts, :save, false)

      GenServer.call(
        __MODULE__,
        {:create_and_start, origin, save, node, config, args},
        @call_timeout
      )
    else
      {:error, %Ecto.Changeset{}} = error -> error
      {:error, reason} -> start_failed(reason, origin)
    end
  end

  @doc """
  Makes saved session `id` active, with its config and counts. Its trace summaries are read
  in the caller, and again in the Tracer when the Writer's flush cuts the session's traces.
  Returns `{:error, :busy}` while the active session runs.
  """
  @spec load(pos_integer()) :: {:ok, Session.t()} | {:error, :busy | :not_found}
  def load(id) when is_integer(id) do
    if match?(%Session{status: :running}, active()) do
      {:error, :busy}
    else
      Writer.flush()
      GenServer.call(__MODULE__, {:load, id, TraceEntryQueries.summaries(id)}, @call_timeout)
    end
  end

  @doc """
  Deletes saved session `id` and its entries, unloading it if active; the running one is
  refused. Its pending entries are written in the caller first.
  """
  @spec delete(pos_integer()) ::
          {:ok, Voyager.Schemas.TraceSession.t()}
          | {:error, :busy | :not_found | Ecto.Changeset.t()}
  def delete(id) when is_integer(id) do
    Writer.flush()
    GenServer.call(__MODULE__, {:delete, id})
  end

  @doc """
  Closes the active session. Returns `{:error, :busy}` while it runs, and `{:error, :changed}`
  when `id` is given and is not the active session.
  """
  @spec close(integer() | nil) :: :ok | {:error, :busy | :changed}
  def close(id \\ nil), do: GenServer.call(__MODULE__, {:close, id})

  @doc """
  Sets the active session to trace `node` with `attrs` (see `Config`); a stopped session goes
  back to `:idle`. Selected pids are resolved on `node` in the caller. Returns `{:error, :busy}`
  while it runs, and `{:error, :changed}` when `id` is given and is not the active session.
  """
  @spec configure(node(), map(), origin(), integer() | nil) ::
          {:ok, Session.t()}
          | {:error, :no_session | :busy | :changed | Ecto.Changeset.t() | term()}
  def configure(node, attrs, origin, id \\ nil) when origin in [:ui, :mcp] do
    with {:ok, config} <- attrs |> Config.changeset() |> Ecto.Changeset.apply_action(:validate),
         {:ok, _pids} <- resolve_pids(node, config) do
      GenServer.call(__MODULE__, {:configure, node, config, origin, id})
    end
  end

  @doc """
  Starts or resumes the configured session, resolving its pids on the node again in the caller.
  The agent's refusals come back as `{:error, reason}`, `{:error, :changed}` means the
  session was reconfigured or replaced meanwhile, or is not session `id` when that is given,
  and `{:error, :storage_limit}` that a saved session has no storage left.
  """
  @spec start(origin(), integer() | nil) :: {:ok, Session.t()} | {:error, term()}
  def start(origin, id \\ nil) when origin in [:ui, :mcp] do
    with {:ok, %{node: node, config: config} = session} <- startable(active(), id),
         {:ok, summary} <- rows_summary(session.id) do
      case resolve_pids(node, config) do
        {:ok, pids} ->
          args = Config.to_agent(config, pids)

          GenServer.call(
            __MODULE__,
            {:start, origin, session.id, node, config, {args, summary}},
            @call_timeout
          )

        {:error, reason} ->
          start_failed(reason, origin)
      end
    end
  end

  @doc """
  Asks the remote tracer to stop; a `:stopped` entry with reason `:stopped` follows.
  Stops any session, whoever started it, unless `id` is given and is not the active session:
  that returns `{:error, :changed}`.
  """
  @spec stop(origin(), integer() | nil) :: :ok | {:error, :changed}
  def stop(origin, id \\ nil) when origin in [:ui, :mcp] do
    case GenServer.call(__MODULE__, {:stop, origin, id}) do
      {:ok, node, tracer} ->
        stop_tracer(node, tracer)
        :ok

      reply ->
        reply
    end
  end

  @doc """
  Ends a running session with `:disconnected` once its tracer goes down, without calling the node.
  The remote tracer stops by itself when this node disconnects.
  """
  @spec disconnecting() :: :ok
  def disconnecting, do: GenServer.cast(__MODULE__, :disconnecting)

  @spec active() :: Session.t() | nil
  def active, do: GenServer.call(__MODULE__, :active, @call_timeout)

  @doc "Session `id`, and whether it is the `:active` one or only `:saved`. The database is read in the caller."
  @spec session(integer()) :: {:ok, Session.t(), :active | :saved} | {:error, :not_found}
  def session(id) when is_integer(id) do
    case active() do
      %Session{id: ^id} = session -> {:ok, session, :active}
      _other -> with_saved(id, &{:ok, saved_session(&1), :saved})
    end
  end

  @doc "The total budget in MB that saved sessions share."
  @spec storage_limit_mb() :: non_neg_integer()
  def storage_limit_mb, do: Settings.get(:trace_storage_limit_mb, @default_storage_limit_mb)

  @doc """
  Saves the storage limit and gives the active session its new share, stopping its run once
  the share is used up. Lowering it deletes nothing. Returns `{:error, :locked}` when
  application config sets it.
  """
  @spec put_storage_limit_mb(pos_integer()) :: :ok | {:error, :locked | Ecto.Changeset.t()}
  def put_storage_limit_mb(mb) when is_integer(mb) and mb > 0 do
    with {:ok, _setting} <- Settings.put(:trace_storage_limit_mb, mb),
         do: GenServer.cast(__MODULE__, :storage_limit_changed)
  end

  @doc "The bytes the other saved sessions leave of the storage limit for session `id`."
  @spec storage_limit(integer()) :: non_neg_integer()
  def storage_limit(id) when is_integer(id) do
    max(storage_limit_mb() * 1_000_000 - TraceSessionQueries.bytes_except(id), 0)
  end

  @spec storage_limit_locked?() :: boolean()
  def storage_limit_locked?, do: Settings.locked?(:trace_storage_limit_mb)

  @spec kept_traces() :: pos_integer()
  defdelegate kept_traces, to: MemoryLog

  @doc """
  A page of up to `:limit` (default 100, at least 1) entries of session `id` with `seq` in
  `[:since, :before)` (integers >= 0). `:order` is `:desc` (default) for the newest entries of the
  range first or `:asc` for the oldest first. `truncated?` says entries in the range the page
  covers were evicted from memory; saved sessions are read from the database and never are.
  Raises `ArgumentError` on an unknown option or a bad value.
  """
  @spec entries(integer(),
          since: non_neg_integer(),
          before: non_neg_integer(),
          order: :asc | :desc,
          limit: pos_integer()
        ) ::
          {:ok, %{entries: [Entry.t()], truncated?: boolean()}} | {:error, :not_found}
  def entries(id, opts \\ []) do
    opts = Keyword.validate!(opts, [:since, :before, order: :desc, limit: 100])
    Enum.each(opts, fn {key, value} -> validate_entries_opt!(key, value) end)

    case GenServer.call(__MODULE__, {:entries, id, opts}) do
      :saved ->
        with_saved(id, fn _row ->
          {:ok, %{entries: TraceEntryQueries.page(id, opts), truncated?: false}}
        end)

      reply ->
        reply
    end
  end

  @doc """
  Up to `:limit` (default 100) trace entries of session `id` containing `query` as written in
  the syntax rows are shown in (`TermSyntax.current/0`), ignoring ASCII case, with `seq` below
  `:before`, newest first. Runs in the caller. A saved session searches
  all its traces, an unsaved one the at most #{@kept_traces} still in memory. `total` counts
  every match, and is nil once `:before` is given. Raises `ArgumentError` on an unknown option
  or a bad value.
  """
  @spec search(integer(), String.t(), before: non_neg_integer(), limit: pos_integer()) ::
          {:ok, %{entries: [Entry.t()], total: non_neg_integer() | nil}} | {:error, :not_found}
  def search(id, query, opts \\ []) do
    opts = Keyword.validate!(opts, [:before, limit: 100])
    Enum.each(opts, fn {key, value} -> validate_entries_opt!(key, value) end)
    query = Search.query(query)
    syntax = TermSyntax.current()

    if id > 0 do
      with_saved(id, fn _row -> {:ok, TraceEntryQueries.search(id, query, syntax, opts)} end)
    else
      with {:ok, log} <- GenServer.call(__MODULE__, {:memory_log, id}),
           do: {:ok, Search.filter(log.traces, query, syntax, opts)}
    end
  end

  @doc """
  The call that trace event `seq` of session `id` belongs to: its call event and outcome, either
  nil when the log lacks it, and the config that traced the event. `{:error, :not_found}` when the
  session or the event is gone, as an unsaved session keeps only its newest #{@kept_traces}
  traces. Runs in the caller.
  """
  @spec find_call(integer(), non_neg_integer()) :: {:ok, call()} | {:error, :not_found}
  def find_call(id, seq) do
    found =
      if id > 0 do
        with_saved(id, fn _row -> {:ok, TraceEntryQueries.find_call(id, seq)} end)
      else
        with {:ok, log} <- GenServer.call(__MODULE__, {:memory_log, id}),
             do: {:ok, MemoryLog.find_call(log, seq)}
      end

    case found do
      {:ok, nil} -> {:error, :not_found}
      found -> found
    end
  end

  @doc """
  The runs, activity histogram and event `Summary` of session `id` (whole session and
  since its last start). Runs in the caller for saved sessions. While the active session
  runs, its summaries and activity come from memory and `activity` covers only the last
  minute (`live?: true`); once stopped it has one segment per run with the gaps between them,
  and past `Overview`'s bucket cap only the newest runs get one. For an unsaved stopped
  session, `activity` covers only the at most #{@kept_traces} traces kept in memory.
  """
  @spec overview(integer()) ::
          {:ok,
           %{
             runs: [Overview.run()],
             activity: Overview.activity() | nil,
             summary: Summary.t(),
             last_run_summary: Summary.t()
           }}
          | {:error, :not_found}
  def overview(id) when is_integer(id) do
    case GenServer.call(__MODULE__, {:overview, id}, @call_timeout) do
      {:saved, nil} ->
        with_saved(id, fn row -> {:ok, saved_overview(row)} end)

      # A running session is polled, and Writer.flush/0 behind a backlog outlasts its call timeout.
      {:saved, %{live: %{}} = active} ->
        {:ok, active_overview(id, active)}

      {:saved, _stale} ->
        with_saved(id, &flushed_overview(id, &1))

      reply ->
        reply
    end
  end

  @doc """
  The `Summary` of every trace event of session `id`, including those evicted from memory,
  and of those since its last start. Kept up to date in memory for the active session; another
  saved session, or the active one once the Writer cut traces past its storage limit, is
  summarized from the database in the caller, a scan of all its events.
  """
  @spec summary(integer()) ::
          {:ok, %{session: Summary.t(), last_run: Summary.t()}} | {:error, :not_found}
  def summary(id) do
    case GenServer.call(__MODULE__, {:summary, id}) do
      :saved -> with_saved(id, &{:ok, TraceEntryQueries.summaries(&1.id)})
      reply -> reply
    end
  end

  @doc "The runs of session `id`, oldest first. Runs in the caller for saved sessions."
  @spec runs(integer()) :: {:ok, [Overview.run()]} | {:error, :not_found}
  def runs(id) do
    case GenServer.call(__MODULE__, {:runs, id}) do
      {:saved, active} ->
        with_saved(id, fn row ->
          session = active || saved_session(row)
          {runs, _max_ats} = saved_runs(row.id, TraceEntryQueries.controls(row.id), session)
          {:ok, runs}
        end)

      reply ->
        reply
    end
  end

  @impl true
  def init(nil), do: {:ok, %__MODULE__{}, {:continue, :interrupt_running}}

  @impl true
  def handle_continue(:interrupt_running, state) do
    # Nothing appends until this returns, so the wait ends; a timeout would exit on every restart.
    Writer.flush(:infinity)
    TraceSessionActions.interrupt_running()
    TraceSessionActions.delete_unconfigured()
    broadcast({:session_closed, nil})
    broadcast_session(nil)
    {:noreply, state}
  end

  @impl true
  def handle_call(request, _from, %{session: %Session{status: :running}} = state)
      when is_session_change(request),
      do: {:reply, {:error, :busy}, state}

  def handle_call({:create, origin, save}, _from, state) do
    prune_unconfigured(state.session)

    origin
    |> new_session(save)
    |> activate()
  end

  def handle_call({:create_configured, origin, save, node, config}, _from, state) do
    prune_unconfigured(state.session)
    session = %{new_session(origin, save) | node: node, config: config}
    broadcast({:session_activated, session})

    state =
      append(%__MODULE__{session: session}, [Entry.configured(origin, node, config, nil)])

    {:reply, {:ok, state.session}, state}
  end

  def handle_call({:create_and_start, origin, save, node, config, {spec, limits}}, _from, state) do
    session = %{new_session(origin, save) | node: node, config: config}

    with :ok <- check_storage(session),
         {:ok, tracer, clock_offset_us} <- start_tracer(session, spec, limits) do
      prune_unconfigured(state.session)
      broadcast({:session_activated, session})

      state =
        %__MODULE__{session: session}
        |> append([Entry.configured(origin, node, config, nil)])
        |> begin_run(tracer, origin, clock_offset_us)

      {:reply, {:ok, state.session}, state}
    else
      {:error, reason} ->
        if save, do: delete_unstarted(session.id)
        {:reply, start_failed(reason, origin), state}
    end
  end

  def handle_call({:load, id, summaries}, _from, state) do
    Writer.flush()
    summaries = if take_cuts(id), do: TraceEntryQueries.summaries(id), else: summaries
    TraceSessionActions.interrupt_running()

    case TraceSessionQueries.get(id) do
      nil ->
        {:reply, {:error, :not_found}, state}

      row ->
        unless match?(%Session{id: ^id}, state.session), do: prune_unconfigured(state.session)

        row
        |> saved_session()
        |> activate(%MemoryLog{summary: summaries.session, last_run_summary: summaries.last_run})
    end
  end

  def handle_call({:delete, id}, _from, %{session: %{id: id, status: :running}} = state),
    do: {:reply, {:error, :busy}, state}

  def handle_call({:delete, id}, _from, %{session: %{id: id, save: true}}) do
    result = TraceSessionActions.delete(id)
    broadcast({:session_closed, id})
    broadcast_session(nil)
    {:reply, result, %__MODULE__{}}
  end

  def handle_call({:delete, id}, _from, state) do
    result = TraceSessionActions.delete(id)
    if match?({:ok, _row}, result), do: broadcast({:session_deleted, id})
    {:reply, result, refresh_storage_limit(state)}
  end

  def handle_call({:close, _id}, _from, %{session: nil} = state), do: {:reply, :ok, state}

  def handle_call({:close, id}, _from, %{session: %{id: active}} = state)
      when is_integer(id) and id != active,
      do: {:reply, {:error, :changed}, state}

  def handle_call({:close, _id}, _from, %{session: session}) do
    prune_unconfigured(session)
    broadcast({:session_closed, session.id})
    broadcast_session(nil)
    {:reply, :ok, %__MODULE__{}}
  end

  def handle_call({:configure, _node, _config, _origin, _id}, _from, %{session: nil} = state),
    do: {:reply, {:error, :no_session}, state}

  def handle_call(
        {:configure, _node, _config, _origin, id},
        _from,
        %{session: %{id: active}} = state
      )
      when is_integer(id) and id != active,
      do: {:reply, {:error, :changed}, state}

  def handle_call({:configure, node, config, origin, _id}, _from, %{session: session} = state) do
    idle = %{session | node: node, config: config, status: :idle, stop_reason: nil}

    state =
      %{state | session: idle}
      |> append([Entry.configured(origin, node, config, session.config)])

    {:reply, {:ok, state.session}, state}
  end

  def handle_call({:start, _origin, _id, _node, _config, _args}, _from, %{session: nil} = state),
    do: {:reply, {:error, :no_session}, state}

  # The caller resolved the pids, so `node` and `config` must still be the session's.
  def handle_call(
        {:start, origin, id, node, config, {{spec, limits}, summary}},
        _from,
        %{session: %Session{id: id, node: node, config: config} = session} = state
      ) do
    with :ok <- check_storage(session),
         {:ok, tracer, clock_offset_us} <- start_tracer(session, spec, limits) do
      # A cut leaves the log no summary, which every poll would rescan from the rows.
      state = %{state | log: %{state.log | summary: state.log.summary || summary}}
      state = begin_run(state, tracer, origin, clock_offset_us)
      {:reply, {:ok, state.session}, state}
    else
      {:error, reason} -> {:reply, start_failed(reason, origin), state}
    end
  end

  def handle_call({:start, _origin, _id, _node, _config, _args}, _from, state),
    do: {:reply, {:error, :changed}, state}

  # The session ends on the tracer's done message or its DOWN, never on this reply.
  def handle_call(
        {:stop, origin, id},
        _from,
        %{session: %{status: :running, id: active} = session} = state
      )
      when is_nil(id) or id == active do
    {:reply, {:ok, session.node, session.tracer}, put_stop_request(state, :stopped, origin)}
  end

  def handle_call({:stop, _origin, id}, _from, %{session: %{id: id}} = state),
    do: {:reply, :ok, state}

  def handle_call({:stop, _origin, id}, _from, state) when is_integer(id),
    do: {:reply, {:error, :changed}, state}

  def handle_call({:stop, _origin, _id}, _from, state), do: {:reply, :ok, state}

  def handle_call(:active, _from, state), do: {:reply, state.session, state}

  def handle_call(
        {:entries, id, opts},
        _from,
        %{session: %{id: id, save: false} = session} = state
      ) do
    {:reply, {:ok, MemoryLog.page(state.log, session.seq, opts)}, state}
  end

  def handle_call({:entries, _id, _opts}, _from, state), do: {:reply, :saved, state}

  def handle_call(
        {:overview, id},
        _from,
        %{session: %{id: id, save: false} = session} = state
      ) do
    runs = Overview.runs(state.log.controls, session)

    activity =
      live_activity(state) ||
        Overview.activity(runs, Overview.trace_timestamps(runs, state.log.traces))

    {:reply,
     {:ok,
      %{
        runs: runs,
        activity: activity,
        summary: state.log.summary,
        last_run_summary: state.log.last_run_summary
      }}, state}
  end

  def handle_call({:overview, id}, _from, %{session: %{id: id} = session} = state) do
    active = %{
      session: session,
      controls: state.log.controls,
      summary: state.log.summary,
      last_run_summary: state.log.last_run_summary,
      live: live_activity(state)
    }

    {:reply, {:saved, active}, state}
  end

  def handle_call({:overview, _id}, _from, state), do: {:reply, {:saved, nil}, state}

  def handle_call(
        {:summary, id},
        _from,
        %{session: %{id: id}, log: %{summary: %Summary{}, last_run_summary: %Summary{}}} = state
      ),
      do:
        {:reply, {:ok, %{session: state.log.summary, last_run: state.log.last_run_summary}},
         state}

  def handle_call({:summary, _id}, _from, state), do: {:reply, :saved, state}

  def handle_call({:runs, id}, _from, %{session: %{id: id, save: false} = session} = state),
    do: {:reply, {:ok, Overview.runs(state.log.controls, session)}, state}

  def handle_call({:runs, id}, _from, %{session: %{id: id} = session} = state),
    do: {:reply, {:saved, session}, state}

  def handle_call({:runs, _id}, _from, state), do: {:reply, {:saved, nil}, state}

  def handle_call({:memory_log, id}, _from, %{session: %{id: id, save: false}} = state),
    do: {:reply, {:ok, state.log}, state}

  def handle_call({:memory_log, _id}, _from, state), do: {:reply, {:error, :not_found}, state}

  @impl true
  def handle_cast(:storage_limit_changed, state) do
    broadcast({:storage_limit_changed, storage_limit_mb()})
    {:noreply, refresh_storage_limit(state)}
  end

  def handle_cast(:disconnecting, %{session: %{status: :running}} = state),
    do: {:noreply, put_stop_request(state, :disconnected, nil)}

  def handle_cast(:disconnecting, state), do: {:noreply, state}

  @impl true
  def handle_info(
        {:voyager_trace_events, tracer, events, agent_dropped},
        %{session: %{tracer: tracer, status: :running} = session, run: run} = state
      ) do
    {session, fitting} = fit_storage(session, events)

    keep =
      cond do
        overloaded?(session) -> 0
        fitting < length(events) -> fitting
        true -> :all
      end

    {entries, session, run} = Run.absorb(run, session, events, agent_dropped, keep)
    state = append(%{state | session: session, run: run}, entries)
    state = if fitting < length(events), do: request_stop(state, :storage_limit), else: state
    {:noreply, stop_over_limit(state)}
  end

  def handle_info(
        {:voyager_trace_done, tracer, reason, %{dropped: agent_dropped}},
        %{session: %{tracer: tracer, status: :running}, run: run} = state
      ) do
    {:noreply, end_run(state, reason, Run.total_dropped(run, agent_dropped)), :hibernate}
  end

  def handle_info(
        {:DOWN, _ref, :process, tracer, reason},
        %{session: %{tracer: tracer, status: :running} = session} = state
      ) do
    {:noreply, end_run(state, down_reason(reason), session.dropped), :hibernate}
  end

  def handle_info(
        {:trace_written, id, bytes, external, cut_seqs},
        %{session: %{id: id} = session} = state
      ) do
    session = Session.saved(session, bytes, external, cut_seqs != [])
    state = count_cut(%{state | session: session}, cut_seqs)
    broadcast_entries(state.session, [])
    {:noreply, stop_over_limit(state)}
  end

  def handle_info({:trace_written, other, _bytes, _external, _cut_seqs}, state) do
    broadcast({:session_written, other})
    {:noreply, refresh_storage_limit(state)}
  end

  def handle_info({:trace_write_failed, id, external}, %{session: %{id: id} = session} = state) do
    session = %{session | queued: max(session.queued - external, 0)}
    {:noreply, request_stop(%{state | session: session}, :write_failed)}
  end

  def handle_info({:voyager_trace_started, tracer}, %{session: %{tracer: tracer}} = state),
    do: {:noreply, state}

  # A start that timed out here still runs once a suspended node answers, so nothing owns it.
  def handle_info({:voyager_trace_started, tracer}, state) when is_pid(tracer) do
    Logger.warning("Stopping tracer #{inspect(tracer)} on #{node(tracer)}, whose start timed out")
    stop_tracer_async(node(tracer), tracer)
    {:noreply, state}
  end

  def handle_info(_stale, state), do: {:noreply, state}

  # A summary held in memory may predate a cut the Tracer has yet to count, so only the rows' is read.
  defp rows_summary(id) do
    case GenServer.call(__MODULE__, {:summary, id}) do
      :saved -> with_saved(id, &{:ok, TraceEntryQueries.summaries(&1.id).session})
      {:ok, _in_memory} -> {:ok, nil}
    end
  end

  # The Writer reports a flush before it returns, and the row read after it counts what it cut.
  defp take_cuts(id, cut? \\ false) do
    receive do
      {:trace_written, ^id, _bytes, _external, cut_seqs} -> take_cuts(id, cut? or cut_seqs != [])
    after
      0 -> cut?
    end
  end

  defp startable(nil, _id), do: {:error, :no_session}

  defp startable(%Session{id: active}, id) when is_integer(id) and id != active,
    do: {:error, :changed}

  defp startable(%Session{config: nil}, _id), do: {:error, :not_configured}
  defp startable(%Session{status: :running}, _id), do: {:error, :busy}
  defp startable(%Session{} = session, _id), do: {:ok, session}

  defp resolve_pids(_node, %Config{processes: processes}) when processes != :pids, do: {:ok, []}

  defp resolve_pids(node, config), do: Voyager.Pid.resolve_all(node, config.pids)

  defp start_failed(reason, origin) do
    Voyager.Telemetry.dispatch!("voyager.trace.start_failed",
      metadata: %{origin: origin, reason: reason}
    )

    {:error, reason}
  end

  defp stop_tracer(node, tracer),
    do: Agent.call(node, :trace_stop, [tracer], Agent.default_timeout())

  defp stop_tracer_async(node, tracer),
    do: Task.Supervisor.start_child(Voyager.TaskSupervisor, fn -> stop_tracer(node, tracer) end)

  defp validate_entries_opt!(:order, order) when order in [:asc, :desc], do: :ok
  defp validate_entries_opt!(:limit, limit) when is_integer(limit) and limit >= 1, do: :ok

  defp validate_entries_opt!(key, seq)
       when key in [:since, :before] and is_integer(seq) and seq >= 0,
       do: :ok

  defp validate_entries_opt!(key, value),
    do: raise(ArgumentError, "invalid #{inspect(key)} option: #{inspect(value)}")

  defp new_session(origin, save) do
    id = new_session_id(origin, save)

    %Session{
      id: id,
      origin: origin,
      save: save,
      created_at: DateTime.utc_now(),
      storage_limit: storage_limit(id)
    }
  end

  defp new_session_id(origin, true) do
    {:ok, row} = TraceSessionActions.create(%{origin: origin, status: :idle})
    row.id
  end

  # `System.unique_integer/1` repeats after a restart, and a copied AI prompt outlives one.
  defp new_session_id(_origin, false), do: -System.os_time(:microsecond)

  # A stored config that no longer loads is also nil; `seq: 0` leaves that session and its traces alone.
  defp prune_unconfigured(%Session{id: id, save: true, config: nil, seq: 0}) do
    case TraceSessionActions.delete(id) do
      {:ok, _row} ->
        :ok

      {:error, :not_found} ->
        :ok

      {:error, reason} ->
        Logger.warning("Failed to delete unconfigured trace session #{id}: #{inspect(reason)}")
        :ok
    end
  end

  defp prune_unconfigured(_session), do: :ok

  defp with_saved(id, fun) do
    Writer.flush()

    case TraceSessionQueries.get(id) do
      nil -> {:error, :not_found}
      row -> fun.(row)
    end
  end

  defp saved_session(row) do
    Session.from_row(
      row,
      TraceEntryQueries.controls(row.id),
      TraceEntryQueries.traces_before_last_run(row.id),
      TraceEntryQueries.next_seq(row.id),
      storage_limit(row.id)
    )
  end

  defp fill_interrupted_run(session_id, %{stopped_at: nil, reason: reason} = run, max_ats)
       when reason != :running do
    {traces, max_at} = TraceEntryQueries.open_run_extent(session_id, run)

    {duration_ms, max_ats} =
      case max_at do
        %DateTime{} = at ->
          {max(DateTime.diff(at, run.started_at, :millisecond), 0),
           Map.put(max_ats, run.index, DateTime.to_unix(at, :microsecond))}

        nil ->
          {0, max_ats}
      end

    {%{run | traces: traces, duration_ms: duration_ms}, max_ats}
  end

  defp fill_interrupted_run(_session_id, run, max_ats), do: {run, max_ats}

  defp saved_overview(row) do
    controls = TraceEntryQueries.controls(row.id)
    traces_before = TraceEntryQueries.traces_before_last_run(row.id)

    {runs, max_ats} =
      saved_runs(row.id, controls, Session.from_row(row, controls, traces_before, 0, 0))

    summaries = TraceEntryQueries.summaries(row.id)

    %{
      runs: runs,
      activity: TraceEntryQueries.activity(row.id, runs, max_ats),
      summary: summaries.session,
      last_run_summary: summaries.last_run
    }
  end

  # The flush in `with_saved/2` can cut traces, which the Tracer counts before it answers again.
  defp flushed_overview(id, row) do
    case GenServer.call(__MODULE__, {:overview, id}, @call_timeout) do
      {:saved, nil} -> {:ok, saved_overview(row)}
      {:saved, active} -> {:ok, active_overview(id, active)}
    end
  end

  defp active_overview(id, %{
         session: session,
         controls: kept_controls,
         summary: summary,
         last_run_summary: last_run_summary,
         live: live
       }) do
    # The Writer may still hold this activation's newest controls; the log keeps them all.
    controls = Enum.uniq_by(kept_controls ++ TraceEntryQueries.controls(id), & &1.seq)
    {runs, max_ats} = saved_runs(id, controls, session)

    summaries =
      if summary && last_run_summary,
        do: %{session: summary, last_run: last_run_summary},
        else: TraceEntryQueries.summaries(id)

    %{
      runs: runs,
      activity: live || TraceEntryQueries.activity(id, runs, max_ats),
      summary: summaries.session,
      last_run_summary: summaries.last_run
    }
  end

  # An interrupted run's traces are range-scanned on every overview poll.
  defp saved_runs(session_id, controls, session) do
    controls
    |> Overview.runs(session)
    |> Enum.map_reduce(%{}, &fill_interrupted_run(session_id, &1, &2))
  end

  defp live_activity(%{session: %{status: :running}, log: log}),
    do: Overview.live_activity(log.live)

  defp live_activity(_state), do: nil

  defp activate(session, log \\ %MemoryLog{}) do
    broadcast({:session_activated, session})
    broadcast_session(session)
    {:reply, {:ok, session}, %__MODULE__{session: session, log: log}}
  end

  defp start_tracer(session, spec, limits) do
    case Agent.call(session.node, :trace_start, [self(), spec, limits], Agent.default_timeout()) do
      # trace_start reads the remote clock after setup, so a call midpoint stamps traces early.
      {:ok, {:ok, tracer, remote_us}} ->
        {:ok, tracer, System.os_time(:microsecond) - remote_us}

      {:ok, {:error, _} = error} ->
        error

      {:error, _} = error ->
        error
    end
  end

  defp begin_run(%{session: session} = state, tracer, origin, clock_offset_us) do
    Process.monitor(tracer)
    session = Session.running(session, tracer, storage_limit(session.id))
    emit_started(session, origin)

    append(%{state | session: session, run: Run.new(session, origin, clock_offset_us)}, [
      Entry.started(origin)
    ])
  end

  @spec end_run(state(), stop_reason(), non_neg_integer()) :: state()
  defp end_run(%{run: run} = state, reason, dropped) do
    {reason, origin} = run.stop_request || {reason, nil}
    session = Session.stopped(state.session, reason, dropped)
    run_traces = session.traces - session.run_traces_before
    run_dropped = session.dropped - run.dropped_before
    emit_stopped(run, reason, run_traces, run_dropped)

    %{state | session: session, run: nil}
    |> append(
      Entry.dropped(session.dropped - run.dropped_logged) ++
        [Entry.stopped(origin, reason, run_traces, run_dropped)]
    )
  end

  defp emit_started(session, origin) do
    Voyager.Telemetry.dispatch!("voyager.trace.start",
      metadata:
        session.config
        |> Map.take([:capture, :scope, :return_trace, :processes])
        |> Map.put(:origin, origin)
    )
  end

  defp emit_stopped(run, reason, traces, dropped) do
    Voyager.Telemetry.dispatch!("voyager.trace.stop",
      measurements: %{
        events: traces,
        dropped: dropped,
        duration_ms: System.monotonic_time(:millisecond) - run.started_ms
      },
      metadata: %{origin: run.origin, reason: reason}
    )
  end

  defp count_cut(state, []), do: state

  # The saved rows count the traces the Writer cut as dropped, in the runs they came from.
  defp count_cut(%{session: session, run: run} = state, cut_seqs) do
    own = Enum.count(cut_seqs, &(&1 > session.run_started_seq))
    earlier = length(cut_seqs) - own

    %{
      state
      | session: Session.cut(session, own, earlier),
        run: run && Run.cut(run, own, earlier),
        log: MemoryLog.cut(state.log, cut_seqs)
    }
    |> request_stop(:storage_limit)
  end

  defp stop_over_limit(%{session: session} = state) when session.bytes > session.storage_limit,
    do: request_stop(state, :storage_limit)

  defp stop_over_limit(state), do: state

  # A run is only stopped after a write passes the limit, so each start on a full session grows it.
  defp check_storage(%Session{save: true, id: id, bytes: bytes}) do
    if bytes >= storage_limit(id), do: {:error, :storage_limit}, else: :ok
  end

  defp check_storage(_session), do: :ok

  defp delete_unstarted(id) do
    with {:error, reason} <- TraceSessionActions.delete(id),
         do: Logger.error("Deleting unstarted trace session #{id} failed: #{inspect(reason)}")
  end

  defp request_stop(%{session: session, run: %Run{stop_request: nil}} = state, reason) do
    stop_tracer_async(session.node, session.tracer)
    put_stop_request(state, reason, nil)
  end

  defp request_stop(state, _reason), do: state

  defp put_stop_request(%{run: run} = state, reason, origin),
    do: %{state | run: %{run | stop_request: {reason, origin}}}

  defp refresh_storage_limit(%{session: %Session{save: true} = session} = state) do
    session = %{session | storage_limit: storage_limit(session.id)}
    broadcast_entries(session, [])
    stop_over_limit(%{state | session: session})
  end

  defp refresh_storage_limit(state), do: state

  defp down_reason(:noconnection), do: :node_down
  defp down_reason(reason), do: {:tracer_down, reason}

  # The limit counts the Writer's queue, or a fast run saves its whole backlog past it. Until a
  # save refines the ratio, each batch's first event can raise it, as shapes vary within a run.
  defp fit_storage(%Session{save: true} = session, [event | _] = events) do
    sizes = Enum.map(events, &:erlang.external_size/1)

    session =
      if session.refined,
        do: session,
        else: Session.sampled(session, TraceEntryActions.trace_bytes(event), hd(sizes))

    {session, Session.fitting(session, sizes)}
  end

  defp fit_storage(session, events), do: {session, length(events)}

  # Batches are dropped here too, so a flood cannot grow this process' mailbox either.
  defp overloaded?(session) do
    {:message_queue_len, len} = Process.info(self(), :message_queue_len)
    len > @max_mailbox or (session.save and Writer.overloaded?())
  end

  @spec append(state(), [Entry.unnumbered()]) :: state()
  defp append(state, []), do: state

  defp append(%__MODULE__{session: session} = state, entries) do
    {entries, log} = MemoryLog.append(state.log, entries, session.seq)
    session = %{session | seq: session.seq + length(entries)}

    session =
      if session.save,
        do: %{session | queued: session.queued + Writer.append(session, entries)},
        else: session

    broadcast_entries(session, entries)

    %{state | session: session, log: log}
  end

  defp broadcast_entries(session, entries) do
    broadcast({:session_entries, session, entries})
    broadcast_session(session)
  end

  defp broadcast(message), do: Phoenix.PubSub.broadcast(Voyager.PubSub, @topic, message)

  defp broadcast_session(session),
    do: Phoenix.PubSub.broadcast(Voyager.PubSub, @session_topic, {:session_updated, session})
end
