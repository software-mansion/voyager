defmodule Voyager.Services.TracerTest do
  # async: false because these tests swap the global erpc impl and share the app's Tracer.
  use Voyager.DataCase, async: false

  import ExUnit.CaptureLog

  alias Voyager.Actions.TraceEntries, as: TraceEntryActions
  alias Voyager.Actions.TraceSessions, as: TraceSessionActions
  alias Voyager.Erpc.Impl, as: ErpcImpl
  alias Voyager.Queries.TraceEntries, as: TraceEntryQueries
  alias Voyager.Queries.TraceSessions, as: TraceSessionQueries
  alias Voyager.Repo
  alias Voyager.Schemas.TraceEvent
  alias Voyager.Schemas.TraceSession
  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.Tracer.Writer
  alias Voyager.Test.TracerFixture
  alias Voyager.Test.VoyagerAgentFixture

  setup do
    VoyagerAgentFixture.load!()

    prev_erpc = Application.get_env(:voyager, :erpc)
    Application.put_env(:voyager, :erpc, ErpcImpl)
    on_exit(fn -> Application.put_env(:voyager, :erpc, prev_erpc) end)

    Phoenix.PubSub.subscribe(Voyager.PubSub, Tracer.topic())
    # The stop's DB write must land before the sandbox owner exits.
    on_exit(fn ->
      Tracer.stop(:ui)
      _ = :sys.get_state(Tracer)
      Writer.flush()
    end)

    {:ok, session} = Tracer.create(:ui)
    %{session: session}
  end

  test "creates and closes the active session", %{session: %{id: id}} do
    assert_receive {:session_activated, %{id: ^id, origin: :ui, save: false, status: :idle}}

    assert {:ok, %{id: new_id, origin: :mcp, save: true}} = Tracer.create(:mcp, save: true)
    refute new_id == id
    assert %{id: ^new_id} = Tracer.active()
    assert {:ok, %{entries: [], truncated?: false}} = Tracer.entries(new_id)

    assert :ok = Tracer.close()
    assert_receive {:session_closed, ^new_id}
    assert nil == Tracer.active()
    assert {:error, :not_found} = Tracer.entries(new_id)
    assert {:error, :not_found} = Tracer.entries(id)
    assert {:error, :no_session} = configure()
    assert {:error, :no_session} = Tracer.start(:ui)
  end

  test "logs the configure, the events and the stop with their origins" do
    assert {:ok, %{id: id, status: :idle}} = configure(%{}, :mcp)

    assert_receive {:session_entries, %{id: ^id},
                    [%{seq: 0, kind: :configured, origin: :mcp, node: node, config: _config}]}

    assert node == Node.self()

    assert {:ok, %{id: ^id, status: :running}} = Tracer.start(:ui)

    assert_receive {:session_entries, %{status: :running},
                    [%{seq: 1, kind: :started, origin: :ui}]}

    Date.leap_year?(~D[2024-01-01])

    assert_receive {:session_entries, %{traces: 1},
                    [%{seq: 2, kind: :trace, type: :call, mfa: {Date, :leap_year?, 1}}]},
                   1_000

    assert :ok = Tracer.stop(:mcp)

    assert_receive {:session_entries,
                    %{status: :stopped, stop_reason: :stopped, stopped_at: %DateTime{}},
                    [
                      %{
                        seq: 3,
                        kind: :stopped,
                        origin: :mcp,
                        reason: :stopped,
                        traces: 1,
                        dropped: 0
                      }
                    ]}

    assert %{id: ^id, status: :stopped} = Tracer.active()

    assert {:ok,
            %{
              entries: [
                %{kind: :stopped},
                %{kind: :trace},
                %{kind: :started},
                %{kind: :configured}
              ],
              truncated?: false
            }} = Tracer.entries(id)

    assert {:ok, %{entries: [%{seq: 2}, %{seq: 1}]}} = Tracer.entries(id, before: 3, limit: 2)

    assert {:ok, %{entries: [%{seq: 1}, %{seq: 2}]}} =
             Tracer.entries(id, since: 1, order: :asc, limit: 2)

    assert {:ok, %{entries: [%{seq: 3}, %{seq: 2}]}} = Tracer.entries(id, since: 1, limit: 2)
    assert {:ok, %{entries: [], truncated?: false}} = Tracer.entries(id, since: 4, order: :asc)

    assert {:ok, %{entries: [%{seq: 3}, _, _, _], truncated?: false}} =
             Tracer.entries(id, before: 1_000)
  end

  test "publishes the session status with each change" do
    Phoenix.PubSub.subscribe(Voyager.PubSub, Tracer.session_topic())

    assert {:ok, _session} = configure()
    assert_receive {:session_updated, %{status: :idle, config: %Config{}}}
    assert {:ok, _session} = Tracer.start(:ui)
    assert_receive {:session_updated, %{status: :running, traces: 0}}

    Date.leap_year?(~D[2024-01-01])
    assert_receive {:session_updated, %{status: :running, traces: 1}}, 1_000

    assert :ok = Tracer.stop(:ui)
    assert_receive {:session_updated, %{status: :stopped, traces: 1}}
    assert :ok = Tracer.close()
    assert_receive {:session_updated, nil}
  end

  for save <- [false, true] do
    test "a configured entry carries the config it replaced, save: #{save}" do
      assert {:ok, %{id: id}} = Tracer.create(:ui, save: unquote(save))
      assert {:ok, %{config: first}} = configure()
      assert {:ok, %{config: second}} = configure(%{max_events: 5})

      assert {:ok, %{entries: [%{previous: ^first, config: ^second}, %{previous: nil}]}} =
               Tracer.entries(id)
    end
  end

  test "broadcasts a saved session's size once its entries are saved, without a next batch" do
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    assert {:ok, _session} = Tracer.start(:ui)
    Date.leap_year?(~D[2024-01-01])
    assert_receive {:session_entries, %{traces: 1}, [%{kind: :trace}]}, 1_000
    Writer.flush()
    _ = :sys.get_state(Tracer)

    assert %{bytes: bytes} = TraceSessionQueries.get(id)
    assert_receive {:session_entries, %{id: ^id, status: :running, bytes: ^bytes}, []}
  end

  test "saves a saved session's log as it is appended, reading back what was broadcast" do
    assert {:ok, %{id: id}} = Tracer.create(:mcp, save: true)
    assert id > 0
    assert %{status: :idle, origin: :mcp} = TraceSessionQueries.get(id)

    assert {:ok, _session} = configure()
    assert_receive {:session_entries, _session, [configured]}
    assert {:ok, _session} = Tracer.start(:ui)
    assert_receive {:session_entries, _session, [started]}
    Writer.flush()
    assert %{status: :running, started_at: %DateTime{}} = TraceSessionQueries.get(id)

    Date.leap_year?(~D[2024-01-01])
    assert_receive {:session_entries, %{traces: 1}, [%{kind: :trace} = trace]}, 1_000
    assert :ok = Tracer.stop(:mcp)
    assert_receive {:session_entries, _session, [%{kind: :stopped} = stopped]}
    Writer.flush()

    assert %{status: :stopped, stop_reason: :stopped, traces: 1, bytes: bytes, node: node} =
             TraceSessionQueries.get(id)

    assert bytes > 0
    assert node == Atom.to_string(Node.self())

    assert {:ok, %{entries: entries, truncated?: false}} = Tracer.entries(id)
    assert entries == [stopped, trace, started, configured]
    assert %{mfa: {Date, :leap_year?, 1}, args: [~D[2024-01-01]]} = trace

    assert {:ok, %{entries: [%{seq: 1}, %{seq: 2}]}} =
             Tracer.entries(id, since: 1, order: :asc, limit: 2)

    assert {:ok, %{entries: [%{seq: 1}]}} = Tracer.entries(id, before: 2, limit: 1)
  end

  test "drops what passes the storage limit, stops the saved run and refuses to resume it" do
    assert {:ok, %{id: id}} = Tracer.create(:mcp, save: true)
    assert {:ok, _session} = configure()
    Writer.flush()
    _ = :sys.get_state(Tracer)
    %{bytes: configured} = Tracer.active()
    event = %{type: :call, pid: self(), process: nil, mfa: {Date, :leap_year?, 1}, at: 1}
    room = div(TraceEntryActions.trace_bytes(event) * 3, 2)
    others = Tracer.storage_limit_mb() * 1_000_000 - configured - room
    Repo.insert!(%TraceSession{origin: :ui, status: :stopped, bytes: others})

    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, List.duplicate(event, 3), 0})
    assert_receive {:session_entries, %{status: :stopped, stop_reason: :storage_limit}, _}, 1_000
    Writer.flush()
    _ = :sys.get_state(Tracer)

    # Only the kept event's term bytes were queued, and its save freed them.
    assert %{queued: 0, ratio: {_stored, seen}} = Tracer.active()
    assert seen == :erlang.external_size(event)

    assert %{status: :stopped, stop_reason: :storage_limit, traces: 1, dropped: 2, bytes: full} =
             TraceSessionQueries.get(id)

    assert {:error, :storage_limit} = Tracer.start(:ui)
    Writer.flush()
    assert %{bytes: ^full} = TraceSessionQueries.get(id)
  end

  test "saves only the traces that fit the storage limit, stops the run and counts the rest as dropped" do
    {id, batch} = overpriced_batch()
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, batch, 0})
    assert_receive {:session_entries, %{status: :stopped, stop_reason: :storage_limit}, _}, 1_000
    Writer.flush()
    _ = :sys.get_state(Tracer)

    assert %{traces: 2, dropped: 3, bytes: bytes, storage_limit: limit} = Tracer.active()
    assert %{traces: 2, dropped: 3, bytes: ^bytes} = TraceSessionQueries.get(id)
    assert bytes <= limit
    assert [%{traces: 2, dropped: 3}] = stopped_rows(id)
    assert {:ok, _session} = configure()
    assert {:error, :storage_limit} = Tracer.start(:ui)
    assert :ok = Tracer.put_storage_limit_mb(Tracer.storage_limit_mb() + 1)
    assert {:ok, %{status: :running}} = Tracer.start(:ui)
  end

  test "counts traces the writer cut after their run ended as dropped in its stopped entry" do
    {id, batch} = overpriced_batch()
    :ok = :sys.suspend(Writer)
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, batch, 0})
    assert :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, %{status: :stopped, traces: 5}, _}, 1_000
    :ok = :sys.resume(Writer)
    Writer.flush()

    assert %{traces: 2, dropped: 3} = TraceSessionQueries.get(id)
    assert [%{traces: 2, dropped: 3}] = stopped_rows(id)
    assert {:ok, %{runs: [%{traces: 2, dropped: 3}]}} = Tracer.overview(id)
  end

  test "counts traces the writer cut from an ended run against that run, not the next one" do
    {id, batch} = overpriced_batch()
    :ok = :sys.suspend(Writer)
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, batch, 0})
    assert :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, %{status: :stopped}, _}, 1_000
    assert {:ok, _session} = Tracer.start(:ui)
    :ok = :sys.resume(Writer)
    assert_receive {:session_entries, %{status: :stopped, stop_reason: :storage_limit}, _}, 1_000
    Writer.flush()

    assert %{traces: 2, dropped: 3} = TraceSessionQueries.get(id)
    assert [%{traces: 0, dropped: 0}, %{traces: 2, dropped: 3}] = stopped_rows(id)
  end

  test "counts traces the writer cut from a run before the last one against that run" do
    {_id, batch} = overpriced_batch()
    :ok = :sys.suspend(Writer)
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, batch, 0})
    assert :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, %{status: :stopped}, _}, 1_000
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, [hd(batch)], 0})
    assert :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, %{status: :stopped, traces: 6}, _}, 1_000
    :ok = :sys.resume(Writer)
    Writer.flush()

    assert %{traces: 3, dropped: 3, run_traces_before: 2} = Tracer.active()
    refute_received {:session_entries, %{traces: 3, run_traces_before: 5}, _}
  end

  test "cuts the rest of a run the writer cut in an earlier save" do
    {id, [event | _] = batch} = overpriced_batch()
    :ok = :sys.suspend(Writer)
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, batch, 0})
    _ = :sys.get_state(Tracer)
    :ok = :sys.suspend(Tracer)
    :ok = :sys.resume(Writer)
    Writer.flush()
    send(Tracer, {:voyager_trace_events, tracer, [event], 0})
    :ok = :sys.resume(Tracer)
    assert_receive {:session_entries, %{status: :stopped, stop_reason: :storage_limit}, _}, 1_000
    Writer.flush()
    _ = :sys.get_state(Tracer)

    assert %{traces: 2, dropped: 4} = Tracer.active()
    assert %{traces: 2, dropped: 4} = TraceSessionQueries.get(id)
    assert [%{traces: 2, dropped: 4}] = stopped_rows(id)
  end

  test "leaves the counts alone for a cut sent before a reload emptied the queue" do
    assert {:ok, %{id: id}} = Tracer.create(:mcp, save: true)
    assert {:ok, _session} = configure()
    assert {:ok, _session} = Tracer.start(:ui)
    %{bytes: bytes} = Tracer.active()
    send(Tracer, {:trace_written, id, bytes, 100, [1, 2]})
    assert %{status: :running, traces: 0, dropped: 0, run_traces_before: 0} = Tracer.active()
  end

  test "fits what it saves to the storage limit when it saves" do
    {id, batch} = overpriced_batch()
    :ok = :sys.suspend(Writer)
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, batch, 0})
    assert :ok = Tracer.put_storage_limit_mb(Tracer.storage_limit_mb() + 1)
    _ = :sys.get_state(Tracer)
    :ok = :sys.resume(Writer)
    Writer.flush()

    assert %{traces: 5, dropped: 0} = TraceSessionQueries.get(id)
  end

  # The first and last events price the batch, and store far fewer bytes per term byte than the rest.
  defp overpriced_batch do
    assert {:ok, %{id: id}} = Tracer.create(:mcp, save: true)
    assert {:ok, _session} = configure()
    Writer.flush()
    _ = :sys.get_state(Tracer)
    event = %{type: :call, pid: self(), process: nil, mfa: {Date, :leap_year?, 1}, at: 1}
    large = Map.put(event, :args, [List.duplicate(200, 4_000)])
    room = TraceEntryActions.trace_bytes(event) + div(TraceEntryActions.trace_bytes(large) * 3, 2)
    others = Tracer.storage_limit_mb() * 1_000_000 - Tracer.active().bytes - room
    Repo.insert!(%TraceSession{origin: :ui, status: :stopped, bytes: others})
    {id, [event, large, large, large, event]}
  end

  defp stopped_rows(id), do: Enum.filter(TraceEntryQueries.controls(id), &(&1.kind == :stopped))

  test "prices a batch by its last event when that stores more per term byte than its first" do
    assert {:ok, _session} = Tracer.create(:mcp, save: true)
    assert {:ok, _session} = configure()
    event = %{type: :call, pid: self(), process: nil, mfa: {Date, :leap_year?, 1}, at: 1}
    large = Map.put(event, :args, [:binary.copy("x", 10_000)])
    others = Tracer.storage_limit_mb() * 1_000_000 - TraceEntryActions.trace_bytes(large)
    Repo.insert!(%TraceSession{origin: :ui, status: :stopped, bytes: others})

    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, [event, large, large], 0})
    assert %{traces: 1, dropped: 2} = :sys.get_state(Tracer).session
  end

  test "gives the active session its share of a new storage limit" do
    assert {:ok, %{id: id}} = Tracer.create(:mcp, save: true)
    Repo.insert!(%TraceSession{origin: :ui, status: :stopped, bytes: 10_000_000})

    assert :ok = Tracer.put_storage_limit_mb(50)

    assert %{storage_limit: 40_000_000} = Tracer.active()
    assert_receive {:session_entries, %{id: ^id, storage_limit: 40_000_000}, []}
  end

  test "leaves an unsaved session's share alone when the storage limit changes", %{
    session: %{id: id}
  } do
    assert :ok = Tracer.put_storage_limit_mb(50)
    _ = :sys.get_state(Tracer)
    refute_received {:session_entries, %{id: ^id}, []}
  end

  test "gives the active session the storage a deleted session frees" do
    {:ok, _setting} = Voyager.Settings.put(:trace_storage_limit_mb, 50)
    %{id: other} = Repo.insert!(%TraceSession{origin: :ui, status: :stopped, bytes: 10_000_000})
    assert {:ok, %{id: id, storage_limit: 40_000_000}} = Tracer.create(:mcp, save: true)

    assert {:ok, _row} = Tracer.delete(other)

    assert %{storage_limit: 50_000_000} = Tracer.active()
    assert_receive {:session_entries, %{id: ^id, storage_limit: 50_000_000}, []}
  end

  test "takes the previous saved session's last writes from the active session's share" do
    {:ok, _setting} = Voyager.Settings.put(:trace_storage_limit_mb, 1)
    assert {:ok, _session} = Tracer.create(:ui, save: true)
    on_exit(fn -> :sys.resume(Writer) end)
    :sys.suspend(Writer)
    assert {:ok, previous} = configure()

    entry = %{
      seq: previous.seq,
      kind: :trace,
      at: 1,
      type: :call,
      pid: self(),
      process: nil,
      mfa: {Date, :leap_year?, 1}
    }

    Writer.append(previous, [entry], 0)
    assert {:ok, %{id: id, storage_limit: 1_000_000}} = Tracer.create(:mcp, save: true)

    :sys.resume(Writer)
    Writer.flush()
    _ = :sys.get_state(Tracer)

    share = Tracer.storage_limit(id)
    assert share < 1_000_000
    assert %{id: ^id, storage_limit: ^share} = Tracer.active()
  end

  test "stops a saved run once a lowered storage limit leaves it no room" do
    assert {:ok, _session} = Tracer.create(:mcp, save: true)
    assert {:ok, _session} = configure()
    assert {:ok, _session} = Tracer.start(:ui)
    Writer.flush()
    _ = :sys.get_state(Tracer)
    Repo.insert!(%TraceSession{origin: :ui, status: :stopped, bytes: 1_000_000})

    assert :ok = Tracer.put_storage_limit_mb(1)

    assert_receive {:session_entries, _session, [%{kind: :stopped, reason: :storage_limit}]},
                   1_000
  end

  test "starts an unsaved session while saved ones use all the storage" do
    {:ok, _} = Voyager.Settings.put(:trace_storage_limit_mb, 0)
    assert {:ok, _session} = configure()
    assert {:ok, %{status: :running}} = Tracer.start(:ui)
  end

  test "refuses to create and start a saved session while saved ones use all the storage" do
    {:ok, _} = Voyager.Settings.put(:trace_storage_limit_mb, 0)
    rows = Repo.aggregate(TraceSession, :count)
    attrs = %{module: "Elixir.Date", processes: "all", max_events: 1_000}

    assert {:error, :storage_limit} =
             Tracer.create_and_start(Node.self(), attrs, :mcp, save: true)

    assert Repo.aggregate(TraceSession, :count) == rows
  end

  test "keeps an unsaved session out of the database" do
    assert {:ok, %{id: id}} = configure(%{max_events: 1})
    assert id < 0
    assert {:ok, _session} = Tracer.start(:ui)
    Date.leap_year?(~D[2024-01-01])
    assert_receive {:session_entries, _session, [%{kind: :stopped}]}

    assert TraceSessionQueries.all() == []
    assert {:ok, %{entries: [%{kind: :stopped} | _]}} = Tracer.entries(id)
  end

  test "loads a saved session and resumes it from its config" do
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure(%{max_events: 1})
    assert {:ok, _session} = Tracer.start(:ui)
    Date.leap_year?(~D[2024-01-01])
    assert_receive {:session_entries, _session, [%{kind: :stopped}]}
    assert {:ok, _session} = Tracer.create(:ui)

    assert {:ok, %{id: ^id, status: :stopped, seq: 4, traces: 1, node: node, config: config}} =
             Tracer.load(id)

    assert_receive {:session_activated, %{id: ^id}}
    assert node == Node.self()
    assert %Config{module: "Elixir.Date", max_events: 1} = config
    assert %{id: ^id} = Tracer.active()

    assert {:ok, %{status: :running}} = Tracer.start(:ui)
    Date.leap_year?(~D[2024-01-01])
    assert_receive {:session_entries, %{traces: 2}, [%{seq: 6, kind: :stopped}]}
    Writer.flush()
    assert %{traces: 2} = TraceSessionQueries.get(id)
  end

  test "loads a session whose saved status stayed running as interrupted" do
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure(%{max_events: 1})
    assert {:ok, _session} = Tracer.start(:ui)
    Date.leap_year?(~D[2024-01-01])
    assert_receive {:session_entries, _session, [%{kind: :stopped}]}
    assert {:ok, _session} = Tracer.create(:ui)
    Writer.flush()
    Repo.update_all(TraceSession, set: [status: :running, stop_reason: nil])

    assert {:ok, %{id: ^id, status: :stopped, stop_reason: :interrupted}} = Tracer.load(id)
    assert {:ok, %{status: :running}} = Tracer.start(:ui)
  end

  test "keeps a saved session whose stored config no longer loads when it is closed" do
    row =
      Repo.insert!(%TraceSession{
        origin: :ui,
        status: :stopped,
        node: Atom.to_string(Node.self()),
        config: %{"module" => "Elixir.Date", "processes" => "everything"},
        stop_reason: :stopped,
        traces: 42
      })

    TraceEntryActions.insert_all(row.id, [%{seq: 0, kind: :started, at: 1_000_000, origin: :ui}])

    assert {:ok, %{config: nil, traces: 42}} = Tracer.load(row.id)
    assert :ok = Tracer.close()
    assert %{traces: 42} = TraceSessionQueries.get(row.id)
  end

  test "closes only the session it is asked to close", %{session: %{id: id}} do
    assert {:ok, %{id: new_id}} = Tracer.create(:ui)

    assert {:error, :changed} = Tracer.close(id)
    assert %{id: ^new_id} = Tracer.active()

    assert :ok = Tracer.close(new_id)
    assert nil == Tracer.active()
  end

  test "broadcasts the Writer's late save of a session that is no longer active" do
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    on_exit(fn -> :sys.resume(Writer) end)
    :sys.suspend(Writer)
    assert {:ok, _session} = configure()
    assert :ok = Tracer.close()
    assert %{config: nil} = TraceSessionQueries.get(id)

    :sys.resume(Writer)
    Writer.flush()

    assert_receive {:session_written, ^id}
    assert %{config: %{}} = TraceSessionQueries.get(id)
  end

  for {target, create_opts} <- [{"an inactive", []}, {"the active", [save: true]}] do
    test "deletes #{target} saved session behind a Writer backlog without blocking the Tracer" do
      tracer = Process.whereis(Tracer)
      %{id: other} = Repo.insert!(%TraceSession{origin: :ui, status: :stopped})
      assert {:ok, active} = Tracer.create(:ui, unquote(create_opts))
      id = if active.save, do: active.id, else: other

      on_exit(fn -> :sys.resume(Writer) end)
      :sys.suspend(Writer)
      :erlang.trace(Process.whereis(Writer), true, [:receive])
      delete = Task.async(fn -> Tracer.delete(id) end)

      assert_receive {:trace, _writer, :receive, {:"$gen_call", {caller, _tag}, :flush}}, 2_000
      assert caller == delete.pid
      assert %{id: _active} = Tracer.active()

      :sys.resume(Writer)
      assert {:ok, %{id: ^id}} = Task.await(delete)
      assert tracer == Process.whereis(Tracer)
    end
  end

  test "a restarted Tracer waits for a Writer that is behind instead of exiting" do
    on_exit(fn -> :sys.resume(Writer) end)
    :sys.suspend(Writer)
    old = Process.whereis(Tracer)
    Process.exit(old, :kill)

    tracer = Enum.find(Stream.repeatedly(fn -> Process.whereis(Tracer) end), &(&1 && &1 != old))
    ref = Process.monitor(tracer)
    refute_receive {:DOWN, ^ref, :process, ^tracer, _reason}, 5_500

    :sys.resume(Writer)
    _ = :sys.get_state(tracer)
    assert tracer == Process.whereis(Tracer)
  end

  test "broadcasts a deleted saved session that was not active" do
    %{id: other} = Repo.insert!(%TraceSession{origin: :ui, status: :stopped})

    assert {:ok, _row} = Tracer.delete(other)
    assert_receive {:session_deleted, ^other}

    assert {:error, :not_found} = Tracer.delete(other)
    refute_received {:session_deleted, ^other}
  end

  test "deletes an unconfigured saved session when closed" do
    assert {:ok, %{id: closed_id}} = Tracer.create(:ui, save: true)
    assert :ok = Tracer.close()
    assert nil == TraceSessionQueries.get(closed_id)
    assert {:error, :not_found} = Tracer.load(closed_id)
  end

  test "deletes an unconfigured saved session when create/2 replaces it" do
    assert {:ok, %{id: replaced_id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = Tracer.create(:ui, save: true)
    assert nil == TraceSessionQueries.get(replaced_id)
  end

  test "keeps a configured idle saved session when closed" do
    assert {:ok, %{id: configured_id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    assert :ok = Tracer.close()
    assert %{id: ^configured_id} = TraceSessionQueries.get(configured_id)
  end

  test "deletes an unconfigured saved session when load/1 replaces it, but not when it reloads" do
    assert {:ok, %{id: configured_id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    assert :ok = Tracer.close()

    assert {:ok, %{id: empty_id}} = Tracer.create(:ui, save: true)
    assert {:ok, %{id: ^empty_id}} = Tracer.load(empty_id)
    assert %{id: ^empty_id} = TraceSessionQueries.get(empty_id)
    assert {:ok, %{id: ^configured_id}} = Tracer.load(configured_id)
    assert nil == TraceSessionQueries.get(empty_id)
  end

  test "keeps an unconfigured saved session on a failed create_and_start/3, deletes it on success" do
    assert {:ok, %{id: kept_id}} = Tracer.create(:ui, save: true)

    assert {:error, :unknown_function} =
             Tracer.create_and_start(
               Node.self(),
               %{module: "Elixir.Voyager.NoSuchModule", processes: "all", max_events: 1},
               :mcp
             )

    assert %{id: ^kept_id} = Tracer.active()
    assert %{id: ^kept_id} = TraceSessionQueries.get(kept_id)

    assert {:ok, _started} =
             Tracer.create_and_start(
               Node.self(),
               %{module: "Elixir.Date", processes: "all", max_events: 1},
               :mcp
             )

    assert nil == TraceSessionQueries.get(kept_id)
  end

  test "deletes unconfigured saved sessions with delete_unconfigured/0" do
    assert {:ok, %{id: empty_id}} = TraceSessionActions.create(%{origin: :ui, status: :idle})
    assert {:ok, %{id: configured_id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    Writer.flush()

    assert :ok = TraceSessionActions.delete_unconfigured()

    assert nil == TraceSessionQueries.get(empty_id)
    assert %{id: ^configured_id} = TraceSessionQueries.get(configured_id)
  end

  test "refuses to load a missing session or while running" do
    assert {:error, :not_found} = Tracer.load(0)
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    assert {:ok, _session} = Tracer.start(:ui)
    assert {:error, :busy} = Tracer.load(id)
  end

  test "deletes a saved session unless it runs" do
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    assert {:ok, _session} = Tracer.start(:ui)
    assert {:error, :busy} = Tracer.delete(id)

    assert :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, _session, [%{kind: :stopped}]}
    assert {:ok, _row} = Tracer.delete(id)
    assert_receive {:session_closed, ^id}
    assert nil == Tracer.active()
    assert {:error, :not_found} = Tracer.entries(id)
    assert {:error, :not_found} = Tracer.delete(id)
  end

  test "leaves an unsaved active session intact on delete" do
    assert {:ok, %{id: id}} = Tracer.create(:ui)
    assert {:ok, %{id: ^id, status: :idle}} = configure()

    assert {:error, :not_found} = Tracer.delete(id)

    refute_receive {:session_closed, ^id}, 100
    assert %{id: ^id, status: :idle} = Tracer.active()

    assert {:ok, %{entries: [%{seq: 0, kind: :configured}], truncated?: false}} =
             Tracer.entries(id, since: 0, order: :asc)
  end

  test "resumes a stopped session" do
    assert {:ok, %{id: id}} = configure(%{max_events: 1})
    assert {:ok, _session} = Tracer.start(:ui)
    Date.leap_year?(~D[2024-01-01])

    assert_receive {:session_entries, %{id: ^id},
                    [%{kind: :stopped, origin: nil, reason: :event_limit}]}

    assert {:ok, %{id: ^id, status: :running}} = Tracer.start(:ui)
    Date.leap_year?(~D[2024-01-01])
    assert_receive {:session_entries, %{id: ^id, traces: 2}, [%{kind: :stopped, traces: 1}]}

    assert {:ok, %{entries: entries}} = Tracer.entries(id)

    assert Enum.map(entries, &{&1.seq, &1.kind}) == [
             {6, :stopped},
             {5, :trace},
             {4, :started},
             {3, :stopped},
             {2, :trace},
             {1, :started},
             {0, :configured}
           ]
  end

  test "tracks the run a resumed session is on" do
    assert {:ok, %{run_started_at: nil, run_traces_before: 0}} = configure(%{max_events: 1})
    assert {:ok, %{run_started_at: first, run_traces_before: 0} = run} = Tracer.start(:ui)
    Date.leap_year?(~D[2024-01-01])
    assert_receive {:session_entries, _session, [%{kind: :stopped}]}

    assert {:ok, %{started_at: started_at, run_started_at: second, run_traces_before: 1}} =
             Tracer.start(:ui)

    assert started_at == run.started_at
    assert DateTime.compare(second, first) == :gt
  end

  test "derives a saved session's run from its log" do
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure(%{max_events: 1})

    for _run <- 1..2 do
      assert {:ok, _session} = Tracer.start(:ui)
      Date.leap_year?(~D[2024-01-01])
      assert_receive {:session_entries, _session, [%{kind: :stopped}]}
    end

    assert {:ok, %{entries: entries}} = Tracer.entries(id)
    started = Enum.find(entries, &(&1.kind == :started))
    started_at = DateTime.from_unix!(started.at, :microsecond)
    assert {:ok, _session} = Tracer.create(:ui)

    assert {:ok, %{run_started_at: ^started_at, run_traces_before: 1}, :saved} =
             Tracer.session(id)

    assert {:ok, %{run_started_at: ^started_at, run_traces_before: 1}} = Tracer.load(id)
  end

  test "reads the active session from memory", %{session: %{id: id}} do
    assert {:ok, %{id: ^id, save: false}, :active} = Tracer.session(id)

    assert {:ok, %{id: saved}} = Tracer.create(:ui, save: true)
    assert {:ok, %{id: ^saved}, :active} = Tracer.session(saved)
  end

  test "reads a saved session that is not active from its row" do
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, %{config: config, node: node}} = configure(%{max_events: 1})
    assert {:ok, _session} = Tracer.start(:ui)
    Date.leap_year?(~D[2024-01-01])
    assert_receive {:session_entries, %{storage_limit: storage_limit}, [%{kind: :stopped}]}
    assert {:ok, _session} = Tracer.create(:ui)

    assert {:ok,
            %{
              id: ^id,
              save: true,
              status: :stopped,
              stop_reason: :event_limit,
              traces: 1,
              seq: 4,
              node: ^node,
              config: ^config,
              storage_limit: ^storage_limit
            }, :saved} = Tracer.session(id)
  end

  test "does not find a missing or closed unsaved session", %{session: %{id: id}} do
    assert {:error, :not_found} = Tracer.session(0)
    assert :ok = Tracer.close()
    assert {:error, :not_found} = Tracer.session(id)
  end

  test "saves the storage limit to its setting" do
    assert Tracer.storage_limit_mb() == 100
    assert :ok = Tracer.put_storage_limit_mb(7)
    _ = :sys.get_state(Tracer)
    assert Tracer.storage_limit_mb() == 7
    assert_receive {:storage_limit_changed, 7}
  end

  for save <- [true, false] do
    describe "search/3 with save: #{save}" do
      @describetag save: save

      test "takes %, _ and backslash literally", %{save: save} do
        {id, [percent, _digit, underscore, _letter, backslash]} =
          searchable(save, ["100%", "1000", "a_b", "axb", "c:\\d"])

        assert {:ok, %{entries: [^percent], total: 1}} = Tracer.search(id, "100%")
        assert {:ok, %{entries: [^underscore], total: 1}} = Tracer.search(id, "a_b")
        assert {:ok, %{entries: [^backslash], total: 1}} = Tracer.search(id, "\\")
      end

      test "folds ASCII case only", %{save: save} do
        {id, [ascii, polish]} = searchable(save, ["HeLLo", "ŻÓŁW"])

        assert {:ok, %{entries: [^ascii], total: 1}} = Tracer.search(id, "hello")
        assert {:ok, %{entries: [], total: 0}} = Tracer.search(id, "żółw")
        assert {:ok, %{entries: [^polish], total: 1}} = Tracer.search(id, "ŻÓŁw")
      end

      test "pages newest first, over trace rows only, counting on the first page", %{save: save} do
        {id, [a, b, c, _other]} = searchable(save, ["needle a", "needle b", "needle c", "other"])
        assert :ok = Tracer.stop(:ui)
        assert_receive {:session_entries, _session, [%{kind: :stopped}]}

        assert {:ok, %{entries: [^c, ^b], total: 3}} = Tracer.search(id, "needle", limit: 2)

        assert {:ok, %{entries: [^a], total: nil}} =
                 Tracer.search(id, "needle", before: b.seq, limit: 2)

        assert {:ok, %{entries: [], total: nil}} = Tracer.search(id, "needle", before: a.seq)
        assert {:ok, %{total: 4}} = Tracer.search(id, "")
      end

      test "finds a pid shown under any node index", %{save: save} do
        "<0." <> rest = Voyager.Pid.format(self(), :distribution)
        {id, [entry]} = searchable(save, ["pid"])

        assert {:ok, %{entries: [^entry]}} = Tracer.search(id, "<0." <> rest)
        assert {:ok, %{entries: [^entry]}} = Tracer.search(id, "<7." <> rest)
        assert {:ok, %{entries: [^entry]}} = Tracer.search(id, "#PID<12." <> rest)
        assert {:ok, %{entries: []}} = Tracer.search(id, "<7.0.0>")
      end

      test "finds the call an event belongs to by its seq", %{save: save} do
        event = %{pid: self(), process: nil, mfa: {Date, :leap_year?, 1}}

        {id, [call, _other, ret]} =
          traced(
            save,
            [
              Map.merge(event, %{type: :call, returns: true, at: 10, args: [~D[2024-01-01]]}),
              Map.merge(event, %{
                type: :call,
                returns: true,
                at: 12,
                args: [1],
                mfa: {Date, :new, 3}
              }),
              Map.merge(event, %{type: :return, at: 25, value: true})
            ],
            %{return_trace: true}
          )

        assert ret.duration_us == 15
        assert {:ok, %{call_event: ^call, outcome: ^ret}} = Tracer.find_call(id, call.seq)
        assert {:ok, %{call_event: ^call, outcome: ^ret}} = Tracer.find_call(id, ret.seq)
        assert Tracer.find_call(id, 0) == {:error, :not_found}
        assert Tracer.find_call(id, ret.seq + 100) == {:error, :not_found}
      end

      test "finds a call past a nested one that traces no return", %{save: save} do
        event = %{pid: self(), process: nil, mfa: {Date, :leap_year?, 1}}

        {id, [call, nested, ret]} =
          traced(
            save,
            [
              Map.merge(event, %{type: :call, returns: true, at: 10}),
              Map.merge(event, %{type: :call, at: 12}),
              Map.merge(event, %{type: :return, at: 25, value: true})
            ],
            %{return_trace: true}
          )

        assert nested.returns == false
        refute Map.has_key?(call, :returns)
        assert {:ok, %{call_event: ^call, outcome: ^ret}} = Tracer.find_call(id, call.seq)
        assert {:ok, %{call_event: ^call, outcome: ^ret}} = Tracer.find_call(id, ret.seq)
        assert {:ok, %{call_event: ^nested, outcome: nil}} = Tracer.find_call(id, nested.seq)
      end

      test "finds a call with the config that traced it", %{save: save} do
        event = %{pid: self(), process: nil, mfa: {Date, :leap_year?, 1}, type: :call, at: 10}
        {id, [untimed]} = traced(save, [event])
        assert :ok = Tracer.stop(:ui)
        assert_receive {:session_entries, _session, [%{kind: :stopped}]}
        {:ok, _session} = configure(%{return_trace: true})
        {:ok, %{tracer: tracer}} = Tracer.start(:ui)
        send(Tracer, {:voyager_trace_events, tracer, [event], 0})
        _ = :sys.get_state(Tracer)
        Writer.flush()
        [_untimed, timed] = traces(id)

        assert {:ok, %{config: %{return_trace: false}}} = Tracer.find_call(id, untimed.seq)
        assert {:ok, %{config: %{return_trace: true}}} = Tracer.find_call(id, timed.seq)
      end
    end
  end

  test "searches every trace an unsaved session keeps, whatever controls follow them" do
    kept = Tracer.kept_traces()
    {id, [oldest | _]} = searchable(false, Enum.map(1..kept, &"trace #{&1}"))
    assert :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, _session, [%{kind: :stopped}]}

    assert {:ok, %{entries: [^oldest], total: 1}} = Tracer.search(id, ~s("trace 1"))
    assert {:ok, %{total: ^kept}} = Tracer.search(id, "")
  end

  test "searches a saved session that is not active" do
    {id, [entry]} = searchable(true, ["needle"])
    assert :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, _session, [%{kind: :stopped}]}
    assert {:ok, _session} = Tracer.create(:ui)

    assert {:ok, %{entries: [^entry], total: 1}} = Tracer.search(id, "needle")
  end

  test "finds a saved call across a recursion deeper than memory keeps" do
    event = %{pid: self(), process: nil, mfa: {Date, :leap_year?, 1}}
    depth = Tracer.kept_traces() + 1
    calls = for at <- 1..depth, do: Map.merge(event, %{type: :call, returns: true, at: at})

    returns =
      for at <- 1..depth, do: Map.merge(event, %{type: :return, at: depth + at, value: at})

    {id, [outer | _]} = traced(true, calls ++ returns, %{return_trace: true})
    {:ok, %{entries: [outcome]}} = Tracer.entries(id, limit: 1)

    assert outcome.duration_us == 2 * depth - 1
    assert {:ok, %{call_event: ^outer, outcome: ^outcome}} = Tracer.find_call(id, outer.seq)
    assert {:ok, %{call_event: ^outer, outcome: ^outcome}} = Tracer.find_call(id, outcome.seq)
  end

  test "does not find a call evicted from memory, or of a missing or closed session" do
    {id, [oldest]} = searchable(false, ["oldest"])
    assert {:ok, %{call_event: ^oldest}} = Tracer.find_call(id, oldest.seq)

    newer = for n <- 1..Tracer.kept_traces(), do: %{Map.delete(oldest, :seq) | args: [n]}
    send(Tracer, {:voyager_trace_events, Tracer.active().tracer, newer, 0})
    [kept | _] = traces(id)

    assert {:error, :not_found} = Tracer.find_call(id, oldest.seq)
    assert {:ok, %{call_event: ^kept}} = Tracer.find_call(id, kept.seq)
    assert {:error, :not_found} = Tracer.find_call(1_000_000, 0)
    assert :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, _session, [%{kind: :stopped}]}
    assert :ok = Tracer.close()
    assert {:error, :not_found} = Tracer.find_call(id, kept.seq)
  end

  test "does not search a missing or closed session", %{session: %{id: id}} do
    assert {:error, :not_found} = Tracer.search(1_000_000, "x")
    assert :ok = Tracer.close()
    assert {:error, :not_found} = Tracer.search(id, "x")
  end

  test "rejects invalid search options" do
    assert_raise ArgumentError, ~r/invalid :limit option/, fn ->
      Tracer.search(1, "x", limit: 0)
    end

    assert_raise ArgumentError, ~r/invalid :before option/, fn ->
      Tracer.search(1, "x", before: -1)
    end

    assert_raise ArgumentError, fn -> Tracer.search(1, "x", order: :asc) end
  end

  test "rejects invalid entries options" do
    assert_raise ArgumentError, ~r/invalid :limit option/, fn ->
      Tracer.entries(1, limit: 0)
    end

    assert_raise ArgumentError, ~r/invalid :since option/, fn ->
      Tracer.entries(1, since: -1)
    end

    assert_raise ArgumentError, ~r/invalid :before option/, fn ->
      Tracer.entries(1, before: "9")
    end

    assert_raise ArgumentError, ~r/invalid :order option/, fn -> Tracer.entries(1, order: :up) end
    assert_raise ArgumentError, fn -> Tracer.entries(1, sort: :asc) end
  end

  test "summarizes a session the same from memory and from the database" do
    summaries =
      for save <- [false, true] do
        assert {:ok, %{id: id}} = Tracer.create(:ui, save: save)
        assert {:ok, _session} = configure(%{return_trace: true, max_events: 2})
        # Renamed between runs, as the agent caches a name per run; the latest sorts first.
        run_named(id, :z_name, ~D[2024-01-01])
        run_named(id, :a_name, ~D[2023-01-01])

        assert {:ok, %{summary: summary, last_run_summary: last_run}} = Tracer.overview(id)
        assert [%{duration_us: slowest}, %{duration_us: next}] = summary.slowest
        assert is_integer(slowest) and is_integer(next) and slowest >= next
        active = %{summary: comparable(summary), last_run_summary: comparable(last_run)}
        assert {:ok, _session} = Tracer.create(:ui)

        if save do
          assert {:ok, %{summary: from_db, last_run_summary: last_from_db}} = Tracer.overview(id)

          assert %{summary: comparable(from_db), last_run_summary: comparable(last_from_db)} ==
                   active
        end

        active
      end

    assert [unsaved, saved] = summaries
    assert unsaved == saved

    assert %{calls: 2, returns: 2, exceptions: 0, functions: %{{Date, :leap_year?, 1} => 2}} =
             saved.summary

    assert %{slowest: [_, _]} = saved.summary
    assert [{pid, {:a_name, 2}}] = Map.to_list(saved.summary.processes)
    assert pid == self()

    assert %{calls: 1, returns: 1, slowest: [_], processes: %{^pid => {:a_name, 1}}} =
             saved.last_run_summary
  end

  test "overview/1 returns runs, activity slices and summary for unsaved and saved sessions" do
    for save <- [false, true] do
      assert {:ok, %{id: id}} = Tracer.create(:ui, save: save)
      assert {:ok, _session} = configure(%{return_trace: true, max_events: 2})
      run_named(id, :z_name, ~D[2024-01-01])
      run_named(id, :a_name, ~D[2023-01-01])

      assert {:ok, %{runs: [run1, run2], activity: activity, summary: summary}} =
               Tracer.overview(id)

      assert run1.traces == 2
      assert run2.traces == 2
      assert %{live?: false, segments: [_first, %{gap_before_ms: gap}] = segments} = activity
      assert is_integer(gap)
      assert segments |> Enum.flat_map(& &1.counts) |> Enum.sum() == 4
      assert summary.calls == 2
      assert summary.returns == 2
    end

    assert {:error, :not_found} = Tracer.overview(-999)
  end

  test "overview/1 counts a saved run that crashed before its stop entry was written" do
    assert {:ok, %{id: id}} = TraceSessionActions.create(%{origin: :ui, status: :stopped})

    TraceEntryActions.insert_all(id, [
      %{seq: 0, kind: :started, at: 1_000_000, origin: :ui},
      trace_row(1, 2_000_000),
      trace_row(2, 8_000_000),
      %{seq: 3, kind: :started, at: 20_000_000, origin: :ui},
      trace_row(4, 22_000_000),
      %{
        seq: 5,
        kind: :stopped,
        at: 30_000_000,
        origin: :ui,
        reason: :stopped,
        traces: 1,
        dropped: 0
      }
    ])

    assert {:ok, %{runs: [crashed, later], activity: %{segments: [first, second]}}} =
             Tracer.overview(id)

    assert crashed.stopped_at == nil
    assert crashed.reason == :interrupted
    assert crashed.traces == 2
    assert crashed.duration_ms == 7_000
    assert later.traces == 1
    assert length(first.counts) > 1
    assert Enum.sum(first.counts) == 2
    assert second.gap_before_ms == 12_000
  end

  test "overview/1 spans a last run interrupted at boot by its traces, not the boot time" do
    assert {:ok, %{id: id}} = TraceSessionActions.create(%{origin: :ui, status: :running})
    day_ago = System.os_time(:microsecond) - 86_400_000_000

    TraceEntryActions.insert_all(id, [
      %{seq: 0, kind: :started, at: day_ago, origin: :ui},
      trace_row(1, day_ago + 1_000_000),
      trace_row(2, day_ago + 7_000_000)
    ])

    TraceSessionActions.interrupt_running()

    assert {:ok, %{runs: [run], activity: %{bucket_ms: 1_000, segments: [segment]}}} =
             Tracer.overview(id)

    assert run.stopped_at == nil
    assert run.reason == :interrupted
    assert run.traces == 2
    assert run.duration_ms == 7_000
    assert segment.counts == [0, 1, 0, 0, 0, 0, 1]
  end

  test "overview/1 keeps a loaded session's earlier totals once it resumes" do
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure(%{max_events: 1})
    run_named(id, :first_run, ~D[2024-01-01])
    assert {:ok, _session} = Tracer.create(:ui)
    assert {:ok, _session} = Tracer.load(id)

    assert {:ok, %{summary: %{calls: 1}, last_run_summary: %{calls: 1}}} = Tracer.overview(id)

    run_named(id, :second_run, ~D[2023-01-01])

    assert {:ok,
            %{
              summary: %{calls: 2, functions: %{{Date, :leap_year?, 1} => 2}},
              last_run_summary: %{calls: 1}
            }} = Tracer.overview(id)
  end

  for save <- [true, false] do
    test "overview/1 draws a running session's last minute from memory with save: #{save}" do
      assert {:ok, %{id: id}} = Tracer.create(:ui, save: unquote(save))
      assert {:ok, _session} = configure()
      assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
      at = System.os_time(:microsecond)
      event = %{type: :call, pid: self(), process: nil, mfa: {Date, :leap_year?, 1}, at: at}
      send(Tracer, {:voyager_trace_events, tracer, List.duplicate(event, 3), 0})
      _ = :sys.get_state(Tracer)
      Writer.flush()
      Repo.delete_all(TraceEvent)

      assert {:ok, %{activity: %{live?: true, segments: [segment]}, summary: %{calls: 3}}} =
               Tracer.overview(id)

      assert Enum.sum(segment.counts) == 3
    end
  end

  test "overview/1 of a running saved session does not wait for the Writer" do
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    :ok = :sys.suspend(Writer)
    on_exit(fn -> :sys.resume(Writer) end)
    assert {:ok, _session} = Tracer.start(:ui)

    assert {:ok, %{runs: [%{index: 1, reason: :running}], activity: %{live?: true}}} =
             Tracer.overview(id)
  end

  test "summary/1 reads the active saved session from memory" do
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    at = System.os_time(:microsecond)
    event = %{type: :call, pid: self(), process: nil, mfa: {Date, :leap_year?, 1}, at: at}
    send(Tracer, {:voyager_trace_events, tracer, [event], 0})
    _ = :sys.get_state(Tracer)
    Writer.flush()
    Repo.delete_all(TraceEvent)

    assert {:ok, %{session: %{calls: 1}, last_run: %{calls: 1}}} = Tracer.summary(id)
    assert {:error, :not_found} = Tracer.summary(-1)
  end

  test "overview/1 normalizes remote clock skew into Voyager's live window" do
    assert {:ok, %{id: id}} = Tracer.create(:ui)
    assert {:ok, _session} = configure()
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    skew_us = 3_600_000_000
    :sys.replace_state(Tracer, &put_in(&1.run.clock_offset_us, -skew_us))

    remote_at = System.os_time(:microsecond) + skew_us
    event = %{type: :call, pid: self(), process: nil, mfa: {Date, :leap_year?, 1}, at: remote_at}
    send(Tracer, {:voyager_trace_events, tracer, List.duplicate(event, 4), 0})
    _ = :sys.get_state(Tracer)

    assert {:ok, %{activity: %{live?: true, segments: [segment]}}} = Tracer.overview(id)
    assert Enum.sum(segment.counts) == 4
  end

  test "anchors the remote clock to the trace_start reply, not the call's midpoint" do
    assert {:ok, _session} = configure()
    skew_us = 3_600_000_000

    # Mox global mode: the Tracer process makes the erpc call.
    Mox.set_mox_global()
    Application.put_env(:voyager, :erpc, Voyager.ErpcMock)

    Mox.stub(Voyager.ErpcMock, :call, fn
      node, mod, :trace_start, args, timeout ->
        {:ok, tracer, _remote_us} = ErpcImpl.call(node, mod, :trace_start, args, timeout)
        {:ok, tracer, System.os_time(:microsecond) - skew_us}

      node, mod, fun, args, timeout ->
        ErpcImpl.call(node, mod, fun, args, timeout)
    end)

    assert {:ok, %{status: :running}} = Tracer.start(:ui)
    Application.put_env(:voyager, :erpc, ErpcImpl)

    assert %{run: %{clock_offset_us: offset_us}} = :sys.get_state(Tracer)
    assert (offset_us - skew_us) in 0..20_000
  end

  test "start, stop and configure refuse a session that is not the expected one" do
    assert {:ok, %{id: id} = session} = configure()

    assert {:error, :changed} = Tracer.start(:ui, id + 1)

    assert {:error, :changed} =
             Tracer.configure(node(), Map.from_struct(session.config), :ui, id + 1)

    assert {:ok, _session} = Tracer.start(:ui, id)
    assert {:error, :changed} = Tracer.stop(:ui, id + 1)
    assert %{status: :running} = Tracer.active()
    assert :ok = Tracer.stop(:ui, id)
  end

  test "stops a tracer that reports to it without being its session's, as after a start timeout" do
    {:ok, config} =
      %{module: "Elixir.Date", function: "leap_year?", processes: :all, max_time_ms: 60_000}
      |> Config.changeset()
      |> Ecto.Changeset.apply_action(:validate)

    {spec, limits} = Config.to_agent(config, [])

    {:ok, {:ok, orphan, _now_us}} =
      Voyager.Agent.call(node(), :trace_start, [Process.whereis(Tracer), spec, limits], 5_000)

    ref = Process.monitor(orphan)

    assert_receive {:DOWN, ^ref, :process, ^orphan, :normal}, 1_000
    assert %{status: :idle} = Tracer.active()
  end

  test "ignores a tracer report from the node that carries no pid" do
    assert {:ok, %{id: id}} = Tracer.create(:ui)
    tracer = Process.whereis(Tracer)

    send(tracer, {:voyager_trace_started, :foo})

    assert %{id: ^id} = Tracer.active()
    assert Process.whereis(Tracer) == tracer
  end

  test "configuring a stopped session sets it back to idle, leaving the stop to its run" do
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure(%{max_events: 1})
    assert {:ok, _session} = Tracer.start(:ui)
    Date.leap_year?(~D[2024-01-01])
    assert_receive {:session_entries, %{id: ^id, status: :stopped}, _entries}

    assert {:ok, %{status: :idle, stop_reason: nil, stopped_at: %DateTime{}}} =
             configure(%{max_events: 2})

    Writer.flush()
    assert %{status: :idle, stop_reason: nil} = TraceSessionQueries.get(id)
    assert {:ok, [%{reason: :event_limit, stopped_at: %DateTime{}}]} = Tracer.runs(id)
  end

  test "lists a session's runs the same from memory and from the database" do
    runs =
      for save <- [false, true] do
        assert {:ok, %{id: id}} = Tracer.create(:ui, save: save)
        assert {:ok, _session} = configure(%{return_trace: true, max_events: 2})
        run_named(id, :first_run, ~D[2024-01-01])
        assert {:ok, _session} = configure(%{capture: :arity, return_trace: true, max_events: 2})
        run_named(id, :second_run, ~D[2023-01-01])

        assert {:ok, runs} = Tracer.runs(id)
        Enum.map(runs, &Map.take(&1, [:index, :reason, :traces, :dropped, :config]))
      end

    assert [unsaved, saved] = runs
    assert unsaved == saved

    assert [
             %{index: 1, reason: :event_limit, traces: 2, config: %{capture: :args}},
             %{index: 2, reason: :event_limit, traces: 2, config: %{capture: :arity}}
           ] = saved

    assert {:error, :not_found} = Tracer.runs(-1)
  end

  test "counts a saved run that crashed before its stop entry was written" do
    assert {:ok, %{id: id}} = TraceSessionActions.create(%{origin: :ui, status: :stopped})

    TraceEntryActions.insert_all(id, [
      %{seq: 0, kind: :started, at: 1_000_000, origin: :ui},
      trace_row(1, 2_000_000),
      trace_row(2, 8_000_000),
      %{seq: 3, kind: :started, at: 20_000_000, origin: :ui},
      trace_row(4, 22_000_000),
      %{
        seq: 5,
        kind: :stopped,
        at: 30_000_000,
        origin: :ui,
        reason: :stopped,
        traces: 1,
        dropped: 0
      }
    ])

    assert {:ok, [crashed, later]} = Tracer.runs(id)
    assert %{stopped_at: nil, reason: :interrupted, traces: 2, duration_ms: 7_000} = crashed
    assert %{reason: :stopped, traces: 1} = later
  end

  defp trace_row(seq, at) do
    %{
      seq: seq,
      kind: :trace,
      type: :call,
      pid: self(),
      process: :my_server,
      mfa: {Date, :leap_year?, 1},
      at: at
    }
  end

  defp comparable(summary),
    do: %{summary | slowest: Enum.map(summary.slowest, &Map.take(&1, [:type, :mfa, :pid]))}

  defp run_named(id, name, date) do
    Process.register(self(), name)
    assert {:ok, _session} = Tracer.start(:ui)
    Date.leap_year?(date)
    assert_receive {:session_entries, %{id: ^id}, [%{kind: :stopped}]}
    Process.unregister(name)
  end

  test "puts the call's duration on its return" do
    assert {:ok, %{id: id}} = configure(%{return_trace: true, max_events: 4})
    assert {:ok, _session} = Tracer.start(:ui)
    Date.leap_year?(~D[2024-01-01])
    Date.leap_year?(~D[2023-01-01])
    assert_receive {:session_entries, %{id: ^id}, [%{kind: :stopped}]}

    assert [call1, ret1, call2, ret2] = traces(id)
    assert %{type: :return, value: false, duration_us: duration} = ret2
    assert duration == ret2.at - call2.at
    assert %{type: :return, value: true, duration_us: _} = ret1
    refute Map.has_key?(call1, :duration_us)
  end

  test "a restarted Tracer interrupts the run after the Writer's buffered rows land" do
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    assert {:ok, _session} = Tracer.start(:ui)
    TracerFixture.restart_tracer!()
    assert %{status: :stopped, stop_reason: :interrupted} = TraceSessionQueries.get(id)
  end

  test "a restarted Tracer deletes unconfigured saved sessions and keeps configured ones" do
    assert {:ok, %{id: configured_id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    assert {:ok, %{id: empty_id}} = Tracer.create(:ui, save: true)
    Writer.flush()
    assert %{id: ^empty_id} = TraceSessionQueries.get(empty_id)

    TracerFixture.restart_tracer!()
    assert nil == TraceSessionQueries.get(empty_id)
    assert %{id: ^configured_id} = TraceSessionQueries.get(configured_id)
  end

  test "a restarted Tracer tells the indicator the session is gone" do
    Phoenix.PubSub.subscribe(Voyager.PubSub, Tracer.session_topic())
    Process.exit(Process.whereis(Tracer), :kill)

    assert_receive {:session_updated, nil}
    assert_receive {:session_closed, nil}
  end

  test "the writer saves what it buffered when it shuts down" do
    assert {:ok, session} = Tracer.create(:ui, save: true)

    entry = %{
      seq: 0,
      kind: :trace,
      at: 1,
      type: :call,
      pid: self(),
      process: nil,
      mfa: {Date, :leap_year?, 1}
    }

    Writer.append(session, [entry], 0)
    old = Process.whereis(Writer)
    GenServer.stop(old)
    assert Repo.aggregate(TraceEvent, :count) == 1

    Stream.repeatedly(fn -> {Process.whereis(Writer), Process.whereis(Tracer)} end)
    |> Enum.find(fn {writer, tracer} -> writer && writer != old && tracer end)

    _ = :sys.get_state(Tracer)
  end

  test "returns the config errors" do
    assert {:error, %Ecto.Changeset{valid?: false}} = configure(%{module: nil})
    refute_receive {:session_entries, _session, _entries}
  end

  test "resolves selected pids on the traced node" do
    attrs = %{module: "Elixir.Date", pids: ["<0.45.6>"], max_events: 1}
    assert {:error, :noconnection} = Tracer.configure(:other@nohost, attrs, :ui)
    refute_receive {:session_entries, _session, _entries}
  end

  test "resolves the pids again on start" do
    assert {:ok, _session} = configure()
    :sys.replace_state(Tracer, &put_in(&1.session.node, :other@nohost))
    assert {:error, :noconnection} = Tracer.start(:ui)
  end

  test "refuses to start a session reconfigured while its pids resolve" do
    assert {:ok, _session} = configure()

    :sys.suspend(Tracer)
    start = Task.async(fn -> Tracer.start(:ui) end)
    await_queued(1)
    reconfigure = Task.async(fn -> configure(%{max_events: 5}) end)
    await_queued(2)
    :sys.resume(Tracer)

    assert {:error, :changed} = Task.await(start)
    assert {:ok, %{status: :idle}} = Task.await(reconfigure)
  end

  test "refuses to start without a config" do
    assert {:error, :not_configured} = Tracer.start(:ui)
  end

  test "start and configure refuse a session that is not the expected one" do
    assert {:ok, %{id: id, config: config}} = configure()

    assert {:error, :changed} = Tracer.start(:ui, id + 1)

    assert {:error, :changed} =
             Tracer.configure(
               Node.self(),
               %{Map.from_struct(config) | max_events: 5},
               :ui,
               id + 1
             )

    assert %{status: :idle, config: ^config} = Tracer.active()
    assert {:ok, %{status: :running}} = Tracer.start(:ui, id)
  end

  test "refuses to change the session while running" do
    assert {:ok, _session} = configure()
    assert {:ok, _session} = Tracer.start(:ui)
    assert {:error, :busy} = Tracer.start(:ui)
    assert {:error, :busy} = configure()
    assert {:error, :busy} = Tracer.create(:ui)
    assert {:error, :busy} = Tracer.close()
  end

  test "ends a disconnected session when its tracer goes down" do
    assert {:ok, _session} = configure()
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    assert :ok = Tracer.disconnecting()
    _ = :sys.get_state(Tracer)
    Process.exit(tracer, :noconnection)

    assert_receive {:session_entries, %{stop_reason: :disconnected},
                    [%{kind: :stopped, origin: nil, reason: :disconnected}]}
  end

  test "ends the session when the remote tracer dies" do
    assert {:ok, _session} = configure()
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    Process.exit(tracer, :kill)

    assert_receive {:session_entries, _session,
                    [%{kind: :stopped, reason: {:tracer_down, :killed}}]}
  end

  test "keeps every control entry but only the newest events", %{session: session} do
    assert {:ok, _session} = configure(%{max_events: 501})
    assert {:ok, _session} = Tracer.start(:ui)

    for _ <- 1..501, do: Date.leap_year?(~D[2024-01-01])

    assert_receive {:session_entries, %{traces: 501}, [%{kind: :stopped}]}

    assert {:ok, %{entries: [%{kind: :stopped} | entries], truncated?: true}} =
             Tracer.entries(session.id, limit: 1_000)

    assert [%{kind: :started}, %{kind: :configured}] = Enum.take(entries, -2)
    assert length(entries) == 502
  end

  test "logs the drops reported when the run ends" do
    assert {:ok, _session} = configure()
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_done, tracer, :time_limit, %{traces: 0, dropped: 3}})

    assert_receive {:session_entries, %{dropped: 3},
                    [
                      %{kind: :dropped, count: 3},
                      %{kind: :stopped, reason: :time_limit, dropped: 3}
                    ]}

    Process.exit(tracer, :kill)
  end

  test "logs batches dropped here and by the agent" do
    assert {:ok, _session} = configure()
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)

    :sys.suspend(Tracer)
    for _ <- 1..1_005, do: send(Tracer, {:voyager_trace_events, tracer, [%{}], 0})
    :sys.resume(Tracer)

    assert_receive {:session_entries, %{traces: 1, dropped: 4},
                    [%{seq: 2, kind: :dropped, count: 4}, %{seq: 3, kind: :trace}]}

    assert_receive {:session_entries, %{traces: 1_001, dropped: 4}, [%{seq: 1_003, kind: :trace}]}

    send(Tracer, {:voyager_trace_events, tracer, [%{}], 2})

    assert_receive {:session_entries, %{dropped: 6},
                    [%{seq: 1_004, kind: :dropped, count: 2}, %{seq: 1_005, kind: :trace}]}
  end

  test "an unsaved session ignores the Writer's backlog" do
    on_exit(fn -> :sys.resume(Writer) end)
    assert {:ok, _session} = Tracer.create(:ui, save: true)
    assert {:ok, saved} = configure()
    :sys.suspend(Writer)

    entry = %{
      seq: 0,
      kind: :trace,
      at: 1,
      type: :call,
      pid: self(),
      process: nil,
      mfa: {Date, :leap_year?, 1}
    }

    Writer.append(saved, for(seq <- 0..10_000, do: %{entry | seq: seq}), 0)
    assert Writer.overloaded?()

    assert {:ok, _session} = Tracer.create(:ui)
    assert {:ok, _session} = configure()
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, [entry], 0})
    _ = :sys.get_state(Tracer)

    assert %{traces: 1, dropped: 0} = Tracer.active()
    :sys.resume(Writer)
  end

  test "keeps a saved session's bytes in step with its saved rows" do
    Phoenix.PubSub.subscribe(Voyager.PubSub, Tracer.session_topic())
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure(%{max_events: 3})
    assert {:ok, _session} = Tracer.start(:ui)
    for _ <- 1..3, do: Date.leap_year?(~D[2024-01-01])
    assert_receive {:session_entries, _session, [%{kind: :stopped}]}

    Writer.flush()
    _ = :sys.get_state(Tracer)
    assert %{bytes: bytes} = TraceSessionQueries.get(id)
    assert bytes > 0
    assert %{bytes: ^bytes} = Tracer.active()
    assert_receive {:session_entries, %{id: ^id, bytes: ^bytes}, []}
    assert_receive {:session_updated, %{id: ^id, bytes: ^bytes}}
  end

  test "the writer saves a session's first traces at once, then waits for its timer" do
    assert {:ok, session} = Tracer.create(:ui, save: true)

    entry = %{
      seq: 0,
      kind: :trace,
      at: 1,
      type: :call,
      pid: self(),
      process: nil,
      mfa: {Date, :leap_year?, 1}
    }

    Writer.append(session, [entry], 100)
    _ = :sys.get_state(Writer)
    assert Repo.aggregate(TraceEvent, :count) == 1

    Writer.append(%{session | ratio: {1, 1}}, [%{entry | seq: 1}], 100)
    _ = :sys.get_state(Writer)
    assert Repo.aggregate(TraceEvent, :count) == 1
  end

  test "the writer saves a full queue without waiting for its timer" do
    assert {:ok, session} = Tracer.create(:ui, save: true)
    session = %{session | ratio: {1, 1}}

    entries =
      for seq <- 0..1_999 do
        %{
          seq: seq,
          kind: :trace,
          at: 1,
          type: :call,
          pid: self(),
          process: nil,
          mfa: {Date, :leap_year?, 1}
        }
      end

    Writer.append(session, entries, 0)
    _ = :sys.get_state(Writer)
    assert Repo.aggregate(TraceEvent, :count) == 2_000
  end

  test "a fast saved run of large terms stores no more than its storage limit" do
    {:ok, _setting} = Voyager.Settings.put(:trace_storage_limit_mb, 1)
    assert {:ok, %{id: id}} = Tracer.create(:ui, save: true)

    assert {:ok, _session} =
             configure(%{
               module: "Elixir.Enum",
               function: "max",
               max_events: 1_000,
               budget: 5_000
             })

    assert {:ok, _session} = Tracer.start(:ui)
    list = Enum.to_list(1..2_000)
    for _ <- 1..200, do: Enum.max(list)

    assert_receive {:session_entries, %{status: :stopped, stop_reason: :storage_limit}, _entries},
                   5_000

    Writer.flush()
    _ = :sys.get_state(Tracer)

    assert %{traces: traces, dropped: dropped, bytes: bytes} = TraceSessionQueries.get(id)
    assert traces + dropped == 200
    assert bytes <= 1_000_000
    assert bytes > 900_000
  end

  test "the writer charges a session the pages its rows take" do
    assert {:ok, %{id: id} = session} = Tracer.create(:ui, save: true)
    used = TraceEntryQueries.used_bytes()
    map = Map.new(1..100, &{"key_#{&1}", {&1, :ok, "value #{&1}"}})

    args =
      List.duplicate(42, 40) ++
        List.duplicate(map, 40) ++ List.duplicate(Enum.to_list(1..2_000), 40)

    entries =
      for {arg, seq} <- Enum.with_index(args) do
        %{
          seq: seq,
          kind: :trace,
          at: 1,
          type: :call,
          pid: self(),
          process: nil,
          mfa: {Enum, :max, 1},
          args: [arg]
        }
      end

    Writer.append(session, entries, 0)
    Writer.flush()
    # The session row's own update can take a page after the Writer measures.
    assert_in_delta TraceSessionQueries.get(id).bytes,
                    TraceEntryQueries.used_bytes() - used,
                    4_096
  end

  test "the writer holds no garbage once a saved run of large terms is saved" do
    assert {:ok, _session} = Tracer.create(:ui, save: true)

    assert {:ok, _session} =
             configure(%{module: "Elixir.Enum", function: "max", max_events: 600, budget: 5_000})

    assert {:ok, _session} = Tracer.start(:ui)
    list = Enum.to_list(1..2_000)
    for _ <- 1..600, do: Enum.max(list)
    assert_receive {:session_entries, _session, [%{kind: :stopped, reason: :event_limit}]}, 5_000
    # Writer.flush/0 would hibernate the Writer itself, so this waits for its timer's flush.
    Stream.repeatedly(fn -> Repo.aggregate(TraceEvent, :count) end) |> Enum.find(&(&1 == 600))

    pid = Process.whereis(Writer)
    _ = :sys.get_state(pid)
    {:memory, held} = Process.info(pid, :memory)
    :erlang.garbage_collect(pid)
    {:memory, live} = Process.info(pid, :memory)
    assert held - live < 1_000_000
  end

  test "hibernates the writer after a first save and the tracer when a run ends" do
    assert {:ok, _session} = Tracer.create(:ui, save: true)
    writer = trace_hibernation(Writer)
    tracer = trace_hibernation(Tracer)
    :erlang.trace(writer, true, [:receive])
    assert {:ok, _session} = configure(%{max_events: 1})
    assert hibernated_on_append?(writer)

    assert {:ok, _session} = Tracer.start(:ui)
    Date.leap_year?(~D[2024-01-01])
    assert_receive {:trace, ^tracer, :call, {:gen_server, :loop_hibernate, _args}}, 1_000
  end

  # An earlier test's flush timer also hibernates the Writer, so only a hibernate after an append counts.
  defp hibernated_on_append?(pid, appended? \\ false) do
    receive do
      {:trace, ^pid, :receive, {:"$gen_cast", {:append, _, _, _}}} ->
        hibernated_on_append?(pid, true)

      {:trace, ^pid, :receive, :flush} ->
        hibernated_on_append?(pid, false)

      {:trace, ^pid, :call, {:gen_server, :loop_hibernate, _}} when appended? ->
        true

      {:trace, ^pid, :call, _call} ->
        hibernated_on_append?(pid, appended?)
    after
      1_000 -> false
    end
  end

  # A process woken by mail already waiting leaves no other trace of hibernating than this call.
  # Its trace flags go when this test's process exits, so only the pattern is undone.
  defp trace_hibernation(name) do
    pid = Process.whereis(name)
    :erlang.trace_pattern({:gen_server, :loop_hibernate, 4}, true, [:local])
    on_exit(fn -> :erlang.trace_pattern({:gen_server, :loop_hibernate, 4}, false, [:local]) end)
    :erlang.trace(pid, true, [:call])
    pid
  end

  test "counts the pages in use without the free list" do
    Repo.query!("CREATE TABLE scratch_blobs (data BLOB)")
    Repo.query!("INSERT INTO scratch_blobs VALUES (zeroblob(100000))")
    held = TraceEntryQueries.used_bytes()
    Repo.query!("DELETE FROM scratch_blobs")
    assert TraceEntryQueries.used_bytes() < held
  end

  test "the writer counts a backlog of few but large entries as overloaded, received or not" do
    on_exit(fn ->
      :sys.resume(Writer)
      Writer.flush(:infinity)
    end)

    assert {:ok, session} = Tracer.create(:ui, save: true)
    :sys.suspend(Writer)

    entry = %{
      seq: 0,
      kind: :trace,
      at: 1,
      type: :call,
      pid: self(),
      process: nil,
      mfa: {Enum, :max, 1},
      args: [:binary.copy("x", 1_000_000)]
    }

    Writer.append(session, [entry], 0)
    refute Writer.overloaded?()
    Writer.append(session, [%{entry | seq: 1}], 96_000_000)
    assert Writer.overloaded?()
    :sys.resume(Writer)
    Writer.flush()
    refute Writer.overloaded?()
    :sys.suspend(Writer)

    for seq <- 2..101,
        do: Writer.append(session, [%{entry | seq: seq, args: [:binary.copy("x", 1_000_000)]}], 0)

    assert Writer.overloaded?()
  end

  test "saves the run started after a reload that numbers from below the last cut" do
    {id, [event | _] = batch} = overpriced_batch()
    :ok = :sys.suspend(Writer)
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, batch, 0})
    _ = :sys.get_state(Tracer)
    old = Process.whereis(Tracer)
    :ok = :sys.suspend(old)
    :ok = :sys.resume(Writer)
    Writer.flush()
    Process.exit(old, :kill)

    _ =
      :sys.get_state(
        Enum.find(Stream.repeatedly(fn -> Process.whereis(Tracer) end), &(&1 && &1 != old))
      )

    assert {:ok, %{seq: 4}} = Tracer.load(id)
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, [event], 0})
    _ = :sys.get_state(Tracer)
    Writer.flush()

    assert %{traces: 3, dropped: 3} = TraceSessionQueries.get(id)
  end

  test "sheds a batch while the writer lags without pricing it" do
    on_exit(fn ->
      :sys.resume(Writer)
      Writer.flush(:infinity)
    end)

    assert {:ok, session} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    :sys.suspend(Writer)
    event = %{type: :call, pid: self(), process: nil, mfa: {Date, :leap_year?, 1}, at: 1}
    Writer.append(session, [Map.merge(event, %{seq: 1_000, kind: :trace})], 96_000_000)
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, [event], 0})

    assert %{sample: nil, traces: 0, dropped: 1} = Tracer.active()
  end

  test "sheds batches while the writer lags" do
    assert {:ok, _session} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)

    on_exit(fn -> :sys.resume(Writer) end)
    :sys.suspend(Writer)
    event = %{type: :call, pid: self(), process: nil, mfa: {Date, :leap_year?, 1}, at: 1}
    batch = List.duplicate(event, 200)
    for _ <- 1..60, do: send(Tracer, {:voyager_trace_events, tracer, batch, 0})
    _ = :sys.get_state(Tracer)
    assert %{dropped: dropped} = Tracer.active()
    assert dropped > 0
    :sys.resume(Writer)
  end

  test "ends a saved run whose entries cannot be saved" do
    tracer_pid = Process.whereis(Tracer)
    assert {:ok, _session} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    Writer.flush()
    :ok = :sys.suspend(Writer)
    assert {:ok, _session} = Tracer.start(:ui)
    Repo.delete_all(TraceSession)
    :ok = :sys.resume(Writer)

    capture_log(fn ->
      assert_receive {:session_entries, _session, [%{kind: :stopped, reason: :write_failed}]},
                     1_000

      Writer.flush()
    end)

    assert Process.whereis(Tracer) == tracer_pid
  end

  test "frees the queue of a write that fails" do
    assert {:ok, _session} = Tracer.create(:ui, save: true)
    assert {:ok, _session} = configure()
    assert {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    Writer.flush()
    _ = :sys.get_state(Tracer)
    Repo.delete_all(TraceSession)
    event = %{type: :call, pid: self(), process: nil, mfa: {Date, :leap_year?, 1}, at: 1}

    capture_log(fn ->
      send(Tracer, {:voyager_trace_events, tracer, [event], 0})

      assert_receive {:session_entries, _session, [%{kind: :stopped, reason: :write_failed}]},
                     1_000

      Writer.flush()
    end)

    _ = :sys.get_state(Tracer)
    assert %{queued: 0} = Tracer.active()
  end

  test "returns the agent's refusal on start" do
    assert {:ok, _session} = configure(%{module: "Elixir.Voyager.NoSuchModule"})
    assert {:error, :unknown_function} = Tracer.start(:ui)
    refute_receive {:session_entries, %{status: :running}, _entries}
  end

  test "creates and starts a session at once", %{session: %{id: old_id}} do
    attrs = %{module: "Elixir.Date", processes: "all", max_events: 1_000}

    assert {:ok, %{id: id, origin: :mcp, status: :running}} =
             Tracer.create_and_start(Node.self(), attrs, :mcp)

    refute id == old_id
    assert_receive {:session_activated, %{id: ^id, status: :idle}}
    assert_receive {:session_entries, %{id: ^id}, [%{seq: 0, kind: :configured, origin: :mcp}]}
    assert_receive {:session_entries, %{id: ^id}, [%{seq: 1, kind: :started, origin: :mcp}]}
    assert {:error, :busy} = Tracer.create_and_start(Node.self(), attrs, :mcp)
  end

  test "keeps the previous session when creating and starting one fails", %{session: %{id: id}} do
    attrs = %{module: "Elixir.Voyager.NoSuchModule", processes: "all", max_events: 1_000}
    assert {:error, :unknown_function} = Tracer.create_and_start(Node.self(), attrs, :mcp)

    attrs = %{module: "Elixir.Date", pids: ["<0.45.6>"], max_events: 1}
    assert {:error, :noconnection} = Tracer.create_and_start(:other@nohost, attrs, :mcp)

    assert {:error, %Ecto.Changeset{}} = Tracer.create_and_start(Node.self(), %{}, :mcp)
    assert %{id: ^id} = Tracer.active()
  end

  test "creates a configured session at once", %{session: %{id: old_id}} do
    attrs = %{module: "Elixir.Date", processes: "all", max_events: 1_000}

    assert {:ok, %{id: id, origin: :ui, save: true, status: :idle, config: %Config{}}} =
             Tracer.create_configured(Node.self(), attrs, :ui, save: true)

    refute id == old_id
    assert_receive {:session_activated, %{id: ^id, config: %Config{module: "Elixir.Date"}}}
    assert_receive {:session_entries, %{id: ^id}, [%{seq: 0, kind: :configured, origin: :ui}]}
    assert %{id: ^id, node: node} = Tracer.active()
    assert node == Node.self()

    Writer.flush()
    assert %TraceSession{config: %{"module" => "Elixir.Date"}} = TraceSessionQueries.get(id)

    assert {:ok, _session} = Tracer.start(:ui)
    assert {:error, :busy} = Tracer.create_configured(Node.self(), attrs, :ui, save: false)
  end

  test "keeps the previous session when creating a configured one fails", %{session: %{id: id}} do
    attrs = %{module: "Elixir.Date", pids: ["<0.45.6>"], max_events: 1}

    assert {:error, :noconnection} =
             Tracer.create_configured(:other@nohost, attrs, :ui, save: true)

    assert {:error, %Ecto.Changeset{}} =
             Tracer.create_configured(Node.self(), %{}, :ui, save: true)

    assert %{id: ^id} = Tracer.active()
    assert TraceSessionQueries.total_count(nil) == 0
  end

  test "emits telemetry without the traced function" do
    events = [
      [:voyager, :trace, :start],
      [:voyager, :trace, :start_failed],
      [:voyager, :trace, :stop]
    ]

    handler = {__MODULE__, self()}
    :telemetry.attach_many(handler, events, &__MODULE__.forward_telemetry/4, self())
    on_exit(fn -> :telemetry.detach(handler) end)

    assert {:ok, _session} = configure()
    assert {:ok, _session} = Tracer.start(:ui)
    assert :ok = Tracer.stop(:mcp)
    assert {:ok, _session} = configure(%{module: "Elixir.Voyager.NoSuchModule"})
    assert {:error, _reason} = Tracer.start(:mcp)

    assert_receive {:telemetry, [:voyager, :trace, :start], _,
                    %{origin: :ui, processes: :pids, capture: :args} = meta}

    refute Map.has_key?(meta, :module)

    assert_receive {:telemetry, [:voyager, :trace, :stop],
                    %{events: 0, dropped: 0, duration_ms: _}, %{origin: :ui, reason: :stopped}}

    assert_receive {:telemetry, [:voyager, :trace, :start_failed], _, %{origin: :mcp}}
  end

  defp searchable(save, args) do
    event = %{type: :call, pid: self(), process: nil, mfa: {Date, :leap_year?, 1}, at: 10}
    traced(save, Enum.map(args, &Map.put(event, :args, [&1])))
  end

  defp traced(save, events, overrides \\ %{}) do
    {:ok, %{id: id}} = Tracer.create(:ui, save: save)
    {:ok, _session} = configure(overrides)
    {:ok, %{tracer: tracer}} = Tracer.start(:ui)
    send(Tracer, {:voyager_trace_events, tracer, events, 0})
    _ = :sys.get_state(Tracer)
    Writer.flush()
    {id, traces(id)}
  end

  defp traces(id) do
    {:ok, %{entries: entries}} = Tracer.entries(id, since: 0, order: :asc)
    Enum.filter(entries, &(&1.kind == :trace))
  end

  defp await_queued(len) do
    Stream.repeatedly(fn -> Process.info(Process.whereis(Tracer), :message_queue_len) end)
    |> Enum.find(&(&1 == {:message_queue_len, len}))
  end

  def forward_telemetry(event, measurements, metadata, pid),
    do: send(pid, {:telemetry, event, measurements, metadata})

  defp configure(overrides \\ %{}, origin \\ :ui) do
    attrs =
      Map.merge(
        %{
          module: "Elixir.Date",
          function: "leap_year?",
          arity: 1,
          pids: [Voyager.Pid.format(self(), :distribution)],
          capture: :args,
          max_events: 1_000,
          max_time_ms: 5_000,
          budget: 50
        },
        overrides
      )

    Tracer.configure(Node.self(), attrs, origin)
  end
end
