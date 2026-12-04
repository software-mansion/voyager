defmodule Voyager.SurveyFakes do
  @moduledoc "The Voyager website's survey endpoints, stubbed for `Voyager.Services.Survey`."

  alias Voyager.Services.Survey

  @doc "The survey as the website's `GET /api/survey` serves it."
  @spec survey_json() :: map()
  def survey_json do
    %{
      "version" => 1,
      "questions" => [
        %{
          "type" => "scale",
          "id" => "rating",
          "label" => "How would you rate Voyager?",
          "options" => ~w(1 2 3 4 5),
          "lowLabel" => "Very poor",
          "highLabel" => "Excellent",
          "required" => true
        },
        %{
          "type" => "group",
          "label" => "What keeps you from using Voyager more?",
          "hint" => "Select all that apply.",
          "questions" => [
            %{
              "type" => "multiple",
              "id" => "features",
              "label" => "Missing features",
              "options" => ["No logs", "No runtime charts"]
            },
            %{
              "type" => "multiple",
              "id" => "reasons",
              "label" => "Other reasons",
              "options" => ["I use Windows"],
              "otherMaxLength" => 500
            }
          ]
        },
        %{
          "type" => "text",
          "id" => "feedback",
          "label" => "Anything else you'd like to tell us?",
          "maxLength" => 2000
        }
      ]
    }
  end

  @doc "Serves `survey_json/0` on GET and answers POSTs with `post`."
  @spec stub_website((Plug.Conn.t() -> Plug.Conn.t())) :: :ok
  def stub_website(post \\ &Req.Test.json(&1, %{ok: true})) do
    Req.Test.stub(Survey, fn
      %{method: "GET"} = conn -> Req.Test.json(conn, survey_json())
      conn -> post.(conn)
    end)
  end
end
