defmodule VoyagerWeb.FormSchemas.KubernetesConnectionParams do
  use Ecto.Schema
  import Ecto.Changeset

  @fields [:context, :namespace, :pod, :node_name, :name_type, :cookie, :dist_port]

  @type t :: %__MODULE__{}

  @primary_key false
  embedded_schema do
    field :context, :string
    field :namespace, :string
    field :pod, :string
    field :node_name, :string
    field :name_type, Ecto.Enum, values: [:shortnames, :longnames], default: :longnames
    field :cookie, :string
    field :dist_port, :integer
  end

  @spec changeset(map()) :: Ecto.Changeset.t()
  def changeset(attrs \\ %{}) do
    %__MODULE__{}
    |> cast(attrs, @fields)
    |> validate_required([:context, :namespace, :pod, :node_name, :cookie])
    |> validate_format(:node_name, ~r/^[^@\s]+@[^@\s]+$/, message: "Use the name@host format")
    |> validate_length(:node_name, max: 255)
    |> validate_length(:cookie, max: 255)
    |> validate_number(:dist_port, greater_than: 0, less_than: 65_536)
  end
end
