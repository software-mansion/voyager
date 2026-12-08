defmodule Voyager.SurveyFakes do
  @moduledoc "The Voyager website's survey endpoints, stubbed for `Voyager.Services.Survey`."

  alias Voyager.Services.Survey

  @doc "The survey as the website's `GET /api/survey` serves it."
  @spec survey_json() :: map()
  def survey_json do
    %{
      "version" => 3,
      "questions" => [
        %{
          "type" => "scale",
          "id" => "enjoyment",
          "label" => "How much did you enjoy using Voyager?",
          "required" => true,
          "options" => ["1", "2", "3", "4", "5"],
          "lowLabel" => "Not at all",
          "highLabel" => "A lot"
        },
        %{
          "type" => "multiple",
          "id" => "connect_targets",
          "label" => "Where do you plan to connect Voyager?",
          "max" => 3,
          "options" => [
            "A node on my machine",
            "A server over SSH",
            "Docker / Docker Compose",
            "Kubernetes",
            "Fly.io",
            "Gigalixir",
            "AWS",
            "Google Cloud",
            "Azure",
            "Render / Heroku"
          ]
        },
        %{
          "type" => "multiple",
          "id" => "blockers",
          "label" => "What keeps you from using Voyager more?",
          "max" => 2,
          "options" => [
            "Connecting to my nodes",
            "Slow on my nodes",
            "My current tool is enough",
            "License or price",
            "I rarely need to inspect a node"
          ]
        },
        %{
          "type" => "multiple",
          "id" => "missing_features",
          "label" => "What features are you missing the most?",
          "max" => 3,
          "options" => [
            "Logs",
            "Cluster view",
            "Runtime charts",
            "Sockets & ports",
            "Memory allocators",
            "Windows build"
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
