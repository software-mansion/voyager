defmodule TracingDemo.Signal do
  def pulse(x), do: x
end

defmodule Voyager.TmpStress.DemoStressTest do
  use Voyager.TraceToolCase, async: false

  import ExUnit.CaptureLog
  import Voyager.TestUtils

  alias Voyager.Services.DemoNode

  @cookie "SUPERSECRETDEMOCOOKIE7777777777777777777777777777777"

  setup do
    pid = start_demo_node!()
    {:ok, peer} = Elixir.Agent.start(fn -> nil end)
    on_exit(fn -> Process.exit(peer, :kill) end)
    on_exit(fn -> :sys.resume(Tracer) end)

    :sys.replace_state(DemoNode, fn s ->
      %{s | peer: peer, node: node(), cookie: @cookie, origin: :ui, timer: nil,
            started_ms: System.monotonic_time(:millisecond)}
    end)

    events = for e <- [[:voyager, :trace, :start_failed], [:voyager, :demo, :connect], [:voyager, :demo, :stop]], do: e
    handler = {__MODULE__, self()}
    :ok = :telemetry.attach_many(handler, events, fn ev, m, md, p -> send(p, {:tel, ev, m, md}) end, self())
    on_exit(fn -> :telemetry.detach(handler) end)

    %{demo: pid, peer: peer}
  end

  defp tasks, do: Task.Supervisor.children(Voyager.TaskSupervisor)

  defp await_tasks(timeout \\ 10_000) do
    for t <- tasks() do
      ref = Process.monitor(t)
      receive do
        {:DOWN, ^ref, :process, ^t, reason} -> reason
      after
        timeout -> {:still_running, t}
      end
    end
  end

  defp drain(acc \\ []) do
    receive do
      msg -> drain([msg | acc])
    after
      200 -> Enum.reverse(acc)
    end
  end

  test "baseline: node_connected starts a demo session" do
    log = capture_log(fn ->
      send(DemoNode, {:node_connected, node()})
      _ = :sys.get_state(DemoNode)
      IO.inspect(await_tasks(), label: "baseline task exits")
    end)
    IO.inspect(Tracer.active() |> Map.take([:status, :origin, :node, :id]), label: "baseline active")
    IO.puts("baseline log: " <> log)
  end

  test "Tracer suspended: DemoNode stays responsive, task times out" do
    :sys.suspend(Tracer)

    log = capture_log(fn ->
      send(DemoNode, {:node_connected, node()})
      {us, running} = :timer.tc(fn -> DemoNode.running?() end)
      IO.inspect({us, running}, label: "running? while Tracer suspended (us)")
      {us2, st} = :timer.tc(fn -> :sys.get_state(DemoNode) end)
      IO.inspect({us2, st.timer}, label: "get_state latency")
      t0 = System.monotonic_time(:millisecond)
      reasons = await_tasks(15_000)
      IO.inspect({System.monotonic_time(:millisecond) - t0, reasons}, label: "task exit after ms")
    end)

    :sys.resume(Tracer)
    IO.inspect(Tracer.active(), label: "active after resume")
    IO.puts("SUSPENDED LOG:\n" <> log)
    IO.inspect(String.contains?(log, @cookie), label: "cookie in log")
    assert Process.alive?(Process.whereis(DemoNode))
  end

  test "Tracer blocks on create_and_start past call timeout" do
    me = self()
    debug = fn
      st, {:in, {:"$gen_call", _from, {:create_and_start, _, _, _, _, _}}}, _ ->
        send(me, :blocked)
        Process.sleep(7_000)
        st
      st, _ev, _ -> st
    end
    :ok = :sys.install(Tracer, {debug, :ok})
    on_exit(fn -> :sys.remove(Tracer, debug) end)

    log = capture_log(fn ->
      send(DemoNode, {:node_connected, node()})
      assert_receive :blocked, 2_000
      IO.inspect(await_tasks(15_000), label: "task exit (create_and_start blocked)")
      _ = :sys.get_state(Tracer)
    end)
    :sys.remove(Tracer, debug)
    IO.inspect(Tracer.active() |> then(&(&1 && Map.take(&1, [:status, :origin]))), label: "active after blocked create")
    IO.puts("BLOCKED LOG:\n" <> log)
    IO.inspect(String.contains?(log, @cookie), label: "cookie in log")
  end

  for n <- [1, 2, 50] do
    test "burst of #{n} node_connected" do
      n = unquote(n)
      log = capture_log(fn ->
        for _ <- 1..n, do: send(DemoNode, {:node_connected, node()})
        _ = :sys.get_state(DemoNode)
        IO.inspect(length(tasks()), label: "tasks spawned (#{n})")
        await_tasks()
        _ = :sys.get_state(Tracer)
      end)
      msgs = drain()
      activated = Enum.count(msgs, &match?({:session_activated, _}, &1))
      busy = Enum.count(msgs, &match?({:tel, [:voyager, :trace, :start_failed], _, %{reason: :busy}}, &1))
      connects = Enum.count(msgs, &match?({:tel, [:voyager, :demo, :connect], _, _}, &1))
      warnings = log |> String.split("Demo tracing session failed") |> length() |> Kernel.-(1)
      IO.inspect(%{n: n, activated: activated, start_failed_busy: busy, demo_connect_tel: connects, warnings: warnings}, label: "burst")
    end
  end

  test "user creates an idle session between check and create (TOCTOU)" do
    me = self()
    debug = fn
      st, {:in, {:"$gen_call", _from, :active}}, _ -> send(me, :active_called); st
      st, _ev, _ -> st
    end
    :sys.suspend(Tracer)
    send(DemoNode, {:node_connected, node()})
    _ = :sys.get_state(DemoNode)
    # task is now blocked on active() in the Tracer mailbox; user's create gets queued behind it
    user = Task.async(fn -> Tracer.create(:ui) end)
    Process.sleep(50)
    :sys.resume(Tracer)
    {:ok, user_session} = Task.await(user)
    await_tasks()
    active = Tracer.active()
    IO.inspect({user_session.id, active.id, active.origin, active.status}, label: "user idle session replaced?")
    _ = debug
  end

  test "node_connected for demo then other node immediately" do
    log = capture_log(fn ->
      send(DemoNode, {:node_connected, node()})
      send(DemoNode, {:node_connected, :"other@127.0.0.1"})
      st = :sys.get_state(DemoNode)
      IO.inspect({st.peer, st.node, st.origin}, label: "demo state after other node")
      await_tasks()
    end)
    a = Tracer.active()
    IO.inspect(a && Map.take(a, [:status, :node, :origin]), label: "active after demo stopped")
    IO.puts(log)
  end

  test "nodedown during task", %{peer: peer} do
    ref = Process.monitor(peer)
    log = capture_log(fn ->
      send(DemoNode, {:node_connected, node()})
      send(DemoNode, {:nodedown, node(), nil})
      assert_receive {:DOWN, ^ref, _, _, _}
      await_tasks()
    end)
    a = Tracer.active()
    IO.inspect(a && Map.take(a, [:status, :node, :origin]), label: "active after nodedown")
    IO.puts(log)
  end

  test "Tracer.close while task runs" do
    :sys.suspend(Tracer)
    send(DemoNode, {:node_connected, node()})
    _ = :sys.get_state(DemoNode)
    closer = Task.async(fn -> Tracer.close() end)
    :sys.resume(Tracer)
    IO.inspect(Task.await(closer), label: "close result")
    await_tasks()
    IO.inspect(Tracer.close(), label: "close after demo session started")
  end

  test "origin nil in state" do
    :sys.replace_state(DemoNode, &%{&1 | origin: nil})
    log = capture_log(fn ->
      send(DemoNode, {:node_connected, node()})
      _ = :sys.get_state(DemoNode)
      IO.inspect(await_tasks(), label: "origin nil task exit")
    end)
    IO.puts("ORIGIN NIL LOG:\n" <> log)
    IO.inspect(Tracer.active(), label: "active")
  end

  test "start(:bogus) and other invalid input" do
    pid = Process.whereis(DemoNode)
    IO.inspect(catch_error(DemoNode.start(:bogus)), label: "start(:bogus)")
    assert Process.whereis(DemoNode) == pid
  end

  test "node_connected nil when idle crashes DemoNode? and does crash log carry cookie" do
    pid = Process.whereis(DemoNode)
    ref = Process.monitor(pid)
    :sys.replace_state(DemoNode, &%{&1 | node: nil, started_ms: nil})
    log = capture_log(fn ->
      send(DemoNode, {:node_connected, nil})
      receive do
        {:DOWN, ^ref, _, _, reason} -> IO.inspect(reason, label: "DemoNode DOWN")
      after 1000 -> IO.puts("DemoNode survived")
      end
    end)
    IO.inspect(String.contains?(log, @cookie), label: "cookie in DemoNode crash log")
    IO.puts(log |> String.slice(0, 1500))
  end
end
