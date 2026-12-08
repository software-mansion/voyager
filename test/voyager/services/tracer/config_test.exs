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
    elixir = match_spec("fn [a] when a > 1 -> :ok end", nil)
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

  test "refuses a long comment-only match spec, even turned off, without raising" do
    for source <- [
          String.duplicate("#", 5000) <> "x",
          "#" <> String.duplicate(" ", 20_000) <> "x"
        ],
        enabled <- [true, false] do
      assert %{match_spec_source: ["longer than 4096 bytes"]} =
               errors(source |> match_spec(:elixir) |> Map.put(:match_spec_enabled, enabled))
    end
  end

  test "refuses a match spec whose clause heads all miss the arity" do
    assert %{match_spec_source: ["no clause matches arity 1"]} =
             errors(match_spec("fn [a, _] -> a end", :elixir))

    assert %{match_spec_source: ["no clause matches arity 1"]} =
             errors(match_spec("fn [a, b | _] -> a end", :elixir))

    assert %{match_spec_source: ["no clause matches arity 1"]} =
             errors(match_spec("fn [] -> true end", :elixir))

    assert {:ok, _config} = apply_attrs(match_spec("fn [a] -> a\n[a, _] -> a end", :elixir))
    assert {:ok, _config} = apply_attrs(match_spec("fn [a | _] -> a end", :elixir))
    assert {:ok, _config} = apply_attrs(match_spec("fun([A | _]) -> A end", :erlang))
    assert {:ok, _config} = apply_attrs(match_spec("fn args -> args end", :elixir))
  end

  test "a clause that asks for returns traces them alone, whatever Return values says" do
    for {source, syntax, action} <- [
          {"fn [a] when a > 10 -> return_trace() end", :elixir, :return_trace},
          {"fn [a] when a > 10 -> :return_trace end", :elixir, :return_trace},
          {"fun([A]) when A > 10 -> exception_trace() end", :erlang, :exception_trace},
          {"fun([A]) when A > 10 -> exception_trace end", :erlang, :exception_trace}
        ],
        return_trace <- [false, true] do
      attrs = source |> match_spec(syntax) |> Map.put(:return_trace, return_trace)

      assert {:ok, %Config{return_trace: true} = config} = apply_attrs(attrs)
      assert config.match_spec == [{[:"$1"], [{:>, :"$1", 10}], [{action}]}]
      assert Config.match_spec_return_trace?(config)
      refute Config.chosen_return_trace?(config)

      assert {%{return_trace: false, match_spec: [{_head, _guards, [{encoded}]}]}, _limits} =
               Config.to_agent(config, [self()])

      assert encoded == {:"$voyager_atom", Atom.to_string(action)}
    end

    assert {:ok, %Config{return_trace: true, match_spec: spec}} =
             apply_attrs(match_spec("fn [a] -> message(a)\n_ -> return_trace() end", :elixir))

    assert spec == [{[:"$1"], [], [message: :"$1"]}, {:_, [], [{:return_trace}]}]

    assert {:ok, %Config{return_trace: true}} =
             apply_attrs(match_spec("fn _ -> return_trace()\nreturn_trace() end", :elixir))
  end

  test "Return values traces every clause of a match spec that asks for no returns" do
    attrs = "fn [a] -> a end" |> match_spec(:elixir) |> Map.put(:return_trace, true)

    assert {:ok, %Config{return_trace: true} = config} = apply_attrs(attrs)
    refute Config.match_spec_return_trace?(config)
    assert Config.chosen_return_trace?(config)
    assert {%{return_trace: true}, _limits} = Config.to_agent(config, [self()])

    off =
      "fn [a] -> return_trace() end" |> match_spec(:elixir) |> Map.put(:match_spec_enabled, false)

    assert {:ok, %Config{return_trace: false, match_spec: nil} = config} = apply_attrs(off)
    refute Config.match_spec_return_trace?(config)
  end

  test "refuses message in a clause that traces returns, and actions the agent refuses" do
    assert {:ok, %Config{return_trace: false}} =
             apply_attrs(match_spec("fn [a] -> message(:return_trace) end", :elixir))

    for attrs <- [
          "fn [a] -> message(false) end" |> match_spec(:elixir) |> Map.put(:return_trace, true),
          match_spec("fn [a] -> message(false)\nreturn_trace() end", :elixir),
          match_spec("fn [a] -> a\n_ -> message(false)\nexception_trace() end", :elixir)
        ] do
      assert %{match_spec_source: ["message is not allowed in a clause that traces returns"]} =
               errors(attrs)
    end

    assert %{match_spec_source: ["the return_trace action is not allowed"]} =
             errors(match_spec("fn [a] -> message(return_trace()) end", :elixir))

    assert %{match_spec_source: ["the display action is not allowed"]} =
             errors(match_spec("fn [a] -> display(a) end", :elixir))

    assert %{
             match_spec_source: ["`andalso` is only allowed in a guard, not in a match spec body"]
           } =
             errors(match_spec("fun([A]) -> message(A andalso true) end", :erlang))

    clauses = "fn " <> Enum.map_join(1..11, "\n", fn _ -> "[a] -> a" end) <> " end"

    assert %{match_spec_source: ["expected at most 10 clauses"]} =
             errors(match_spec(clauses, :elixir))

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
             " \n " |> match_spec(:erlang) |> Map.put(:match_spec_enabled, false) |> apply_attrs()

    assert %{match_spec_syntax: ["can't be blank"]} = errors(match_spec("fn [a] -> a end", nil))

    assert %{match_spec_enabled: ["can't be blank"]} =
             errors(Map.put(@valid, :match_spec_enabled, nil))
  end

  test "a match spec turned off keeps its text and reaches neither the checks nor the agent" do
    source = "fn [a, _] -> display(a) end"
    off = source |> match_spec(:elixir) |> Map.put(:match_spec_enabled, false)

    assert {:ok,
            %Config{
              match_spec_enabled: false,
              match_spec_source: ^source,
              match_spec_syntax: :elixir,
              match_spec: nil
            } = config} = apply_attrs(off)

    assert {%{match_spec: :undefined}, _limits} = Config.to_agent(config, [self()])

    {:ok, on} = apply_attrs(match_spec("fn [a] -> a end", :elixir))
    assert on.match_spec != nil

    assert %Config{match_spec: nil, match_spec_source: "fn [a] -> a end"} =
             on
             |> Config.changeset(%{match_spec_enabled: false})
             |> Ecto.Changeset.apply_changes()

    assert %{match_spec_source: ["can't be blank"]} = errors(match_spec(nil, :elixir))
  end

  test "to_stored/1 keeps the parsed match spec through from_stored/1" do
    {:ok, config} =
      apply_attrs(match_spec(~s(fn [a] when a == "zażółć \\"q\\"" ->\n  :ok end), :elixir))

    assert config
           |> Config.to_stored()
           |> JSON.encode!()
           |> JSON.decode!()
           |> Config.from_stored() == config

    assert Config.from_stored(%{"module" => "Elixir.Date", "match_spec" => "!"}) == nil
    assert Config.from_stored(%{"module" => "Elixir.Date", "match_spec" => 5}) == nil
  end

  defp match_spec(source, syntax),
    do:
      Map.merge(@valid, %{
        match_spec_enabled: true,
        match_spec_source: source,
        match_spec_syntax: syntax
      })

  defp apply_attrs(attrs),
    do: attrs |> Config.changeset() |> Ecto.Changeset.apply_action(:validate)

  defp errors(attrs), do: attrs |> Config.changeset() |> errors_on()
end
