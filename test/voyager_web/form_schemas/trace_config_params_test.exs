defmodule VoyagerWeb.FormSchemas.TraceConfigParamsTest do
  # async: false because one test switches the global term syntax.
  use Voyager.DataCase, async: false

  import Voyager.TestUtils, only: [reset_term_syntax: 1]

  alias Voyager.Services.TermSyntax
  alias Voyager.Services.Tracer.Config
  alias VoyagerWeb.FormSchemas.TraceConfigParams

  defp to_config(attrs, params \\ TraceConfigParams.from_config(nil)) do
    {:ok, params} =
      params
      |> TraceConfigParams.changeset(attrs)
      |> Ecto.Changeset.apply_action(:validate)

    TraceConfigParams.to_config(params)
  end

  defp errors(attrs) do
    nil
    |> TraceConfigParams.from_config()
    |> TraceConfigParams.changeset(Map.put_new(attrs, "module", "MyApp.Repo"))
    |> Ecto.Changeset.traverse_errors(&VoyagerWeb.CoreComponents.translate_error/1)
  end

  setup :reset_term_syntax

  test "writes any module and function name so that it reads back unchanged" do
    modules =
      ~w(Elixir.Date queue my-module Elixir.My-Mod PKIX1Explicit88 foo@bar) ++
        ["voy_odd\n", "a'b\\c\"d\t", "a b"]

    functions = ~w(leap_year? + it's\\ 'quoted' :"quoted" \#{x}) ++ ["odd\n", "a\tb", "a b"]

    for syntax <- [:elixir, :erlang], module <- modules, function <- functions do
      {:ok, ^syntax} = TermSyntax.save_setting(syntax)
      config = %Config{module: module, function: function, processes: :all, max_events: 1}
      params = TraceConfigParams.from_config(config)

      assert %Config{module: ^module, function: ^function} = to_config(%{}, params),
             "#{syntax}: #{inspect(params.module)} #{inspect(params.function)}"
    end
  end

  test "prefills from a config as typed, and gives the same config back" do
    config = %Config{
      module: "Elixir.MyApp.Repo",
      function: "_",
      processes: :pids,
      pids: ["<0.1.0>", "<0.2.0>"],
      capture: :args,
      scope: :local,
      return_trace: true,
      budget: 100,
      max_events: nil,
      max_rate: nil,
      max_time_ms: 60_000
    }

    params = TraceConfigParams.from_config(config)

    assert %TraceConfigParams{
             module: "MyApp.Repo",
             function: nil,
             pids: "<0.1.0>, <0.2.0>",
             max_events: nil,
             max_rate: nil,
             max_time: 60,
             max_time_unit: :s
           } = params

    assert to_config(%{}, params) == config

    assert %TraceConfigParams{module: ":lists"} =
             TraceConfigParams.from_config(%{config | module: "lists"})
  end

  test "prefills a time that is not whole seconds in milliseconds, and gives it back" do
    config = %{to_config(%{"module" => "Date"}) | max_time_ms: 1_500}
    params = TraceConfigParams.from_config(config)

    assert %TraceConfigParams{max_time: 1_500, max_time_unit: :ms} = params
    assert to_config(%{}, params) == config
  end

  test "keeps a cleared limit empty instead of the new session's default" do
    attrs = %{"module" => "Date", "max_events" => "5", "max_rate" => "", "max_time" => ""}

    assert %Config{max_events: 5, max_rate: nil, max_time_ms: nil} = to_config(attrs)
  end

  test "puts a time over the cap on the time field, in its unit" do
    assert %{max_time: ["must be less than or equal to 3600"]} =
             errors(%{"max_time" => "7200", "max_time_unit" => "s"})

    assert %{max_time: ["must be less than or equal to 3600000"]} =
             errors(%{"max_time" => "7200000", "max_time_unit" => "ms"})
  end

  test "drops the typed pids when another process set is picked" do
    attrs = %{"module" => "Date", "processes" => "all", "pids" => "<0.1.0>"}

    assert %Config{processes: :all, pids: []} = to_config(attrs)
  end

  test "starts the match spec in the term syntax and keeps no syntax without a match spec" do
    assert %TraceConfigParams{match_spec_source: nil, match_spec_syntax: syntax} =
             TraceConfigParams.from_config(nil)

    assert syntax == TermSyntax.current()

    assert %Config{match_spec_source: nil, match_spec_syntax: nil, match_spec: nil} =
             to_config(%{"module" => "Date", "match_spec_syntax" => "erlang"})

    assert %Config{match_spec_syntax: :erlang, match_spec: [{[:"$1"], [], [:"$1"]}]} =
             to_config(%{
               "module" => "Date",
               "match_spec_enabled" => "true",
               "match_spec_source" => "fun([A]) -> A end",
               "match_spec_syntax" => "erlang"
             })
  end

  test "keeps a match spec that is turned off and prefills it for the next edit" do
    config =
      to_config(%{
        "module" => "Date",
        "match_spec_enabled" => "false",
        "match_spec_source" => "fun([A]) -> A end",
        "match_spec_syntax" => "erlang"
      })

    assert %Config{match_spec_enabled: false, match_spec: nil} = config

    assert %TraceConfigParams{
             match_spec_enabled: false,
             match_spec_source: "fun([A]) -> A end",
             match_spec_syntax: :erlang
           } = TraceConfigParams.from_config(config)
  end

  test "tells when the match spec sets Return values, whatever the input says" do
    params = fn attrs ->
      nil
      |> TraceConfigParams.from_config()
      |> TraceConfigParams.changeset(Map.put(attrs, "match_spec_syntax", "elixir"))
      |> Ecto.Changeset.apply_changes()
    end

    on = %{"match_spec_enabled" => "true", "match_spec_source" => "fn _ -> return_trace() end"}

    assert TraceConfigParams.match_spec_return_trace?(params.(on))

    assert TraceConfigParams.match_spec_return_trace?(
             params.(Map.put(on, "return_trace", "true"))
           )

    assert %Config{return_trace: true} = TraceConfigParams.to_config(params.(on))

    refute TraceConfigParams.match_spec_return_trace?(
             params.(%{on | "match_spec_enabled" => "false"})
           )

    refute TraceConfigParams.match_spec_return_trace?(
             params.(%{
               "match_spec_enabled" => "true",
               "match_spec_source" => "fn _ -> true end",
               "return_trace" => "true"
             })
           )
  end

  test "puts a match spec error on the match spec field" do
    assert %{match_spec_source: ["this is Elixir syntax, switch to Elixir"]} =
             errors(%{
               "match_spec_enabled" => "true",
               "match_spec_source" => "fn [a] -> a end",
               "match_spec_syntax" => "erlang"
             })
  end

  test "refuses a module that is neither an Elixir nor an Erlang name" do
    assert %{module: ["must look like MyApp.Repo or :lists"]} = errors(%{"module" => "my app"})
  end

  test "turns the form into a config, from milliseconds, a pid list and an Elixir module" do
    attrs = %{
      "module" => "MyApp.Repo",
      "function" => "",
      "arity" => "",
      "processes" => "pids",
      "pids" => "<0.1.0>, <0.2.0>\n<0.3.0>",
      "max_time" => "250",
      "max_time_unit" => "ms"
    }

    assert %Config{
             module: "Elixir.MyApp.Repo",
             function: "_",
             arity: nil,
             processes: :pids,
             pids: ["<0.1.0>", "<0.2.0>", "<0.3.0>"],
             capture: :arity,
             scope: :global,
             return_trace: false,
             budget: 5_000,
             max_events: 10_000,
             max_rate: 1_000,
             max_time_ms: 250
           } = to_config(attrs)
  end
end
