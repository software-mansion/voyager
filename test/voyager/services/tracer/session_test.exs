defmodule Voyager.Services.Tracer.SessionTest do
  use ExUnit.Case, async: true

  alias Voyager.Schemas.TraceSession
  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.Tracer.Session

  defp session(fields \\ []) do
    struct!(%Session{id: 1, origin: :ui, created_at: ~U[2026-01-01 00:00:00Z]}, fields)
  end

  test "full?/2 counts a session as full while its average trace does not fit" do
    assert Session.full?(session(bytes: 1_000), 1_000)
    refute Session.full?(session(bytes: 900), 1_000)
    assert Session.full?(session(bytes: 900, traces: 9), 1_000)
    refute Session.full?(session(bytes: 900, traces: 9), 1_001)
  end

  describe "fitting/3 and saved/4" do
    test "counts the events that fit what the saved bytes and the queue leave, at the higher ratio" do
      session = session(storage_limit: 1_000, bytes: 400, queued: 50, ratio: {524_288, 262_144})

      assert {2, %Session{sample: {{1, 1}, 50}}} =
               Session.fitting(session, [100, 100, 100], fn -> {1, 1} end)

      assert {1, _session} = Session.fitting(session, [100, 100, 100], fn -> {3, 1} end)
      assert {2, _session} = Session.fitting(session, [100, 150, 100], fn -> {1, 1} end)
    end

    test "prices at the sample while fewer than 64 pages stand behind the ratio" do
      session = session(storage_limit: 1_000, bytes: 400, queued: 50, ratio: {4_096, 154})
      assert {3, _session} = Session.fitting(session, [100, 100, 100], fn -> {1, 1} end)
    end

    test "reuses the sample until the traces queued since price at 1/32 of the limit" do
      session = session(storage_limit: 3_200, queued: 199, sample: {{1, 1}, 100})
      assert {_fitting, ^session} = Session.fitting(session, [1], fn -> {2, 1} end)
      resampled = Session.fitting(%{session | queued: 200}, [1], fn -> {2, 1} end)
      assert {_fitting, %{sample: {{2, 1}, 200}}} = resampled
    end

    test "a new run resamples and starts at the next seq" do
      assert %Session{sample: nil, run_started_seq: 7} =
               Session.running(session(sample: {{1, 1}, 0}, seq: 7), self(), 0)
    end

    test "a save moves its term bytes from the queue to the total, refines the ratio and resamples" do
      assert %Session{bytes: 400, queued: 20, ratio: {300, 60}, sample: nil} =
               Session.saved(session(bytes: 100, queued: 80, sample: {{1, 1}, 0}), 400, 60, 0)
    end

    test "a save of more than the queue holds, sent before a reload, empties it and keeps the ratio" do
      assert %Session{queued: 0, ratio: nil} = Session.saved(session(queued: 10), 400, 20, 0)
    end

    test "a save of control entries only keeps the ratio" do
      assert %Session{bytes: 4_096, ratio: {10, 5}} =
               Session.saved(session(ratio: {10, 5}), 4_096, 0, 0)

      assert %Session{ratio: nil} = Session.saved(session(), 4_096, 0, 0)
    end

    test "a save that cut traces counts them as dropped and keeps the ratio" do
      session = session(traces: 5, dropped: 1, queued: 80, ratio: {10, 5})

      assert %Session{traces: 3, dropped: 3, queued: 20, ratio: {10, 5}} =
               Session.saved(session, 400, 60, 2)
    end
  end

  describe "running/3" do
    test "marks the session running with its tracer and limit" do
      tracer = self()
      running = Session.running(session(), tracer, 1_000)

      assert %Session{tracer: ^tracer, status: :running, storage_limit: 1_000} = running
      assert %DateTime{} = running.started_at
      assert running.stop_reason == nil
      assert running.stopped_at == nil
    end

    test "keeps the first run's start and clears the last run's end" do
      started_at = ~U[2026-01-01 01:00:00Z]

      stopped =
        session(
          status: :stopped,
          started_at: started_at,
          stopped_at: ~U[2026-01-01 02:00:00Z],
          stop_reason: :stopped
        )

      running = Session.running(stopped, self(), 0)

      assert running.started_at == started_at
      assert running.stopped_at == nil
      assert running.stop_reason == nil
    end
  end

  describe "stopped/3" do
    test "records the reason, the dropped total and the stop time" do
      running = session(status: :running, tracer: self(), dropped: 1)
      stopped = Session.stopped(running, :event_limit, 9)

      assert %Session{status: :stopped, stop_reason: :event_limit, dropped: 9} = stopped
      assert %DateTime{} = stopped.stopped_at
      assert stopped.tracer == running.tracer
    end
  end

  describe "from_row/5" do
    @row %TraceSession{
      id: 7,
      origin: :mcp,
      status: :stopped,
      stop_reason: :time_limit,
      traces: 12,
      dropped: 3,
      bytes: 456,
      started_at: ~U[2026-01-02 03:00:00Z],
      stopped_at: ~U[2026-01-02 04:00:00Z],
      inserted_at: ~N[2026-01-02 02:00:00]
    }

    test "builds a saved session from the row and its control entries" do
      config = %Config{module: "Elixir.Date"}

      session =
        Session.from_row(
          @row,
          [%{kind: :configured, node: :a@host, config: config}],
          4,
          20,
          5_000
        )

      assert %Session{
               id: 7,
               origin: :mcp,
               save: true,
               node: :a@host,
               config: ^config,
               status: :stopped,
               stop_reason: :time_limit,
               traces: 12,
               run_traces_before: 4,
               dropped: 3,
               bytes: 456,
               storage_limit: 5_000,
               seq: 20,
               created_at: ~U[2026-01-02 02:00:00Z],
               started_at: ~U[2026-01-02 03:00:00Z],
               stopped_at: ~U[2026-01-02 04:00:00Z]
             } = session
    end
  end
end
