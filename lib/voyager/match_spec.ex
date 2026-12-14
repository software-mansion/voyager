defmodule Voyager.MatchSpec do
  @moduledoc """
  Reads a match spec without running it (`:ms_transform` folds constant operators, nothing
  else) and checks it in steps the caller composes:

      with {:ok, spec} <- MatchSpec.parse_fun(input, :elixir, :trace),
           :ok <- MatchSpec.check_clauses(spec, Refusals.max_match_spec_clauses()),
           :ok <- MatchSpec.check_actions(spec, Refusals.refused_actions(return_trace?)),
           :ok <- MatchSpec.check_body(spec),
           :ok <- MatchSpec.check_compiles(spec, :trace),
           encoded = MatchSpec.encode(spec),
           :ok <- MatchSpec.check_size(encoded) do
        {:ok, encoded}
      end

  The checks after `check_shape/1` assume a spec that passes it, as a `parse_fun/3` result
  always does; a `parse/1` result needs `check_shape/1` first.

  What a spec may hold is OTP's to say:
  [Match Specifications in Erlang](https://www.erlang.org/doc/apps/erts/match_spec.html) for a
  term, [`ms_transform`](https://www.erlang.org/doc/apps/stdlib/ms_transform.html) for a
  function. The clause count and refused actions are the caller's to pass.

  In Erlang text `"abc"` is a list, and a binary of non-ASCII text needs its encoding,
  `<<"zażółć"/utf8>>`: without it each character is cut to one byte.

  `parse/1` and `parse_fun/3` create the atoms on this node.

  ## Limits

  A few bytes of input can ask for a lot of memory, so both parsers enforce:

    * **4096 bytes of UTF-8 input**: `{:error, :input_too_large}` above it.
    * **10 000 free atoms**: `{:error, :atom_table_full}` below it.
    * **524 288 bits per binary segment** (size × unit, the agent's 64 KiB spec cap), with a
      literal size: `{:error, {:syntax, message}}` otherwise.
    * **8 MiB and 2 seconds per parse**: `{:error, :limit_exceeded}` past either.
    * **No `!` operator** in an Erlang fun: `{:error, {:syntax, message}}`.

  Parses run one at a time on the node, so the atom and memory limits hold for the node; a
  caller waits for the parses queued before it.
  """

  alias Voyager.MatchSpec.Bounded
  alias Voyager.MatchSpec.ElixirParser
  alias Voyager.MatchSpec.ErlangParser

  @max_bytes 4_096
  @atom_tag :"$voyager_atom"
  @plain_atoms MapSet.new([:_, :"$_", :"$$", :"$*" | for(n <- 0..1_000, do: :"$#{n}")])
  @max_match_spec_bytes 65_536

  @type t :: [{term(), [term()], [term()]}]
  @type type :: :table | :trace
  @type reason ::
          :input_too_large
          | :atom_table_full
          | :limit_exceeded
          | {:syntax, String.t()}
          | {:unsupported, String.t()}
          | :invalid_shape
          | {:too_many_clauses, pos_integer()}
          | {:encoded_too_large, pos_integer()}
          | {:refused_action, atom()}
          | {:unsafe_body_op, atom()}
          | {:compile, [String.t()]}
          | {:unknown_atom, String.t()}

  @doc """
  A missing trailing `.` is added. Calls, funs, operators and variables are syntax errors.
  """
  @spec parse(String.t()) :: {:ok, term()} | {:error, reason()}
  def parse(source) when is_binary(source) do
    with :ok <- check_input(source), do: Bounded.run(fn -> ErlangParser.parse_term(source) end)
  end

  @doc """
  Turns one anonymous function written as text into a match spec, with
  [`ms_transform`](https://www.erlang.org/doc/apps/stdlib/ms_transform.html).

  An `:elixir` function is compiled to its Erlang form without being evaluated, then translated
  like an Erlang one. Calls outside `Kernel` are Erlang BIFs and trace actions, with Erlang
  argument order: `map_get(:key, map)`, `element(1, tuple)`, `return_trace()`. `map.key` works
  only in a guard; in a body write `map_get(:key, map)`. The only macros are `and`, `or`,
  `in`, `..`, `is_nil/1` and `is_struct/1,2`. 

  `import`, `require`, `__ENV__`, `__MODULE__`, `__DIR__`, `%Name{}` (match `%{__struct__: Name}` instead) 
  and calls to any module but `:erlang` are `{:unsupported, message}`.

  `bindings()` compiles to `'$*'`, which ERTS returns as that atom; only `'$$'` in a term is
  the list of bound variables.
  """
  @spec parse_fun(String.t(), :erlang | :elixir, type()) :: {:ok, t()} | {:error, reason()}
  def parse_fun(source, language, type)
      when is_binary(source) and language in [:erlang, :elixir] and type in [:table, :trace] do
    parser = if language == :erlang, do: ErlangParser, else: ElixirParser
    with :ok <- check_input(source), do: Bounded.run(fn -> parser.parse_fun(source, type) end)
  end

  @doc "Checks the spec is a non-empty proper list of `{head, [guard], [body]}` clauses."
  @spec check_shape(term()) :: :ok | {:error, :invalid_shape}
  def check_shape([{_head, guards, body} | rest]) when is_list(guards) and is_list(body) do
    cond do
      List.improper?(guards) or List.improper?(body) -> {:error, :invalid_shape}
      rest == [] -> :ok
      true -> check_shape(rest)
    end
  end

  def check_shape(_spec), do: {:error, :invalid_shape}

  @spec check_clauses(t(), pos_integer()) :: :ok | {:error, reason()}
  def check_clauses(spec, max) when is_integer(max) and max > 0 do
    if length(spec) <= max, do: :ok, else: {:error, {:too_many_clauses, max}}
  end

  @doc """
  Refuses actions which are in `refused` at any depth of the guards or body.
  Heads are patterns, never actions, so they are not walked. Any tuple that starts with a
  refused atom counts, so `message({:display, a})` is refused too, as the agent does.
  """
  @spec check_actions(t(), [atom()]) :: :ok | {:error, reason()}
  def check_actions(spec, refused) when is_list(refused) do
    case refused(for({_head, guards, body} <- spec, do: guards ++ body), refused) do
      nil -> :ok
      action -> {:error, {:refused_action, action}}
    end
  end

  @doc """
  Refuses `andalso` and `orelse` anywhere in a clause body. A failing `andalso`/`orelse`
  nested inside another body term corrupts the ETS table the match runs against (an ERTS bug
  through at least OTP 29.1.3); a later read of that table then crashes the node. Both stay
  allowed in guards, where they cannot corrupt anything.
  """
  @spec check_body(t()) :: :ok | {:error, reason()}
  def check_body(spec) do
    case Enum.find_value(spec, fn {_head, _guards, body} -> body_op(body) end) do
      nil -> :ok
      op -> {:error, {:unsafe_body_op, op}}
    end
  end

  @doc """
  Compiles the spec with `:erlang.match_spec_test/3` for `type`, catching unknown guard
  functions, unbound variables and actions the type does not allow (`message` in a `:table`
  spec).
  """
  @spec check_compiles(t(), type()) :: :ok | {:error, reason()}
  def check_compiles(spec, type) when type in [:table, :trace] do
    # `match_spec_test/3` runs the body on this node, and `{enable_trace, _}` segfaults it.
    silenced = for {head, guards, body} <- spec, do: {head, [false | guards], body}

    case :erlang.match_spec_test(test_object(type), silenced, type) do
      {:ok, _result, _flags, _warnings} -> :ok
      {:error, errors} -> {:error, {:compile, Enum.map(errors, &to_string(elem(&1, 1)))}}
    end
  end

  # `Voyager.Agent` hashes these into its module name at compile time, so never depend on it here.
  @spec agent_macros() :: keyword()
  def agent_macros, do: [MAX_MATCH_SPEC_BYTES: @max_match_spec_bytes]

  @spec max_bytes() :: pos_integer()
  def max_bytes, do: @max_bytes

  @doc "The largest encoded match spec the agent takes."
  @spec max_match_spec_bytes() :: pos_integer()
  def max_match_spec_bytes, do: @max_match_spec_bytes

  @doc """
  Catches a spec the agent would refuse as too large. Use after `encode/1`: the agent measures
  the spec before resolving its atoms.
  """
  @spec check_size(term()) :: :ok | {:error, reason()}
  def check_size(term) do
    if :erlang.external_size(term) <= @max_match_spec_bytes,
      do: :ok,
      else: {:error, {:encoded_too_large, @max_match_spec_bytes}}
  end

  @doc """
  Replaces every atom with `{:"$voyager_atom", name}`, which the agent resolves against the
  atoms its node already has. Only `_`, `$_`, `$$`, `$0` to `$1000` and `$*` stay atoms, so
  sending the spec creates at most those there.
  """
  @spec encode(term()) :: term()
  def encode(atom) when is_atom(atom) do
    if plain?(atom), do: atom, else: {@atom_tag, Atom.to_string(atom)}
  end

  def encode([head | tail]), do: [encode(head) | encode(tail)]

  def encode(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> encode() |> List.to_tuple()

  # `Map.new/2` would dispatch `Enumerable` on a `__struct__` key, running a `File.Stream` read.
  def encode(map) when is_map(map),
    do: :maps.from_list(for {k, v} <- :maps.to_list(map), do: {encode(k), encode(v)})

  def encode(term), do: term

  @spec format_error(reason()) :: String.t()
  def format_error(:input_too_large), do: "longer than #{@max_bytes} bytes"
  def format_error(:atom_table_full), do: "atom table exhausted"

  def format_error(:limit_exceeded),
    do:
      "building it needs more than #{Bounded.max_heap_megabytes()} MiB or #{Bounded.timeout()} ms"

  def format_error({:syntax, detail}), do: detail
  def format_error({:unsupported, detail}), do: detail
  def format_error(:invalid_shape), do: "expected a list of {head, guards, body} clauses"
  def format_error({:too_many_clauses, 1}), do: "expected one {head, guards, body} clause"
  def format_error({:too_many_clauses, max}), do: "expected at most #{max} clauses"

  def format_error({:encoded_too_large, max_bytes}),
    do: "the expanded, encoded spec is over #{max_bytes} bytes"

  def format_error({:refused_action, action}), do: "the #{action} action is not allowed"

  def format_error({:unsafe_body_op, op}),
    do: "`#{op}` is only allowed in a guard, not in a match spec body"

  def format_error({:compile, errors}), do: Enum.join(errors, " ")

  def format_error({:unknown_atom, name}),
    do: "atom #{inspect(name, printable_limit: 255)} does not exist on the node"

  # ERTS also reads `$1001` and up as variables; tagged, they work only where the node has them.
  # A node has `$*` only once it has loaded `ms_transform`, so a tagged one would be refused.
  defp plain?(atom), do: MapSet.member?(@plain_atoms, atom)

  defp check_input(source) do
    cond do
      byte_size(source) > @max_bytes -> {:error, :input_too_large}
      not String.valid?(source) -> {:error, {:syntax, "not valid UTF-8"}}
      true -> :ok
    end
  end

  defp refused(term, refused) when is_tuple(term) and tuple_size(term) > 0 do
    action = elem(term, 0)
    if action in refused, do: action, else: refused(Tuple.to_list(term), refused)
  end

  defp refused([head | tail], refused), do: refused(head, refused) || refused(tail, refused)
  defp refused(map, refused) when is_map(map), do: refused(Map.to_list(map), refused)
  defp refused(_term, _refused), do: nil

  defp body_op(term) when is_tuple(term) and tuple_size(term) > 0 do
    op = elem(term, 0)
    if op in [:andalso, :orelse], do: op, else: body_op(Tuple.to_list(term))
  end

  defp body_op([head | tail]), do: body_op(head) || body_op(tail)
  defp body_op(map) when is_map(map), do: body_op(Map.to_list(map))
  defp body_op(_term), do: nil

  defp test_object(:table), do: {}
  defp test_object(:trace), do: []
end
