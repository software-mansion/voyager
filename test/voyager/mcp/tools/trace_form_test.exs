defmodule Voyager.MCP.Tools.TraceFormTest do
  use ExUnit.Case, async: true

  import Voyager.TraceToolCase, only: [match_spec_attrs: 1]

  alias Voyager.MCP.Tools.TraceForm
  alias Voyager.Services.Tracer.Config

  test "an unchanged form keeps the config, including what the form cannot show" do
    for attrs <- [
          %{processes: :existing, budget: 20_000, max_time_ms: 2_500, max_events: 50_000},
          %{
            processes: :pids,
            pids: ["<0.1.0>", "<0.2.0>"],
            capture: :args,
            scope: :local,
            return_trace: true,
            max_events: 10,
            max_rate: 5
          },
          %{processes: :new, function: "_", arity: nil, max_time_ms: 60_000},
          %{module: "calendar", function: "is_leap_year", max_events: 1},
          %{
            match_spec_enabled: true,
            match_spec_source: "fun([Y]) -> return_trace() end",
            match_spec_syntax: :erlang,
            max_events: 1
          },
          %{
            match_spec_enabled: true,
            match_spec_source: "  # é \"quoted\"\nfn [y] when y > 1 -> message({y, \"ż\"}) end\n",
            match_spec_syntax: :elixir,
            max_events: 1
          },
          %{
            match_spec_enabled: true,
            match_spec_source: ";fn [y] -> true end",
            match_spec_syntax: :elixir,
            max_events: 1
          },
          %{
            match_spec_enabled: false,
            match_spec_source: "(fun([Y]) -> message(Y) end)",
            match_spec_syntax: :erlang,
            max_events: 1
          }
        ] do
      current = config(attrs)

      assert {:ok, accepted} =
               current |> TraceForm.defaults() |> TraceForm.config_attrs(current)

      assert apply_attrs(accepted) == current
    end
  end

  test "a filled match spec field turns it on, in the syntax its keyword names" do
    for {source, syntax} <- [
          {"fn [y] when y > 2000 -> message(y) end", :elixir},
          {"fun([Y]) when Y > 2000 -> return_trace(); (_) -> true end", :erlang}
        ] do
      content = %{"function" => "Date.leap_year?/1", "max_events" => 1, "match_spec" => source}

      assert {:ok, attrs} = TraceForm.config_attrs(content)

      assert %Config{
               match_spec_enabled: true,
               match_spec_source: ^source,
               match_spec_syntax: ^syntax,
               match_spec: [_clause | _rest]
             } = apply_attrs(attrs)
    end
  end

  test "an emptied match spec field turns it off and keeps its text" do
    current = config(match_spec_attrs("fn [y] -> message(y) end"))

    for emptied <- ["", " \n", nil] do
      content = %{TraceForm.defaults(current) | "match_spec" => emptied}

      assert {:ok, attrs} = TraceForm.config_attrs(content, current)

      assert %Config{
               match_spec_enabled: false,
               match_spec_source: "fn [y] -> message(y) end",
               match_spec_syntax: :elixir,
               match_spec: nil
             } = apply_attrs(attrs)
    end
  end

  test "checks the match spec against a changed function or return values, naming its field" do
    current = config(match_spec_attrs("fn [y] -> message(y) end"))
    defaults = TraceForm.defaults(current)

    for {changed, error} <- [
          {%{defaults | "function" => "Date.leap_year?/2"},
           "match_spec no clause matches arity 2"},
          {%{defaults | "return_trace" => true},
           "match_spec message is not allowed in a clause that traces returns"},
          {%{defaults | "match_spec" => ~s|fn [y] -> Foo.bar("%{zz_no_such_atom}") end|},
           ~s|match_spec `Foo.bar("%{zz_no_such_atom}")` is not supported|}
        ] do
      assert {:error, %Ecto.Changeset{} = changeset} = TraceForm.config_attrs(changed, current)
      assert TraceForm.format_errors(changeset) == error
    end
  end

  test "refuses return values while a match spec clause asks for returns itself" do
    current = config(match_spec_attrs("fn [y] when y > 1 -> return_trace(); _ -> true end"))
    defaults = TraceForm.defaults(current)

    assert {:ok, _attrs} = TraceForm.config_attrs(defaults, current)

    assert {:error, "`return_trace` must be off" <> _} =
             TraceForm.config_attrs(%{defaults | "return_trace" => true}, current)
  end

  test "refuses a match spec that is not a function" do
    for match_spec <- ["[{'_', [], []}]", "true", "function() end", 5] do
      content = %{"function" => "Date", "max_events" => 1, "match_spec" => match_spec}

      assert {:error, message} = TraceForm.config_attrs(content)
      assert message =~ "`match_spec` must be"
    end
  end

  test "the form has an optional match spec field, prefilled and capped at the parser's limit" do
    field = TraceForm.schema(%{"match_spec" => "fn [y] -> true end"})["properties"]["match_spec"]

    assert %{"type" => "string", "default" => "fn [y] -> true end", "maxLength" => 4096} = field
    assert field["description"] =~ "sent to the AI"

    schema = TraceForm.schema(%{})
    refute Map.has_key?(schema["properties"]["match_spec"], "default")
    assert schema["required"] == ["function"]
  end

  test "checks a proposed match spec's syntax before the form shows it" do
    for match_spec <- [
          nil,
          "",
          "fn [y] when y > 1 -> return_trace() end",
          "fun(_) -> true end",
          "(fn [y] -> y end) "
        ] do
      assert TraceForm.check_match_spec(match_spec) == :ok
    end

    for {match_spec, error} <- [
          {"[{'_', [], []}]", "`match_spec` must be"},
          {"fn [y] ->", "`match_spec` missing terminator: end"},
          {"fun([Y]) -> lists:reverse(Y) end", "`match_spec` fun containing the remote function"}
        ] do
      assert {:error, message} = TraceForm.check_match_spec(match_spec)
      assert message =~ error
    end
  end

  test "checks a prefilled match spec as the answer would be, leaving the other fields to the user" do
    defaults = %{"function" => "Date.leap_year?/1", "match_spec" => "fn [y] -> y end"}

    assert TraceForm.check_prefill(defaults) == :ok
    assert TraceForm.check_prefill(%{defaults | "function" => nil}) == :ok
    assert TraceForm.check_prefill(Map.put(defaults, "max_events", 0)) == :ok

    for {prefill, error} <- [
          {%{"match_spec" => "fn [a, b] -> true end"}, "match_spec no clause matches arity 1"},
          {%{"match_spec" => "fn [y] -> message(y) end", "return_trace" => true},
           "match_spec message is not allowed in a clause that traces returns"},
          {%{"match_spec" => "fn [y] -> return_trace() end", "return_trace" => true},
           "`return_trace` must be off"}
        ] do
      assert {:error, message} = TraceForm.check_prefill(Map.merge(defaults, prefill))
      assert message =~ error
    end
  end

  test "keeps a multi-line match spec whose line breaks a single-line input joined or dropped" do
    for stored <- [
          "# late years\nfn [y] when y > 2000 ->\n  true\nend",
          "# c\r\nfn [y] -> true end"
        ],
        separator <- [" ", "", "\n", "\r\n"] do
      current = config(match_spec_attrs(stored))
      answered = String.replace(stored, ~r/\r?\n/, separator)
      answer = %{TraceForm.defaults(current) | "match_spec" => answered}

      assert {:ok, %{"match_spec_source" => ^stored}} = TraceForm.config_attrs(answer, current)
    end
  end

  test "applies a changed time limit and a cleared process list" do
    current = config(%{processes: :existing, max_time_ms: 2_500})
    changed = %{TraceForm.defaults(current) | "max_time_ms" => 5_000}
    assert {:ok, %{"max_time_ms" => 5_000}} = TraceForm.config_attrs(changed, current)

    current = config(%{processes: :pids, pids: ["<0.1.0>"]})
    cleared = %{TraceForm.defaults(current) | "pids" => ""}
    assert {:ok, %{"processes" => "all"}} = TraceForm.config_attrs(cleared, current)
  end

  test "refuses an answer that is not an object, or pids that are not a list of them" do
    for content <- [
          5,
          %{"function" => "Date", "pids" => ["<0.1.0>"]},
          %{"function" => "Date", "pids" => " , "},
          %{"function" => "Date", "pids" => 1}
        ] do
      assert {:error, message} = TraceForm.config_attrs(content)
      assert message =~ ~r/object|`pids`/
    end

    assert {:ok, %{"processes" => "pids", "pids" => ["<0.1.0>"]}} =
             TraceForm.config_attrs(%{
               "function" => "Date",
               "pids" => "<0.1.0>,",
               "max_events" => 1
             })
  end

  defp config(attrs) do
    %{
      module: "Elixir.Date",
      function: "leap_year?",
      arity: 1,
      processes: :all,
      max_time_ms: 5_000
    }
    |> Map.merge(attrs)
    |> apply_attrs()
  end

  defp apply_attrs(attrs) do
    {:ok, config} = attrs |> Config.changeset() |> Ecto.Changeset.apply_action(:validate)
    config
  end
end
