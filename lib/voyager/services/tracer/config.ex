defmodule Voyager.Services.Tracer.Config do
  @moduledoc """
  A tracing session's parameters, validated before they reach the agent so the
  UI and MCP can report errors per field. The agent still validates on start.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Voyager.MatchSpec
  alias Voyager.Services.Tracer.Refusals

  @limits [:max_events, :max_rate, :max_time_ms]
  @max_time_ms 3_600_000
  @max_budget 100_000
  @max_pids 100
  @elixir_module ~r/^(?:Elixir\.)?((?:[A-Z]\w*\.)*[A-Z]\w*)$/
  @erlang_module ~r/^:?([a-z][\w@]*)$/
  @return_actions [{:return_trace}, {:exception_trace}]

  @primary_key false
  embedded_schema do
    field :module, :string
    field :function, :string, default: "_"
    field :arity, :integer
    field :processes, Ecto.Enum, values: [:all, :existing, :new, :pids], default: :pids
    field :pids, {:array, :string}, default: []
    field :capture, Ecto.Enum, values: [:arity, :args], default: :arity
    field :scope, Ecto.Enum, values: [:local, :global], default: :global
    field :return_trace, :boolean, default: false
    field :budget, :integer, default: Voyager.Agent.default_budget()
    field :max_events, :integer
    field :max_rate, :integer
    field :max_time_ms, :integer
    field :match_spec_enabled, :boolean, default: false
    field :match_spec_source, :string
    field :match_spec_syntax, Ecto.Enum, values: [:elixir, :erlang]
    field :match_spec, Voyager.JsonTerm
  end

  @type t :: %__MODULE__{}

  @spec max_time_ms() :: pos_integer()
  def max_time_ms, do: @max_time_ms

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(config \\ %__MODULE__{}, attrs) do
    config
    |> cast(attrs, __schema__(:fields) -- [:match_spec])
    |> validate_required([
      :module,
      :function,
      :processes,
      :capture,
      :scope,
      :return_trace,
      :budget,
      :match_spec_enabled
    ])
    |> validate_length(:module, max: 255)
    |> validate_length(:function, max: 255)
    |> validate_exclusion(:module, ["_"], message: "cannot be a wildcard")
    |> validate_number(:arity, greater_than_or_equal_to: 0, less_than_or_equal_to: 255)
    |> validate_number(:budget, greater_than_or_equal_to: 0, less_than_or_equal_to: @max_budget)
    |> validate_number(:max_events, greater_than: 0)
    |> validate_number(:max_rate, greater_than: 0)
    |> validate_number(:max_time_ms, greater_than: 0, less_than_or_equal_to: @max_time_ms)
    |> validate_wildcard_arity()
    |> validate_limits()
    |> validate_pids()
    |> validate_module_allowed()
    |> put_match_spec()
  end

  @doc """
  The `module` the agent takes for a typed name: `MyApp.Repo` becomes `Elixir.MyApp.Repo` and
  `:lists` becomes `lists`. A quoted atom (`'my-module'`, `:"Elixir.MyApp.Repo"`) names the
  module as written. `nil` when it is none of these.
  """
  @spec module_name(String.t()) :: String.t() | nil
  def module_name(module) when is_binary(module) do
    module = String.trim(module)

    with nil <- quoted_atom(module) do
      case {Regex.run(@elixir_module, module, capture: :all_but_first),
            Regex.run(@erlang_module, module, capture: :all_but_first)} do
        {[elixir], _erlang} -> "Elixir." <> elixir
        {nil, [erlang]} -> erlang
        {nil, nil} -> nil
      end
    end
  end

  @doc "The `function` the agent takes for a typed name: the atom `'leap_year?'` or `:\"leap_year?\"` quotes."
  @spec function_name(String.t()) :: String.t()
  def function_name(function) when is_binary(function), do: quoted_atom(function) || function

  # Read as a string, which takes the same escapes: scanning the atom would intern typed text.
  defp quoted_atom("'" <> _rest = name) do
    with [body] <- Regex.run(~r/\A'(.*)'\z/s, name, capture: :all_but_first),
         string = Regex.replace(~r/\\.|"/s, body, &if(&1 == "\"", do: "\\\"", else: &1)),
         {:ok, [{:string, _line, chars}], _end} <-
           :erl_scan.string(String.to_charlist(~s("#{string}"))),
         name when is_binary(name) <- :unicode.characters_to_binary(chars) do
      name
    else
      _not_an_atom -> nil
    end
  end

  defp quoted_atom(":\"" <> rest) do
    case Code.string_to_quoted("\"" <> rest, existing_atoms_only: true, emit_warnings: false) do
      {:ok, name} when is_binary(name) -> name
      _not_an_atom -> nil
    end
  end

  defp quoted_atom(_bare), do: nil

  @doc "Loads a stored config map, returning `nil` when empty or incompatible with this schema."
  @spec from_stored(map() | nil) :: t() | nil
  def from_stored(data) when is_map(data) do
    Ecto.embedded_load(__MODULE__, data, :json)
  rescue
    ArgumentError -> nil
  end

  def from_stored(_data), do: nil

  @doc "The map `from_stored/1` loads back, for a JSON column."
  @spec to_stored(t()) :: map()
  def to_stored(%__MODULE__{} = config), do: Ecto.embedded_dump(config, :json)

  @doc "The match spec as typed, `nil` while it is turned off."
  @spec match_spec_source(t()) :: String.t() | nil
  def match_spec_source(%__MODULE__{match_spec_enabled: true, match_spec_source: source}),
    do: source

  def match_spec_source(%__MODULE__{}), do: nil

  @doc "The syntax a match spec's leading keyword names: `fn` is Elixir, `fun` is Erlang."
  @spec infer_match_spec_syntax(String.t()) :: :elixir | :erlang | nil
  def infer_match_spec_syntax(source) when is_binary(source) do
    case Regex.run(~r/^(?:[\s(]|[#%][^\n]*)*+(fn|fun)\b/, source, capture: :all_but_first) do
      ["fn"] -> :elixir
      ["fun"] -> :erlang
      nil -> nil
    end
  end

  @doc """
  Whether clauses of the match spec ask for returns themselves. Then only they trace returns,
  and the Return values input decides nothing.
  """
  @spec match_spec_return_trace?(t()) :: boolean()
  def match_spec_return_trace?(%__MODULE__{match_spec: spec}),
    do: Enum.any?(spec || [], fn {_head, _guards, body} -> asks_returns?(body) end)

  @doc """
  The Return values choice for every clause, which the agent takes and the forms show; `false`
  while a match spec clause asks for returns itself.
  """
  @spec chosen_return_trace?(t()) :: boolean()
  def chosen_return_trace?(%__MODULE__{} = config),
    do: config.return_trace and not match_spec_return_trace?(config)

  @doc "The `{spec, limits}` pair `trace_start` takes on the agent; `pids` are the resolved `:pids`."
  @spec to_agent(t(), [pid()]) :: {map(), map()}
  def to_agent(%__MODULE__{} = config, pids) do
    spec = %{
      module: config.module,
      function: if(config.function == "_", do: :_, else: config.function),
      arity: config.arity || :_,
      processes: if(config.processes == :pids, do: pids, else: config.processes),
      capture: config.capture,
      scope: config.scope,
      # The agent traces returns of every clause on this flag, and of a clause that asks for them.
      return_trace: chosen_return_trace?(config),
      match_spec: if(config.match_spec, do: MatchSpec.encode(config.match_spec), else: :undefined)
    }

    limits =
      config
      |> Map.take([:budget | @limits])
      |> Map.reject(fn {_key, value} -> is_nil(value) end)

    {spec, limits}
  end

  # `trace:function/4` takes '_' only in the rightmost fields.
  defp validate_wildcard_arity(changeset) do
    if get_field(changeset, :function) == "_" and get_field(changeset, :arity) != nil do
      add_error(changeset, :arity, "must be empty when the function is a wildcard")
    else
      changeset
    end
  end

  defp validate_limits(changeset) do
    if Enum.any?(@limits, &get_field(changeset, &1)) do
      changeset
    else
      add_error(changeset, :max_events, "set at least one of max events, max rate or max time")
    end
  end

  defp validate_pids(changeset) do
    pids = get_field(changeset, :pids)

    cond do
      get_field(changeset, :processes) != :pids ->
        changeset

      pids in [nil, []] ->
        add_error(changeset, :pids, "can't be blank")

      length(pids) > @max_pids ->
        add_error(changeset, :pids, "at most #{@max_pids} pids")

      not Enum.all?(pids, &pid_string?/1) ->
        add_error(changeset, :pids, "must be pids like <123.45.0>")

      true ->
        changeset
    end
  end

  defp validate_module_allowed(changeset) do
    module = get_field(changeset, :module)

    cond do
      is_nil(module) ->
        changeset

      module == Atom.to_string(Voyager.Agent.module()) or Refusals.always_refused?(module) ->
        add_error(changeset, :module, "cannot be traced")

      get_field(changeset, :processes) == :pids ->
        changeset

      Refusals.hot?(module) ->
        add_error(changeset, :module, "is too hot to trace on all processes, select pids")

      true ->
        changeset
    end
  end

  # Turned off, the text stays for the next edit and only the parsed spec, which the agent gets, goes.
  defp put_match_spec(changeset) do
    source = get_field(changeset, :match_spec_source)
    syntax = get_field(changeset, :match_spec_syntax)
    enabled? = get_field(changeset, :match_spec_enabled) == true

    cond do
      is_nil(source) and enabled? ->
        add_error(changeset, :match_spec_source, "can't be blank")

      is_nil(source) ->
        change(changeset, match_spec_syntax: nil, match_spec: nil)

      is_nil(syntax) ->
        add_error(changeset, :match_spec_syntax, "can't be blank")

      # Turned on, `MatchSpec.parse_fun/3` refuses the same length.
      not enabled? ->
        changeset
        |> put_change(:match_spec, nil)
        |> validate_length(:match_spec_source,
          max: MatchSpec.max_bytes(),
          count: :bytes,
          message: MatchSpec.format_error(:input_too_large)
        )

      true ->
        case parse_match_spec(changeset, source, syntax) do
          {:ok, spec, return_trace?} ->
            change(changeset, match_spec: spec, return_trace: return_trace?)

          {:error, message} ->
            add_error(changeset, :match_spec_source, message)
        end
    end
  end

  defp parse_match_spec(changeset, source, syntax) do
    with :ok <- check_syntax(source, syntax),
         {:ok, spec} <- MatchSpec.parse_fun(source, syntax, :trace),
         spec = Enum.map(spec, &return_actions/1),
         asked? = match_spec_return_trace?(%__MODULE__{match_spec: spec}),
         return_trace? = asked? or get_field(changeset, :return_trace) == true,
         :ok <- check_arity(spec, get_field(changeset, :arity)),
         :ok <- MatchSpec.check_clauses(spec, Refusals.max_match_spec_clauses()),
         :ok <- check_actions(spec, return_trace? and not asked?),
         :ok <- MatchSpec.check_body(spec),
         :ok <- MatchSpec.check_compiles(spec, :trace),
         :ok <- spec |> MatchSpec.encode() |> MatchSpec.check_size() do
      {:ok, spec, return_trace?}
    else
      {:error, {:refused_action, :message}} ->
        {:error, "message is not allowed in a clause that traces returns"}

      {:error, {:other_syntax, other}} ->
        name = other |> Atom.to_string() |> String.capitalize()
        {:error, "this is #{name} syntax, switch to #{name}"}

      {:error, {:arity, arity}} ->
        {:error, "no clause matches arity #{arity}"}

      {:error, reason} ->
        {:error, MatchSpec.format_error(reason)}
    end
  end

  # A bare atom in a body is a constant that traces nothing; it is read as the action it names.
  defp return_actions({head, guards, body}) do
    body =
      Enum.map(body, fn
        action when {action} in @return_actions -> {action}
        term -> term
      end)

    {head, guards, body}
  end

  defp asks_returns?(body), do: Enum.any?(body, &(&1 in @return_actions))

  # Mirrors the agent's check in trace_match_spec/3; the two must refuse the same specs.
  defp check_actions(spec, every_clause?) do
    Enum.find_value(spec, :ok, fn {head, guards, body} ->
      refused = Refusals.refused_actions(every_clause? or asks_returns?(body))
      kept = Enum.reject(body, &(&1 in @return_actions))

      with :ok <- MatchSpec.check_actions([{head, guards, kept}], refused), do: nil
    end)
  end

  # The other syntax's keyword would get a parse error about this syntax's grammar instead.
  defp check_syntax(source, syntax) do
    case infer_match_spec_syntax(source) do
      other when other in [nil, syntax] -> :ok
      other -> {:error, {:other_syntax, other}}
    end
  end

  # A list head of another length than the traced arity never matches a call.
  defp check_arity(_spec, nil), do: :ok

  defp check_arity(spec, arity) do
    if Enum.any?(spec, fn {head, _guards, _body} -> fits_arity?(head, arity) end),
      do: :ok,
      else: {:error, {:arity, arity}}
  end

  defp fits_arity?([_arg | rest], arity), do: arity > 0 and fits_arity?(rest, arity - 1)
  defp fits_arity?([], arity), do: arity == 0
  defp fits_arity?(_rest, _arity), do: true

  defp pid_string?(pid), do: is_binary(pid) and Voyager.Pid.parse(pid) != nil
end
