defmodule Voyager.Services.SurveyTest do
  # async: false because the survey cache is VM-global and concurrent Settings writes hit "Database busy".
  use Voyager.DataCase, async: false

  import Voyager.TestUtils, only: [reset_cached_setting: 1]

  alias Voyager.Services.Survey
  alias Voyager.Settings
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
             enjoyment,
             %{type: :multiple, id: "connect_targets", number: 2, max: 3},
             %{type: :multiple, id: "blockers", number: 3, max: 2},
             %{type: :multiple, id: "missing_features", number: 4, max: 3},
             %{type: :text, id: "feedback", number: 5, max_length: 2000}
           ] = survey.questions

    assert enjoyment == %{
             type: :scale,
             id: "enjoyment",
             number: 1,
             label: "How much did you enjoy using Voyager?",
             options: ~w(1 2 3 4 5),
             scale_labels: %{min: "Not at all", max: "A lot"},
             required?: true
           }

    assert survey.version == 3
    assert Survey.cached() == survey
  end

  test "rejects a survey it cannot render, and a failed reply" do
    [enjoyment, _connect_targets, blockers, _missing_features, feedback] =
      SurveyFakes.survey_json()["questions"]

    for questions <- [
          [],
          [%{enjoyment | "type" => "date"}],
          [%{enjoyment | "type" => "single"}],
          [%{"type" => "group", "label" => "Group", "hint" => "Hint", "questions" => [blockers]}],
          [%{enjoyment | "id" => "../enjoyment"}],
          [%{enjoyment | "id" => "enjoyment\n"}],
          [%{enjoyment | "options" => [1, 2]}],
          [Map.delete(enjoyment, "lowLabel")],
          [%{blockers | "max" => 0}],
          [%{blockers | "max" => "2"}],
          [%{feedback | "maxLength" => "2000"}],
          ["enjoyment"]
        ] do
      Req.Test.stub(Survey, &Req.Test.json(&1, %{"version" => 2, "questions" => questions}))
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
          &Req.Test.json(&1, %{"version" => 2, "questions" => []})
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

  test "posts the answers to the website and completes the version only on success" do
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()

    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 502, ""))

    assert Survey.submit(survey, %{"choices" => %{"enjoyment" => "4"}}) ==
             {:error, {:http_status, 502}}

    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 200, "<html>Log in to Wi-Fi</html>"))

    assert Survey.submit(survey, %{"choices" => %{"enjoyment" => "4"}}) ==
             {:error, {:http_status, 200}}

    assert Survey.state(3) == "new"

    stub_website_capturing()

    answers = %{
      "choices" => %{"enjoyment" => "4", "blockers" => ["Slow on my nodes"]},
      "feedback" => "Nice"
    }

    assert :ok = Survey.submit(survey, answers)
    assert_receive {:posted, payload}

    assert payload["choices"] == %{
             "enjoyment" => ["4"],
             "connect_targets" => [],
             "blockers" => ["Slow on my nodes"],
             "missing_features" => []
           }

    assert payload |> Map.keys() |> Enum.sort() == ~w(app choices feedback)
    assert payload["feedback"] == "Nice"
    assert payload["app"]["version"] == Voyager.version()
    assert Survey.state(3) == "completed"
    assert Survey.state(4) == "new"
  end

  test "sends only well-formed answers from tampered params" do
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()
    stub_website_capturing()

    answers = %{
      "choices" => %{"enjoyment" => %{"0" => "4"}, "blockers" => ["Slow on my nodes", 7]},
      "other" => "Tracing",
      "feedback" => ["Nice"]
    }

    assert :ok = Survey.submit(survey, answers)
    assert_receive {:posted, payload}

    assert payload["choices"] == %{
             "enjoyment" => [],
             "connect_targets" => [],
             "blockers" => ["Slow on my nodes"],
             "missing_features" => []
           }

    refute Map.has_key?(payload, "other")
    assert payload["feedback"] == ""
  end

  test "sends the install id only while telemetry is enabled" do
    enabled? = Telemetry.enabled?()
    on_exit(fn -> Telemetry.set_enabled(enabled?) end)
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()
    stub_website_capturing()
    answers = %{"choices" => %{"enjoyment" => "4"}}

    assert Telemetry.enabled?()
    assert :ok = Survey.submit(survey, answers)
    assert_receive {:posted, %{"app" => %{"install_id" => install_id}}}
    assert install_id == InstallId.get()

    {:ok, _setting} = Telemetry.set_enabled(false)
    assert :ok = Survey.submit(survey, answers)
    assert_receive {:posted, %{"app" => %{"install_id" => ""}}}
  end

  test "bumps only while nudged, shows a dot until completed, then nothing" do
    assert Survey.nudge("new") == :dot
    assert Survey.nudge("nudged") == :bump
    assert Survey.nudge("prompted") == :dot
    assert Survey.nudge("dismissed") == :dot
    assert Survey.nudge("completed") == :none
  end

  test "prompts until the survey is shown, and offers it on the connect page until shown there" do
    reset_cached_setting({Survey, :offered})
    assert Survey.prompt?(3)
    refute Survey.offer?(3)

    "nudged" = Survey.advance(3, "nudged")
    assert Survey.prompt?(3)
    assert Survey.offer?(3)

    "prompted" = Survey.advance(3, "prompted")
    refute Survey.prompt?(3)
    assert Survey.offer?(3)

    Survey.mark_offered()
    refute Survey.offer?(3)
  end

  test "caps picks at each question's max, keeping the previous ones first" do
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()
    previous = %{"choices" => %{"blockers" => ["Slow on my nodes", "License or price"]}}

    answers = %{
      "choices" => %{
        "enjoyment" => "4",
        "blockers" => ["Connecting to my nodes", "Slow on my nodes", "License or price"]
      }
    }

    assert Survey.cap_picks(survey, answers, previous) == %{
             "choices" => %{
               "enjoyment" => "4",
               "blockers" => ["Slow on my nodes", "License or price"]
             }
           }

    assert Survey.cap_picks(survey, previous, %{}) == previous
    assert Survey.cap_picks(survey, %{"choices" => "tampered"}, %{}) == %{"choices" => "tampered"}
  end

  test "advances the state only forward, per survey version" do
    assert Survey.state(2) == "new"
    assert Survey.advance(2, "nudged") == "nudged"
    assert Survey.advance(2, "new") == "nudged"
    assert Survey.advance(2, "dismissed") == "dismissed"
    assert Survey.advance(2, "prompted") == "dismissed"
    assert Survey.state(2) == "dismissed"

    assert Survey.state(3) == "new"
    assert Survey.advance(3, "prompted") == "prompted"
    assert Survey.state(2) == "new"
  end

  test "reads an unknown stored state as new" do
    for value <- [%{version: 2, state: "snoozed"}, %{version: 2, state: :nudged}, 2] do
      {:ok, _setting} = Settings.put(:survey, value)
      assert Survey.state(2) == "new"
    end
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
