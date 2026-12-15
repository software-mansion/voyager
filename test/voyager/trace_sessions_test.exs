defmodule Voyager.TraceSessionsTest do
  use Voyager.DataCase, async: true

  alias Voyager.Actions.TraceEntries, as: TraceEntryActions
  alias Voyager.Actions.TraceSessions, as: TraceSessionActions
  alias Voyager.Queries.TraceEntries, as: TraceEntryQueries
  alias Voyager.Queries.TraceSessions, as: TraceSessionQueries
  alias Voyager.Repo
  alias Voyager.Schemas.TraceEvent
  alias Voyager.Schemas.TraceSession
  alias Voyager.Schemas.TraceSessionEvent
  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.Tracer.Overview
  alias Voyager.Services.Tracer.Session
  alias Voyager.Services.Tracer.Summary

  test "interrupt_running/0 stops running sessions" do
    %{id: running} = session!(:running)
    %{id: idle} = session!(:idle)

    assert :ok = TraceSessionActions.interrupt_running()

    assert %{status: :stopped, stop_reason: :interrupted, stopped_at: %DateTime{}} =
             TraceSessionQueries.get(running)

    assert %{status: :idle} = TraceSessionQueries.get(idle)
  end

  test "bytes_except/1 sums the other sessions' bytes, 0 when there are none" do
    assert 0 == TraceSessionQueries.bytes_except(0)

    %{id: id} = session!(:stopped, 40)
    session!(:stopped, 60)

    assert 100 == TraceSessionQueries.bytes_except(0)
    assert 60 == TraceSessionQueries.bytes_except(id)
  end

  test "deleting a session deletes its entries" do
    %{id: id} = session!(:stopped)
    TraceEntryActions.insert_all(id, [trace(0, %{})])

    assert {:ok, _session} = TraceSessionActions.delete(id)
    assert TraceEntryQueries.page(id, limit: 10) == []
    assert {:error, :not_found} = TraceSessionActions.delete(id)
  end

  test "round-trips session entries" do
    %{id: id} = session!(:stopped)

    config = %Config{
      module: "Elixir.Date",
      pids: ["<0.1.0>"],
      capture: :args,
      max_events: 5,
      match_spec_enabled: true,
      match_spec_source: "fn [a] -> a end",
      match_spec_syntax: :elixir,
      match_spec: [{[:"$1"], [], [:"$1"]}]
    }

    entries = [
      %{
        seq: 0,
        kind: :configured,
        at: 1,
        origin: :mcp,
        node: :app@host,
        config: config,
        previous: nil
      },
      %{seq: 1, kind: :started, at: 2, origin: :ui},
      %{seq: 2, kind: :dropped, at: 3, origin: nil, count: 4},
      %{
        seq: 3,
        kind: :stopped,
        at: 4,
        origin: nil,
        reason: {:tracer_down, :killed},
        traces: 0,
        dropped: 4
      }
    ]

    TraceEntryActions.insert_all(id, entries)

    assert TraceEntryQueries.page(id, since: 0, order: :asc, limit: 10) == entries

    assert [%{seq: 3}, %{seq: 1}, %{seq: 0}] = TraceEntryQueries.controls(id)
    assert TraceEntryQueries.next_seq(id) == 4
  end

  test "page/2 reads forward from since or back from before" do
    %{id: id} = session!(:stopped)
    TraceEntryActions.insert_all(id, Enum.map(0..4, &trace(&1, %{})))

    assert [1, 2] == seqs(TraceEntryQueries.page(id, since: 1, order: :asc, limit: 2))
    assert [2, 3] == seqs(TraceEntryQueries.page(id, since: 2, order: :asc, before: 4, limit: 10))
    assert [4, 3] == seqs(TraceEntryQueries.page(id, limit: 2))
    assert [2, 1] == seqs(TraceEntryQueries.page(id, before: 3, limit: 2))
    assert TraceEntryQueries.next_seq(session!(:idle).id) == 0
  end

  test "reads both tables as one log ordered by seq" do
    %{id: id} = session!(:stopped)

    TraceEntryActions.insert_all(id, [
      %{seq: 0, kind: :started, at: 1, origin: :ui},
      trace(1, %{}),
      trace(2, %{}),
      %{seq: 3, kind: :dropped, at: 2, origin: nil, count: 1},
      trace(4, %{}),
      %{seq: 5, kind: :stopped, at: 3, origin: :ui, reason: :stopped, traces: 3, dropped: 1}
    ])

    assert [0, 1, 2, 3] == seqs(TraceEntryQueries.page(id, since: 0, order: :asc, limit: 4))
    assert [4, 3, 2] == seqs(TraceEntryQueries.page(id, before: 5, limit: 3))
    assert [5, 0] == seqs(TraceEntryQueries.controls(id))
    assert TraceEntryQueries.next_seq(id) == 6

    assert {:ok, _session} = TraceSessionActions.delete(id)
    assert TraceEntryQueries.page(id, limit: 10) == []
  end

  test "round-trips trace entries, a nil return value included" do
    %{id: id} = session!(:running)

    entries = [
      trace(0, %{args: [self(), "bin", make_ref()], truncated: true}),
      trace(1, %{type: :return, value: nil, truncated: false, duration_us: 12}),
      trace(2, %{type: :exception, value: {:error, :badarg}, truncated: false}),
      trace(3, %{process: {:proc_lib, :init_p, 5}}),
      trace(4, %{message: [data: 1], truncated: false})
    ]

    TraceEntryActions.insert_all(id, entries)

    assert TraceEntryQueries.page(id, since: 0, order: :asc, limit: 10) == entries
  end

  test "insert_all/2 stores the inspected event as search text and counts at least its bytes" do
    %{id: id} = session!(:running)
    pid = self()
    pid_string = Voyager.Pid.format(pid, :local)
    call = trace(0, %{args: [pid, "bin"], truncated: true})

    bytes = TraceEntryActions.insert_all(id, [call])

    assert %{search_text: text} = Repo.get_by!(TraceEvent, session_id: id)

    assert text ==
             ~s|#PID#{pid_string} :my_server Date.leap_year?/1 (#PID#{pid_string}, "bin")\n| <>
               ~s|#{pid_string} my_server 'Elixir.Date':'leap_year?'/1 (#{pid_string}, <<"bin">>)|

    terms = [pid, :my_server, call.args] |> Enum.map(&:erlang.external_size/1) |> Enum.sum()

    assert bytes >= terms + byte_size(text) + byte_size("Elixir.Date") + byte_size("leap_year?")
  end

  test "insert_all/2 counts what small, page-sized and multi-page rows take in SQLite pages" do
    %{id: id} = session!(:running)
    used_before = TraceEntryQueries.used_bytes()

    map = Map.new(1..100, &{"key_#{&1}", {&1, :ok, "value #{&1}", [&1, &1 * 2]}})

    entries =
      [42, map, Enum.to_list(1..2_000), String.duplicate("x", 2_000)]
      |> Enum.flat_map(&List.duplicate(&1, 40))
      |> Enum.with_index(&trace(&2, %{args: [&1], truncated: false}))

    bytes = TraceEntryActions.insert_all(id, entries)
    used = TraceEntryQueries.used_bytes() - used_before

    assert_in_delta bytes, used, used * 0.03
  end

  test "fit/2 keeps the session rows and the traces up to the first that does not fit" do
    small = trace(1, %{args: [1], truncated: false})
    big = trace(2, %{args: [:crypto.strong_rand_bytes(9_000)], truncated: false})
    later = trace(3, %{args: [2], truncated: false})
    started = %{seq: 0, kind: :started, at: 1, origin: :ui}

    chunks = [
      TraceEntryActions.prepare(1, [started, small]),
      TraceEntryActions.prepare(1, [big, later])
    ]

    room = 4_096 + TraceEntryActions.trace_bytes(small) + TraceEntryActions.trace_bytes(later)

    assert {[%{session: [_], trace: [%{seq: 1}]}, %{session: [], trace: []}], _bytes, cut_seqs} =
             TraceEntryActions.fit(chunks, room)

    assert Enum.sort(cut_seqs) == [2, 3]

    room = TraceEntryActions.trace_bytes(small)

    assert {[%{session: [_], trace: []}], _bytes, [1]} = TraceEntryActions.fit([hd(chunks)], room)
  end

  test "fit/2 counts the page space a row leaves unused when the next does not fit it" do
    [half, over_half] =
      for bytes <- [325, 425],
          do:
            &trace(&1, %{
              args: [Base.encode16(:crypto.strong_rand_bytes(bytes))],
              truncated: false
            })

    rows = for seq <- 1..6, do: if(rem(seq, 2) == 1, do: half.(seq), else: over_half.(seq))
    assert [2_048, 4_096] = Enum.map(Enum.take(rows, 2), &TraceEntryActions.trace_bytes/1)

    assert {[%{trace: kept}], _bytes, [6, 5, 4]} =
             TraceEntryActions.fit([TraceEntryActions.prepare(1, rows)], 3 * 4_096)

    assert [1, 2, 3] = Enum.map(kept, & &1.seq)
  end

  test "settle_stopped/2 lowers a stop row to its run's saved traces, the rest dropped" do
    %{id: id} = session!(:stopped)
    started = &%{seq: &1, kind: :started, at: 1, origin: :ui}

    stopped =
      &%{seq: &1, kind: :stopped, at: 1, origin: :ui, reason: :stopped, traces: &2, dropped: 0}

    cut = [trace(2, %{}), trace(3, %{}), stopped.(5, 3)]
    lost = [stopped.(8, 1)]
    after_interrupted = [started.(9), trace(10, %{}), trace(11, %{}), stopped.(14, 1)]
    TraceEntryActions.insert_all(id, cut ++ lost ++ after_interrupted)

    for seq <- [5, 8, 14], do: assert(:ok = TraceEntryActions.settle_stopped(id, seq))

    assert [{5, 2, 1}, {8, 0, 1}, {14, 1, 0}] ==
             TraceSessionEvent
             |> Repo.all_by(session_id: id, kind: :stopped)
             |> Enum.sort_by(& &1.seq)
             |> Enum.map(&{&1.seq, &1.traces, &1.dropped})
  end

  test "sync/3 adds the saved traces and counts the rest of what the session received as dropped" do
    %{id: id} = Repo.insert!(%TraceSession{origin: :ui, status: :running, traces: 4, bytes: 10})

    session = %Session{
      id: id,
      origin: :ui,
      created_at: DateTime.utc_now(),
      traces: 10,
      dropped: 1
    }

    assert TraceSessionActions.sync(%{session | status: :running}, 100, 3) == 110
    assert %{traces: 7, dropped: 4} = Repo.get!(TraceSession, id)
  end

  test "insert_all/2 counts a configured entry's config bytes" do
    %{id: id} = session!(:idle)
    pids = for n <- 1..100, do: "<0.#{n}.0>"
    config = %Voyager.Services.Tracer.Config{module: "Elixir.Date", pids: pids}
    entry = %{seq: 0, kind: :configured, at: 1, origin: :ui, node: node(), config: config}

    assert TraceEntryActions.insert_all(id, [entry]) > 100 * byte_size("<0.1.0>")
  end

  test "compresses large terms and counts the compressed bytes" do
    %{id: id} = session!(:running)
    args = [List.duplicate(%{state: :running, name: "worker"}, 200)]

    bytes = TraceEntryActions.insert_all(id, [trace(0, %{args: args, truncated: false})])

    assert [%{args: ^args}] = TraceEntryQueries.page(id, limit: 1)
    assert %{args: stored, search_text: text} = Repo.get_by!(TraceEvent, session_id: id)
    assert byte_size(stored) < :erlang.external_size(args) / 10
    assert bytes - byte_size(text) < :erlang.external_size(args)
  end

  test "from_row/5 reads a never started session" do
    assert %Session{id: 1, save: true, node: nil, run_started_at: nil} =
             Session.from_row(row(), [], 0, 0, 0)
  end

  test "from_row/5 takes the newest config and the last run's start" do
    first = %Config{module: "Elixir.Date"}
    second = %Config{module: "Elixir.Time"}

    log = [
      %{seq: 7, kind: :stopped, at: 7, traces: 9},
      %{seq: 6, kind: :started, at: 6},
      %{seq: 5, kind: :configured, at: 5, node: :b@host, config: second},
      %{seq: 4, kind: :stopped, at: 4, traces: 3},
      %{seq: 3, kind: :started, at: 3},
      %{seq: 2, kind: :stopped, at: 2, traces: 2},
      %{seq: 1, kind: :started, at: 1},
      %{seq: 0, kind: :configured, at: 0, node: :a@host, config: first}
    ]

    assert %Session{node: :b@host, config: ^second, run_started_at: at} =
             Session.from_row(row(), log, 0, 0, 0)

    assert at == DateTime.from_unix!(6, :microsecond)
  end

  test "traces_before_last_run/1 counts runs interrupted without a stopped entry" do
    %{id: id} = session!(:stopped)
    %{id: never_started} = session!(:idle)
    started = &%{seq: &1, kind: :started, at: &1, origin: :ui}

    TraceEntryActions.insert_all(id, [
      started.(0),
      trace(1, %{}),
      trace(2, %{}),
      started.(3),
      trace(4, %{}),
      started.(5),
      trace(6, %{})
    ])

    TraceEntryActions.insert_all(never_started, [trace(0, %{})])

    assert TraceEntryQueries.traces_before_last_run(id) == 3
    assert TraceEntryQueries.traces_before_last_run(never_started) == 0
  end

  test "search/4 matches one syntax's line, one session and trace rows only" do
    %{id: id} = session!(:stopped)
    %{id: other} = session!(:stopped)
    needle = trace(1, %{args: ["needle"]})

    TraceEntryActions.insert_all(id, [
      %{seq: 0, kind: :started, at: 1, origin: :ui},
      needle,
      trace(2, %{args: ["other"]})
    ])

    TraceEntryActions.insert_all(other, [trace(0, %{args: ["needle"]})])

    assert %{entries: [%{seq: 1}], total: 1} =
             TraceEntryQueries.search(id, ~s|("needle")|, :elixir, limit: 10)

    assert %{entries: [%{seq: 1}], total: 1} =
             TraceEntryQueries.search(id, ~s|(<<"needle">>)|, :erlang, limit: 10)

    assert %{total: 0} = TraceEntryQueries.search(id, ~s|(<<"needle">>)|, :elixir, limit: 10)
    assert %{total: 0} = TraceEntryQueries.search(id, "Elixir.Date", :elixir, limit: 10)
    assert %{total: 0} = TraceEntryQueries.search(id, "started", :elixir, limit: 10)
  end

  test "page/1 paginates by id, filters by node, excludes active id and counts runs" do
    config = %Config{module: "Elixir.Date", function: "leap_year?", arity: 1, max_events: 10}

    s1 =
      Repo.insert!(%TraceSession{
        origin: :ui,
        status: :stopped,
        node: "a@host",
        config: Map.from_struct(config)
      })

    s2 = Repo.insert!(%TraceSession{origin: :mcp, status: :stopped, node: "b@host"})
    s3 = Repo.insert!(%TraceSession{origin: :ui, status: :stopped, node: "a@host"})

    TraceEntryActions.insert_all(s1.id, [
      %{seq: 0, kind: :started, at: 1, origin: :ui},
      %{seq: 1, kind: :started, at: 2, origin: :ui}
    ])

    assert %{rows: [first, second], has_more?: true} = TraceSessionQueries.page(limit: 2)
    assert [first.id, second.id] == [s3.id, s2.id]

    assert %{rows: [oldest], has_more?: false} =
             TraceSessionQueries.page(before_id: second.id, limit: 2)

    assert oldest.id == s1.id
    assert oldest.runs == 2
    assert %Config{module: "Elixir.Date"} = oldest.config

    assert %{rows: [only_a], has_more?: false} =
             TraceSessionQueries.page(node: "a@host", exclude_id: s3.id, limit: 10)

    assert only_a.id == s1.id
    assert TraceSessionQueries.counts_by_node(nil) == %{"a@host" => 2, "b@host" => 1}
    assert TraceSessionQueries.counts_by_node(s3.id) == %{"a@host" => 1, "b@host" => 1}
    assert TraceSessionQueries.total_count(s3.id) == 2
  end

  test "find_listed/2 loads a saved session matching the node filter and counts runs" do
    saved =
      Repo.insert!(%TraceSession{
        origin: :ui,
        status: :stopped,
        node: "a@host"
      })

    TraceEntryActions.insert_all(saved.id, [
      %{seq: 0, kind: :started, at: 1, origin: :ui},
      %{seq: 1, kind: :started, at: 2, origin: :ui}
    ])

    assert %{id: id, runs: 2} = TraceSessionQueries.find_listed(saved.id, "a@host")
    assert id == saved.id
    assert %{id: ^id, runs: 2} = TraceSessionQueries.find_listed(saved.id, nil)
    assert TraceSessionQueries.find_listed(saved.id, "b@host") == nil
    assert TraceSessionQueries.find_listed(saved.id + 999, nil) == nil
  end

  test "returns nil config for a stored row whose config no longer matches the schema" do
    stale =
      Repo.insert!(%TraceSession{
        origin: :ui,
        status: :stopped,
        node: "a@host",
        config: %{"module" => "Elixir.Date", "processes" => "everything"}
      })

    Repo.insert!(%Voyager.Schemas.TraceSessionEvent{
      session_id: stale.id,
      seq: 0,
      kind: :configured,
      at: ~U[2026-01-01 00:00:00.000000Z],
      origin: :ui,
      node: "a@host",
      config: %{"module" => "Elixir.Date", "arity" => "x"}
    })

    assert %{rows: [%{id: id, config: nil}]} = TraceSessionQueries.page(limit: 10)
    assert id == stale.id
    assert [%{kind: :configured, config: nil}] = TraceEntryQueries.controls(stale.id)
  end

  test "activity/3 buckets saved trace rows in SQLite to match Overview.activity/2" do
    %{id: id} = session!(:stopped)

    controls = [
      %{seq: 0, kind: :started, at: 1_000_000, origin: :ui},
      %{
        seq: 2,
        kind: :stopped,
        at: 6_000_000,
        origin: :ui,
        reason: :stopped,
        traces: 1,
        dropped: 0
      },
      %{seq: 3, kind: :started, at: 10_000_000, origin: :ui},
      %{
        seq: 6,
        kind: :stopped,
        at: 30_000_000,
        origin: :ui,
        reason: :stopped,
        traces: 2,
        dropped: 0
      }
    ]

    traces = [
      trace(1, %{at: 2_000_000}),
      trace(4, %{at: 12_123_456}),
      trace(5, %{at: 28_999_999})
    ]

    TraceEntryActions.insert_all(id, controls ++ traces)

    stopped_controls = TraceEntryQueries.controls(id)
    stopped_session = Session.from_row(row(), stopped_controls, 0, 0, 0)
    stopped_runs = Overview.runs(stopped_controls, stopped_session)

    expected_stopped =
      Overview.activity(stopped_runs, Overview.trace_timestamps(stopped_runs, traces))

    assert TraceEntryQueries.activity(id, stopped_runs, %{}) == expected_stopped
  end

  test "activity/3 caps saved sessions with >60 runs to the newest 60 matching Overview.activity/2" do
    %{id: id} = session!(:stopped)

    {entries, traces} =
      Enum.reduce(1..65, {[], []}, fn index, {all, traces} ->
        start_at = (index - 1) * 10_000_000
        start_seq = (index - 1) * 3
        trace_entry = trace(start_seq + 1, %{at: start_at + 1_000_000})

        run_entries = [
          %{seq: start_seq, kind: :started, at: start_at, origin: :ui},
          trace_entry,
          %{
            seq: start_seq + 2,
            kind: :stopped,
            at: start_at + 5_000_000,
            origin: :ui,
            reason: :stopped,
            traces: 1,
            dropped: 0
          }
        ]

        {all ++ run_entries, [trace_entry | traces]}
      end)

    TraceEntryActions.insert_all(id, entries)
    controls = TraceEntryQueries.controls(id)
    runs = Overview.runs(controls, Session.from_row(row(), controls, 0, 0, 0))
    expected = Overview.activity(runs, Overview.trace_timestamps(runs, Enum.reverse(traces)))

    assert %{bucket_ms: 5_000, segments: segments} =
             actual = TraceEntryQueries.activity(id, runs, %{})

    assert length(segments) == 60
    assert actual == expected
  end

  test "summaries/1 summarizes the last run, the whole session for one run and nothing before a start" do
    %{id: one_run} = session!(:stopped)
    %{id: two_runs} = session!(:stopped)
    %{id: never_started} = session!(:idle)
    started = &%{seq: &1, kind: :started, at: &1, origin: :ui}

    TraceEntryActions.insert_all(one_run, [started.(0), trace(1, %{})])

    TraceEntryActions.insert_all(two_runs, [
      started.(0),
      trace(1, %{}),
      started.(2),
      trace(3, %{}),
      trace(4, %{})
    ])

    TraceEntryActions.insert_all(never_started, [trace(0, %{})])

    assert %{session: %{calls: 1} = session, last_run: session} =
             TraceEntryQueries.summaries(one_run)

    assert %{session: %{calls: 3}, last_run: %{calls: 2}} = TraceEntryQueries.summaries(two_runs)

    assert %{session: %{calls: 1}, last_run: %Summary{} = empty} =
             TraceEntryQueries.summaries(never_started)

    assert empty == %Summary{}
  end

  defp seqs(entries), do: Enum.map(entries, & &1.seq)

  defp row do
    %TraceSession{id: 1, origin: :ui, status: :stopped, inserted_at: ~N[2026-01-01 00:00:00]}
  end

  defp session!(status, bytes \\ 0) do
    Repo.insert!(%TraceSession{origin: :ui, status: status, bytes: bytes})
  end

  defp trace(seq, overrides) do
    Map.merge(
      %{
        seq: seq,
        kind: :trace,
        type: :call,
        pid: self(),
        process: :my_server,
        mfa: {Date, :leap_year?, 1},
        at: System.os_time(:microsecond)
      },
      overrides
    )
  end
end
