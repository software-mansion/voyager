defmodule VoyagerWeb.Hooks.SurveyHookTest do
  # async: false because the test replaces the app's NodeSession state.
  use VoyagerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Voyager.Fakes
  alias Voyager.Services.Survey

  setup do
    Fakes.connect_node!(Fakes.node_session(node_name: "demo@localhost"))
    :ok
  end

  test "takes the survey from the Feedback modal, then offers it again without the dot",
       %{conn: conn} do
    Req.Test.stub(Survey, &Req.Test.json(&1, %{ok: true}))
    {:ok, view, _html} = live(conn, "/node/demo@localhost/sockets")

    assert has_element?(view, "#sidebar-feedback-dot")
    open_survey(view)
    assert has_element?(view, "#survey-submit[disabled]")

    view |> form("#survey-form", survey: %{"rating" => "5"}) |> render_submit()
    render_async(view, 1_000)
    assert has_element?(view, "#survey-sent")

    view |> element("#survey-done") |> render_click()
    refute has_element?(view, "#sidebar-feedback-dot")

    open_survey(view)
    assert has_element?(view, "#survey-form")
  end

  test "ignores a second send and closing while the first send is in flight", %{conn: conn} do
    test_pid = self()

    Req.Test.stub(Survey, fn conn ->
      send(test_pid, {:sending, self()})
      receive do: (:reply -> Req.Test.json(conn, %{ok: true}))
    end)

    {:ok, view, _html} = live(conn, "/node/demo@localhost/sockets")
    open_survey(view)
    survey_form = form(view, "#survey-form", survey: %{"rating" => "5"})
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
    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 502, ""))
    {:ok, view, _html} = live(conn, "/node/demo@localhost/sockets")
    open_survey(view)

    view |> form("#survey-form", survey: %{"rating" => "5"}) |> render_submit()
    render_async(view, 1_000)
    assert has_element?(view, "#survey-error")
    assert has_element?(view, "#survey_rating-4[checked]")

    view |> element("#survey-modal-close") |> render_click()
    open_survey(view)
    refute has_element?(view, "#survey-error")
    assert has_element?(view, "#survey_rating-4[checked]")
  end

  test "flags an Other answer over the length limit while typing", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/node/demo@localhost/sockets")
    open_survey(view)
    refute has_element?(view, "#survey_reasons_other[aria-invalid]")

    too_long = String.duplicate("a", Survey.other_max_length() + 1)
    view |> form("#survey-form", survey: %{"reasons_other" => too_long}) |> render_change()
    assert has_element?(view, "#survey_reasons_other.input-error[aria-invalid=true]")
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
    view |> element("#feedback-take-survey") |> render_click()
  end
end
