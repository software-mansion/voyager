defmodule Voyager.SurveyFakes do
  @moduledoc "The Voyager website's survey endpoints, stubbed for `Voyager.Services.Survey`."

  alias Voyager.Services.Survey

  @doc """
  A made-up survey in the website's `GET /api/survey` shape, so tests don't depend on the real
  questions: a required scale, a multiple capped at 2, one capped at 1, and a text.
  """
  @spec survey_json() :: map()
  def survey_json do
    %{
      "version" => 3,
      "questions" => [
        %{
          "type" => "scale",
          "id" => "trip",
          "label" => "How was your trip?",
          "required" => true,
          "options" => ["1", "2", "3", "4"],
          "lowLabel" => "Bumpy",
          "highLabel" => "Smooth"
        },
        %{
          "type" => "multiple",
          "id" => "snacks",
          "label" => "Which snacks did you pack?",
          "max" => 2,
          "options" => ["Apples", "Crackers", "Dried mango", "Pretzels"]
        },
        %{
          "type" => "multiple",
          "id" => "pets",
          "label" => "Who came along?",
          "max" => 1,
          "options" => ["A cat", "A dog", "A parrot"]
        },
        %{
          "type" => "text",
          "id" => "notes",
          "label" => "Any notes from the road?",
          "maxLength" => 300
        }
      ]
    }
  end

  @doc "Answers `survey_json/0`'s required scale with its third option, and nothing else."
  @spec answers() :: map()
  def answers, do: %{"choices" => %{"trip" => "3"}}

  @doc "Serves `survey_json/0` on GET and answers POSTs with `post`."
  @spec stub_website((Plug.Conn.t() -> Plug.Conn.t())) :: :ok
  def stub_website(post \\ &Req.Test.json(&1, %{ok: true})) do
    Req.Test.stub(Survey, fn
      %{method: "GET"} = conn -> Req.Test.json(conn, survey_json())
      conn -> post.(conn)
    end)
  end

  @doc """
  Holds each request until the test sends `:reply` to the stub, then answers with `reply`.

  Sends `{:held, stub_pid}` to the calling process as the request arrives.
  """
  @spec hold((Plug.Conn.t() -> Plug.Conn.t())) :: (Plug.Conn.t() -> Plug.Conn.t())
  def hold(reply) do
    test_pid = self()

    fn conn ->
      send(test_pid, {:held, self()})
      receive do: (:reply -> reply.(conn))
    end
  end
end
