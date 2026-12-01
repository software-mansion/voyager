defmodule VoyagerWeb.FormSchemas.SurveyParams do
  @moduledoc """
  Answers to the in-app survey. Every answer is checked against
  `Voyager.Services.Survey.questions/0`, so a tampered submission is invalid.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Voyager.Services.Survey

  @primary_key false
  embedded_schema do
    field :rating, :string
    field :connection, {:array, :string}, default: []
    field :features, {:array, :string}, default: []
    field :reasons, {:array, :string}, default: []
    field :reasons_other, :string
    field :feedback, :string
  end

  @type t :: %__MODULE__{}

  @spec changeset(map()) :: Ecto.Changeset.t()
  def changeset(attrs \\ %{}) do
    questions = Survey.questions()

    changeset =
      %__MODULE__{}
      |> cast(attrs, __schema__(:fields))
      |> validate_required(for(%{key: key, required?: true} <- questions, do: key),
        message: "Please pick an answer."
      )

    questions
    |> Enum.reduce(changeset, &validate_answer/2)
    |> validate_length(:reasons_other, max: Survey.other_max_length())
  end

  defp validate_answer(%{type: :scale, key: key, options: options}, changeset),
    do: validate_inclusion(changeset, key, options)

  defp validate_answer(%{type: :multiple, key: key, options: options}, changeset),
    do: validate_subset(changeset, key, options)

  defp validate_answer(%{type: :text, key: key}, changeset),
    do: validate_length(changeset, key, max: Survey.feedback_max_length())

  defp validate_answer(%{type: :heading}, changeset), do: changeset
end
