defmodule VoyagerWeb.Hooks.SurveyHook do
  @moduledoc """
  LiveView hook behind the sidebar's Feedback entry. Assigns `@feedback_open?`,
  `@survey_open?`, `@survey`, `@survey_form`, `@survey_status` and
  `@survey_pending?`, which drives the waiting dot.

  The survey comes from `Voyager.Services.Survey`: its cached copy, or a fetch
  started on mount when none has run yet. Opening the Feedback modal fetches it
  again and offers it only once that fetch succeeds; a failed fetch forgets it.
  Answers are sent without blocking the view. The survey can be taken again;
  closing its "Thanks" view starts a blank form.
  """

  import Phoenix.LiveView
  import Phoenix.Component
  import VoyagerWeb.Helpers

  alias Voyager.Services.Survey

  def on_mount(:default, _params, _session, socket) do
    socket
    |> assign(feedback_open?: false, survey_open?: false)
    |> assign_survey(Survey.cached())
    |> reset_survey()
    |> fetch_missing_survey()
    |> attach_hook(:survey_events, :handle_event, &handle_event/3)
    |> attach_hook(:survey_async, :handle_async, &handle_async/3)
    |> cont()
  end

  # Clearing @survey under an open survey_modal/1 would crash its render.
  defp handle_event("open-feedback", _params, %{assigns: %{survey_open?: true}} = socket),
    do: {:halt, socket}

  # start_async/3 doesn't stop a running task of the same name, whose fetch still writes the cache.
  defp handle_event("open-feedback", _params, socket) do
    socket
    |> assign(feedback_open?: true, survey: nil)
    |> cancel_async(:survey_fetch)
    |> start_async(:survey_fetch, &Survey.fetch/0)
    |> halt()
  end

  defp handle_event("close-feedback", _params, socket),
    do: {:halt, assign(socket, :feedback_open?, false)}

  defp handle_event(event, _params, %{assigns: %{survey: nil}} = socket)
       when event in ["open-survey", "validate-survey", "submit-survey"],
       do: {:halt, socket}

  defp handle_event("open-survey", _params, socket),
    do: {:halt, assign(socket, feedback_open?: false, survey_open?: true)}

  # The start_async task is linked to this view: a page change mid-send would kill it.
  defp handle_event(event, _params, %{assigns: %{survey_status: :sending}} = socket)
       when event in ["submit-survey", "close-survey"],
       do: {:halt, socket}

  defp handle_event("close-survey", _params, %{assigns: %{survey_status: :sent}} = socket) do
    socket
    |> assign(:survey_open?, false)
    |> assign_survey(socket.assigns.survey)
    |> reset_survey()
    |> halt()
  end

  defp handle_event("close-survey", _params, socket),
    do: {:halt, assign(socket, survey_open?: false, survey_status: :idle)}

  defp handle_event("validate-survey", params, socket),
    do: {:halt, assign_form(socket, survey_params(params))}

  defp handle_event("submit-survey", params, %{assigns: %{survey: survey}} = socket) do
    answers = survey_params(params)

    socket
    |> assign(:survey_status, :sending)
    |> assign_form(answers)
    |> start_async(:survey_submit, fn -> Survey.submit(survey, answers) end)
    |> halt()
  end

  defp handle_event(_event, _params, socket), do: {:cont, socket}

  defp handle_async(:survey_fetch, {:ok, {:ok, survey}}, socket),
    do: {:halt, assign_survey(socket, survey)}

  defp handle_async(:survey_fetch, _failure, socket), do: {:halt, assign_survey(socket, nil)}

  defp handle_async(:survey_submit, {:ok, :ok}, socket),
    do: {:halt, assign(socket, :survey_status, :sent)}

  defp handle_async(:survey_submit, _failure, socket),
    do: {:halt, assign(socket, :survey_status, :error)}

  defp handle_async(_name, _result, socket), do: {:cont, socket}

  defp fetch_missing_survey(socket) do
    if connected?(socket) and not Survey.fetched?(),
      do: start_async(socket, :survey_fetch, &Survey.fetch/0),
      else: socket
  end

  defp survey_params(%{"survey" => %{} = params}), do: params
  defp survey_params(_params), do: %{}

  defp assign_survey(socket, nil), do: assign(socket, survey: nil, survey_pending?: false)

  defp assign_survey(socket, survey),
    do: assign(socket, survey: survey, survey_pending?: not Survey.completed?(survey.version))

  defp reset_survey(socket) do
    socket
    |> assign(:survey_status, :idle)
    |> assign_form(%{})
  end

  defp assign_form(socket, answers),
    do: assign(socket, :survey_form, to_form(answers, as: :survey))
end
