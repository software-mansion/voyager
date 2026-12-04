defmodule Voyager.Services.SurveyTest do
  # async: false because the survey cache is VM-global and concurrent Settings writes hit "Database busy".
  use Voyager.DataCase, async: false

  import Voyager.TestUtils, only: [reset_cached_setting: 1]

  alias Voyager.Services.Survey
  alias Voyager.SurveyFakes
  alias Voyager.Telemetry
  alias Voyager.Telemetry.InstallId

  setup do: reset_cached_setting({Survey, :survey})

  test "fetches the website's survey and caches it" do
    SurveyFakes.stub_website()
    assert Survey.cached() == nil
    refute Survey.fetched?()

    assert {:ok, survey} = Survey.fetch()

    assert [
             %{type: :scale, id: "rating", number: 1, required?: true, options: ~w(1 2 3 4 5)},
             %{type: :heading, number: 2, description: "Select all that apply."},
             %{type: :multiple, id: "features", number: nil, other_max_length: nil},
             %{type: :multiple, id: "reasons", other_max_length: 500},
             %{type: :text, id: "feedback", number: 3, max_length: 2000}
           ] = survey.questions

    assert survey.version == 1
    assert Survey.cached() == survey
  end

  test "rejects a survey it cannot render, and a failed reply" do
    [rating, group, feedback] = SurveyFakes.survey_json()["questions"]

    for questions <- [
          [],
          [%{rating | "type" => "date"}],
          [%{rating | "id" => "../rating"}],
          [%{rating | "id" => "rating\n"}],
          [%{"type" => "multiple", "id" => "loose", "label" => "Loose", "options" => ["A"]}],
          [%{group | "questions" => [rating]}],
          [%{rating | "options" => [1, 2]}],
          [put_in(group, ["questions", Access.at(0), "otherMaxLength"], -1)],
          [%{feedback | "maxLength" => "2000"}]
        ] do
      Req.Test.stub(Survey, &Req.Test.json(&1, %{"version" => 1, "questions" => questions}))
      assert Survey.fetch() == {:error, :invalid_survey}
    end

    Req.Test.stub(Survey, &Req.Test.json(&1, ["not", "a", "survey"]))
    assert Survey.fetch() == {:error, :invalid_survey}

    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 502, ""))
    assert Survey.fetch() == {:error, {:http_status, 502}}
  end

  test "forgets the cached survey when a fetch fails" do
    for website_down <- [
          &Plug.Conn.send_resp(&1, 502, ""),
          &Req.Test.json(&1, %{"version" => 1, "questions" => []})
        ] do
      SurveyFakes.stub_website()
      assert {:ok, survey} = Survey.fetch()
      assert Survey.cached() == survey

      Req.Test.stub(Survey, website_down)
      assert {:error, _reason} = Survey.fetch()
      assert Survey.cached() == nil
      assert Survey.fetched?()
    end
  end

  test "posts the answers to the website and marks the version completed only on success" do
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()

    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 502, ""))

    assert Survey.submit(survey, %{"choices" => %{"rating" => "5"}}) ==
             {:error, {:http_status, 502}}

    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 200, "<html>Log in to Wi-Fi</html>"))

    assert Survey.submit(survey, %{"choices" => %{"rating" => "5"}}) ==
             {:error, {:http_status, 200}}

    refute Survey.completed?(1)

    stub_website_capturing()

    answers = %{
      "choices" => %{"rating" => "3", "features" => ["No runtime charts"]},
      "other" => %{"reasons" => "Tracing"},
      "feedback" => "Nice"
    }

    assert :ok = Survey.submit(survey, answers)
    assert_receive {:posted, payload}

    assert payload["choices"] == %{
             "rating" => ["3"],
             "features" => ["No runtime charts"],
             "reasons" => []
           }

    assert payload["other"] == %{"reasons" => "Tracing"}
    assert payload["feedback"] == "Nice"
    assert payload["app"]["version"] == Voyager.version()
    assert Survey.completed?(1)
    refute Survey.completed?(2)
  end

  test "sends only well-formed answers from tampered params" do
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()
    stub_website_capturing()

    answers = %{
      "choices" => %{"rating" => %{"5" => "5"}, "features" => ["No logs", 7]},
      "other" => "Tracing",
      "feedback" => ["Nice"]
    }

    assert :ok = Survey.submit(survey, answers)
    assert_receive {:posted, payload}
    assert payload["choices"] == %{"rating" => [], "features" => ["No logs"], "reasons" => []}
    assert payload["other"] == %{"reasons" => ""}
    assert payload["feedback"] == ""
  end

  test "sends the install id only while telemetry is enabled" do
    on_exit(fn -> Telemetry.set_enabled(true) end)
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()
    stub_website_capturing()

    assert Telemetry.enabled?()
    assert :ok = Survey.submit(survey, %{"choices" => %{"rating" => "5"}})
    assert_receive {:posted, %{"app" => %{"install_id" => install_id}}}
    assert install_id == InstallId.get()

    {:ok, _setting} = Telemetry.set_enabled(false)
    assert :ok = Survey.submit(survey, %{"choices" => %{"rating" => "5"}})
    assert_receive {:posted, %{"app" => %{"install_id" => ""}}}
  end

  defp stub_website_capturing do
    test_pid = self()

    SurveyFakes.stub_website(fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:posted, Jason.decode!(body)})
      Req.Test.json(conn, %{ok: true})
    end)
  end
end
