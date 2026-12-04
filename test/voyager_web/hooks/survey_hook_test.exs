defmodule VoyagerWeb.Hooks.SurveyHookTest do
  # async: false because the test replaces the app's NodeSession state and the survey cache.
  use VoyagerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Voyager.TestUtils, only: [reset_cached_setting: 1]

  alias Voyager.Fakes
  alias Voyager.Services.Survey
  alias Voyager.SurveyFakes

  setup do
    Fakes.connect_node!(Fakes.node_session(node_name: "demo@localhost"))
    SurveyFakes.stub_website()
    reset_cached_setting({Survey, :survey})
  end

  test "takes the website's survey from the Feedback modal, then offers it again without the dot",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/node/demo@localhost/sockets")
    render_async(view, 1_000)

    assert has_element?(view, "#sidebar-feedback-dot")
    open_survey(view)
    assert has_element?(view, "#survey-submit[disabled]")
    assert has_element?(view, "#survey-send-hint")
    assert has_element?(view, "#survey_reasons_other[maxlength='500']")
    assert has_element?(view, "#survey_feedback[maxlength='2000']")

    view |> form("#survey-form", survey: %{choices: %{rating: "5"}}) |> render_change()
    refute has_element?(view, "#survey-send-hint")
    refute has_element?(view, "#survey-submit[disabled]")

    view |> form("#survey-form", survey: %{choices: %{rating: "5"}}) |> render_submit()
    render_async(view, 1_000)
    assert has_element?(view, "#survey-sent")

    view |> element("#survey-done") |> render_click()
    refute has_element?(view, "#sidebar-feedback-dot")

    open_survey(view)
    render_hook(view, "open-feedback", %{})
    assert has_element?(view, "#survey-form")
  end

  test "offers no survey when the website serves an empty one", %{conn: conn} do
    Req.Test.stub(Survey, &Req.Test.json(&1, %{"version" => 1, "questions" => []}))
    {:ok, view, _html} = live(conn, "/node/demo@localhost/sockets")
    render_async(view, 1_000)
    refute has_element?(view, "#sidebar-feedback-dot")

    view |> element("#sidebar-feedback") |> render_click()
    assert has_element?(view, "#feedback-report")
    refute has_element?(view, "#feedback-take-survey")

    render_hook(view, "open-survey", %{})
    render_hook(view, "submit-survey", %{"survey" => %{"choices" => %{"rating" => "5"}}})
    refute has_element?(view, "#survey-modal")
  end

  test "hides the survey when the fetch on opening Feedback fails, and skips the fetch on later mounts",
       %{conn: conn} do
    test_pid = self()
    {:ok, view, _html} = live(conn, "/node/demo@localhost/sockets")
    render_async(view, 1_000)
    assert has_element?(view, "#sidebar-feedback-dot")

    Req.Test.stub(Survey, fn conn ->
      send(test_pid, {:fetching, self()})
      receive do: (:reply -> Plug.Conn.send_resp(conn, 502, ""))
    end)

    view |> element("#sidebar-feedback") |> render_click()
    assert_receive {:fetching, website}
    refute has_element?(view, "#feedback-take-survey")

    send(website, :reply)
    render_async(view, 1_000)
    refute has_element?(view, "#feedback-take-survey")
    refute has_element?(view, "#sidebar-feedback-dot")

    {:ok, view, _html} = live(conn, "/node/demo@localhost/sockets")
    refute_receive {:fetching, _website}

    SurveyFakes.stub_website()
    view |> element("#sidebar-feedback") |> render_click()
    render_async(view, 1_000)
    assert has_element?(view, "#feedback-take-survey")
    assert has_element?(view, "#sidebar-feedback-dot")
  end

  test "ignores a second send and closing while the first send is in flight", %{conn: conn} do
    test_pid = self()

    SurveyFakes.stub_website(fn conn ->
      send(test_pid, {:sending, self()})
      receive do: (:reply -> Req.Test.json(conn, %{ok: true}))
    end)

    {:ok, view, _html} = live(conn, "/node/demo@localhost/sockets")
    render_async(view, 1_000)
    open_survey(view)
    survey_form = form(view, "#survey-form", survey: %{choices: %{rating: "5"}})
    render_submit(survey_form)
    assert_receive {:sending, stub}
    assert has_element?(view, "#survey-modal-close[disabled]")

    render_submit(survey_form)
    render_hook(view, "close-survey", %{})
    refute_receive {:sending, _stub}
    assert has_element?(view, "#survey-form")

    send(stub, :reply)
    render_async(view, 1_000)
    assert has_element?(view, "#survey-sent")
  end

  test "shows a warning when the send fails and keeps the answers", %{conn: conn} do
    SurveyFakes.stub_website(&Plug.Conn.send_resp(&1, 502, ""))
    {:ok, view, _html} = live(conn, "/node/demo@localhost/sockets")
    render_async(view, 1_000)
    open_survey(view)

    view |> form("#survey-form", survey: %{choices: %{rating: "5"}}) |> render_submit()
    render_async(view, 1_000)
    assert has_element?(view, "#survey-error")
    assert has_element?(view, "#survey_rating-4[checked]")

    view |> element("#survey-modal-close") |> render_click()
    open_survey(view)
    refute has_element?(view, "#survey-error")
    assert has_element?(view, "#survey_rating-4[checked]")
  end

  test "closes the Feedback modal", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/node/demo@localhost/sockets")
    view |> element("#sidebar-feedback") |> render_click()
    assert has_element?(view, "#feedback-modal")

    view |> element("#feedback-modal-close") |> render_click()
    refute has_element?(view, "#feedback-modal")
  end

  defp open_survey(view) do
    view |> element("#sidebar-feedback") |> render_click()
    render_async(view, 1_000)
    view |> element("#feedback-take-survey") |> render_click()
  end
end
