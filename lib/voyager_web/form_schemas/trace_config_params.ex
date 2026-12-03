defmodule VoyagerWeb.FormSchemas.TraceConfigParams do
  @moduledoc """
  The session parameters form: time in seconds or milliseconds and pids as one text. It holds
  no tracing rules of its own; `Voyager.Services.Tracer.Config` validates, and its errors land
  on the form's fields.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Voyager.Services.TermSyntax
  alias Voyager.Services.Tracer.Config

  @primary_key false
  embedded_schema do
    field :module, :string
    field :function, :string
    field :arity, :integer
    field :processes, Ecto.Enum, values: Ecto.Enum.values(Config, :processes)
    field :pids, :string
    field :capture, Ecto.Enum, values: Ecto.Enum.values(Config, :capture)
    field :scope, Ecto.Enum, values: Ecto.Enum.values(Config, :scope)
    field :return_trace, :boolean
    field :budget, :integer
    field :max_events, :integer
    field :max_rate, :integer
    field :max_time, :integer
    field :max_time_unit, Ecto.Enum, values: [:s, :ms]
    field :match_spec_enabled, :boolean
    field :match_spec_source, :string
    field :match_spec_syntax, Ecto.Enum, values: Ecto.Enum.values(Config, :match_spec_syntax)
  end

  @type t :: %__MODULE__{}

  @doc "The form for `config`, or a new session's defaults for `nil`."
  @spec from_config(Config.t() | nil) :: t()
  # No schema defaults: `cast/4` turns a cleared input into the field's default.
  def from_config(nil),
    do:
      from_config(%Config{
        processes: :all,
        max_events: 10_000,
        max_rate: 1_000,
        max_time_ms: 300_000
      })

  def from_config(%Config{} = config) do
    {max_time, max_time_unit} = form_time(config.max_time_ms)

    %__MODULE__{
      module: typed_module(config.module),
      function: if(config.function != "_", do: typed_function(config.function)),
      arity: config.arity,
      processes: config.processes,
      pids: Enum.join(config.pids, ", "),
      capture: config.capture,
      scope: config.scope,
      return_trace: config.return_trace,
      budget: config.budget,
      max_events: config.max_events,
      max_rate: config.max_rate,
      max_time: max_time,
      max_time_unit: max_time_unit,
      match_spec_enabled: config.match_spec_enabled,
      match_spec_source: config.match_spec_source,
      match_spec_syntax: config.match_spec_syntax || TermSyntax.current()
    }
  end

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(%__MODULE__{} = params, attrs) do
    params
    |> cast(attrs, __schema__(:fields))
    |> validate_change(:module, fn :module, module ->
      if Config.module_name(module),
        do: [],
        else: [module: "must look like #{module_examples()}"]
    end)
    |> validate_config()
  end

  @doc """
  A module's full name (`Elixir.MyApp.Repo`, `lists`) as it is typed in the form: `MyApp.Repo`
  and `:lists` in Elixir syntax, `'Elixir.MyApp.Repo'` and `lists` in Erlang syntax. A name
  the syntax cannot write bare (`my-module`) is a quoted atom.
  """
  @spec typed_module(String.t() | nil) :: String.t() | nil
  def typed_module(nil), do: nil

  def typed_module(name) do
    case {TermSyntax.current(), name} do
      {:erlang, name} -> erlang_atom(name)
      {:elixir, "Elixir." <> elixir} -> elixir_module(elixir, name)
      {:elixir, erlang} -> elixir_module(":" <> erlang, name)
    end
  end

  defp elixir_module(bare, name),
    do: if(Config.module_name(bare) == name, do: bare, else: elixir_atom(name))

  @doc "A function's name as it is typed in the form: a quoted atom when it would not read back bare."
  @spec typed_function(String.t()) :: String.t()
  def typed_function(name) do
    cond do
      TermSyntax.current() == :erlang -> erlang_atom(name)
      name =~ ~r/\A[[:graph:]]+\z/u and Config.function_name(name) == name -> name
      true -> elixir_atom(name)
    end
  end

  @doc "An Elixir and an Erlang module as `typed_module/1` writes them, for a hint."
  @spec module_examples() :: String.t()
  def module_examples, do: "#{typed_module("Elixir.MyApp.Repo")} or #{typed_module("lists")}"

  @doc "The pids in the form's `pids` text, or in what a tampered param sent in its place."
  @spec split_pids(term()) :: [String.t()]
  def split_pids(pids) when is_binary(pids), do: String.split(pids, ~r/[\s,]+/, trim: true)
  def split_pids(_not_text), do: []

  @doc """
  The `pids` text with `change` applied to its pids. A process is kept once, whether its pid
  is written as the node prints it (`<0.98.0>`) or as this node does (`<1234.98.0>`).
  """
  @spec update_pids(term(), ([String.t()] -> [String.t()])) :: String.t()
  def update_pids(pids, change) do
    pids
    |> split_pids()
    |> change.()
    |> Enum.uniq_by(&Voyager.Pid.format(&1, :local))
    |> Enum.join(", ")
  end

  @doc "The config a valid form describes."
  @spec to_config(t()) :: Config.t()
  def to_config(%__MODULE__{} = params) do
    params
    |> config_attrs()
    |> Config.changeset()
    |> apply_changes()
  end

  @doc "Whether clauses of the match spec ask for returns, so the Return values input decides nothing."
  @spec match_spec_return_trace?(t()) :: boolean()
  def match_spec_return_trace?(%__MODULE__{} = params),
    do: params |> to_config() |> Config.match_spec_return_trace?()

  defp validate_config(changeset) do
    config = changeset |> apply_changes() |> config_attrs() |> Config.changeset()
    Enum.reduce(config.errors, changeset, &copy_error/2)
  end

  # A field that already failed to cast or parse would get a second, misleading error.
  defp copy_error({field, error}, changeset) do
    {field, {message, opts}} = form_error(field, error, get_field(changeset, :max_time_unit))

    if Keyword.has_key?(changeset.errors, field),
      do: changeset,
      else: add_error(changeset, field, message, opts)
  end

  defp form_error(:max_time_ms, {message, opts}, unit) do
    opts =
      if opts[:number] && unit != :ms,
        do: Keyword.update!(opts, :number, &div(&1, 1_000)),
        else: opts

    {:max_time, {message, opts}}
  end

  defp form_error(field, error, _unit), do: {field, error}

  defp form_time(ms) when is_integer(ms) and rem(ms, 1_000) != 0, do: {ms, :ms}
  defp form_time(ms), do: {ms && div(ms, 1_000), :s}

  defp time_ms(time, :ms), do: time
  defp time_ms(time, _seconds), do: time && time * 1_000

  defp config_attrs(%__MODULE__{} = params) do
    %{
      module: params.module && Config.module_name(params.module),
      function: (params.function && Config.function_name(params.function)) || "_",
      arity: params.arity,
      processes: params.processes,
      pids: pids(params),
      capture: params.capture,
      scope: params.scope,
      return_trace: params.return_trace,
      budget: params.budget,
      max_events: params.max_events,
      max_rate: params.max_rate,
      max_time_ms: time_ms(params.max_time, params.max_time_unit),
      match_spec_enabled: params.match_spec_enabled,
      match_spec_source: params.match_spec_source,
      match_spec_syntax: params.match_spec_syntax
    }
  end

  # shortcut: a reserved word (`end`) stays unquoted, quote from the atom if one is ever traced.
  defp erlang_atom(name) do
    if name =~ ~r/\A[a-z][\w@]*\z/ do
      name
    else
      name |> String.to_charlist() |> :io_lib.write_string(?') |> IO.chardata_to_string()
    end
  end

  # shortcut: U+0080 to U+009F print as `\xHH`, which reads back as a byte; write `\u` if one is ever traced.
  defp elixir_atom(name), do: ":" <> inspect(name, binaries: :as_strings)

  # The hidden pids input keeps its text for another process set; the config must not.
  defp pids(%__MODULE__{processes: :pids, pids: pids}), do: split_pids(pids)

  defp pids(_params), do: []
end
