defmodule Voyager.MatchSpec.Utils do
  @moduledoc false

  alias Voyager.MatchSpec

  # A segment bigger than the agent's match spec cap could never be sent.
  @max_segment_bits MatchSpec.max_match_spec_bytes() * 8

  @doc "Turns a fun's clauses in Erlang abstract format into a match spec, as `fun2ms` does."
  @spec transform([tuple()], :table | :trace) ::
          {:ok, MatchSpec.t()} | {:error, MatchSpec.reason()}
  def transform(clauses, type) do
    with :ok <- check_segments(clauses), do: ms_transform(clauses, type)
  end

  @doc """
  Runs on Erlang abstract format, before anything is built: one segment is one allocation,
  made before `max_heap_size` can stop the process.
  """
  @spec check_segments(term()) :: :ok | {:error, MatchSpec.reason()}
  def check_segments(abstract) do
    case segment_error(abstract) do
      nil -> :ok
      message -> {:error, {:syntax, message}}
    end
  end

  @spec format_error_info({term(), module(), term()}) :: String.t()
  def format_error_info({_location, module, description}) when is_atom(module) do
    description |> module.format_error() |> to_string()
  end

  defp ms_transform(clauses, type) do
    dialect = if type == :trace, do: :dbg, else: :ets

    case :ms_transform.transform_from_shell(dialect, clauses, []) do
      {:error, [{_file, [reason | _]} | _], _warnings} ->
        {:error, {:unsupported, format_error_info(reason)}}

      spec ->
        {:ok, spec}
    end
  catch
    # `:ms_transform` raises on calls in a head (`fun({f(x)}) -> ok end`) and exits on crashes.
    _kind, _reason -> {:error, {:unsupported, "the fun cannot be turned into a match spec"}}
  end

  defp segment_error({:bin_element, _anno, value, size, types}),
    do: size_error(size, types) || segment_error(value)

  defp segment_error(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> segment_error()
  defp segment_error(list) when is_list(list), do: Enum.find_value(list, &segment_error/1)
  defp segment_error(_term), do: nil

  defp size_error(:default, _types), do: nil

  defp size_error({kind, _anno, size}, types) when kind in [:integer, :char] do
    if size * unit(types) > @max_segment_bits,
      do: "binary segments must be at most #{@max_segment_bits} bits"
  end

  defp size_error(_size, _types), do: "binary segment sizes must be integer literals"

  defp unit(:default), do: 1

  defp unit(types) do
    case List.keyfind(types, :unit, 0) do
      {:unit, unit} -> unit
      nil -> if Enum.any?(types, &(&1 in [:binary, :bytes])), do: 8, else: 1
    end
  end
end
