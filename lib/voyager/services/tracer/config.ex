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
      :budget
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
      return_trace: config.return_trace,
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

  defp put_match_spec(changeset) do
    source = get_field(changeset, :match_spec_source)
    syntax = get_field(changeset, :match_spec_syntax)

    cond do
      is_nil(source) ->
        put_change(changeset, :match_spec_syntax, nil)

      is_nil(syntax) ->
        add_error(changeset, :match_spec_syntax, "can't be blank")

      true ->
        return_trace? = get_field(changeset, :return_trace) == true

        case parse_match_spec(source, syntax, return_trace?, get_field(changeset, :arity)) do
          {:ok, spec} -> put_change(changeset, :match_spec, spec)
          {:error, message} -> add_error(changeset, :match_spec_source, message)
        end
    end
  end

  defp parse_match_spec(source, syntax, return_trace?, arity) do
    with :ok <- check_syntax(source, syntax),
         {:ok, spec} <- MatchSpec.parse_fun(source, syntax, :trace),
         :ok <- check_arity(spec, arity),
         :ok <- MatchSpec.check_clauses(spec, Refusals.max_match_spec_clauses()),
         :ok <- check_action_atoms(spec),
         :ok <- MatchSpec.check_actions(spec, Refusals.refused_actions(return_trace?)),
         :ok <- MatchSpec.check_body(spec),
         :ok <- MatchSpec.check_compiles(spec, :trace),
         :ok <- spec |> MatchSpec.encode() |> MatchSpec.check_size() do
      {:ok, spec}
    else
      {:error, {:refused_action, action}} when action in [:return_trace, :exception_trace] ->
        if return_trace?,
          do: {:error, "remove #{action}, Return values already traces returns"},
          else: {:error, "turn on Return values instead of #{action}"}

      {:error, {:refused_action, :message}} when return_trace? ->
        {:error, "message is not allowed while Return values is on"}

      {:error, {:other_syntax, other}} ->
        name = other |> Atom.to_string() |> String.capitalize()
        {:error, "this is #{name} syntax, switch to #{name}"}

      {:error, {:arity, arity}} ->
        {:error, "no clause matches arity #{arity}"}

      {:error, reason} ->
        {:error, MatchSpec.format_error(reason)}
    end
  end

  # The other syntax's keyword would get a parse error about this syntax's grammar instead.
  defp check_syntax(source, syntax) do
    case {syntax, Regex.run(~r/^(?:\s|[#%][^\n]*)*(fn|fun)\b/, source, capture: :all_but_first)} do
      {:elixir, ["fun"]} -> {:error, {:other_syntax, :erlang}}
      {:erlang, ["fn"]} -> {:error, {:other_syntax, :elixir}}
      _keyword -> :ok
    end
  end

  # A bare atom in a body is a constant, so `-> :return_trace` would trace no returns.
  defp check_action_atoms(spec) do
    case Enum.find_value(spec, fn {_head, _guards, body} ->
           Enum.find(body, &(&1 in [:return_trace, :exception_trace]))
         end) do
      nil -> :ok
      action -> {:error, {:refused_action, action}}
    end
  end

  # A list head of another length than the traced arity never matches a call.
  defp check_arity(_spec, nil), do: :ok

  defp check_arity(spec, arity) do
    if Enum.any?(spec, fn {head, _guards, _body} ->
         not is_list(head) or List.improper?(head) or length(head) == arity
       end),
       do: :ok,
       else: {:error, {:arity, arity}}
  end

  defp pid_string?(pid), do: is_binary(pid) and Voyager.Pid.parse(pid) != nil
end
