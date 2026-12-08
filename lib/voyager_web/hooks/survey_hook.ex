defmodule VoyagerWeb.Hooks.SurveyHook do
  @moduledoc """
  `on_mount` hook behind the survey button and popup. Assigns `@survey` (nil
  while unavailable), `@survey_open?`, `@survey_shown?`, `@survey_form`,
  `@survey_status` and `@survey_nudge`, and handles `"open-survey"`,
  `"survey-shown"` (pushed once the popup is on screen), `"validate-survey"`,
  `"submit-survey"` and `"close-survey"`.
  """

  import Phoenix.LiveView
  import Phoenix.Component
  import VoyagerWeb.Helpers

  alias Voyager.NodeSession
  alias Voyager.NodeSession.Session
  alias Voyager.Services.Survey

  @nudge_ms 30_000
  @prompt_ms 180_000

  def on_mount(:default, _params, _session, socket) do
    socket
    |> assign(survey_open?: false, survey_shown?: false)
    |> assign_survey(Survey.cached())
    |> reset_survey()
    |> offer_survey()
    |> fetch_missing_survey()
    |> schedule_timers()
    |> attach_hook(:survey_events, :handle_event, &handle_event/3)
    |> attach_hook(:survey_async, :handle_async, &handle_async/3)
    |> attach_hook(:survey_timers, :handle_info, &handle_info/2)
    |> cont()
  end

  defp handle_event(event, _params, %{assigns: %{survey: nil}} = socket)
       when event in [
              "open-survey",
              "survey-shown",
              "validate-survey",
              "submit-survey",
              "close-survey"
            ],
       do: {:halt, socket}

  defp handle_event("open-survey", _params, socket),
    do: {:halt, assign(socket, :survey_open?, true)}

  defp handle_event("survey-shown", _params, socket) do
    if offer_page?(socket), do: Survey.mark_offered()

    socket
    |> assign(:survey_shown?, true)
    |> advance("prompted")
    |> halt()
  end

  # A send in flight finishes first, so it can't go out twice and its result has a popup to show in.
  defp handle_event(event, _params, %{assigns: %{survey_status: :sending}} = socket)
       when event in ["submit-survey", "close-survey"],
       do: {:halt, socket}

  defp handle_event("close-survey", _params, %{assigns: %{survey_status: :sent}} = socket) do
    socket
    |> assign(survey_open?: false, survey_shown?: false)
    |> assign_survey(socket.assigns.survey)
    |> reset_survey()
    |> halt()
  end

  defp handle_event("close-survey", _params, socket) do
    socket
    |> assign(survey_open?: false, survey_shown?: false, survey_status: :idle)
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

  defp handle_async(:survey_fetch, {:ok, {:ok, survey}}, socket) do
    socket
    |> assign_survey(survey)
    |> offer_survey()
    |> halt()
  end

  defp handle_async(:survey_fetch, _failure, socket), do: {:halt, assign_survey(socket, nil)}

  defp handle_async(:survey_submit, {:ok, :ok}, socket),
    do: {:halt, assign(socket, :survey_status, :sent)}

  defp handle_async(:survey_submit, _failure, socket),
    do: {:halt, assign(socket, :survey_status, :error)}

  defp handle_async(_name, _result, socket), do: {:cont, socket}

  defp handle_info(message, %{assigns: %{survey: nil}} = socket)
       when message in [:survey_nudge, :survey_prompt],
       do: {:halt, socket}

  defp handle_info(:survey_nudge, socket), do: {:halt, advance(socket, "nudged")}

  defp handle_info(:survey_prompt, %{assigns: %{survey: %{version: version}}} = socket) do
    if Survey.prompt?(version),
      do: {:halt, assign(socket, :survey_open?, true)},
      else: {:halt, socket}
  end

  defp handle_info(_message, socket), do: {:cont, socket}

  defp fetch_missing_survey(socket) do
    if connected?(socket) and not Survey.fetched?(),
      do: start_async(socket, :survey_fetch, &Survey.fetch/0),
      else: socket
  end

  defp schedule_timers(%{assigns: %{session: %Session{connected_at: connected_at}}} = socket) do
    if connected?(socket) do
      elapsed = DateTime.diff(DateTime.utc_now(), connected_at, :millisecond)
      Process.send_after(self(), :survey_nudge, max(@nudge_ms - elapsed, 0))
      Process.send_after(self(), :survey_prompt, max(@prompt_ms - elapsed, 0))
    end

    socket
  end

  defp schedule_timers(socket), do: socket

  defp offer_survey(%{assigns: %{survey: %{version: version}}} = socket) do
    if offer_page?(socket) and connected?(socket) and not NodeSession.connected?() and
         Survey.offer?(version),
       do: assign(socket, :survey_open?, true),
       else: socket
  end

  defp offer_survey(socket), do: socket

  # Node pages open the popup from their timers; only the connect page has no session.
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

  defp assign_survey(socket, survey),
    do: socket |> assign(:survey, survey) |> assign_state(Survey.state(survey.version))

  defp assign_state(socket, state), do: assign(socket, :survey_nudge, Survey.nudge(state))

  defp reset_survey(socket) do
    socket
    |> assign(:survey_status, :idle)
    |> assign_form(%{})
  end

  defp assign_form(socket, answers),
    do: assign(socket, :survey_form, to_form(answers, as: :survey))
end
