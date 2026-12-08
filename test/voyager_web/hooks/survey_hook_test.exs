defmodule VoyagerWeb.Hooks.SurveyHookTest do
  # async: false because the test replaces the app's NodeSession and AppUpdater state and the survey cache.
  use VoyagerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Voyager.TestUtils, only: [reset_cached_setting: 1, await_element: 2]

  alias Voyager.Fakes
  alias Voyager.Services.AppUpdater
  alias Voyager.Services.Survey
  alias Voyager.SurveyFakes

  @page "/node/demo@localhost/sockets"
  @bump "#open-survey[class*='motion-safe:animate-bump']"

  setup do
    Fakes.connect_node!(Fakes.node_session(node_name: "demo@localhost"))
    SurveyFakes.stub_website()
    reset_cached_setting({Survey, :survey})
    reset_cached_setting({Survey, :offered})
  end

  test "takes the website's survey from the survey button, then hides the button",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)

    assert has_element?(view, "#open-survey-dot")
    open_survey(view)
    assert has_element?(view, "#survey-enjoyment-missing")
    assert has_element?(view, "#survey_feedback[maxlength='2000']")

    view
    |> form("#survey-form", survey: %{choices: %{enjoyment: "4"}})
    |> render_change()

    refute has_element?(view, "#survey-enjoyment-missing")
    refute has_element?(view, "#survey-form button[type=submit]:not([disabled])")

    view
    |> form("#survey-form", survey: %{choices: %{enjoyment: "4"}})
    |> render_submit()

    render_async(view, 1_000)
    assert has_element?(view, "#survey-sent")
    assert Survey.state(3) == "completed"
    assert has_element?(view, "#main-content[tabindex='-1']")
    assert has_element?(view, "#survey-done[phx-click*='#main-content']")

    view |> element("#survey-done") |> render_click()
    refute has_element?(view, "#survey-modal")
    refute has_element?(view, "#open-survey")
  end

  test "renders each question on its own page, the scale first with its end labels",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    open_survey(view)

    for {id, step} <-
          Enum.with_index(~w(enjoyment connect_targets blockers missing_features feedback), 1) do
      assert has_element?(view, "#survey-step-#{step} #survey-#{id}")
    end

    refute has_element?(view, "#survey-step-1.invisible")
    assert has_element?(view, "#survey-step-2.invisible")
    refute has_element?(view, "#survey-steps[tabindex]")
    assert has_element?(view, "#survey-step-2-next[phx-click*='tabindex']")
    assert has_element?(view, "#survey_enjoyment-0[type=radio][value='1']")
    assert has_element?(view, "#survey_enjoyment-0[aria-describedby='survey_enjoyment-min']")
    assert has_element?(view, "#survey_enjoyment-4[aria-describedby='survey_enjoyment-max']")
    assert has_element?(view, "#survey_enjoyment-min", "Not at all")
    assert has_element?(view, "#survey_enjoyment-max", "A lot")
    assert has_element?(view, "#survey-connect_targets-limit")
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
    assert has_element?(view, "#survey-step-5-back")
    refute has_element?(view, "#survey-step-5-next")
    assert has_element?(view, "#survey-step-5 #survey-submit")

    view |> form("#survey-form", survey: %{choices: %{enjoyment: "2"}}) |> render_change()
    refute has_element?(view, "#survey-step-1-next[aria-disabled]")
    refute has_element?(view, "#survey-step-1-hint")
    assert has_element?(view, "#survey_enjoyment-1[checked]")
  end

  test "caps a question's picks at its max, keeping the earlier ones", %{conn: conn} do
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    open_survey(view)
    assert has_element?(view, "#survey-blockers-limit")
    refute has_element?(view, "#survey_blockers-0[disabled]")

    view
    |> form("#survey-form",
      survey: %{choices: %{blockers: ["Slow on my nodes", "License or price"]}}
    )
    |> render_change()

    assert has_element?(view, "#survey_blockers-0[disabled]")
    refute has_element?(view, "#survey_blockers-1[disabled]")
    refute has_element?(view, "#survey_blockers-3[disabled]")
    assert has_element?(view, "#survey-blockers-picked[aria-live=polite]")
    refute has_element?(view, "#survey_missing_features-0[disabled]")

    view
    |> element("#survey-form")
    |> render_change(%{
      "survey" => %{
        "choices" => %{
          "blockers" => ["Connecting to my nodes", "Slow on my nodes", "License or price"]
        }
      }
    })

    refute has_element?(view, "#survey_blockers-0[checked]")
    assert has_element?(view, "#survey_blockers-1[checked]")
    assert has_element?(view, "#survey_blockers-3[checked]")
  end

  test "offers no survey when the website serves an empty one", %{conn: conn} do
    Req.Test.stub(Survey, &Req.Test.json(&1, %{"version" => 2, "questions" => []}))
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    refute has_element?(view, "#open-survey")

    render_hook(view, "open-survey", %{})
    render_hook(view, "survey-shown", %{})
    render_hook(view, "close-survey", %{})
    render_hook(view, "submit-survey", %{"survey" => %{"choices" => %{"enjoyment" => "4"}}})
    refute has_element?(view, "#survey-modal")
  end

  test "hides the survey button when the fetch fails, and skips the fetch on later mounts",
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
  end

  test "ignores a second send and closing while the first send is in flight", %{conn: conn} do
    test_pid = self()

    SurveyFakes.stub_website(fn conn ->
      send(test_pid, {:sending, self()})
      receive do: (:reply -> Req.Test.json(conn, %{ok: true}))
    end)

    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    open_survey(view)
    survey_form = form(view, "#survey-form", survey: %{choices: %{enjoyment: "3"}})
    render_submit(survey_form)
    assert_receive {:sending, stub}
    assert has_element?(view, "#survey-close[disabled]")
    assert has_element?(view, "#survey-submit[aria-disabled]")
    refute has_element?(view, "#survey-submit[disabled]")

    render_submit(survey_form)
    render_hook(view, "close-survey", %{})
    refute_receive {:sending, _stub}
    assert has_element?(view, "#survey-form")

    send(stub, :reply)
    render_async(view, 1_000)
    assert has_element?(view, "#survey-sent")
  end

  test "shows a warning when the send fails, keeps the answers, and closing dismisses the survey",
       %{conn: conn} do
    SurveyFakes.stub_website(&Plug.Conn.send_resp(&1, 502, ""))
    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    open_survey(view)

    view
    |> form("#survey-form", survey: %{choices: %{enjoyment: "4"}})
    |> render_submit()

    render_async(view, 1_000)
    assert has_element?(view, "#survey-error")
    assert has_element?(view, "#survey_enjoyment-3[checked]")

    view |> element("#survey-close") |> render_click()
    assert Survey.state(3) == "dismissed"
    open_survey(view)
    refute has_element?(view, "#survey-error")
    assert has_element?(view, "#survey_enjoyment-3[checked]")
  end

  test "finishes a send when its page goes away mid-send, completing the survey", %{conn: conn} do
    test_pid = self()

    SurveyFakes.stub_website(fn conn ->
      send(test_pid, {:sending, self()})
      receive do: (:reply -> Req.Test.json(conn, %{ok: true}))
    end)

    {:ok, view, _html} = live(conn, @page)
    render_async(view, 1_000)
    open_survey(view)
    view |> form("#survey-form", survey: %{choices: %{enjoyment: "3"}}) |> render_submit()
    assert_receive {:sending, stub}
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

  test "bumps 30 s and opens the survey 180 s after connecting by default, until it is shown",
       %{conn: conn} do
    {:ok, _survey} = Survey.fetch()

    connected_for(31)
    {:ok, view, _html} = live(conn, @page)
    await_element(view, @bump)
    refute has_element?(view, "#survey-modal")

    connected_for(181)
    {:ok, view, _html} = live(conn, @page)
    await_element(view, "#survey-modal")
    assert Survey.state(3) == "nudged"

    {:ok, reloaded, _html} = live(conn, @page)
    await_element(reloaded, "#survey-modal")
    render_hook(reloaded, "survey-shown", %{})
    assert Survey.state(3) == "prompted"
  end

  test "bumps the survey button only while nudged, and hides it once completed",
       %{conn: conn} do
    {:ok, _survey} = Survey.fetch()

    for {state, bump?} <- [
          {"new", false},
          {"nudged", true},
          {"prompted", false},
          {"dismissed", false}
        ] do
      ^state = Survey.advance(3, state)
      {:ok, view, _html} = live(conn, @page)
      assert has_element?(view, "#open-survey-dot")
      assert has_element?(view, @bump) == bump?
      refute has_element?(view, "#survey-modal")
    end

    "completed" = Survey.advance(3, "completed")
    {:ok, view, _html} = live(conn, @page)
    refute has_element?(view, "#open-survey")
  end

  test "stops bumping for good once the survey opens, and a dismissed survey still opens from the button",
       %{conn: conn} do
    {:ok, _survey} = Survey.fetch()
    "nudged" = Survey.advance(3, "nudged")
    {:ok, view, _html} = live(conn, @page)
    assert has_element?(view, @bump)

    open_survey(view)
    refute has_element?(view, @bump)
    assert Survey.state(3) == "prompted"

    view |> element("#survey-close") |> render_click()
    assert Survey.state(3) == "dismissed"

    send(view.pid, :survey_nudge)
    send(view.pid, :survey_prompt)
    refute has_element?(view, "#survey-modal")
    refute has_element?(view, @bump)
    assert has_element?(view, "#open-survey-dot")

    open_survey(view)
    assert has_element?(view, "#survey-modal")
    assert Survey.state(3) == "dismissed"
  end

  test "opens the survey once per version after the prompt delay since connecting, and closing dismisses it",
       %{conn: conn} do
    connected_for(181)
    {:ok, _survey} = Survey.fetch()

    {:ok, view, _html} = live(conn, @page)
    await_element(view, "#survey-modal")
    render_hook(view, "survey-shown", %{})
    assert Survey.state(3) == "prompted"
    refute has_element?(view, @bump)

    {:ok, remounted, _html} = live(conn, @page)
    send(remounted.pid, :survey_prompt)
    refute has_element?(remounted, "#survey-modal")
    assert has_element?(remounted, "#open-survey[data-nudge=dot]")

    view |> element("#survey-modal-backdrop") |> render_click()
    refute has_element?(view, "#survey-modal")
    assert has_element?(view, "#open-survey[data-nudge=dot]")
    refute has_element?(view, @bump)
    assert Survey.state(3) == "dismissed"
  end

  test "opens the survey on the connect page while nudged until it was shown there, and closing dismisses it",
       %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, _survey} = Survey.fetch()
    {:ok, view, _html} = live(conn, ~p"/")
    refute has_element?(view, "#survey-modal")

    "nudged" = Survey.advance(3, "nudged")
    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#survey-modal #survey-form")
    assert has_element?(view, "#survey-modal-box[phx-mounted*='#survey-title']")
    assert has_element?(view, "#survey-modal-box[phx-mounted*='survey-shown']")
    assert has_element?(view, "#survey-close[phx-click*='#connect-title']")
    assert has_element?(view, "#connect-title[tabindex='-1']")

    {:ok, reconnected, _html} = live(conn, ~p"/")
    assert has_element?(reconnected, "#survey-modal")
    assert Survey.state(3) == "nudged"

    render_hook(view, "survey-shown", %{})
    assert Survey.state(3) == "prompted"
    {:ok, remounted, _html} = live(conn, ~p"/")
    refute has_element?(remounted, "#survey-modal")

    view |> element("#survey-modal-backdrop") |> render_click()
    refute has_element?(view, "#survey-modal")
    assert Survey.state(3) == "dismissed"
  end

  test "opens the survey on the connect page once the launch fetch returns it while prompted",
       %{conn: conn} do
    Fakes.put_session(nil)
    "prompted" = Survey.advance(3, "prompted")
    {:ok, view, _html} = live(conn, ~p"/")
    render_async(view, 1_000)
    assert has_element?(view, "#survey-modal")

    view
    |> form("#survey-form", survey: %{choices: %{enjoyment: "4"}})
    |> render_submit()

    render_async(view, 1_000)
    assert has_element?(view, "#survey-modal #survey-sent")
    assert Survey.state(3) == "completed"

    view |> element("#survey-done") |> render_click()
    refute has_element?(view, "#survey-modal")
  end

  test "doesn't open the survey on the connect page once it is dismissed or completed",
       %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, _survey} = Survey.fetch()

    for state <- ~w(dismissed completed) do
      ^state = Survey.advance(3, state)
      {:ok, view, _html} = live(conn, ~p"/")
      refute has_element?(view, "#survey-modal")
    end
  end

  test "doesn't open the survey on the connect page while a node is connected", %{conn: conn} do
    {:ok, _survey} = Survey.fetch()
    "nudged" = Survey.advance(3, "nudged")

    {:ok, view, _html} = live(conn, ~p"/")
    refute has_element?(view, "#survey-modal")
    assert Survey.offer?(3)
  end

  test "opens the survey on the connect page only once the update popup closes", %{conn: conn} do
    Fakes.put_session(nil)
    previous = :sys.get_state(AppUpdater)
    update = %{version: "9.9.9", status: :available, popup?: true}
    :sys.replace_state(AppUpdater, &%{&1 | update: update})
    on_exit(fn -> :sys.replace_state(AppUpdater, fn _state -> previous end) end)
    {:ok, _survey} = Survey.fetch()
    "nudged" = Survey.advance(3, "nudged")

    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#app-update-modal")
    refute has_element?(view, "#survey-modal")

    assert Survey.offer?(3)

    view |> element("#dismiss-app-update") |> render_click()
    refute has_element?(view, "#app-update-modal")
    assert has_element?(view, "#survey-modal")
  end

  test "keeps a shown survey on the connect page over a late update popup, which waits until it closes",
       %{conn: conn} do
    Fakes.put_session(nil)
    {:ok, _survey} = Survey.fetch()
    "nudged" = Survey.advance(3, "nudged")
    {:ok, view, _html} = live(conn, ~p"/")
    render_hook(view, "survey-shown", %{})

    send(view.pid, {:app_update, %{version: "9.9.9", status: :available, popup?: true}})
    assert has_element?(view, "#survey-modal #survey-form")
    refute has_element?(view, "#app-update-modal")

    view |> element("#survey-modal-backdrop") |> render_click()
    refute has_element?(view, "#survey-modal")
    assert has_element?(view, "#app-update-modal")
  end

  defp open_survey(view) do
    view |> element("#open-survey") |> render_click()
    render_hook(view, "survey-shown", %{})
  end

  defp connected_for(seconds) do
    connected_at = DateTime.add(DateTime.utc_now(), -seconds, :second)
    Fakes.put_session(Fakes.node_session(node_name: "demo@localhost", connected_at: connected_at))
  end
end
