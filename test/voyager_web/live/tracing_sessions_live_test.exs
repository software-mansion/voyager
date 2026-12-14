defmodule VoyagerWeb.TracingSessionsLiveTest do
  # async: false because these tests swap the global erpc impl and drive the app's Tracer.
  use VoyagerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Voyager.Test.TracerFixture

  alias Voyager.Actions.TraceEntries, as: TraceEntryActions
  alias Voyager.Queries.TraceSessions, as: TraceSessionQueries
  alias Voyager.Repo
  alias Voyager.Schemas.TraceSession
  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.Tracer.Session
  alias Voyager.Services.Tracer.Writer

  @node_name node_name()

  setup :setup_tracer

  defp open_sessions(conn, path \\ ~p"/node/#{@node_name}/tracing") do
    {:ok, view, _html} = live(conn, path)
    render_async(view)
    view
  end

  defp tile_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#history-tiles > button")
    |> LazyHTML.attribute("id")
  end

  defp await_queued_creates(count) do
    {:messages, messages} = Process.info(Process.whereis(Tracer), :messages)

    queued =
      Enum.count(messages, fn
        {:"$gen_call", _from, {:create, :ui, _save?}} -> true
        {:"$gen_call", _from, {:create_configured, :ui, _save?, _node, _config}} -> true
        _other -> false
      end)

    if queued < count, do: await_queued_creates(count)
  end

  # A reply Tracer.overview/1 cannot use raises in the fetch task, which the view sees as an exit.
  defp fail_queued_overview do
    {:messages, messages} = Process.info(Process.whereis(Tracer), :messages)

    case Enum.find(messages, &match?({:"$gen_call", _from, {:overview, _id}}, &1)) do
      {:"$gen_call", from, _request} -> GenServer.reply(from, {:saved, %{live: %{}}})
      nil -> fail_queued_overview()
    end
  end

  defp assert_flush_requested do
    assert_receive {:trace, _writer, :receive, {:"$gen_call", _from, :flush}}, 2_000
  end

  defp await_queued(pid, count) do
    {:message_queue_len, queued} = Process.info(pid, :message_queue_len)
    if queued < count, do: await_queued(pid, count)
  end

  defp insert_saved!(overrides \\ %{}) do
    config =
      Map.get(overrides, :config, %Config{
        module: "Elixir.Date",
        function: "leap_year?",
        arity: 1,
        max_events: 100
      })

    row =
      Repo.insert!(%TraceSession{
        origin: Map.get(overrides, :origin, :ui),
        status: Map.get(overrides, :status, :stopped),
        node: Map.get(overrides, :node, @node_name),
        config: config && Map.from_struct(config),
        stop_reason: Map.get(overrides, :stop_reason, :stopped),
        traces: Map.get(overrides, :traces, 42),
        dropped: Map.get(overrides, :dropped, 0),
        bytes: Map.get(overrides, :bytes, 2_000),
        started_at: ~U[2026-11-12 10:00:00.000000Z],
        stopped_at: ~U[2026-11-12 10:01:00.000000Z]
      })

    runs = Map.get(overrides, :runs, 1)

    if runs > 0 do
      events =
        for idx <- 1..runs do
          %{seq: idx - 1, kind: :started, at: idx * 1_000_000, origin: :ui}
        end

      TraceEntryActions.insert_all(row.id, events)
    end

    row
  end

  defp insert_runs!(session_id, spans) do
    entries =
      spans
      |> Enum.with_index()
      |> Enum.flat_map(fn {{from_s, to_s}, idx} ->
        [
          %{seq: idx * 2, kind: :started, at: from_s * 1_000_000, origin: :ui},
          %{
            seq: idx * 2 + 1,
            kind: :stopped,
            at: to_s * 1_000_000,
            origin: :ui,
            reason: :stopped,
            traces: 0,
            dropped: 0
          }
        ]
      end)

    TraceEntryActions.insert_all(session_id, entries)
  end

  defp trace_entry(seq, at, fields \\ %{}) do
    Map.merge(
      %{
        seq: seq,
        kind: :trace,
        type: :call,
        pid: self(),
        process: nil,
        mfa: {Date, :leap_year?, 1},
        at: at
      },
      fields
    )
  end

  defp duplicate_with_failing_pid_resolve(conn, resolve) do
    saved =
      insert_saved!(%{
        config: %Config{
          module: "Elixir.Date",
          function: "leap_year?",
          arity: 1,
          processes: :pids,
          pids: ["<0.42.0>"],
          max_events: 50
        }
      })

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{saved.id}")

    Mox.set_mox_global()
    Mox.stub_with(Voyager.ErpcMock, Voyager.Erpc.Impl)

    Mox.expect(Voyager.ErpcMock, :call, fn _node, :lists, :map, _args, _timeout ->
      resolve.()
    end)

    Application.put_env(:voyager, :erpc, Voyager.ErpcMock)

    view
    |> element("#duplicate-session")
    |> render_click()

    view
    |> element("#copy-session-modal-cancel")
    |> render_click()

    settle(view)
    view
  end

  defp assert_trace_here_drops_config(view) do
    view
    |> element("#trace-here")
    |> render_click()

    view
    |> element("#copy-session-modal-cancel")
    |> render_click()

    {path, flash} = assert_redirect(view)
    active = Tracer.active()
    assert active.config == nil
    assert flash["error"] =~ "Parameters could not be copied"
    assert path == ~p"/node/#{@node_name}/tracing/#{active.id}"
  end

  test "renders empty state with other-node count and switches to all nodes", %{conn: conn} do
    other = insert_saved!(%{node: "worker@127.0.0.1", stop_reason: :interrupted})

    view = open_sessions(conn)

    assert has_element?(view, "#session-count", "0")
    assert has_element?(view, "#node-filter-chip", @node_name)
    assert has_element?(view, "#tiles-empty", "1 saved on other nodes")
    assert has_element?(view, "#overview-empty")
    assert has_element?(view, "#storage-footer", "2 KB")

    view
    |> element("#tiles-show-all-nodes")
    |> render_click()

    assert_patch(view, ~p"/node/#{@node_name}/tracing?node=all")
    assert has_element?(view, "#node-picker-trigger", "All nodes")
    assert has_element?(view, "#session-count", "1")
    assert has_element?(view, "#history-tiles button[data-tone=error]", "worker@127.0.0.1")
    assert has_element?(view, "#session-card[data-session-id='#{other.id}']")
  end

  test "pins the active session once and excludes its saved row from history", %{conn: conn} do
    older = insert_saved!(%{runs: 2, traces: 120})
    active = create!(save: true)
    {:ok, _session} = configure()

    view = open_sessions(conn)

    assert has_element?(view, "#active-session-tile[data-selected]", "Active")
    refute has_element?(view, "#active-session-tile[data-other-node]")
    refute has_element?(view, "#history-tiles #history-#{active.id}")
    assert has_element?(view, "#history-tiles #history-#{older.id}", "120 traces · 2 runs")
    assert has_element?(view, "#session-count", "2")

    view
    |> element("#history-tiles #history-#{older.id}")
    |> render_click()

    assert_patch(view, ~p"/node/#{@node_name}/tracing?session=#{older.id}")
    assert has_element?(view, "#session-card[data-session-id='#{older.id}']")
  end

  test "paginates history with Show older and disables create while running", %{conn: conn} do
    rows = for _ <- 1..22, do: insert_saved!()
    oldest = List.first(rows)

    create!()
    {:ok, _session} = configure()
    {:ok, _session} = Tracer.start(:ui)

    view = open_sessions(conn)

    assert has_element?(view, "#create-session[aria-disabled]")
    refute has_element?(view, "#history-tiles #history-#{oldest.id}")
    assert has_element?(view, "#show-older")

    view
    |> element("#show-older")
    |> render_click()

    assert has_element?(view, "#history-tiles #history-#{oldest.id}")
    refute has_element?(view, "#show-older")
  end

  test "deep-links a session beyond page 1 without disturbing history order", %{conn: conn} do
    rows = for _ <- 1..22, do: insert_saved!()
    oldest = List.first(rows)
    second_oldest = Enum.at(rows, 1)

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{oldest.id}")

    assert has_element?(view, "#session-card[data-session-id='#{oldest.id}']")
    refute has_element?(view, "#history-tiles #history-#{oldest.id}")

    view
    |> element("#show-older")
    |> render_click()

    assert has_element?(view, "#history-tiles #history-#{oldest.id}[data-selected]")

    assert Enum.take(tile_ids(view), -2) == [
             "history-#{second_oldest.id}",
             "history-#{oldest.id}"
           ]
  end

  test "keeps history newest first when a reload also moves the selection", %{conn: conn} do
    [oldest, middle, newest] = for _ <- 1..3, do: insert_saved!()
    foreign = insert_saved!(%{node: "worker@127.0.0.1"})
    local_order = Enum.map([newest, middle, oldest], &"history-#{&1.id}")

    view = open_sessions(conn)

    assert has_element?(view, "#history-#{newest.id}[data-selected]")
    assert tile_ids(view) == local_order

    view
    |> element("#node-filter-clear")
    |> render_click()

    assert tile_ids(view) == ["history-#{foreign.id}" | local_order]

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?node=all&session=#{foreign.id}")

    assert has_element?(view, "#history-#{foreign.id}[data-selected]")

    view
    |> element("#node-picker [data-filter-node='#{@node_name}']")
    |> render_click()

    assert has_element?(view, "#history-#{newest.id}[data-selected]")
    assert tile_ids(view) == local_order
  end

  test "ignores a ?session id too large for the database", %{conn: conn} do
    saved = insert_saved!()

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=99999999999999999999")

    assert has_element?(view, "#session-card[data-session-id='#{saved.id}']")
  end

  test "closes the delete confirmation when another session gets selected", %{conn: conn} do
    first = insert_saved!()
    second = insert_saved!()

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{first.id}")

    view
    |> element("#delete-session")
    |> render_click()

    assert has_element?(view, "#delete-session-modal")

    render_patch(view, ~p"/node/#{@node_name}/tracing?session=#{second.id}")

    refute has_element?(view, "#delete-session-modal")
    assert TraceSessionQueries.get(first.id)
  end

  test "falls back to default selection when ?session is hidden by the filter or unknown", %{
    conn: conn
  } do
    local = insert_saved!()
    foreign = insert_saved!(%{node: "worker@127.0.0.1"})

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{foreign.id}")
    assert has_element?(view, "#session-card[data-session-id='#{local.id}']")

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{foreign.id + 999}")
    assert has_element?(view, "#session-card[data-session-id='#{local.id}']")
  end

  test "counts the pinned active tile when filtering by another node", %{conn: conn} do
    create!()
    {:ok, _session} = configure()

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?node=worker@127.0.0.1")

    assert has_element?(view, "#active-session-tile")
    assert has_element?(view, "#session-count", "1")
  end

  test "asks whether to save a new session and warns before replacing an unsaved one", %{
    conn: conn
  } do
    create!()
    {:ok, _session} = configure()

    view = open_sessions(conn)

    view
    |> element("#create-session")
    |> render_click()

    assert has_element?(view, "#create-session-modal #replace-unsaved-warning")

    view
    |> element("#create-session-modal-confirm")
    |> render_click()

    {path, _flash} = assert_redirect(view)
    active = Tracer.active()
    assert active.save
    assert path == ~p"/node/#{@node_name}/tracing/#{active.id}"
  end

  test "answering No creates an unsaved session and dismissing creates nothing", %{conn: conn} do
    view = open_sessions(conn)

    view
    |> element("#create-session")
    |> render_click()

    refute has_element?(view, "#replace-unsaved-warning")

    view
    |> element("#create-session-modal-backdrop")
    |> render_click()

    refute has_element?(view, "#create-session-modal")
    assert Tracer.active() == nil

    view
    |> element("#create-session")
    |> render_click()

    view
    |> element("#create-session-modal-cancel")
    |> render_click()

    assert_redirect(view)
    refute Tracer.active().save
  end

  test "stops a running session after confirmation and unloads it", %{conn: conn} do
    active = create!(save: true)
    {:ok, _session} = configure()
    {:ok, _session} = Tracer.start(:ui)

    view = open_sessions(conn)

    assert has_element?(view, "#overview-status[data-tone=running]")
    refute has_element?(view, "#delete-session")

    view
    |> element("#stop-session")
    |> render_click()

    assert has_element?(view, "#stop-session-modal")

    view
    |> element("#stop-session-modal-confirm")
    |> render_click()

    settle(view)

    assert has_element?(view, "#overview-status[data-tone=open]")
    assert has_element?(view, "#unload-session")

    view
    |> element("#unload-session")
    |> render_click()

    settle(view)

    refute has_element?(view, "#active-session-tile")
    assert has_element?(view, "#history-tiles #history-#{active.id}")
    assert has_element?(view, "#load-session")
  end

  test "unpins the active session when the Tracer restarts", %{conn: conn} do
    active = create!(save: true)
    {:ok, _session} = configure()

    view = open_sessions(conn)

    assert has_element?(view, "#active-session-tile")
    refute has_element?(view, "#history-tiles #history-#{active.id}")

    restart_tracer!()

    refute has_element?(view, "#active-session-tile")
    assert has_element?(view, "#history-tiles #history-#{active.id}")
  end

  test "moves a replaced active saved session into history once", %{conn: conn} do
    older = insert_saved!()
    replaced = create!(save: true)
    {:ok, _session} = configure()

    view = open_sessions(conn)

    assert has_element?(view, "#active-session-tile[phx-value-id='#{replaced.id}']")
    assert has_element?(view, "#session-count", "2")

    unsaved = create!(save: false)
    settle(view)

    assert has_element?(view, "#active-session-tile[phx-value-id='#{unsaved.id}']")
    assert has_element?(view, "#history-tiles #history-#{replaced.id}")
    assert has_element?(view, "#session-count", "3")

    {:ok, _session} = Tracer.load(older.id)
    settle(view)

    assert has_element?(view, "#active-session-tile[phx-value-id='#{older.id}']")
    refute has_element?(view, "#history-tiles #history-#{older.id}")
    assert Enum.count(tile_ids(view), &(&1 == "history-#{replaced.id}")) == 1
    assert has_element?(view, "#session-count", "2")
  end

  test "a session with no traces is removed without a zero count", %{conn: conn} do
    session = insert_saved!(%{traces: 0})
    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{session.id}")

    view
    |> element("#delete-session")
    |> render_click()

    assert has_element?(
             view,
             "#delete-session-modal span.font-mono.text-base-content",
             "Date.leap_year?/1"
           )

    assert has_element?(view, "#delete-session-modal", "session will be removed from history.")
    refute has_element?(view, "#delete-session-modal", "0 traces")
  end

  test "loads a saved session from this node and deletes one after confirmation", %{conn: conn} do
    first = insert_saved!(%{dropped: 5})
    second = insert_saved!()

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{first.id}")

    assert has_element?(view, "#total-dropped", "5")

    view
    |> element("#delete-session")
    |> render_click()

    assert has_element?(view, "#delete-session-modal")

    view
    |> element("#delete-session-modal-confirm")
    |> render_click()

    settle(view)

    refute TraceSessionQueries.get(first.id)
    refute has_element?(view, "#history-tiles #history-#{first.id}")
    assert has_element?(view, "#session-card[data-session-id='#{second.id}']")

    view
    |> element("#load-session")
    |> render_click()

    settle(view)

    assert has_element?(view, "#active-session-tile")
    assert Tracer.active().id == second.id
  end

  test "shows other-node note for active session and Trace on this node for foreign saved rows",
       %{
         conn: conn
       } do
    foreign =
      insert_saved!(%{
        node: "worker@127.0.0.1",
        config: %Config{
          module: "Elixir.Date",
          function: "leap_year?",
          arity: 1,
          processes: :all,
          max_events: 50
        }
      })

    create!(save: true)
    {:ok, _session} = configure()

    :sys.replace_state(Tracer, fn state ->
      %{
        state
        | session: %{
            state.session
            | node: :"worker@127.0.0.1",
              status: :stopped,
              stop_reason: :disconnected
          }
      }
    end)

    view = open_sessions(conn)

    assert has_element?(view, "#other-node-note", "worker@127.0.0.1")
    assert has_element?(view, "#node-filter-chip", @node_name)
    assert has_element?(view, "#active-session-tile[data-other-node]")

    view
    |> element("#node-filter-clear")
    |> render_click()

    view
    |> element("#history-tiles #history-#{foreign.id}")
    |> render_click()

    refute has_element?(view, "#load-session")
    refute has_element?(view, "#duplicate-session")
    assert has_element?(view, "#trace-here")

    view
    |> element("#trace-here")
    |> render_click()

    view
    |> element("#copy-session-modal-cancel")
    |> render_click()

    {path, _flash} = assert_redirect(view)
    active = Tracer.active()
    refute active.save
    assert active.node == Node.self()
    assert active.config.module == "Elixir.Date"
    assert path == ~p"/node/#{@node_name}/tracing/#{active.id}"
  end

  test "duplicates a saved session from this node into a new one, keeping its pids", %{
    conn: conn
  } do
    pid = Voyager.Pid.format(self(), :distribution)

    saved =
      insert_saved!(%{
        config: %Config{
          module: "Elixir.Date",
          function: "leap_year?",
          arity: 1,
          processes: :pids,
          pids: [pid],
          max_events: 50
        }
      })

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{saved.id}")

    view
    |> element("#duplicate-session")
    |> render_click()

    view
    |> element("#copy-session-modal-confirm")
    |> render_click()

    {path, _flash} = assert_redirect(view)
    active = Tracer.active()
    assert active.save
    assert active.id != saved.id
    assert active.status == :idle
    assert active.config.pids == [pid]
    assert TraceSessionQueries.get(saved.id)
    assert path == ~p"/node/#{@node_name}/tracing/#{active.id}"
  end

  test "duplicates the active session once it has stopped", %{conn: conn} do
    start!(%{}, save: true)
    %{id: original_id, config: config} = Tracer.active()
    view = open_sessions(conn)

    assert has_element?(view, "#duplicate-session[aria-disabled='true']")

    Tracer.stop(:ui)
    assert_receive {:session_entries, %{status: :stopped}, _entries}, 2_000
    settle(view)

    view
    |> element("#duplicate-session:not([aria-disabled])")
    |> render_click()

    view
    |> element("#copy-session-modal-cancel")
    |> render_click()

    {path, _flash} = assert_redirect(view)
    active = Tracer.active()
    refute active.save
    assert active.id != original_id
    assert active.config == config
    assert TraceSessionQueries.get(original_id)
    assert path == ~p"/node/#{@node_name}/tracing/#{active.id}"
  end

  test "hides Duplicate for a session with no parameters", %{conn: conn} do
    create!(save: true)
    view = open_sessions(conn)

    assert has_element?(view, "#unload-session")
    refute has_element?(view, "#duplicate-session")
  end

  test "confirms before unloading or replacing an unsaved configured session", %{conn: conn} do
    saved = insert_saved!()
    unsaved = create!(save: false)
    {:ok, _session} = configure()

    view = open_sessions(conn)

    view
    |> element("#unload-session")
    |> render_click()

    assert has_element?(view, "#unload-session-modal")
    assert Tracer.active().id == unsaved.id

    view
    |> element("#unload-session-modal-confirm")
    |> render_click()

    settle(view)

    assert Tracer.active() == nil
    refute has_element?(view, "#active-session-tile")

    unsaved = create!(save: false)
    {:ok, _session} = configure()

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{saved.id}")

    view
    |> element("#load-session")
    |> render_click()

    assert has_element?(view, "#load-session-modal")
    assert Tracer.active().id == unsaved.id

    view
    |> element("#load-session-modal-confirm")
    |> render_click()

    settle(view)

    assert Tracer.active().id == saved.id
    assert has_element?(view, "#active-session-tile")
  end

  test "enables Load into tracer once the running session stops", %{conn: conn} do
    start!()
    saved = insert_saved!()
    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{saved.id}")

    assert has_element?(view, "#load-session[aria-disabled='true']:not([phx-click])")

    Tracer.stop(:ui)
    assert_receive {:session_entries, %{status: :stopped}, _entries}, 2_000
    settle(view)

    assert has_element?(view, "#load-session[phx-click]:not([aria-disabled])")
  end

  test "flashes when Trace on this node cannot copy the saved session's parameters", %{conn: conn} do
    foreign =
      insert_saved!(%{
        node: "worker@127.0.0.1",
        config: %Config{
          module: "erlang",
          function: "send",
          arity: 2,
          processes: :all,
          max_events: 50
        }
      })

    view =
      open_sessions(conn, ~p"/node/#{@node_name}/tracing?node=all&session=#{foreign.id}")

    assert_trace_here_drops_config(view)
  end

  test "flashes when Trace on this node drops a pid-scoped session's parameters", %{conn: conn} do
    foreign =
      insert_saved!(%{
        node: "worker@127.0.0.1",
        config: %Config{
          module: "Elixir.Date",
          function: "leap_year?",
          arity: 1,
          processes: :pids,
          pids: ["<0.42.0>"],
          max_events: 50
        }
      })

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?node=all&session=#{foreign.id}")

    assert_trace_here_drops_config(view)
  end

  test "flashes when Trace on this node finds a stored config that no longer loads", %{
    conn: conn
  } do
    foreign = insert_saved!(%{node: "worker@127.0.0.1"})

    TraceSession
    |> Repo.get!(foreign.id)
    |> Ecto.Changeset.change(config: %{"module" => "Elixir.Date", "processes" => "everything"})
    |> Repo.update!()

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?node=all&session=#{foreign.id}")

    assert_trace_here_drops_config(view)
  end

  test "keeps a reconfigured session's traces and totals visible", %{conn: conn} do
    row = insert_saved!(%{status: :idle, stop_reason: nil, traces: 42})

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{row.id}")

    assert has_element?(view, "#history-#{row.id}", "42 traces")
    assert has_element?(view, "#overview-totals")
    assert has_element?(view, "#overview-runs", "1 run")
    refute has_element?(view, "#overview-idle")
  end

  test "keeps the charts of the active session once it is reconfigured after a run", %{
    conn: conn
  } do
    start!()
    call_traced!(1, 1)
    :ok = Tracer.stop(:ui)

    view = open_sessions(conn)
    assert has_element?(view, "#overview-runs", "1 run")

    {:ok, _session} = configure(%{max_events: 5})
    settle(view)
    render_async(view)

    assert has_element?(view, "#overview-status", "Ready")
    assert has_element?(view, "#overview-runs", "1 run")
    assert has_element?(view, "#overview-activity")
    refute has_element?(view, "#overview-idle")
  end

  test "flashes, drops the stale row and re-enables actions when Load finds no session", %{
    conn: conn
  } do
    other = insert_saved!()
    saved = insert_saved!()

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{saved.id}")

    assert has_element?(view, "#session-count", "2")

    Repo.delete!(saved)

    view
    |> element("#load-session")
    |> render_click()

    settle(view)

    assert has_element?(view, "#flash-error", "No such tracing session.")
    refute has_element?(view, "#history-tiles #history-#{saved.id}")
    assert has_element?(view, "#session-count", "1")
    assert has_element?(view, "#session-card[data-session-id='#{other.id}']")
    assert has_element?(view, "#load-session")
    refute has_element?(view, "#load-session[disabled]")
  end

  test "flashes and drops the stale row when Delete finds no session", %{conn: conn} do
    other = insert_saved!()
    saved = insert_saved!()

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{saved.id}")

    Repo.delete!(saved)

    view
    |> element("#delete-session")
    |> render_click()

    view
    |> element("#delete-session-modal-confirm")
    |> render_click()

    settle(view)

    assert has_element?(view, "#flash-error", "No such tracing session.")
    refute has_element?(view, "#history-tiles #history-#{saved.id}")
    assert has_element?(view, "#session-count", "1")
    assert has_element?(view, "#session-card[data-session-id='#{other.id}']")
    refute has_element?(view, "#load-session[disabled]")
  end

  test "flashes when the node is unreachable while resolving a duplicated session's pids", %{
    conn: conn
  } do
    view =
      duplicate_with_failing_pid_resolve(conn, fn -> :erlang.error({:erpc, :noconnection}) end)

    assert has_element?(view, "#flash-error", "Node is unreachable.")
    refute has_element?(view, "#duplicate-session[disabled]")
    assert Tracer.active() == nil
  end

  test "flashes when the node fails while resolving a duplicated session's pids", %{conn: conn} do
    view = duplicate_with_failing_pid_resolve(conn, fn -> exit(:killed) end)

    assert has_element?(view, "#flash-error", "The node could not resolve the traced PIDs.")
    refute has_element?(view, "#duplicate-session[disabled]")
  end

  test "keeps duplicated parameters off a session that replaces the new one meanwhile", %{
    conn: conn
  } do
    saved =
      insert_saved!(%{
        config: %Config{
          module: "Elixir.Date",
          function: "leap_year?",
          arity: 1,
          processes: :all,
          max_events: 50
        }
      })

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{saved.id}")

    :ok = :sys.suspend(Tracer)

    view
    |> element("#duplicate-session")
    |> render_click()

    view
    |> element("#copy-session-modal-cancel")
    |> render_click()

    await_queued_creates(1)
    other = Task.async(fn -> Tracer.create(:ui, save: false) end)
    await_queued_creates(2)

    assert has_element?(view, "#duplicate-session[disabled]")

    :ok = :sys.resume(Tracer)
    {:ok, %{id: other_id}} = Task.await(other)

    {path, _flash} = assert_redirect(view)
    refute path == ~p"/node/#{@node_name}/tracing/#{other_id}"
    assert %{id: ^other_id, config: nil} = Tracer.active()
  end

  test "updates the running session totals on live PubSub broadcasts and ticks", %{conn: conn} do
    start!()

    view = open_sessions(conn)

    assert has_element?(view, "#overview-status[data-tone=running]")
    assert has_element?(view, "#total-traces", "0")

    call_traced!(3, 3)
    put_queued(view)
    send(view.pid, :tick)

    assert has_element?(view, "#total-traces", "3")
    assert has_element?(view, "#active-session-tile", "3 traces")
  end

  test "redraws the storage footer and total once the storage limit changes", %{conn: conn} do
    insert_saved!()
    view = open_sessions(conn)

    assert has_element?(view, "#storage-footer", "of 100 MB")
    assert has_element?(view, "#total-storage", "of 100 MB")

    :ok = Tracer.put_storage_limit_mb(250)
    _ = :sys.get_state(Tracer)

    assert has_element?(view, "#storage-footer", "of 250 MB")
    assert has_element?(view, "#total-storage", "of 250 MB")
  end

  test "sums the run times of a saved session's runs", %{conn: conn} do
    single = insert_saved!(%{runs: 0})
    insert_runs!(single.id, [{1, 61}])
    multi = insert_saved!(%{runs: 0})
    insert_runs!(multi.id, [{1, 31}, {100, 115}])

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{single.id}")
    assert has_element?(view, "#total-runs", "1:00 run time")

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{multi.id}")
    assert has_element?(view, "#total-runs", "2")
    assert has_element?(view, "#total-runs", "0:45 run time")
  end

  test "sums the run times of a loaded session that ran twice", %{conn: conn} do
    row = insert_saved!(%{runs: 0})
    insert_runs!(row.id, [{1, 21}, {31, 61}])

    {:ok, _session} = Tracer.load(row.id)
    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{row.id}")

    assert has_element?(view, "#total-runs", "0:50 run time")
  end

  test "counts an interrupted run up to its last trace", %{conn: conn} do
    row = insert_saved!(%{runs: 0, stop_reason: :interrupted})

    TraceEntryActions.insert_all(row.id, [
      %{seq: 0, kind: :started, at: 1_000_000, origin: :ui},
      trace_entry(1, 21_000_000)
    ])

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{row.id}")
    assert has_element?(view, "#total-runs", "0:20 run time")

    {:ok, _session} = Tracer.load(row.id)
    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{row.id}")
    assert has_element?(view, "#total-runs", "0:20 run time")
  end

  test "shows no run time for an interrupted run without traces", %{conn: conn} do
    row = insert_saved!(%{runs: 0, traces: 0, stop_reason: :interrupted})
    TraceEntryActions.insert_all(row.id, [%{seq: 0, kind: :started, at: 1_000_000, origin: :ui}])

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{row.id}")
    assert has_element?(view, "#overview-runs", "1 run")
    refute has_element?(view, "#total-runs", "run time")

    {:ok, _session} = Tracer.load(row.id)
    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{row.id}")
    assert has_element?(view, "#overview-runs", "1 run")
    refute has_element?(view, "#total-runs", "run time")
  end

  test "shows no run time once one of several runs was interrupted without traces", %{
    conn: conn
  } do
    row = insert_saved!(%{runs: 0, traces: 0, stop_reason: :interrupted})
    insert_runs!(row.id, [{1, 31}])

    TraceEntryActions.insert_all(row.id, [%{seq: 2, kind: :started, at: 100_000_000, origin: :ui}])

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{row.id}")
    assert has_element?(view, "#overview-runs", "2 runs")
    refute has_element?(view, "#total-runs", "run time")
  end

  test "shows only an exact run time while the overview loads", %{conn: conn} do
    single = insert_saved!()
    multi = insert_saved!(%{runs: 2})
    interrupted = insert_saved!(%{stop_reason: :interrupted})

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?node=all")
    :sys.suspend(Tracer)

    view
    |> element("#history-tiles #history-#{multi.id}")
    |> render_click()

    assert has_element?(view, "#total-runs", "2")
    refute has_element?(view, "#total-runs", "run time")

    view
    |> element("#history-tiles #history-#{interrupted.id}")
    |> render_click()

    refute has_element?(view, "#total-runs", "run time")

    view
    |> element("#history-tiles #history-#{single.id}")
    |> render_click()

    assert has_element?(view, "#total-runs", "1:00 run time")
  end

  test "shows a running session's run time on a later run only once the overview loads", %{
    conn: conn
  } do
    other = insert_saved!()
    start!()
    :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, %{status: :stopped}, _entries}, 2_000
    {:ok, _session} = Tracer.start(:ui)

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{other.id}")
    :ok = :sys.suspend(Tracer)

    view
    |> element("#active-session-tile")
    |> render_click()

    assert has_element?(view, "#stop-session")
    assert has_element?(view, "#total-runs", "2")
    refute has_element?(view, "#total-runs", "run time")

    :ok = :sys.resume(Tracer)
    render_async(view)

    assert has_element?(view, "#total-runs", "run time")
  end

  test "shows a stopped session's run time after a later run only once the overview loads", %{
    conn: conn
  } do
    other = insert_saved!()
    start!()
    :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, %{status: :stopped}, _entries}, 2_000
    {:ok, _session} = Tracer.start(:ui)
    :ok = Tracer.stop(:ui)

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{other.id}")
    :ok = :sys.suspend(Tracer)

    view
    |> element("#active-session-tile")
    |> render_click()

    assert has_element?(view, "#total-runs", "2")
    refute has_element?(view, "#total-runs", "run time")

    :ok = :sys.resume(Tracer)
    render_async(view)

    assert has_element?(view, "#total-runs", "run time")
  end

  test "describes an unloaded saved idle session as not started", %{conn: conn} do
    idle = insert_saved!(%{status: :idle, stop_reason: nil, runs: 0, traces: 0})

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{idle.id}")

    assert has_element?(view, "#overview-status", "Ready")
    assert has_element?(view, "#overview-meta", "Not started · created")
    refute has_element?(view, "#overview-meta", "Stopped")
  end

  test "mounts immediately while Tracer is blocked, ignores premature events, and loads on resume",
       %{conn: conn} do
    saved = insert_saved!()
    active = create!()
    {:ok, _session} = configure()

    :ok = :sys.suspend(Tracer)
    {:ok, view, _html} = live(conn, ~p"/node/#{@node_name}/tracing")

    assert has_element?(view, "#sessions-loading")
    refute has_element?(view, "#sessions-list-card")

    render_click(view, "create-session", %{})
    refute has_element?(view, "#create-session-modal")

    :ok = :sys.resume(Tracer)
    render_async(view)

    refute has_element?(view, "#sessions-loading")
    assert has_element?(view, "#active-session-tile[data-selected]")
    assert has_element?(view, "#history-tiles #history-#{saved.id}")
    assert has_element?(view, "#session-card[data-session-id='#{active.id}']")
  end

  test "mounts immediately while Writer is blocked and loads once it resumes", %{conn: conn} do
    saved = insert_saved!()

    :ok = :sys.suspend(Writer)
    on_exit(fn -> :sys.resume(Writer) end)

    {:ok, view, _html} = live(conn, ~p"/node/#{@node_name}/tracing")

    assert has_element?(view, "#sessions-loading")

    :ok = :sys.resume(Writer)
    render_async(view)

    assert has_element?(view, "#history-tiles #history-#{saved.id}")
  end

  test "applies a broadcast arriving during initial load and honors ?session", %{conn: conn} do
    saved = insert_saved!()
    active = create!()
    {:ok, _session} = configure()

    :ok = :sys.suspend(Tracer)
    {:ok, view, _html} = live(conn, ~p"/node/#{@node_name}/tracing?session=#{saved.id}")

    send(view.pid, {:session_entries, active, []})

    assert has_element?(view, "#active-session-tile")
    assert has_element?(view, "#session-card[data-session-id='#{saved.id}']")

    :ok = :sys.resume(Tracer)
    render_async(view)

    assert has_element?(view, "#active-session-tile")
    assert has_element?(view, "#session-card[data-session-id='#{saved.id}']")
  end

  @tag capture_log: true
  test "renders saved history and flashes an error if initial load exits", %{conn: conn} do
    saved = insert_saved!()

    :ok = Supervisor.terminate_child(Voyager.Services.Tracer.Supervisor, Tracer)
    on_exit(fn -> Supervisor.restart_child(Voyager.Services.Tracer.Supervisor, Tracer) end)

    view = open_sessions(conn)

    assert has_element?(view, "#flash-error", "The tracer did not respond. Try again.")
    assert has_element?(view, "#history-tiles #history-#{saved.id}")
    assert has_element?(view, "#session-card[data-session-id='#{saved.id}']")
  end

  test "keeps loaded older pages when deleting a row from beyond page 1", %{conn: conn} do
    rows = for _ <- 1..22, do: insert_saved!()
    oldest = List.first(rows)
    second_oldest = Enum.at(rows, 1)

    view = open_sessions(conn)

    view
    |> element("#show-older")
    |> render_click()

    view
    |> element("#history-tiles #history-#{oldest.id}")
    |> render_click()

    view
    |> element("#delete-session")
    |> render_click()

    view
    |> element("#delete-session-modal-confirm")
    |> render_click()

    settle(view)

    refute has_element?(view, "#history-tiles #history-#{oldest.id}")
    assert has_element?(view, "#history-tiles #history-#{second_oldest.id}")
    assert has_element?(view, "#session-count", "21")
    refute has_element?(view, "#show-older")
  end

  test "renders overview Runs, Activity, Outcome and Top functions cards", %{conn: conn} do
    first_cfg = %Config{
      module: "Elixir.Date",
      function: "_",
      arity: nil,
      return_trace: true,
      max_events: 100
    }

    second_cfg = %{first_cfg | scope: :local}

    saved =
      insert_saved!(%{
        config: second_cfg,
        runs: 0,
        traces: 8,
        stop_reason: :event_limit
      })

    in_a = %{pid: self(), process: :worker_a, mfa: {Date, :f1, 1}}
    in_b = %{pid: spawn(fn -> :ok end), process: :worker_b, mfa: {Date, :f6, 1}}

    TraceEntryActions.insert_all(saved.id, [
      %{
        seq: 0,
        kind: :configured,
        at: 1_000_000,
        origin: :ui,
        node: Node.self(),
        config: first_cfg
      },
      %{seq: 1, kind: :started, at: 2_000_000, origin: :ui},
      trace_entry(2, 3_000_000, in_a),
      trace_entry(3, 4_000_000, Map.merge(in_a, %{type: :return, value: :ok, duration_us: 10})),
      %{
        seq: 4,
        kind: :stopped,
        at: 6_000_000,
        origin: :ui,
        reason: :stopped,
        traces: 2,
        dropped: 0
      },
      %{
        seq: 5,
        kind: :configured,
        at: 7_000_000,
        origin: :ui,
        node: Node.self(),
        config: second_cfg
      },
      %{seq: 6, kind: :started, at: 8_000_000, origin: :mcp},
      trace_entry(7, 9_000_000, %{in_b | mfa: {Date, :f2, 1}}),
      trace_entry(8, 9_100_000, %{in_b | mfa: {Date, :f3, 1}}),
      trace_entry(9, 9_200_000, %{in_b | mfa: {Date, :f4, 1}}),
      trace_entry(10, 9_300_000, %{in_b | mfa: {Date, :f5, 1}}),
      trace_entry(11, 9_400_000, in_b),
      trace_entry(
        12,
        9_500_000,
        Map.merge(in_b, %{type: :exception, value: :boom, duration_us: 20})
      ),
      %{
        seq: 13,
        kind: :stopped,
        at: 12_000_000,
        origin: :mcp,
        reason: :event_limit,
        traces: 6,
        dropped: 0
      }
    ])

    {:ok, view, _html} = live(conn, ~p"/node/#{@node_name}/tracing")
    render_async(view)

    assert has_element?(view, "#overview-runs", "2 runs")
    assert has_element?(view, "#overview-runs", "Scope")
    assert has_element?(view, "#overview-run-1", "Stopped on request")
    assert has_element?(view, "#overview-run-2", "Event limit reached")
    assert has_element?(view, "#overview-activity", "traces over all runs · 1s slices")
    assert has_element?(view, "#overview-activity [data-tip='2s without a run']", "+2s")
    assert has_element?(view, "#activity-bars[data-tooltip-target='#activity-bars-tip']")
    assert view |> element("#activity-bars-portal") |> render() =~ ~s(id="activity-bars-tip")
    assert has_element?(view, "#activity-scale", "/s")
    assert has_element?(view, "#overview-outcome", "Exceptions")
    assert has_element?(view, "#outcome-processes", "2")
    assert has_element?(view, "#overview-functions", "others (1)")
  end

  test "says the activity covers only the latest runs once they pass the bucket cap", %{
    conn: conn
  } do
    saved = insert_saved!(%{runs: 0, traces: 61})
    config = %Config{module: "Elixir.Date", function: "leap_year?", arity: 1, max_events: 100}

    runs =
      Enum.flat_map(1..61, fn idx ->
        seq = idx * 3 - 2
        started_at = idx * 10_000_000

        [
          %{seq: seq, kind: :started, at: started_at, origin: :ui},
          trace_entry(seq + 1, started_at + 1_000_000),
          %{
            seq: seq + 2,
            kind: :stopped,
            at: started_at + 2_000_000,
            origin: :ui,
            reason: :stopped,
            traces: 1,
            dropped: 0
          }
        ]
      end)

    TraceEntryActions.insert_all(saved.id, [
      %{seq: 0, kind: :configured, at: 0, origin: :ui, node: Node.self(), config: config} | runs
    ])

    view = open_sessions(conn)

    assert has_element?(view, "#overview-runs", "61 runs")
    assert has_element?(view, "#overview-activity", "latest 60 of 61 runs · 2s slices")
    assert has_element?(view, "#overview-activity [data-tip='8s without a run']")
    refute has_element?(view, "#overview-activity [data-tip='8s without a run']", "+8s")
  end

  @tag capture_log: true
  test "keeps the charts and flags the failure when a running session's refresh fails", %{
    conn: conn
  } do
    start!(%{}, save: true)
    view = open_sessions(conn)
    assert has_element?(view, "#overview-runs", "1 run")
    refute has_element?(view, "#overview-error")

    :ok = :sys.suspend(Tracer)
    send(view.pid, :tick)
    fail_queued_overview()
    render_async(view)

    assert has_element?(view, "#overview-error")
    assert has_element?(view, "#overview-runs", "1 run")

    send(view.pid, :tick)
    assert has_element?(view, "#overview-error")

    :ok = :sys.resume(Tracer)
    render_async(view)

    refute has_element?(view, "#overview-error")
    assert has_element?(view, "#overview-runs", "1 run")
  end

  @tag capture_log: true
  test "retries a stopped session's failed overview on request", %{conn: conn} do
    saved = insert_saved!(%{runs: 0})
    insert_runs!(saved.id, [{1, 61}])
    other = insert_saved!()

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{other.id}")
    :ok = :sys.suspend(Tracer)

    view
    |> element("#history-tiles #history-#{saved.id}")
    |> render_click()

    fail_queued_overview()
    render_async(view)

    assert has_element?(view, "#overview-error")
    refute has_element?(view, "#overview-runs")

    send(view.pid, :tick)
    refute has_element?(view, "#overview-loading")

    view
    |> element("#retry-overview")
    |> render_click()

    assert has_element?(view, "#overview-error")
    assert has_element?(view, "#overview-loading")

    :ok = :sys.resume(Tracer)
    render_async(view)

    refute has_element?(view, "#overview-error")
    assert has_element?(view, "#overview-runs", "1 run")
  end

  test "flags the overview of a session that is gone", %{conn: conn} do
    saved = insert_saved!()
    other = insert_saved!()

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{other.id}")
    :ok = :sys.suspend(Tracer)

    view
    |> element("#history-tiles #history-#{saved.id}")
    |> render_click()

    Repo.delete!(saved)
    :ok = :sys.resume(Tracer)
    render_async(view)

    assert has_element?(view, "#overview-error")
    refute has_element?(view, "#overview-loading")
    refute has_element?(view, "#overview-runs")
  end

  @tag capture_log: true
  test "drops an overview failure that lands after the selection left for an unstarted session",
       %{conn: conn} do
    saved = insert_saved!()
    other = insert_saved!()

    idle =
      %{status: :idle, stop_reason: nil, runs: 0, traces: 0}
      |> insert_saved!()
      |> Ecto.Changeset.change(started_at: nil, stopped_at: nil)
      |> Repo.update!()

    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{other.id}")
    :ok = :sys.suspend(Tracer)

    view
    |> element("#history-tiles #history-#{saved.id}")
    |> render_click()

    :ok = :sys.suspend(view.pid)
    send(view.pid, {:session_deleted, saved.id})
    fail_queued_overview()
    await_queued(view.pid, 2)
    :ok = :sys.resume(view.pid)
    :ok = :sys.resume(Tracer)
    render_async(view)

    assert has_element?(view, "#session-card[data-session-id='#{idle.id}']")
    assert has_element?(view, "#overview-idle")
    refute has_element?(view, "#overview-error")
  end

  @tag capture_log: true
  test "redraws a running session's charts once a Tracer restart interrupts it", %{conn: conn} do
    start!(%{}, save: true)
    view = open_sessions(conn)
    assert has_element?(view, "#overview-run-1", "Running")
    assert has_element?(view, "#overview-activity", "last 1m")

    restart_tracer!()
    render_async(view)

    assert has_element?(view, "#overview-run-1", "Voyager restarted during the run")
    refute has_element?(view, "#overview-run-1", "Running")
    refute has_element?(view, "#overview-activity", "last 1m")
    refute has_element?(view, "#overview-error")
  end

  test "keeps an active unconfigured saved session loaded and deletes it when unloaded", %{
    conn: conn
  } do
    {:ok, %{id: id}} = Tracer.create(:ui, save: true)

    view = open_sessions(conn)

    assert has_element?(view, "#active-session-tile")
    assert has_element?(view, "#session-card[data-session-id='#{id}']")

    view
    |> element("#unload-session")
    |> render_click()

    settle(view)

    refute has_element?(view, "#active-session-tile")
    refute has_element?(view, "#history-tiles #history-#{id}")
    assert has_element?(view, "#overview-empty")
    assert nil == TraceSessionQueries.get(id)
  end

  test "deletes a non-running active saved session after confirmation", %{conn: conn} do
    history = insert_saved!()
    {:ok, %{id: id}} = Tracer.create(:ui, save: true)

    view = open_sessions(conn)

    assert has_element?(view, "#active-session-tile")
    assert has_element?(view, "#delete-session")

    view
    |> element("#delete-session")
    |> render_click()

    assert has_element?(view, "#delete-session-modal", "This session")

    view
    |> element("#delete-session-modal-confirm")
    |> render_click()

    settle(view)

    refute has_element?(view, "#active-session-tile")
    assert has_element?(view, "#session-card[data-session-id='#{history.id}']")
    assert nil == Tracer.active()
    assert nil == TraceSessionQueries.get(id)
  end

  test "hides the delete button for an unsaved active session", %{conn: conn} do
    {:ok, _session} = Tracer.create(:ui, save: false)

    view = open_sessions(conn)

    assert has_element?(view, "#active-session-tile")
    refute has_element?(view, "#delete-session")
  end

  test "lists an unloaded saved session as stopped once the Writer catches up", %{conn: conn} do
    session = start!(%{}, save: true)
    Writer.flush()
    view = open_sessions(conn)

    :ok = :sys.suspend(Writer)
    on_exit(fn -> :sys.resume(Writer) end)

    :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, %{status: :stopped}, _entries}, 2_000

    :ok = Tracer.close()

    assert has_element?(view, "#history-#{session.id}")

    :ok = :sys.resume(Writer)
    Writer.flush()
    settle(view)

    assert has_element?(view, "#history-#{session.id}[data-tone=open]")
  end

  test "drops a saved session deleted from its own page", %{conn: conn} do
    kept = insert_saved!()
    deleted = insert_saved!()
    view = open_sessions(conn)

    assert has_element?(view, "#session-card[data-session-id='#{deleted.id}']")

    page = open(conn, deleted.id)

    page
    |> element("#session-delete")
    |> render_click()

    page
    |> element("#delete-session-modal-confirm")
    |> render_click()

    assert_redirect(page)
    settle(view)

    refute has_element?(view, "#history-#{deleted.id}")
    assert has_element?(view, "#session-count", "1")
    assert has_element?(view, "#session-card[data-session-id='#{kept.id}']")
  end

  test "drops the unload confirmation once another session replaces the active one", %{
    conn: conn
  } do
    create!(save: false)
    {:ok, _session} = configure()
    view = open_sessions(conn)

    view
    |> element("#unload-session")
    |> render_click()

    assert has_element?(view, "#unload-session-modal")

    %{id: replacement_id} = create!(save: false)
    {:ok, _session} = configure()
    settle(view)

    refute has_element?(view, "#unload-session-modal")
    assert %{id: ^replacement_id} = Tracer.active()
  end

  test "leaves a session that replaced the one being unloaded", %{conn: conn} do
    create!(save: true)
    {:ok, _session} = configure()
    view = open_sessions(conn)

    :ok = :sys.suspend(Tracer)
    other = Task.async(fn -> Tracer.create(:ui, save: false) end)
    await_queued_creates(1)

    view
    |> element("#unload-session")
    |> render_click()

    :ok = :sys.resume(Tracer)
    {:ok, %{id: other_id}} = Task.await(other)
    settle(view)

    assert has_element?(
             view,
             "#flash-error",
             "The session was reconfigured or replaced meanwhile."
           )

    assert %{id: ^other_id} = Tracer.active()
  end

  test "keeps the active session when a duplicated session's pids cannot be resolved", %{
    conn: conn
  } do
    %{id: active_id} = create!(save: true)
    {:ok, _session} = configure()

    view =
      duplicate_with_failing_pid_resolve(conn, fn -> :erlang.error({:erpc, :noconnection}) end)

    assert has_element?(view, "#flash-error", "Node is unreachable.")
    assert %{id: ^active_id, config: %Config{}} = Tracer.active()
    assert TraceSessionQueries.total_count(nil) == 2
  end

  test "keeps the tile picked while a load was pending selected and in its place", %{conn: conn} do
    [oldest, middle, picked, loaded] = for _ <- 1..4, do: insert_saved!()
    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{loaded.id}")

    :ok = :sys.suspend(Tracer)

    view
    |> element("#load-session")
    |> render_click()

    view
    |> element("#history-#{picked.id}")
    |> render_click()

    :ok = :sys.resume(Tracer)
    settle(view)

    assert Tracer.active().id == loaded.id
    assert tile_ids(view) == Enum.map([picked, middle, oldest], &"history-#{&1.id}")
    assert has_element?(view, "#history-#{picked.id}[data-selected]")
    assert has_element?(view, "#session-card[data-session-id='#{picked.id}']")
  end

  @tag capture_log: true
  test "lists a session once when its broadcast follows a failed initial load", %{conn: conn} do
    saved = insert_saved!(%{status: :running, stop_reason: nil})

    :ok = Supervisor.terminate_child(Voyager.Services.Tracer.Supervisor, Tracer)
    on_exit(fn -> Supervisor.restart_child(Voyager.Services.Tracer.Supervisor, Tracer) end)

    view = open_sessions(conn)

    assert has_element?(view, "#history-tiles #history-#{saved.id}")
    assert has_element?(view, "#session-count", "1")

    running = %Session{
      id: saved.id,
      origin: :ui,
      created_at: DateTime.utc_now(),
      save: true,
      status: :running,
      node: Node.self(),
      config: Config.from_stored(saved.config),
      started_at: saved.started_at,
      run_started_at: saved.started_at,
      runs: 1
    }

    send(view.pid, {:session_entries, running, []})

    assert has_element?(view, "#active-session-tile[data-tone='running']")
    refute has_element?(view, "#history-tiles #history-#{saved.id}")
    assert has_element?(view, "#session-count", "1")
  end

  @tag capture_log: true
  test "redraws a stopped session's charts once a Writer backlog that timed out its overview drains",
       %{conn: conn} do
    start!(%{}, save: true)
    view = open_sessions(conn)

    :ok = :sys.suspend(Writer)
    on_exit(fn -> :sys.resume(Writer) end)
    :erlang.trace(Process.whereis(Writer), true, [:receive])
    :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, %{status: :stopped}, _entries}, 2_000
    put_queued(view)
    assert_flush_requested()
    render_async(view, 7_000)

    assert has_element?(view, "#overview-error")
    assert has_element?(view, "#overview-retrying")
    refute has_element?(view, "#retry-overview")
    assert has_element?(view, "#overview-run-1", "Running")

    assert_flush_requested()
    :ok = :sys.resume(Writer)
    render_async(view, 1_000)

    refute has_element?(view, "#overview-error")
    assert has_element?(view, "#overview-run-1", "Stopped on request")
  end

  @tag capture_log: true
  test "redraws a stopped session's charts when the Writer dies under its overview fetch", %{
    conn: conn
  } do
    start!(%{}, save: true)
    view = open_sessions(conn)

    :ok = :sys.suspend(Writer)
    :erlang.trace(Process.whereis(Writer), true, [:receive])
    :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, %{status: :stopped}, _entries}, 2_000
    put_queued(view)
    assert_flush_requested()

    restart_tracer!(Writer)
    render_async(view, 1_000)

    refute has_element?(view, "#overview-error")
    refute has_element?(view, "#overview-run-1", "Running")
  end

  @tag capture_log: true
  test "redraws a history session's charts when the Writer dies under its overview fetch", %{
    conn: conn
  } do
    saved = insert_saved!(%{runs: 0})
    insert_runs!(saved.id, [{1, 61}])
    other = insert_saved!()
    view = open_sessions(conn, ~p"/node/#{@node_name}/tracing?session=#{other.id}")

    :ok = :sys.suspend(Writer)
    :erlang.trace(Process.whereis(Writer), true, [:receive])

    view
    |> element("#history-tiles #history-#{saved.id}")
    |> render_click()

    assert_flush_requested()
    restart_tracer!(Writer)
    render_async(view, 1_000)

    refute has_element?(view, "#overview-error")
    assert has_element?(view, "#overview-runs")
  end

  test "redraws the selected running session's charts once it stops", %{conn: conn} do
    start!(%{}, save: true)
    view = open_sessions(conn)
    assert has_element?(view, "#overview-run-1", "Running")

    :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, %{status: :stopped}, _entries}, 2_000
    settle(view)
    render_async(view)

    assert has_element?(view, "#overview-run-1", "Stopped on request")
    refute has_element?(view, "#overview-run-1", "Running")
  end

  test "a tick leaves a running session's pending overview fetch alone", %{conn: conn} do
    start!(%{}, save: true)
    view = open_sessions(conn)

    :ok = :sys.suspend(Tracer)
    on_exit(fn -> :sys.resume(Tracer) end)
    send(view.pid, :tick)
    render(view)
    send(view.pid, :tick)
    render(view)

    {:messages, messages} = Process.info(Process.whereis(Tracer), :messages)
    assert Enum.count(messages, &match?({:"$gen_call", _from, {:overview, _id}}, &1)) == 1
  end
end
