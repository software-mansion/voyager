defmodule VoyagerWeb.Components.TracingBrowserComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.Tracer.Session
  alias Voyager.Services.Tracer.Summary
  alias VoyagerWeb.Components.TracingBrowserComponents

  @item %{config: %Config{module: "Elixir.Date", function: "_", arity: nil, max_events: 100}}

  defp render_charts(overview, item \\ @item) do
    overview =
      Map.merge(
        %{runs: [], activity: nil, summary: %Summary{}, last_run_summary: %Summary{}},
        overview
      )

    html =
      render_component(&TracingBrowserComponents.overview_charts/1,
        item: item,
        overview: overview
      )

    LazyHTML.from_fragment(html)
  end

  defp attrs(html, scope, name),
    do: html |> LazyHTML.query("#{scope} [#{name}]") |> LazyHTML.attribute(name)

  defp text(html, selector) do
    html
    |> LazyHTML.query(selector)
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  defp pids(count), do: for(idx <- 1..count, do: :erlang.list_to_pid(~c"<0.#{idx}.0>"))

  defp run(index) do
    %{
      index: index,
      origin: :ui,
      duration_ms: 1_000,
      traces: 1,
      reason: :stopped,
      config: @item.config,
      previous_config: nil
    }
  end

  defp activity(start_at, bucket_ms, counts, live? \\ false) do
    start_us = DateTime.to_unix(start_at, :microsecond)

    %{
      bucket_ms: bucket_ms,
      live?: live?,
      segments: [%{start_us: start_us, counts: counts, gap_before_ms: nil}],
      end_us: start_us + length(counts) * bucket_ms * 1_000
    }
  end

  test "overview_charts/1 scales the function bars to the others row when it is the largest" do
    functions =
      ~w(a b c d e f g h i)a
      |> Map.new(&{{Date, &1, 1}, 1})
      |> Map.put({Date, :a, 1}, 2)

    html = render_charts(%{summary: %Summary{calls: 10, functions: functions}})

    assert text(html, "#overview-functions") =~ "others (4) 4"

    assert attrs(html, "#overview-functions", "style") ==
             ["width: 50%"] ++ List.duplicate("width: 25%", 4) ++ ["width: 100%"]
  end

  test "overview_charts/1 scales a sparse activity to its busiest slice" do
    activity = %{
      bucket_ms: 7_200_000,
      live?: false,
      segments: [%{start_us: 0, counts: [2, 0, 1], gap_before_ms: nil}],
      end_us: 3 * 7_200_000_000
    }

    html = render_charts(%{activity: activity, summary: %Summary{calls: 3}})

    assert text(html, "#activity-scale") == "1/h"

    assert attrs(html, "#overview-activity", "style") ==
             ["height: 100.0%", "height: 0.0%", "height: 50.0%"]
  end

  test "overview_charts/1 counts processes exactly while the summary holds them all" do
    processes = Map.new(pids(3), &{&1, {nil, 1}})

    html = render_charts(%{summary: %Summary{calls: 3, processes: processes}})

    assert text(html, "#outcome-processes") == "3"
  end

  test "overview_charts/1 marks counts as lower bounds once the summary may have dropped keys" do
    kept = div(Summary.max_keys(), 2) + 1
    processes = Map.new(pids(kept), &{&1, {nil, 1}})
    functions = Map.new(1..kept, &{{Date, :leap_year?, &1}, 1})

    html =
      render_charts(%{
        summary: %Summary{calls: 20_000, processes: processes, functions: functions}
      })

    assert text(html, "#outcome-processes") == "5,001+"
    assert text(html, "#overview-functions") =~ "others (4,996+) 19,995"
  end

  test "overview_charts/1 dates the activity labels once the slices cross a day" do
    same_day = render_charts(%{activity: activity(~U[2026-11-09 10:00:00Z], 2_000, [1, 0])})

    assert text(same_day, "#activity-range") == "10:00:00 10:00:04"

    assert attrs(same_day, "#overview-activity", "data-tip") ==
             ["10:00:00–10:00:02 · 1 trace", "10:00:02–10:00:04 · 0 traces"]

    days = render_charts(%{activity: activity(~U[2026-11-09 23:10:00Z], 86_400_000, [2, 1])})

    assert text(days, "#activity-range") == "9 Nov 23:10:00 11 Nov 23:10:00"

    assert attrs(days, "#overview-activity", "data-tip") == [
             "9 Nov 23:10:00–10 Nov 23:10:00 · 2 traces",
             "10 Nov 23:10:00–11 Nov 23:10:00 · 1 trace"
           ]
  end

  test "overview_charts/1 ends a running session's activity at now" do
    counts = List.duplicate(0, 59) ++ [3]
    html = render_charts(%{activity: activity(~U[2026-11-09 10:00:00Z], 1_000, counts, true)})

    assert text(html, "#overview-activity") =~ "last 1m · 1s slices"
    assert text(html, "#activity-range") == "10:00:00 now"
    assert List.last(attrs(html, "#overview-activity", "data-tip")) == "10:00:59 · 3 traces"
  end

  test "overview_charts/1 scopes an unsaved session's activity to the traces it kept" do
    unsaved = %Session{
      id: -1,
      origin: :ui,
      created_at: ~U[2026-11-09 10:00:00Z],
      save: false,
      config: @item.config
    }

    kept = Tracer.kept_traces()

    empty = render_charts(%{}, unsaved)

    assert text(empty, "#overview-activity") == "Activity newest #{kept} No traces captured"
    assert text(render_charts(%{}), "#overview-activity") =~ "traces over all runs"

    capped =
      render_charts(
        %{runs: [run(1), run(2)], activity: activity(~U[2026-11-09 10:00:00Z], 1_000, [1])},
        unsaved
      )

    assert text(capped, "#overview-activity") =~
             "newest #{kept} · latest 1 of 2 runs · 1s slices"
  end

  test "overview_charts/1 lists returns and exceptions only when they were traced" do
    calls_only = render_charts(%{summary: %Summary{calls: 2}})

    assert text(calls_only, "#overview-outcome") =~ "Calls 2 Returns not traced"
    refute text(calls_only, "#overview-outcome") =~ "Exceptions"

    traced = render_charts(%{summary: %Summary{calls: 2, returns: 1, exceptions: 1}})

    assert text(traced, "#overview-outcome") =~ "Calls 2 Returns 1 Exceptions 1"
    refute text(traced, "#overview-outcome") =~ "not traced"
  end

  test "overview_charts/1 names the module of functions from several modules" do
    one_module = %{{Date, :leap_year?, 1} => 2, {Date, :utc_today, 0} => 1}
    html = render_charts(%{summary: %Summary{calls: 3, functions: one_module}})

    assert text(html, "#overview-functions") =~ "leap_year?/1 2 utc_today/0 1"
    refute text(html, "#overview-functions") =~ "Date."

    two_modules = %{{Date, :leap_year?, 1} => 2, {Time, :utc_now, 0} => 1}
    html = render_charts(%{summary: %Summary{calls: 3, functions: two_modules}})

    assert text(html, "#overview-functions") =~ "Date.leap_year?/1 2 Time.utc_now/0 1"
  end

  test "overview_charts/1 shows no duration for an interrupted run that captured nothing" do
    cut_off =
      Map.merge(run(2), %{stopped_at: nil, traces: 0, duration_ms: 0, reason: :interrupted})

    html = render_charts(%{runs: [run(1), cut_off]})

    assert text(html, "#overview-run-1") =~ "0:01"
    assert text(html, "#overview-run-2") =~ "—"
    refute text(html, "#overview-run-2") =~ "0:00"
  end

  test "overview_charts/1 reads return tracing from the runs, not the current config" do
    with_returns = %{@item.config | return_trace: true}
    summary = %Summary{calls: 2}

    reconfigured = render_charts(%{runs: [run(1)], summary: summary}, %{config: with_returns})

    assert text(reconfigured, "#overview-outcome") =~ "Calls 2 Returns not traced"

    traced = render_charts(%{runs: [%{run(1) | config: with_returns}], summary: summary})

    assert text(traced, "#overview-outcome") =~ "Calls 2 Returns 0 Exceptions 0"
  end

  test "overview_charts/1 rounds the activity scale up to 1, 2, 5 or 10 times a power of ten" do
    scale = fn counts ->
      %{activity: activity(~U[2026-11-09 10:00:00Z], 1_000, counts)}
      |> render_charts()
      |> text("#activity-scale")
    end

    assert Enum.map([[2, 1], [3], [7], [12]], scale) == ["2/s", "5/s", "10/s", "20/s"]
  end

  test "overview_charts/1 scales the run bars to the longest run" do
    runs = [run(1), %{run(2) | duration_ms: 4_000}, %{run(3) | duration_ms: 0}]
    html = render_charts(%{runs: runs})

    assert attrs(html, "#overview-runs", "style") == ["width: 3%", "width: 100%", "width: 25%"]
  end

  test "overview_charts/1 sizes the outcome bar by each part's share" do
    html = render_charts(%{summary: %Summary{calls: 2, returns: 1, exceptions: 1}})

    assert attrs(html, "#overview-outcome", "style") ==
             ["width: 50.0%", "width: 25.0%", "width: 25.0%"]
  end

  test "overview_charts/1 lists a lone function only when a run traced a wildcard" do
    exact = %{@item.config | function: "leap_year?", arity: 1}
    summary = %Summary{calls: 2, functions: %{{Date, :leap_year?, 1} => 2}}

    reconfigured = render_charts(%{runs: [%{run(1) | config: exact}], summary: summary})

    assert text(reconfigured, "#overview-functions") == ""

    wildcard =
      render_charts(%{runs: [run(1), %{run(2) | config: exact}], summary: summary}, %{
        config: exact
      })

    assert text(wildcard, "#overview-functions") =~ "leap_year?/1 2"
  end

  test "overview_charts/1 counts a run's traces in words" do
    html = render_charts(%{runs: [run(1), %{run(2) | traces: 2}]})

    assert text(html, "#overview-run-1") =~ "1 trace 0:01"
    assert text(html, "#overview-run-2") =~ "2 traces 0:01"
  end

  test "overview_charts/1 describes the activity bars to a screen reader" do
    html = render_charts(%{activity: activity(~U[2026-11-09 10:00:00Z], 2_000, [1, 3])})

    assert attrs(html, "#overview-activity", "aria-label") ==
             ["4 traces from 10:00:00 to 10:00:04, at most 3 per 2s slice"]

    assert attrs(html, "#overview-activity", "aria-hidden") == []
  end

  test "overview_charts/1 puts Top functions first and Runs last" do
    functions = %{{Date, :leap_year?, 1} => 2, {Date, :utc_today, 0} => 1}

    html =
      render_charts(%{
        runs: [run(1)],
        activity: activity(~U[2026-11-09 10:00:00Z], 1_000, [3]),
        summary: %Summary{calls: 3, functions: functions}
      })

    ids = html |> LazyHTML.query("[id^='overview-']") |> LazyHTML.attribute("id")

    assert Enum.filter(
             ids,
             &(&1 in ~w(overview-functions overview-activity overview-outcome overview-runs))
           ) ==
             ~w(overview-functions overview-activity overview-outcome overview-runs)
  end

  test "overview_charts/1 lists the runs newest first, each above the change that led to it" do
    local = %{@item.config | scope: :local}
    reconfigured = %{run(2) | config: local, previous_config: @item.config}
    html = render_charts(%{runs: [run(1), reconfigured, %{run(3) | config: local}]})

    rows =
      html |> LazyHTML.query("#overview-runs [id^='overview-run-']") |> LazyHTML.attribute("id")

    assert rows == ~w(overview-run-3 overview-run-2 overview-run-1)
    assert text(html, "#overview-runs") =~ ~r/Run 2 .*Scope.*Run 1 /
  end
end
