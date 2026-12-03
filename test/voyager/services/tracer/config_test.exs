defmodule Voyager.Services.Tracer.ConfigTest do
  use ExUnit.Case, async: true

  import Voyager.DataCase, only: [errors_on: 1]

  alias Voyager.Services.Tracer.Config

  @valid %{
    module: "Elixir.Date",
    function: "leap_year?",
    arity: 1,
    pids: ["<0.1.0>"],
    max_events: 10
  }

  test "builds the agent's spec and limits" do
    assert {:ok, config} = apply_attrs(@valid)

    assert {%{
              module: "Elixir.Date",
              function: "leap_year?",
              arity: 1,
              processes: [pid],
              capture: :arity,
              scope: :global,
              return_trace: false,
              match_spec: :undefined
            }, %{budget: 5_000, max_events: 10} = limits} = Config.to_agent(config, [self()])

    assert pid == self()
    refute Map.has_key?(limits, :max_rate)
  end

  test "turns empty function and arity into agent wildcards" do
    assert {:ok, config} = apply_attrs(%{@valid | function: "_", arity: nil})
    assert {%{function: :_, arity: :_}, _limits} = Config.to_agent(config, [self()])
  end

  test "requires an empty arity with a wildcard function" do
    assert %{arity: [_]} = errors(%{@valid | function: "_"})
  end

  test "requires at least one limit" do
    assert %{max_events: [_]} = errors(Map.delete(@valid, :max_events))
  end

  test "caps the time limit and the budget" do
    assert %{max_time_ms: [_], budget: [_]} =
             errors(Map.merge(@valid, %{max_time_ms: 3_600_001, budget: 100_001}))
  end

  test "requires valid pids when tracing selected processes" do
    assert %{pids: [_]} = errors(%{@valid | pids: []})
    assert %{pids: [_]} = errors(%{@valid | pids: ["not a pid"]})
    assert %{pids: [_]} = errors(%{@valid | pids: nil})
    assert %{pids: [_]} = errors(%{@valid | pids: [nil]})

    assert {:ok, _config} =
             apply_attrs(Map.merge(@valid, %{pids: [], processes: :all}))
  end

  test "refuses a hot module on all processes but not on selected pids" do
    assert %{module: [_]} = errors(Map.merge(@valid, %{module: "lists", processes: "new"}))
    assert %{module: [_]} = errors(Map.merge(@valid, %{module: "prim_file", processes: "all"}))
    assert {:ok, _config} = apply_attrs(%{@valid | module: "lists"})
  end

  test "always refuses the trace and agent modules" do
    assert %{module: [_]} = errors(%{@valid | module: "trace"})
    assert %{module: [_]} = errors(%{@valid | module: Atom.to_string(Voyager.Agent.module())})
  end

  test "from_stored/1 loads a stored config map and returns nil on incompatible data" do
    assert %Config{module: "Elixir.Date", processes: :all} =
             Config.from_stored(%{"module" => "Elixir.Date", "processes" => "all"})

    assert Config.from_stored(nil) == nil
    assert Config.from_stored(%{"processes" => "everything"}) == nil
    assert Config.from_stored(%{"arity" => "x"}) == nil
  end

  test "parses a match spec fn in the chosen syntax and sends it encoded" do
    elixir = Map.merge(@valid, %{match_spec_source: "fn [a] when a > 1 -> :ok end"})
    erlang = %{elixir | match_spec_source: "fun([A]) when A > 1 -> ok end"}

    for {attrs, syntax} <- [{elixir, :elixir}, {erlang, :erlang}] do
      assert {:ok, config} = apply_attrs(Map.put(attrs, :match_spec_syntax, syntax))
      assert config.match_spec == [{[:"$1"], [{:>, :"$1", 1}], [:ok]}]

      assert {%{match_spec: [{[:"$1"], _guards, [{:"$voyager_atom", "ok"}]}]}, _limits} =
               Config.to_agent(config, [self()])
    end
  end

  test "names the other syntax when the fn is written in it" do
    assert %{match_spec_source: ["this is Erlang syntax, switch to Erlang"]} =
             errors(match_spec("fun([A]) -> A end", :elixir))

    assert %{match_spec_source: ["this is Elixir syntax, switch to Elixir"]} =
             errors(match_spec("fn [a] -> a end", :erlang))

    assert %{match_spec_source: ["this is Erlang syntax, switch to Erlang"]} =
             errors(match_spec("% note\nfun([A] -> A end", :elixir))

    assert %{match_spec_source: ["expected one fn ... end"]} =
             errors(match_spec("[{'_', [], []}]", :elixir))
  end

  test "refuses a match spec whose clause heads all miss the arity" do
    assert %{match_spec_source: ["no clause matches arity 1"]} =
             errors(match_spec("fn [a, _] -> a end", :elixir))

    assert {:ok, _config} = apply_attrs(match_spec("fn [a] -> a\n[a, _] -> a end", :elixir))
    assert {:ok, _config} = apply_attrs(match_spec("fun([A | _]) -> A end", :erlang))
    assert {:ok, _config} = apply_attrs(match_spec("fn args -> args end", :elixir))
  end

  test "points refused trace actions at the Return values option" do
    assert %{match_spec_source: ["turn on Return values instead of return_trace"]} =
             errors(match_spec("fn [a] -> return_trace() end", :elixir))

    assert %{match_spec_source: ["turn on Return values instead of return_trace"]} =
             errors(match_spec("fn [a] when a > 10 -> :return_trace end", :elixir))

    assert %{match_spec_source: ["turn on Return values instead of exception_trace"]} =
             errors(match_spec("fun([A]) -> exception_trace end", :erlang))

    assert {:ok, _config} =
             apply_attrs(match_spec("fn [a] -> message(:return_trace) end", :elixir))

    assert {:ok, _config} = apply_attrs(match_spec("fn [a] -> message(false) end", :elixir))

    assert %{match_spec_source: ["remove return_trace, Return values already traces returns"]} =
             "fn [a] -> return_trace() end"
             |> match_spec(:elixir)
             |> Map.put(:return_trace, true)
             |> errors()

    assert %{match_spec_source: ["message is not allowed while Return values is on"]} =
             "fn [a] -> message(false) end"
             |> match_spec(:elixir)
             |> Map.put(:return_trace, true)
             |> errors()

    assert %{match_spec_source: ["the display action is not allowed"]} =
             errors(match_spec("fn [a] -> display(a) end", :elixir))

    assert %{return_trace: ["can't be blank"]} =
             "fn [a] -> message(false) end"
             |> match_spec(:elixir)
             |> Map.put(:return_trace, nil)
             |> errors()
  end

  test "a match spec keeps the chosen capture" do
    assert {:ok, %Config{capture: :args, match_spec: [{_head, _guards, [message: :"$1"]}]}} =
             "fn [%{data: data}] when is_list(data) -> message(data) end"
             |> match_spec(:elixir)
             |> Map.put(:capture, :args)
             |> apply_attrs()
  end

  test "a blank match spec clears the parsed spec and the syntax" do
    assert {:ok, %Config{match_spec_source: nil, match_spec_syntax: nil, match_spec: nil}} =
             apply_attrs(match_spec(" \n ", :erlang))

    assert %{match_spec_syntax: ["can't be blank"]} = errors(match_spec("fn [a] -> a end", nil))
  end

  test "to_stored/1 keeps the parsed match spec through from_stored/1" do
    {:ok, config} = apply_attrs(match_spec("fn [a] when a > 1 -> :ok end", :elixir))

    assert config
           |> Config.to_stored()
           |> JSON.encode!()
           |> JSON.decode!()
           |> Config.from_stored() == config

    assert Config.from_stored(%{"module" => "Elixir.Date", "match_spec" => "!"}) == nil
    assert Config.from_stored(%{"module" => "Elixir.Date", "match_spec" => 5}) == nil
  end

  defp match_spec(source, syntax),
    do: Map.merge(@valid, %{match_spec_source: source, match_spec_syntax: syntax})

  defp apply_attrs(attrs),
    do: attrs |> Config.changeset() |> Ecto.Changeset.apply_action(:validate)

  defp errors(attrs), do: attrs |> Config.changeset() |> errors_on()
end
