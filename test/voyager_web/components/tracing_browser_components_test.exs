defmodule VoyagerWeb.Components.TracingBrowserComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.Tracer.Summary
  alias VoyagerWeb.Components.TracingBrowserComponents

  @item %{config: %Config{module: "Elixir.Date", function: "_", arity: nil, max_events: 100}}

  defp render_charts(overview) do
    overview =
      Map.merge(
        %{runs: [], activity: nil, summary: %Summary{}, last_run_summary: %Summary{}},
        overview
      )

    html =
      render_component(&TracingBrowserComponents.overview_charts/1,
        item: @item,
        overview: overview
      )

    LazyHTML.from_fragment(html)
  end

  defp styles(html, selector), do: html |> LazyHTML.query(selector) |> LazyHTML.attribute("style")

  defp text(html, selector) do
    html
    |> LazyHTML.query(selector)
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  defp pids(count), do: for(idx <- 1..count, do: :erlang.list_to_pid(~c"<0.#{idx}.0>"))

  test "overview_charts/1 scales the function bars to the others row when it is the largest" do
    functions =
      ~w(a b c d e f g h i)a
      |> Map.new(&{{Date, &1, 1}, 1})
      |> Map.put({Date, :a, 1}, 2)

    html = render_charts(%{summary: %Summary{calls: 10, functions: functions}})

    assert text(html, "#overview-functions") =~ "others (4) 4"

    assert styles(html, "#overview-functions [style]") ==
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

    assert styles(html, "#overview-activity [style]") ==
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
end
