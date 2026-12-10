defmodule Voyager.MCP.Tools.TraceForm do
  @moduledoc false

  alias Anubis.Server.Frame
  alias Anubis.Server.Stateless
  alias Voyager.MatchSpec
  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.Config

  @function_format ~s(`function` must look like "MyApp.Repo.insert/2", "MyApp.Repo" or ":lists.map/2")
  @pids_format ~s(`pids` must be pids separated by commas, like "<0.123.0>, <0.456.0>", or empty for all processes)
  @match_spec_format "`match_spec` must be an Elixir `fn ... end` or an Erlang `fun ... end`, or empty for none"
  @return_trace_overridden "`return_trace` must be off while a `match_spec` clause asks for returns itself"

  @elixir_mfa ~r/^((?:[A-Z]\w*\.)*[A-Z]\w*)(?:\.([a-z_]\w*[?!]?))?(?:\/(\d{1,3}|_))?$/
  @erlang_mfa ~r/^:?([a-z]\w*)(?:[:.]([a-z_]\w*))?(?:\/(\d{1,3}|_))?$/

  @spec no_forms() :: String.t()
  def no_forms,
    do: "This MCP client does not support forms (elicitation), so it cannot set up a session"

  # Only stateless-era requests (MCP 2026-07-28) can carry the form within the same tool call.
  @spec forms?(Frame.t()) :: boolean()
  def forms?(%Frame{context: context}) do
    elicitation = Map.get(context.client_capabilities || %{}, "elicitation")

    Stateless.era(context.protocol_module) == :stateless and
      (elicitation == %{} or is_map(elicitation["form"]))
  end

  @doc "Tells the user the form's answer drops the unsaved `active` session, unless it is `keep_id`."
  @spec discard_warning(map() | nil, integer() | nil) :: String.t()
  def discard_warning(active, keep_id \\ nil)

  def discard_warning(%{save: false, traces: traces, id: id}, keep_id)
      when traces > 0 and id != keep_id,
      do: " It replaces the unsaved session #{id} and discards its #{traces} events."

  def discard_warning(_active, _keep_id), do: ""

  @spec check_function(String.t() | nil) :: :ok | {:error, String.t()}
  def check_function(nil), do: :ok

  def check_function(function) do
    with {:ok, _mfa} <- parse_function(function), do: :ok
  end

  @doc """
  Checks that a proposed match spec is a function that translates; the accepted form checks the
  rest. Text `current` already holds keeps its syntax, as in `config_attrs/2`.
  """
  @spec check_match_spec(String.t() | nil, Config.t()) :: :ok | {:error, String.t()}
  def check_match_spec(source, current \\ %Config{}) do
    with {:ok, %{"match_spec_enabled" => true, "match_spec_syntax" => syntax}} <-
           match_spec_attrs(source, current),
         {:ok, _spec} <- MatchSpec.parse_fun(source, syntax, :trace) do
      :ok
    else
      {:ok, _none} -> :ok
      {:error, message} when is_binary(message) -> {:error, message}
      {:error, reason} -> {:error, "`match_spec` " <> MatchSpec.format_error(reason)}
    end
  end

  @doc """
  Checks the match spec of a form prefilled with `defaults` as `config_attrs/2` checks the
  answer, so a proposal that cannot be accepted as shown is refused before the user sees it.
  The other fields are left to the user.
  """
  @spec check_prefill(map(), Config.t()) :: :ok | {:error, String.t()}
  def check_prefill(defaults, current \\ %Config{}) do
    case config_attrs(defaults, current) do
      {:error, %Ecto.Changeset{errors: errors} = changeset} ->
        case Keyword.take(errors, [:match_spec_source]) do
          [] -> :ok
          errors -> {:error, format_errors(%{changeset | errors: errors})}
        end

      {:error, @return_trace_overridden} ->
        {:error, @return_trace_overridden}

      _fillable ->
        :ok
    end
  end

  @doc """
  The form's JSON schema, prefilled with `defaults` (string keys, as the form answers).
  `save?: false` leaves out the "Save to history" toggle.
  """
  @spec schema(map(), save?: boolean()) :: map()
  def schema(defaults, opts \\ []) do
    properties = %{
      "function" =>
        property("string", defaults["function"], %{
          "title" => "Function",
          "description" => "Mod.fun/arity, Mod.fun, Mod, or :erlang_mod.fun/arity"
        }),
      "capture_args" =>
        property("boolean", defaults["capture_args"] || false, %{
          "title" => "Capture arguments",
          "description" => "Call arguments are sent to the AI"
        }),
      "return_trace" =>
        property("boolean", defaults["return_trace"], %{
          "title" => "Trace return values",
          "description" => "Return values are sent to the AI"
        }),
      "match_spec" =>
        property("string", defaults["match_spec"], %{
          "title" => "Match spec",
          "maxLength" => MatchSpec.max_bytes(),
          "description" =>
            "Optional: trace only the calls this function matches, e.g. fn [a, _] when a > 10 -> true end or fun([A, _]) when A > 10 -> true end; separate clauses with a semicolon, at most #{MatchSpec.max_bytes()} bytes. A message(...) value and the return values of a clause with return_trace() are sent to the AI"
        }),
      "max_events" =>
        limit(defaults["max_events"], "Stop after this many events (calls, returns, exceptions)"),
      "max_time_ms" =>
        defaults["max_time_ms"]
        |> limit("Stop after this many milliseconds")
        |> Map.put("maximum", Config.max_time_ms()),
      "max_rate" => limit(defaults["max_rate"], "Stop above this many events per second"),
      "pids" =>
        property("string", defaults["pids"], %{
          "title" => "Processes",
          "description" => "Comma-separated pids like <0.123.0>; empty traces all processes"
        }),
      "new_processes_only" =>
        property("boolean", defaults["new_processes_only"] || false, %{
          "title" => "New processes only",
          "description" => "With no pids, trace only processes spawned after the start"
        }),
      "scope" =>
        property("string", defaults["scope"] || "global", %{
          "title" => "Scope",
          "enum" => ["global", "local"],
          "description" =>
            "global sees calls from other modules to exported functions; local also sees calls within the module and private functions"
        })
    }

    properties =
      if Keyword.get(opts, :save?, true),
        do:
          Map.put(
            properties,
            "save",
            property("boolean", defaults["save"] || false, %{
              "title" => "Save to history",
              "description" =>
                "Keep every event in Voyager; an unsaved session keeps only its newest #{Tracer.kept_traces()} and is replaced by the next one"
            })
          ),
        else: properties

    %{"type" => "object", "properties" => properties, "required" => ["function"]}
  end

  @doc "The form defaults of `config`, so a reconfigure starts from what the session traces."
  @spec defaults(Config.t()) :: map()
  def defaults(%Config{} = config) do
    %{
      "function" => function_name(config),
      "capture_args" => config.capture == :args,
      "return_trace" => Config.chosen_return_trace?(config),
      "match_spec" => Config.match_spec_source(config),
      "max_events" => config.max_events,
      "max_time_ms" => config.max_time_ms,
      "max_rate" => config.max_rate,
      "pids" => if(config.processes == :pids, do: Enum.join(config.pids, ", ")),
      "new_processes_only" => config.processes == :new,
      "scope" => Atom.to_string(config.scope)
    }
  end

  # Written the way `parse_function/1` reads it back, so an unchanged form keeps the target.
  defp function_name(%Config{} = config) do
    module =
      case config.module do
        "Elixir." <> module -> module
        module -> ":" <> module
      end

    case {config.function, config.arity} do
      {"_", _arity} -> module
      {function, nil} -> "#{module}.#{function}"
      {function, arity} -> "#{module}.#{function}/#{arity}"
    end
  end

  @doc """
  The validated `Config` attrs of an accepted form. What the form cannot show (`budget`,
  `:existing` processes) keeps `current`'s value while its field is left as `defaults/1`
  prefilled it. An empty match spec field turns the match spec off and keeps `current`'s text.
  """
  @spec config_attrs(term(), Config.t()) ::
          {:ok, map()} | {:error, String.t() | Ecto.Changeset.t()}
  def config_attrs(content, current \\ %Config{})

  def config_attrs(content, current) when is_map(content) do
    new_only? = content["new_processes_only"] == true

    with {:ok, mfa} <- parse_function(content["function"]),
         {:ok, processes} <- processes(content["pids"], new_only?, current),
         {:ok, match_spec_attrs} <- match_spec_attrs(content["match_spec"], current) do
      attrs =
        mfa
        |> Map.merge(processes)
        |> Map.merge(match_spec_attrs)
        |> Map.merge(%{
          "budget" => current.budget,
          "capture" => if(content["capture_args"] == true, do: "args", else: "arity"),
          "return_trace" => content["return_trace"] == true,
          "scope" => content["scope"] || "global",
          "max_events" => content["max_events"],
          "max_rate" => content["max_rate"],
          "max_time_ms" => content["max_time_ms"]
        })

      changeset = Config.changeset(attrs)

      with :ok <-
             check_return_trace(attrs["return_trace"], Ecto.Changeset.apply_changes(changeset)),
           {:ok, _config} <- Ecto.Changeset.apply_action(changeset, :validate),
           do: {:ok, attrs}
    end
  end

  def config_attrs(_content, _current), do: {:error, "The form's answer is not an object"}

  @spec format_errors(Ecto.Changeset.t()) :: String.t()
  def format_errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, &interpolate/2)
    end)
    |> Enum.map_join("; ", fn {field, messages} ->
      "#{form_field(field)} #{Enum.join(messages, ", ")}"
    end)
  end

  defp interpolate({key, value}, message),
    do: String.replace(message, "%{#{key}}", fn _placeholder -> to_string(value) end)

  defp form_field(:match_spec_source), do: :match_spec
  defp form_field(field), do: field

  defp check_return_trace(chosen?, config) do
    if chosen? and Config.match_spec_return_trace?(config),
      do: {:error, @return_trace_overridden},
      else: :ok
  end

  defp match_spec_attrs(source, current) when is_binary(source) do
    source = kept_source(source, current)

    cond do
      String.trim(source) == "" ->
        match_spec_attrs(nil, current)

      syntax = Config.infer_match_spec_syntax(source) || kept_syntax(source, current) ->
        {:ok,
         %{
           "match_spec_enabled" => true,
           "match_spec_source" => source,
           "match_spec_syntax" => syntax
         }}

      true ->
        {:error, @match_spec_format}
    end
  end

  defp match_spec_attrs(nil, current) do
    {:ok,
     %{
       "match_spec_enabled" => false,
       "match_spec_source" => current.match_spec_source,
       "match_spec_syntax" => current.match_spec_syntax
     }}
  end

  defp match_spec_attrs(_source, _current), do: {:error, @match_spec_format}

  # A single-line form input joins or drops the line breaks of the text `defaults/1` prefilled.
  defp kept_source(source, %Config{match_spec_enabled: true, match_spec_source: stored})
       when is_binary(stored) do
    answered = source |> String.replace("\r\n", "\n") |> String.trim()
    joined = for separator <- ["\n", " ", ""], do: String.replace(stored, ~r/\r?\n/, separator)

    if Enum.any?(joined, &(String.trim(&1) == answered)), do: stored, else: source
  end

  defp kept_source(source, _current), do: source

  # The UI stores the syntax next to text that opens with no keyword, like `;fn [a] -> a end`.
  defp kept_syntax(source, %Config{match_spec_source: source, match_spec_syntax: syntax}),
    do: syntax

  defp kept_syntax(_source, _current), do: nil

  defp limit(default, title),
    do: property("integer", default, %{"title" => title, "minimum" => 1})

  defp property(type, nil, fields), do: Map.put(fields, "type", type)

  defp property(type, default, fields),
    do: Map.merge(fields, %{"type" => type, "default" => default})

  defp processes(text, new_only?, current) when is_binary(text) do
    pids = text |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    cond do
      pids != [] -> {:ok, %{"processes" => "pids", "pids" => pids}}
      String.trim(text) == "" -> processes(nil, new_only?, current)
      true -> {:error, @pids_format}
    end
  end

  defp processes(nil, true, _current), do: {:ok, %{"processes" => "new"}}

  defp processes(nil, false, %Config{processes: :existing}),
    do: {:ok, %{"processes" => "existing"}}

  defp processes(nil, false, _current), do: {:ok, %{"processes" => "all"}}
  defp processes(_pids, _new_only?, _current), do: {:error, @pids_format}

  defp parse_function(function) when is_binary(function) do
    function = String.trim(function)

    match =
      Regex.run(@elixir_mfa, function, capture: :all_but_first) ||
        Regex.run(@erlang_mfa, function, capture: :all_but_first)

    if match, do: {:ok, mfa_attrs(match)}, else: {:error, @function_format}
  end

  defp parse_function(_function), do: {:error, @function_format}

  # `Regex.run/3` drops unmatched trailing groups and returns "" for unmatched inner ones.
  defp mfa_attrs([module | rest]) do
    [function, arity] = Enum.take(rest ++ ["", ""], 2)

    %{
      "module" => Config.module_name(module),
      "function" => if(function == "", do: "_", else: function),
      "arity" => if(arity in ["", "_"], do: nil, else: String.to_integer(arity))
    }
  end
end
