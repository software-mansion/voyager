defmodule Voyager.JsonTerm do
  @moduledoc """
  Ecto type for any term in an embedded schema stored as JSON: a `Voyager.StoredTerm` encoding,
  Base64-encoded, so it loads back unchanged. Only `Ecto.embedded_dump/2` encodes it.
  """

  use Ecto.Type

  alias Voyager.StoredTerm

  @impl true
  def type, do: :string

  @impl true
  def cast(term), do: {:ok, term}

  @impl true
  def embed_as(_format), do: :dump

  @impl true
  def dump(term), do: {:ok, term |> StoredTerm.encode() |> Base.encode64()}

  @impl true
  def load(string) when is_binary(string) do
    case Base.decode64(string) do
      {:ok, binary} -> {:ok, StoredTerm.decode(binary)}
      :error -> :error
    end
  end

  def load(_value), do: :error
end
