defmodule Voyager.MatchSpec.BoundedTest do
  use ExUnit.Case, async: true

  alias Voyager.MatchSpec.Bounded

  test "run/1 returns the parse's result" do
    assert Bounded.run(fn -> {:ok, :done} end) == {:ok, :done}
  end

  test "run/1 kills a parse that outgrows its heap" do
    assert Bounded.run(fn -> Enum.to_list(1..2_000_000) end) == {:error, :limit_exceeded}
  end

  test "run/1 kills a parse that runs past its timeout and waits for it to exit" do
    test_pid = self()

    parse = fn ->
      send(test_pid, {:parsing, self()})
      receive do: (:never_sent -> :ok)
    end

    assert Bounded.run(parse) == {:error, :limit_exceeded}
    assert_received {:parsing, pid}
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, :noproc}
  end

  test "run/1 starts a parse only after the one before it ends" do
    test_pid = self()

    first =
      Task.async(fn ->
        Bounded.run(fn ->
          send(test_pid, {:started, self()})
          receive do: (:go -> :first)
        end)
      end)

    assert_receive {:started, parse}
    second = Task.async(fn -> Bounded.run(fn -> send(test_pid, :second_started) end) end)
    refute_receive :second_started

    send(parse, :go)
    assert_receive :second_started
    assert Task.await(first) == :first
    assert Task.await(second) == :second_started
  end

  test "skips the parse of a caller that died while queued" do
    {caller, ref} = spawn_monitor(fn -> :ok end)
    assert_receive {:DOWN, ^ref, :process, ^caller, :normal}

    parse = fn -> send(self(), :ran) end
    assert Bounded.handle_call({:run, parse}, {caller, make_ref()}, nil) == {:noreply, nil}
    refute_received :ran
  end
end
