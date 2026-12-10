defmodule VoyagerWeb.Hooks.SurveyHook do
  @moduledoc """
  `on_mount` hook behind the survey button, the Feedback modal and the survey popup. Assigns
  `@survey` (nil while unavailable), `@survey_popup` (`:closed`, `:queued` when opened
  automatically and waiting for the gate's `"open-queued-survey"`, `:open`, or `:shown` once on
  screen), `@feedback_open?`, `@survey_form`, `@survey_status` and `@survey_nudge`, and handles
  `"open-feedback"`, `"close-feedback"`, `"open-survey"` and `"open-queued-survey"` (both refetch
  the survey first and open it only if the website answers), `"survey-shown"` (pushed once the
  popup is on screen), `"validate-survey"`, `"submit-survey"` and `"close-survey"`.
  """

  import Phoenix.LiveView
  import Phoenix.Component
  import VoyagerWeb.Helpers

  alias Voyager.NodeSession.Session
  alias Voyager.Services.Survey

  @nudge_ms 30_000
  @prompt_ms 180_000

  def on_mount(:default, _params, _session, socket) do
    socket
    |> assign(
      survey_popup: :closed,
      feedback_open?: false,
      survey_opening?: false,
      survey_bump?: false
    )
    |> assign_survey(Survey.cached())
    |> reset_survey()
    |> request_offer()
    |> refresh_survey()
    |> schedule_timers()
    |> attach_hook(:survey_events, :handle_event, &handle_event/3)
    |> attach_hook(:survey_async, :handle_async, &handle_async/3)
    |> attach_hook(:survey_timers, :handle_info, &handle_info/2)
    |> cont()
  end

  defp handle_event("open-feedback", _params, %{assigns: %{survey: nil}} = socket) do
    socket
    |> assign(:feedback_open?, true)
    |> fetch_survey()
    |> halt()
  end

  defp handle_event("open-feedback", _params, socket),
    do: {:halt, assign(socket, :feedback_open?, true)}

  defp handle_event("close-feedback", _params, socket),
    do: {:halt, assign(socket, :feedback_open?, false)}

  defp handle_event(event, _params, %{assigns: %{survey: nil}} = socket)
       when event in [
              "open-survey",
              "open-queued-survey",
              "survey-shown",
              "validate-survey",
              "submit-survey",
              "close-survey"
            ],
       do: {:halt, socket}

  # A click landing before the re-render that disables the connect page's button would fetch mid-connect.
  defp handle_event("open-survey", _params, %{assigns: %{connecting?: true}} = socket),
    do: {:halt, socket}

  # A connect start or a survey button click can dequeue the popup before the gate's push lands.
  defp handle_event("open-queued-survey", _params, %{assigns: %{survey_popup: popup}} = socket)
       when popup != :queued,
       do: {:halt, socket}

  defp handle_event(event, _params, socket) when event in ["open-survey", "open-queued-survey"] do
    socket
    |> assign(:survey_opening?, true)
    |> fetch_survey()
    |> halt()
  end

  defp handle_event("survey-shown", _params, %{assigns: %{survey_popup: :open}} = socket) do
    socket
    |> assign(:survey_popup, :shown)
    |> advance("dismissed")
    |> halt()
  end

  # A popup closed before its mount reported in, e.g. by a connect starting, stays closed.
  defp handle_event("survey-shown", _params, socket), do: {:halt, socket}

  # A send in flight finishes first, so it can't go out twice and its result has a popup to show in.
  defp handle_event(event, _params, %{assigns: %{survey_status: :sending}} = socket)
       when event in ["submit-survey", "close-survey"],
       do: {:halt, socket}

  # A click landing after the send finished or the popup closed would send the answers again.
  defp handle_event(
         "submit-survey",
         _params,
         %{assigns: %{survey_popup: popup, survey_status: status}} = socket
       )
       when popup not in [:open, :shown] or status == :sent,
       do: {:halt, socket}

  defp handle_event("close-survey", _params, %{assigns: %{survey_status: :sent}} = socket) do
    socket
    |> assign(:survey_popup, :closed)
    |> assign_survey(socket.assigns.survey)
    |> reset_survey()
    |> halt()
  end

  defp handle_event("close-survey", _params, socket) do
    socket
    |> assign(survey_popup: :closed, survey_status: :idle)
    |> advance("dismissed")
    |> halt()
  end

  # Clicks landing in one tick can tick more boxes than `max` before the re-render disables the rest.
  defp handle_event("validate-survey", params, %{assigns: assigns} = socket) do
    answers = Survey.cap_picks(assigns.survey, survey_params(params), assigns.survey_form.params)
    {:halt, assign_form(socket, answers)}
  end

  defp handle_event("submit-survey", params, %{assigns: %{survey: survey}} = socket) do
    answers = survey_params(params)

    socket
    |> assign(:survey_status, :sending)
    |> assign_form(answers)
    |> start_async(:survey_submit, fn -> submit_detached(survey, answers) end)
    |> halt()
  end

  defp handle_event(_event, _params, socket), do: {:cont, socket}

  defp handle_async(:survey_fetch, {:ok, {:ok, survey}}, %{assigns: %{survey: previous}} = socket) do
    socket
    |> assign_survey(survey)
    |> offer_survey()
    |> schedule_timers(previous)
    |> open_checked_survey()
    |> halt()
  end

  defp handle_async(:survey_fetch, _failure, socket) do
    socket
    |> assign_survey(nil)
    |> assign(survey_popup: :closed, survey_opening?: false)
    |> halt()
  end

  defp handle_async(:survey_submit, {:ok, :ok}, socket),
    do: {:halt, assign(socket, :survey_status, :sent)}

  defp handle_async(:survey_submit, _failure, socket),
    do: {:halt, assign(socket, :survey_status, :error)}

  defp handle_async(_name, _result, socket), do: {:cont, socket}

  # A refresh failing after mount leaves the timers it scheduled with no survey.
  defp handle_info(message, %{assigns: %{survey: nil}} = socket)
       when message in [:survey_nudge, :survey_prompt],
       do: {:halt, socket}

  defp handle_info(:survey_nudge, %{assigns: %{survey: %{version: version}}} = socket) do
    socket
    |> assign(:survey_bump?, true)
    |> assign_state(Survey.state(version))
    |> halt()
  end

  defp handle_info(:survey_prompt, %{assigns: %{survey: %{version: version}}} = socket),
    do: {:halt, if(Survey.prompt?(version), do: queue_survey(socket), else: socket)}

  defp handle_info(:survey_offer, socket), do: {:halt, offer_survey(socket)}

  # A queued or connect page survey would open over the connect; a disconnect or failed connect offers it again.
  defp handle_info(
         {:node_connecting, _node_name},
         %{assigns: %{survey_popup: popup} = assigns} = socket
       )
       when popup == :queued or (popup == :open and not is_map_key(assigns, :session)),
       do: {:cont, assign(socket, :survey_popup, :closed)}

  defp handle_info({event, _node, _reason}, socket)
       when event in [:node_disconnected, :nodedown, :node_connect_failed],
       do: {:cont, request_offer(socket)}

  defp handle_info(_message, socket), do: {:cont, socket}

  defp refresh_survey(socket) do
    if connected?(socket) and not Survey.fresh?(),
      do: fetch_survey(socket),
      else: socket
  end

  # One key for every fetch: a newer one drops an older one's result, which can't clear an opened survey.
  defp fetch_survey(socket), do: start_async(socket, :survey_fetch, &Survey.fetch/0)

  defp open_checked_survey(%{assigns: %{survey_opening?: false}} = socket), do: socket

  # A connect starting during the check would get the popup over it.
  defp open_checked_survey(%{assigns: %{connecting?: true}} = socket),
    do: assign(socket, :survey_opening?, false)

  defp open_checked_survey(socket),
    do: assign(socket, survey_popup: :open, feedback_open?: false, survey_opening?: false)

  defp schedule_timers(
         %{assigns: %{survey: %{}, session: %Session{connected_at: connected_at}}} = socket
       ) do
    if connected?(socket) do
      elapsed = DateTime.diff(DateTime.utc_now(), connected_at, :millisecond)
      Process.send_after(self(), :survey_nudge, max(@nudge_ms - elapsed, 0))
      Process.send_after(self(), :survey_prompt, max(@prompt_ms - elapsed, 0))
    end

    socket
  end

  defp schedule_timers(socket), do: socket

  # Mount scheduled them already for a survey it had cached.
  defp schedule_timers(socket, nil = _previous), do: schedule_timers(socket)
  defp schedule_timers(socket, _previous), do: socket

  # ConnectLive assigns its node session after on_mount, and its connect state after this hook sees the event.
  defp request_offer(socket) do
    if offer_page?(socket) and connected?(socket), do: send(self(), :survey_offer)
    socket
  end

  # Reads ConnectLive's assigns rather than calling NodeSession, which blocks for a whole connect.
  defp offer_survey(
         %{assigns: %{survey: %{version: version}, connected_session: nil, connecting?: false}} =
           socket
       ) do
    if Survey.prompt?(version), do: queue_survey(socket), else: socket
  end

  defp offer_survey(socket), do: socket

  defp queue_survey(%{assigns: %{survey_popup: :closed}} = socket),
    do: assign(socket, :survey_popup, :queued)

  defp queue_survey(socket), do: socket

  # Only node pages have a session: they mark the survey connected and open it from their timers.
  defp offer_page?(socket), do: not Map.has_key?(socket.assigns, :session)

  # start_async links its task to the view even under a supervisor; a redirect mid-send must not kill the send.
  defp submit_detached(survey, answers) do
    Voyager.TaskSupervisor
    |> Task.Supervisor.async_nolink(fn -> Survey.submit(survey, answers) end)
    |> Task.await(:infinity)
  end

  defp advance(socket, state),
    do: assign_state(socket, Survey.advance(socket.assigns.survey.version, state))

  defp survey_params(%{"survey" => %{} = params}), do: params
  defp survey_params(_params), do: %{}

  defp assign_survey(socket, nil), do: assign(socket, survey: nil, survey_nudge: :none)

  defp assign_survey(socket, survey) do
    state =
      if offer_page?(socket),
        do: Survey.state(survey.version),
        else: Survey.advance(survey.version, "connected")

    socket
    |> assign(:survey, survey)
    |> assign_state(state)
  end

  defp assign_state(socket, state),
    do: assign(socket, :survey_nudge, Survey.nudge(state, socket.assigns.survey_bump?))

  defp reset_survey(socket) do
    socket
    |> assign(:survey_status, :idle)
    |> assign_form(%{})
  end

  defp assign_form(socket, answers),
    do: assign(socket, :survey_form, to_form(answers, as: :survey))
end
