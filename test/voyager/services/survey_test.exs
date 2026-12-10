defmodule Voyager.Services.SurveyTest do
  # async: false because the survey cache is VM-global and concurrent Settings writes hit "Database busy".
  use Voyager.DataCase, async: false

  import Voyager.TestUtils, only: [reset_cached_setting: 1]

  alias Voyager.Services.Survey
  alias Voyager.Settings
  alias Voyager.SurveyFakes
  alias Voyager.Telemetry
  alias Voyager.Telemetry.InstallId

  [scale, capped, single, text] = SurveyFakes.survey_json()["questions"]
  @scale scale
  @capped capped
  @single single
  @text text

  setup do: reset_cached_setting({Survey, :survey})

  test "fetches the website's survey and caches it" do
    SurveyFakes.stub_website()
    assert Survey.cached() == nil
    refute Survey.fresh?()

    assert {:ok, survey} = Survey.fetch()

    assert survey.questions == [
             %{
               type: :scale,
               id: @scale["id"],
               number: 1,
               label: @scale["label"],
               options: @scale["options"],
               low_label: @scale["lowLabel"],
               high_label: @scale["highLabel"],
               required?: true
             },
             multiple(@capped, 2),
             multiple(@single, 3),
             %{
               type: :text,
               id: @text["id"],
               number: 4,
               label: @text["label"],
               max_length: @text["maxLength"]
             }
           ]

    assert survey.version == 3
    assert Survey.cached() == survey
    assert Survey.fresh?()
  end

  test "goes stale a minute after the last fetch, keeping the survey" do
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()

    fetched_ago =
      &:persistent_term.put({Survey, :survey}, {survey, System.monotonic_time(:millisecond) - &1})

    fetched_ago.(59_000)
    assert Survey.fresh?()

    fetched_ago.(60_000)
    refute Survey.fresh?()
    assert Survey.cached() == survey
  end

  test "rejects a survey it cannot render, and a failed reply" do
    for questions <- [
          [],
          [%{@scale | "type" => "date"}],
          [%{@scale | "id" => "../" <> @scale["id"]}],
          [%{@scale | "id" => @scale["id"] <> "\n"}],
          [%{@scale | "options" => [1, 2]}],
          [Map.delete(@scale, "lowLabel")],
          [Map.delete(@capped, "max")],
          [%{@capped | "max" => 0}],
          [%{@capped | "max" => to_string(@capped["max"])}],
          [%{@text | "maxLength" => to_string(@text["maxLength"])}],
          [@scale["id"]]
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
      assert Survey.fresh?()
    end
  end

  test "posts the answers to the website and completes the version only on success" do
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()

    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 502, ""))

    assert Survey.submit(survey, SurveyFakes.answers()) == {:error, {:http_status, 502}}

    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 200, "<html>Log in to Wi-Fi</html>"))

    assert Survey.submit(survey, SurveyFakes.answers()) == {:error, {:http_status, 200}}

    Req.Test.stub(Survey, &Req.Test.json(&1, %{"ok" => false}))

    assert Survey.submit(survey, SurveyFakes.answers()) == {:error, {:http_status, 200}}

    assert Survey.state(3) == "new"

    stub_website_capturing()

    [pick | _rest] = @capped["options"]

    answers =
      SurveyFakes.answers()
      |> put_in(["choices", @capped["id"]], [pick])
      |> Map.put(@text["id"], "Nice")

    assert :ok = Survey.submit(survey, answers)
    assert_receive {:posted, payload}

    assert payload["choices"] == %{
             @scale["id"] => [SurveyFakes.answers()["choices"][@scale["id"]]],
             @capped["id"] => [pick],
             @single["id"] => []
           }

    assert payload |> Map.keys() |> Enum.sort() == Enum.sort(["app", "choices", @text["id"]])
    assert payload[@text["id"]] == "Nice"
    assert payload["app"]["version"] == Voyager.version()
    assert Survey.state(3) == "completed"
    assert Survey.state(4) == "new"
  end

  test "sends only well-formed answers from tampered params" do
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()
    stub_website_capturing()

    [pick | _rest] = @capped["options"]

    answers = %{
      "choices" => %{@scale["id"] => %{"0" => "3"}, @capped["id"] => [pick, 7]},
      "other" => "Hiking",
      @text["id"] => ["Nice"]
    }

    assert :ok = Survey.submit(survey, answers)
    assert_receive {:posted, payload}

    assert payload["choices"] == %{
             @scale["id"] => [],
             @capped["id"] => [pick],
             @single["id"] => []
           }

    refute Map.has_key?(payload, "other")
    assert payload[@text["id"]] == ""
  end

  test "returns a failed send's transport error and keeps the state" do
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()
    Req.Test.stub(Survey, &Req.Test.transport_error(&1, :econnrefused))

    assert {:error, %Req.TransportError{reason: :econnrefused}} =
             Survey.submit(survey, SurveyFakes.answers())

    assert Survey.state(3) == "new"
  end

  test "keeps the stored state when saving a new one fails" do
    :error = Application.fetch_env(:voyager, :survey)
    Application.put_env(:voyager, :survey, %{version: 3, state: "connected"})
    on_exit(fn -> Application.delete_env(:voyager, :survey) end)

    assert Survey.advance(3, "dismissed") == "connected"
    assert Survey.state(3) == "connected"
  end

  test "sends the install id only while telemetry is enabled" do
    enabled? = Telemetry.enabled?()
    on_exit(fn -> Telemetry.set_enabled(enabled?) end)
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()
    stub_website_capturing()
    answers = SurveyFakes.answers()

    assert Telemetry.enabled?()
    assert :ok = Survey.submit(survey, answers)
    assert_receive {:posted, %{"app" => %{"install_id" => install_id}}}
    assert install_id == InstallId.get()

    {:ok, _setting} = Telemetry.set_enabled(false)
    assert :ok = Survey.submit(survey, answers)
    assert_receive {:posted, %{"app" => %{"install_id" => ""}}}
  end

  test "bumps only while connected, shows the button until completed, then nothing" do
    assert Survey.nudge("new", true) == :still
    assert Survey.nudge("connected", false) == :still
    assert Survey.nudge("connected", true) == :bump
    assert Survey.nudge("dismissed", true) == :still
    assert Survey.nudge("completed", false) == :none
  end

  test "prompts only once a node was connected, until the popup is shown or the survey completed" do
    refute Survey.prompt?(3)

    "connected" = Survey.advance(3, "connected")
    assert Survey.prompt?(3)

    "dismissed" = Survey.advance(3, "dismissed")
    refute Survey.prompt?(3)

    "completed" = Survey.advance(3, "completed")
    refute Survey.prompt?(3)
  end

  test "caps picks at each question's max, keeping the previous ones first" do
    SurveyFakes.stub_website()
    {:ok, survey} = Survey.fetch()
    %{"id" => id, "options" => [first | rest], "max" => max} = @capped
    picks = Enum.take(rest, max)
    previous = %{"choices" => %{id => picks}}
    answers = put_in(SurveyFakes.answers(), ["choices", id], [first | picks])

    assert Survey.cap_picks(survey, answers, previous) ==
             put_in(SurveyFakes.answers(), ["choices", id], picks)

    assert Survey.cap_picks(survey, previous, %{}) == previous
    assert Survey.cap_picks(survey, %{"choices" => "tampered"}, %{}) == %{"choices" => "tampered"}
  end

  test "advances the state only forward, per survey version" do
    assert Survey.state(2) == "new"
    assert Survey.advance(2, "connected") == "connected"
    assert Survey.advance(2, "new") == "connected"
    assert Survey.advance(2, "dismissed") == "dismissed"
    assert Survey.advance(2, "connected") == "dismissed"
    assert Survey.state(2) == "dismissed"

    assert Survey.state(3) == "new"
    assert Survey.advance(3, "connected") == "connected"
    assert Survey.state(2) == "new"
  end

  test "reads an unknown stored state as new" do
    for value <- [%{version: 2, state: "nudged"}, %{version: 2, state: :connected}, 2] do
      {:ok, _setting} = Settings.put(:survey, value)
      assert Survey.state(2) == "new"
    end
  end

  defp multiple(question, number) do
    %{
      type: :multiple,
      id: question["id"],
      number: number,
      label: question["label"],
      options: question["options"],
      max: question["max"]
    }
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
