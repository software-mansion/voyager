defmodule VoyagerWeb.Hooks.SurveyHookTest do
  # async: false because the test replaces the app's NodeSession and AppUpdater state and the survey cache.
  use VoyagerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Voyager.TestUtils, only: [reset_cached_setting: 1, await_element: 2]

  alias Voyager.Fakes
  alias Voyager.NodeSession
  alias Voyager.Services.AppUpdater
  alias Voyager.Services.Survey
  alias Voyager.SurveyFakes

  @page "/node/demo@localhost/sockets"
  @bump "#open-survey[class*='motion-safe:animate-bump']"

  @questions SurveyFakes.survey_json()["questions"]
  [scale, capped, single, text] = @questions
  @scale scale
  @capped capped
  @single single
  @text text
  @answer SurveyFakes.answers()["choices"][scale["id"]]

  setup do
    Fakes.connect_node!(Fakes.node_session(node_name: "demo@localhost"))
    SurveyFakes.stub_website()
    reset_cached_setting({Survey, :survey})
  end

  test "takes the website's survey from the survey button, then hides the button",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)

    assert has_element?(view, "#open-survey[phx-click*='push_focus']")
    open_survey(view)
    assert has_element?(view, "#survey-#{@scale["id"]}-missing")
    assert has_element?(view, "#survey_#{@text["id"]}[maxlength='#{@text["maxLength"]}']")

    view
    |> form("#survey-form", survey: SurveyFakes.answers())
    |> render_change()

    refute has_element?(view, "#survey-#{@scale["id"]}-missing")
    refute has_element?(view, "#survey-form button[type=submit]:not([disabled])")

    view
    |> form("#survey-form", survey: SurveyFakes.answers())
    |> render_submit()

    render_async(view, 1_000)
    assert has_element?(view, "#survey-sent")
    assert Survey.state(3) == "completed"
    assert has_element?(view, "#survey-done[phx-click*='#sidebar-feedback']")
    assert has_element?(view, "#survey-done[aria-describedby=survey-sent-title]")
    assert has_element?(view, "#survey-sent-title")

    view |> element("#survey-done") |> render_click()
    refute has_element?(view, "#survey-modal")
    refute has_element?(view, "#open-survey")
  end

  test "renders each question on its own page, the scale first with its end labels",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    open_survey(view)

    for {%{"id" => id, "label" => label}, step} <- Enum.with_index(@questions, 1) do
      assert has_element?(view, "#survey-step-#{step} #survey-#{id}", label)
    end

    refute has_element?(view, "#survey-step-1[hidden]")
    assert has_element?(view, "#survey-step-2[hidden]")
    refute has_element?(view, "#survey-steps[tabindex]")
    assert has_element?(view, "#survey-step-2-next[phx-click*='tabindex']")

    %{"id" => id, "options" => [first | _rest] = options} = @scale
    high = "#survey_#{id}-#{length(options) - 1}"
    assert has_element?(view, "#survey_#{id}-0[type=radio][value='#{first}']")
    assert has_element?(view, "#survey_#{id}-0[aria-describedby='survey_#{id}-low']")
    assert has_element?(view, "#{high}[aria-describedby='survey_#{id}-high']")
    assert has_element?(view, "#survey_#{id}-low", @scale["lowLabel"])
    assert has_element?(view, "#survey_#{id}-high", @scale["highLabel"])
    assert has_element?(view, "#survey-#{@capped["id"]}-limit")
  end

  test "pages through one question per step, blocking Next until the required one is answered",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    open_survey(view)

    refute has_element?(view, "#survey-step-1-back")
    assert has_element?(view, "#survey-step-1-next[aria-disabled]")
    assert has_element?(view, "#survey-step-1-hint")
    refute has_element?(view, "#survey-step-2-next[aria-disabled]")
    last = length(@questions)
    assert has_element?(view, "#survey-step-#{last}-back")
    refute has_element?(view, "#survey-step-#{last}-next")
    assert has_element?(view, "#survey-step-#{last} #survey-submit")

    view |> form("#survey-form", survey: SurveyFakes.answers()) |> render_change()
    refute has_element?(view, "#survey-step-1-next[aria-disabled]")
    refute has_element?(view, "#survey-step-1-hint")
    assert has_element?(view, "#survey-#{@scale["id"]} [value='#{@answer}'][checked]")
  end

  test "caps a question's picks at its max, keeping the earlier ones", %{conn: conn} do
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    open_survey(view)
    %{"id" => id, "options" => [first | rest], "max" => max} = @capped
    picks = Enum.take(rest, max)
    refute has_element?(view, "#survey_#{id}-0[disabled]")

    view |> form("#survey-form", survey: %{"choices" => %{id => picks}}) |> render_change()

    assert has_element?(view, "#survey_#{id}-0[disabled]")
    refute has_element?(view, "#survey_#{id}-1[disabled]")
    assert has_element?(view, "#survey-#{id}-picked[aria-live=polite]")
    refute has_element?(view, "#survey_#{@single["id"]}-0[disabled]")

    view
    |> element("#survey-form")
    |> render_change(%{"survey" => %{"choices" => %{id => [first | picks]}}})

    refute has_element?(view, "#survey_#{id}-0[checked]")
    assert has_element?(view, "#survey_#{id}-1[checked]")
  end

  test "offers no survey when the website serves an empty one", %{conn: conn} do
    Req.Test.stub(Survey, &Req.Test.json(&1, %{"version" => 2, "questions" => []}))
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    refute has_element?(view, "#open-survey")

    render_hook(view, "open-survey", %{})
    render_hook(view, "open-queued-survey", %{})
    render_hook(view, "survey-shown", %{})
    render_hook(view, "close-survey", %{})
    render_hook(view, "validate-survey", %{"survey" => SurveyFakes.answers()})
    render_hook(view, "submit-survey", %{"survey" => SurveyFakes.answers()})
    refute has_element?(view, "#survey-modal")
  end

  test "hides the survey button and disables Fill survey when the fetch fails, skips the fetch on later mounts, and refetches as Feedback opens",
       %{conn: conn} do
    test_pid = self()

    Req.Test.stub(Survey, fn conn ->
      send(test_pid, :fetching)
      Plug.Conn.send_resp(conn, 502, "")
    end)

    {:ok, view, _html} = live(conn, @page)
    assert_receive :fetching
    render_async(view, 1_000)
    refute has_element?(view, "#open-survey")

    {:ok, _view, _html} = live(conn, @page)
    refute_receive :fetching

    view |> element("#sidebar-feedback") |> render_click()
    assert_receive :fetching
    render_async(view, 1_000)
    assert has_element?(view, "#feedback-report-issue")
    assert has_element?(view, "#feedback-fill-survey[disabled]")

    SurveyFakes.stub_website()
    view |> element("#feedback-close") |> render_click()
    view |> element("#sidebar-feedback") |> render_click()
    render_async(view, 1_000)
    assert has_element?(view, "#feedback-fill-survey:not([disabled])")
    assert has_element?(view, "#open-survey")
  end

  test "refetches the survey before opening it from Feedback, opening and flashing nothing when the website is down, nor on a later Feedback refetch",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    test_pid = self()

    Req.Test.stub(Survey, fn conn ->
      send(test_pid, :fetching)
      Plug.Conn.send_resp(conn, 502, "")
    end)

    view |> element("#sidebar-feedback") |> render_click()
    view |> element("#feedback-fill-survey") |> render_click()
    assert_receive :fetching
    render_async(view, 1_000)
    refute has_element?(view, "#survey-modal")
    assert has_element?(view, "#feedback-fill-survey[disabled]")
    refute has_element?(view, "#open-survey")
    refute has_element?(view, "#flash-error")

    SurveyFakes.stub_website()
    view |> element("#feedback-close") |> render_click()
    view |> element("#sidebar-feedback") |> render_click()
    render_async(view, 1_000)
    assert has_element?(view, "#feedback-fill-survey:not([disabled])")
    refute has_element?(view, "#survey-modal")
  end

  test "refetches a minute-old survey on mount, ignoring its timers once the refetch fails",
       %{conn: conn} do
    connected_for(10)
    {:ok, survey} = Survey.fetch()
    stale_at = System.monotonic_time(:millisecond) - 60_000
    :persistent_term.put({Survey, :survey}, {survey, stale_at})
    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 502, ""))

    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    refute has_element?(view, "#open-survey")

    assert Survey.state(3) == "connected"
    send(view.pid, :survey_nudge)
    send(view.pid, :survey_prompt)
    refute has_element?(view, "#survey-gate")
  end

  test "ignores a second send and closing while the first send is in flight", %{conn: conn} do
    SurveyFakes.stub_website(SurveyFakes.hold(&Req.Test.json(&1, %{ok: true})))

    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    open_survey(view)
    survey_form = form(view, "#survey-form", survey: SurveyFakes.answers())
    render_submit(survey_form)
    assert_receive {:held, stub}
    assert has_element?(view, "#survey-close[disabled]")
    assert has_element?(view, "#survey-submit[aria-disabled]")
    refute has_element?(view, "#survey-submit[disabled]")

    render_submit(survey_form)
    render_hook(view, "close-survey", %{})
    refute_receive {:held, _stub}
    assert has_element?(view, "#survey-form")

    send(stub, :reply)
    render_async(view, 1_000)
    assert has_element?(view, "#survey-sent")
  end

  test "ignores a send landing after the answers went out or the popup closed", %{conn: conn} do
    test_pid = self()

    SurveyFakes.stub_website(fn conn ->
      send(test_pid, :posted)
      Req.Test.json(conn, %{ok: true})
    end)

    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    open_survey(view)
    view |> form("#survey-form", survey: SurveyFakes.answers()) |> render_submit()
    render_async(view, 1_000)
    assert_received :posted

    render_hook(view, "submit-survey", %{"survey" => SurveyFakes.answers()})
    render_async(view, 1_000)
    assert has_element?(view, "#survey-sent")

    render_hook(view, "close-survey", %{})
    render_hook(view, "submit-survey", %{"survey" => SurveyFakes.answers()})
    render_async(view, 1_000)
    refute has_element?(view, "#survey-modal")
    refute_received :posted
  end

  test "shows a warning when the send fails, keeps the answers, and closing dismisses the survey",
       %{conn: conn} do
    SurveyFakes.stub_website(&Plug.Conn.send_resp(&1, 502, ""))
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    open_survey(view)

    view
    |> form("#survey-form", survey: SurveyFakes.answers())
    |> render_submit()

    render_async(view, 1_000)
    assert has_element?(view, "#survey-error")
    assert has_element?(view, "#survey-#{@scale["id"]} [value='#{@answer}'][checked]")

    view |> element("#survey-close") |> render_click()
    assert Survey.state(3) == "dismissed"
    open_survey(view)
    refute has_element?(view, "#survey-error")
    assert has_element?(view, "#survey-#{@scale["id"]} [value='#{@answer}'][checked]")
  end

  test "finishes a send when its page goes away mid-send, completing the survey", %{conn: conn} do
    SurveyFakes.stub_website(SurveyFakes.hold(&Req.Test.json(&1, %{ok: true})))

    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    open_survey(view)
    view |> form("#survey-form", survey: SurveyFakes.answers()) |> render_submit()
    assert_receive {:held, stub}
    sending = Process.monitor(stub)
    page = Process.monitor(view.pid)

    # LiveViewTest makes a redirected view wait for its async tasks, which the app's views don't.
    Process.flag(:trap_exit, true)
    Process.exit(view.pid, :kill)
    assert_receive {:DOWN, ^page, :process, _pid, :killed}
    send(stub, :reply)
    assert_receive {:DOWN, ^sending, :process, _pid, :normal}
    assert Survey.state(3) == "completed"
  end

  test "marks the survey connected on a node page, bumps 30 s and opens it 180 s after connecting, dismissing it once shown",
       %{conn: conn} do
    {:ok, _survey} = Survey.fetch()

    connected_for(5)
    {:ok, view, _html} = live(conn, @page)
    assert Survey.state(3) == "connected"
    refute has_element?(view, @bump)

    connected_for(31)
    {:ok, view, _html} = live(conn, @page)
    await_element(view, @bump)
    refute has_element?(view, "#survey-modal")

    connected_for(181)
    {:ok, view, _html} = live(conn, @page)
    open_queued_survey(view)
    assert Survey.state(3) == "connected"

    {:ok, reloaded, _html} = live(conn, @page)
    open_queued_survey(reloaded)
    render_hook(reloaded, "survey-shown", %{})
    assert Survey.state(3) == "dismissed"
  end

  test "opens the survey on the connect page after a 5 s connect", %{conn: conn} do
    {:ok, _survey} = Survey.fetch()
    connected_for(5)
    {:ok, _view, _html} = live(conn, @page)

    Fakes.put_session(nil)
    {:ok, view, _html} = live(conn, ~p"/")
    open_queued_survey(view)
  end

  test "stops bumping for good once the survey opens, and a dismissed survey still opens from the button",
       %{conn: conn} do
    {:ok, _survey} = Survey.fetch()
    connected_for(31)
    {:ok, view, _html} = live(conn, @page)
    await_element(view, @bump)

    open_survey(view)
    refute has_element?(view, @bump)
    assert Survey.state(3) == "dismissed"

    view |> element("#survey-close") |> render_click()
    assert Survey.state(3) == "dismissed"

    send(view.pid, :survey_nudge)
    send(view.pid, :survey_prompt)
    refute has_element?(view, "#survey-gate")
    refute has_element?(view, @bump)
    assert has_element?(view, "#open-survey")

    open_survey(view)
    assert has_element?(view, "#survey-modal")
    assert Survey.state(3) == "dismissed"
  end

  test "opens the Feedback modal from the sidebar with Report issue and Fill survey, and closes it",
       %{conn: conn} do
    {:ok, _survey} = Survey.fetch()
    {:ok, view, _html} = live(conn, @page)
    assert has_element?(view, "#sidebar-feedback[phx-click*='push_focus']")
    refute has_element?(view, "#feedback-modal")

    view |> element("#sidebar-feedback") |> render_click()

    assert has_element?(
             view,
             "#feedback-report-issue[href='https://github.com/software-mansion/voyager/issues/new/choose'][target=_blank]"
           )

    assert has_element?(view, "#feedback-fill-survey:not([disabled])")
    assert has_element?(view, "#feedback-modal[phx-window-keydown*='pop_focus']")

    for close <- ~w(#feedback-close #feedback-modal-backdrop #feedback-report-issue) do
      view |> element(close) |> render_click()
      refute has_element?(view, "#feedback-modal")
      view |> element("#sidebar-feedback") |> render_click()
    end

    view |> element("#feedback-modal") |> render_keydown(%{"key" => "Escape"})
    refute has_element?(view, "#feedback-modal")
  end

  test "fills the survey from the Feedback modal, also once completed, which it keeps",
       %{conn: conn} do
    {:ok, _survey} = Survey.fetch()
    {:ok, view, _html} = live(conn, @page)

    fill_survey_from_feedback(view)
    refute has_element?(view, "#feedback-modal")

    assert has_element?(
             view,
             "#survey-close[phx-click*='pop_focus'][phx-click*='#sidebar-feedback']"
           )

    view |> element("#survey-close") |> render_click()

    "completed" = Survey.advance(3, "completed")
    {:ok, view, _html} = live(conn, @page)
    refute has_element?(view, "#open-survey")

    fill_survey_from_feedback(view)
    render_hook(view, "survey-shown", %{})
    view |> element("#survey-close") |> render_click()
    assert Survey.state(3) == "completed"

    fill_survey_from_feedback(view)

    view
    |> form("#survey-form", survey: SurveyFakes.answers())
    |> render_submit()

    render_async(view, 1_000)
    assert has_element?(view, "#survey-done[phx-click*='#sidebar-feedback']")
    assert Survey.state(3) == "completed"
  end

  test "opens the survey once per version after the prompt delay since connecting, and closing dismisses it",
       %{conn: conn} do
    connected_for(181)
    {:ok, _survey} = Survey.fetch()

    {:ok, view, _html} = live(conn, @page)
    open_queued_survey(view)
    render_hook(view, "survey-shown", %{})
    assert Survey.state(3) == "dismissed"
    refute has_element?(view, @bump)

    {:ok, remounted, _html} = live(conn, @page)
    send(remounted.pid, :survey_prompt)
    refute has_element?(remounted, "#survey-gate")
    refute has_element?(remounted, "#survey-modal")
    assert has_element?(remounted, "#open-survey")
    refute has_element?(remounted, @bump)

    view |> element("#survey-close") |> render_click()
    refute has_element?(view, "#survey-modal")
    assert has_element?(view, "#open-survey")
    refute has_element?(view, @bump)
    assert Survey.state(3) == "dismissed"
  end

  test "opens the survey on the connect page while connected until it is shown, which dismisses it",
       %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, _survey} = Survey.fetch()
    {:ok, view, _html} = live(conn, ~p"/")
    refute has_element?(view, "#survey-gate")

    "connected" = Survey.advance(3, "connected")
    {:ok, view, _html} = live(conn, ~p"/")
    open_queued_survey(view)
    assert has_element?(view, "#survey-modal #survey-form")
    assert has_element?(view, "#survey-modal-box[phx-mounted*='#survey-title']")
    assert has_element?(view, "#survey-modal-box[phx-mounted*='survey-shown']")
    assert has_element?(view, "#survey-close[phx-click*='#connect-title']")
    refute has_element?(view, "#survey-modal-backdrop")
    assert has_element?(view, "#connect-title[tabindex='-1']")

    {:ok, reconnected, _html} = live(conn, ~p"/")
    assert has_element?(reconnected, "#survey-gate")
    assert Survey.state(3) == "connected"

    render_hook(view, "survey-shown", %{})
    assert Survey.state(3) == "dismissed"
    {:ok, remounted, _html} = live(conn, ~p"/")
    refute has_element?(remounted, "#survey-gate")

    view |> element("#survey-close") |> render_click()
    refute has_element?(view, "#survey-modal")
    assert Survey.state(3) == "dismissed"
  end

  test "opens the survey on the connect page once the launch fetch returns it while connected",
       %{conn: conn} do
    Fakes.put_session(nil)
    "connected" = Survey.advance(3, "connected")
    {:ok, view, _html} = live(conn, ~p"/")
    render_async(view, 1_000)
    open_queued_survey(view)

    view
    |> form("#survey-form", survey: SurveyFakes.answers())
    |> render_submit()

    render_async(view, 1_000)
    assert has_element?(view, "#survey-modal #survey-sent")
    assert Survey.state(3) == "completed"

    view |> element("#survey-done") |> render_click()
    refute has_element?(view, "#survey-modal")
  end

  test "takes the survey from the connect page tab, disabled while connecting, then hides the tab",
       %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, view, _html} = live(conn, ~p"/")
    render_async(view, 1_000)
    assert has_element?(view, "#take-survey-btn[phx-click*='push_focus']:not([disabled])")
    send(view.pid, {:node_connecting, "x@h"})
    assert has_element?(view, "#take-survey-btn[disabled]")
    send(view.pid, {:node_connect_failed, "x@h", {:unknown_host_key, nil}})

    view |> element("#take-survey-btn") |> render_click()
    render_async(view, 1_000)
    render_hook(view, "survey-shown", %{})

    view
    |> form("#survey-form", survey: SurveyFakes.answers())
    |> render_submit()

    render_async(view, 1_000)
    assert Survey.state(3) == "completed"
    assert has_element?(view, "#survey-tab")

    view |> element("#survey-done") |> render_click()
    refute has_element?(view, "#survey-modal")
    refute has_element?(view, "#survey-tab")
  end

  test "doesn't open a connect page survey whose check returns after a connect started",
       %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, view, _html} = live(conn, ~p"/")
    render_async(view, 1_000)
    Req.Test.stub(Survey, SurveyFakes.hold(&Req.Test.json(&1, SurveyFakes.survey_json())))

    view |> element("#take-survey-btn") |> render_click()
    assert_receive {:held, stub}
    send(view.pid, {:node_connecting, "x@h"})
    send(stub, :reply)
    render_async(view, 1_000)
    refute has_element?(view, "#survey-modal")
  end

  test "doesn't open the survey on the connect page once it is dismissed or completed",
       %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, _survey} = Survey.fetch()

    for state <- ~w(dismissed completed) do
      ^state = Survey.advance(3, state)
      {:ok, view, _html} = live(conn, ~p"/")
      refute has_element?(view, "#survey-gate")
    end
  end

  test "queues the survey on the connect page when its node disconnects there", %{conn: conn} do
    {:ok, _survey} = Survey.fetch()
    "connected" = Survey.advance(3, "connected")
    {:ok, view, _html} = live(conn, ~p"/")
    refute has_element?(view, "#survey-gate")

    Fakes.put_session(nil)
    send(view.pid, {:node_disconnected, :demo@localhost, nil})
    open_queued_survey(view)
  end

  test "drops a queued survey on the connect page when a connect starts, ignoring the gate's open, still connected",
       %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, _survey} = Survey.fetch()
    "connected" = Survey.advance(3, "connected")
    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#survey-gate")

    send(view.pid, {:node_connecting, "x@h"})
    refute has_element?(view, "#survey-gate")
    render_hook(view, "open-queued-survey", %{})
    refute has_element?(view, "#survey-modal")
    assert Survey.prompt?(3)
  end

  test "queues the survey on the connect page again when a connect fails", %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, _survey} = Survey.fetch()
    "connected" = Survey.advance(3, "connected")
    {:ok, view, _html} = live(conn, ~p"/")
    await_element(view, "#survey-gate")

    send(view.pid, {:node_connecting, "x@h"})
    refute has_element?(view, "#survey-gate")
    send(view.pid, {:node_connect_failed, "x@h", :node_connect_failed})
    open_queued_survey(view)
  end

  test "drops a queued survey on the connect page when its refetch fails", %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, _survey} = Survey.fetch()
    "connected" = Survey.advance(3, "connected")
    {:ok, view, _html} = live(conn, ~p"/")
    await_element(view, "#survey-gate")
    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 502, ""))

    render_hook(view, "open-queued-survey", %{})
    render_async(view, 1_000)
    refute has_element?(view, "#survey-gate")
    refute has_element?(view, "#survey-modal")
  end

  test "fetches nothing for a survey open landing mid-connect", %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, view, _html} = live(conn, ~p"/")
    render_async(view, 1_000)
    test_pid = self()

    Req.Test.stub(Survey, fn conn ->
      send(test_pid, :fetching)
      Req.Test.json(conn, SurveyFakes.survey_json())
    end)

    send(view.pid, {:node_connecting, "x@h"})
    render_hook(view, "open-survey", %{})
    refute_receive :fetching
    refute has_element?(view, "#survey-modal")
  end

  test "closes a connect page survey opened just before a connect started, still connected",
       %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, _survey} = Survey.fetch()
    "connected" = Survey.advance(3, "connected")
    {:ok, view, _html} = live(conn, ~p"/")
    render_hook(view, "open-survey", %{})
    render_async(view, 1_000)
    assert has_element?(view, "#survey-modal")

    send(view.pid, {:node_connecting, "x@h"})
    render_hook(view, "survey-shown", %{})
    refute has_element?(view, "#survey-modal")
    assert Survey.prompt?(3)
  end

  test "opens the survey on the connect page only once the update popup closes", %{conn: conn} do
    Fakes.put_session(nil)
    put_update_popup()
    {:ok, _survey} = Survey.fetch()
    "connected" = Survey.advance(3, "connected")

    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#app-update-modal")
    assert Survey.prompt?(3)

    view |> element("#dismiss-app-update") |> render_click()
    refute has_element?(view, "#app-update-modal")
    open_queued_survey(view)
  end

  test "keeps a shown survey on the connect page over a late update popup, which waits until it closes",
       %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, _survey} = Survey.fetch()
    "connected" = Survey.advance(3, "connected")
    {:ok, view, _html} = live(conn, ~p"/")
    open_queued_survey(view)
    render_hook(view, "survey-shown", %{})

    send(view.pid, {:app_update, %{version: "9.9.9", status: :available, popup?: true}})
    assert has_element?(view, "#survey-modal #survey-form")
    refute has_element?(view, "#app-update-modal")

    view |> element("#survey-close") |> render_click()
    refute has_element?(view, "#survey-modal")
    assert has_element?(view, "#app-update-modal")
  end

  test "keeps a late update popup hidden until the Feedback modal closes", %{conn: conn} do
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    view |> element("#sidebar-feedback") |> render_click()

    send(view.pid, {:app_update, %{version: "9.9.9", status: :available, popup?: true}})
    assert has_element?(view, "#feedback-modal")
    refute has_element?(view, "#app-update-modal")

    view |> element("#feedback-close") |> render_click()
    assert has_element?(view, "#app-update-modal")
  end

  test "shows one popup at a time on node pages, whichever reached the screen first",
       %{conn: conn} do
    update = put_update_popup()
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)

    view |> element("#open-survey") |> render_click()
    assert has_element?(view, "#app-update-modal")
    refute has_element?(view, "#survey-modal")

    view |> element("#dismiss-app-update") |> render_click()
    assert has_element?(view, "#survey-modal")
    render_hook(view, "survey-shown", %{})

    send(view.pid, {:app_update, update})
    assert has_element?(view, "#survey-modal #survey-form")
    refute has_element?(view, "#app-update-modal")
  end

  test "queues an automatically opened survey without showing it until the gate opens it",
       %{conn: conn} do
    connected_for(181)
    {:ok, _survey} = Survey.fetch()
    {:ok, view, _html} = live(conn, @page)
    await_element(view, "#survey-gate[phx-hook][data-on-open=open-queued-survey]")
    refute has_element?(view, "#survey-modal")
    assert Survey.state(3) == "connected"

    view |> element("#open-survey") |> render_click()
    render_async(view, 1_000)
    assert has_element?(view, "#survey-modal")
    refute has_element?(view, "#survey-gate")
    send(view.pid, :survey_prompt)
    refute has_element?(view, "#survey-gate")

    view |> element("#survey-close") |> render_click()
    render_hook(view, "open-queued-survey", %{})
    render_async(view, 1_000)
    refute has_element?(view, "#survey-modal")
  end

  test "bumps the survey button when the fetch returns after the nudge delay", %{conn: conn} do
    Req.Test.stub(Survey, SurveyFakes.hold(&Req.Test.json(&1, SurveyFakes.survey_json())))

    connected_for(31)
    {:ok, view, _html} = live(conn, @page)
    assert_receive {:held, stub}
    refute has_element?(view, "#open-survey")

    send(stub, :reply)
    render_async(view, 1_000)
    await_element(view, @bump)
  end

  test "schedules no timers while no survey is available", %{conn: conn} do
    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 502, ""))
    connected_for(181)
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)

    refute has_element?(view, "#survey-gate")
    refute has_element?(view, "#open-survey")
    assert Survey.state(3) == "new"
  end

  test "skips the connect page offer while a node is connecting, without waiting on NodeSession",
       %{conn: conn} do
    Fakes.put_session(nil)
    "connected" = Survey.advance(3, "connected")
    Req.Test.stub(Survey, SurveyFakes.hold(&Req.Test.json(&1, SurveyFakes.survey_json())))

    {:ok, view, _html} = live(conn, ~p"/")
    assert_receive {:held, stub}
    send(view.pid, {:node_connecting, "slow@host"})
    :ok = :sys.suspend(NodeSession)
    on_exit(fn -> :sys.resume(NodeSession) end)

    send(stub, :reply)
    render_async(view, 1_000)
    refute has_element?(view, "#survey-gate")
    assert Survey.prompt?(3)
  end

  defp put_update_popup do
    previous = :sys.get_state(AppUpdater)
    update = %{version: "9.9.9", status: :available, popup?: true}
    :sys.replace_state(AppUpdater, &%{&1 | update: update})
    on_exit(fn -> :sys.replace_state(AppUpdater, fn _state -> previous end) end)
    update
  end

  defp open_queued_survey(view) do
    await_element(view, "#survey-gate")
    refute has_element?(view, "#survey-modal")
    render_hook(view, "open-queued-survey", %{})
    render_async(view, 1_000)
    assert has_element?(view, "#survey-modal")
  end

  defp fill_survey_from_feedback(view) do
    view |> element("#sidebar-feedback") |> render_click()
    view |> element("#feedback-fill-survey") |> render_click()
    render_async(view, 1_000)
    assert has_element?(view, "#survey-modal")
  end

  defp open_survey(view) do
    view |> element("#open-survey") |> render_click()
    render_async(view, 1_000)
    render_hook(view, "survey-shown", %{})
  end

  defp connected_for(seconds) do
    connected_at = DateTime.add(DateTime.utc_now(), -seconds, :second)
    Fakes.put_session(Fakes.node_session(node_name: "demo@localhost", connected_at: connected_at))
  end
end
