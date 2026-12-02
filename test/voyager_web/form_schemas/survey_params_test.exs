defmodule VoyagerWeb.FormSchemas.SurveyParamsTest do
  use ExUnit.Case, async: true

  import Voyager.TestUtils

  alias Voyager.Services.Survey
  alias VoyagerWeb.FormSchemas.SurveyParams

  test "accepts known answers with Other and feedback at their length limits" do
    cs =
      SurveyParams.changeset(%{
        "rating" => "5",
        "connection" => ["I cannot connect to Kubernetes"],
        "features" => ["No logs", "No runtime charts"],
        "reasons" => ["I use Windows"],
        "reasons_other" => String.duplicate("é", Survey.other_max_length()),
        "feedback" => String.duplicate("👍", Survey.feedback_max_length())
      })

    assert cs.valid?
  end

  test "requires a rating" do
    cs = SurveyParams.changeset(%{"features" => ["No logs"]})
    refute cs.valid?
    assert errors_on(cs).rating == ["Please pick an answer."]
  end

  test "rejects a rating outside the scale" do
    cs = SurveyParams.changeset(%{"rating" => "6"})
    refute cs.valid?
    assert errors_on(cs).rating == ["is invalid"]
  end

  test "rejects a checkbox label the question does not offer" do
    cs = SurveyParams.changeset(%{"rating" => "5", "features" => ["No logs", "No coffee"]})
    refute cs.valid?
    assert errors_on(cs).features == ["has an invalid entry"]
  end

  test "rejects answers of the wrong type" do
    cs =
      SurveyParams.changeset(%{
        "rating" => ["5"],
        "connection" => "I cannot connect to Kubernetes",
        "feedback" => %{"a" => "b"}
      })

    refute cs.valid?
    errors = errors_on(cs)
    assert errors.rating == ["is invalid"]
    assert errors.connection == ["is invalid"]
    assert errors.feedback == ["is invalid"]
  end

  test "rejects Other and feedback one character over their limits" do
    cs =
      SurveyParams.changeset(%{
        "rating" => "5",
        "reasons_other" => String.duplicate("a", Survey.other_max_length() + 1),
        "feedback" => String.duplicate("a", Survey.feedback_max_length() + 1)
      })

    refute cs.valid?
    errors = errors_on(cs)
    assert errors.reasons_other == ["should be at most 500 character(s)"]
    assert errors.feedback == ["should be at most 2000 character(s)"]
  end
end
