defmodule VoyagerWeb.Hooks.SurveyHook do
  @moduledoc """
  LiveView hook behind the sidebar's Feedback entry. Assigns `@feedback_open?`,
  `@survey_open?`, `@survey_form`, `@survey_status` and `@survey_completed?`, and
  sends the form through `Voyager.Services.Survey` without blocking the view.
  The survey can be taken again; closing its "Thanks" view starts a blank form
  and re-reads `@survey_completed?`, which only drives the waiting dot.
  """

  import Phoenix.LiveView
  import Phoenix.Component
  import VoyagerWeb.Helpers

  alias Ecto.Changeset
  alias Voyager.Services.Survey
  alias VoyagerWeb.FormSchemas.SurveyParams

  def on_mount(:default, _params, _session, socket) do
    socket
    |> assign(feedback_open?: false, survey_open?: false, survey_completed?: Survey.completed?())
    |> reset_survey()
    |> attach_hook(:survey_events, :handle_event, &handle_event/3)
    |> attach_hook(:survey_submit, :handle_async, &handle_async/3)
    |> cont()
  end

  defp handle_event("open-feedback", _params, socket),
    do: {:halt, assign(socket, :feedback_open?, true)}

  defp handle_event("close-feedback", _params, socket),
    do: {:halt, assign(socket, :feedback_open?, false)}

  defp handle_event("open-survey", _params, socket),
    do: {:halt, assign(socket, feedback_open?: false, survey_open?: true)}

  # The start_async task is linked to this view: a page change mid-send would kill it.
  defp handle_event(event, _params, %{assigns: %{survey_status: :sending}} = socket)
       when event in ["submit-survey", "close-survey"],
       do: {:halt, socket}

  defp handle_event("close-survey", _params, %{assigns: %{survey_status: :sent}} = socket) do
    socket
    |> assign(survey_open?: false, survey_completed?: Survey.completed?())
    |> reset_survey()
    |> halt()
  end

  defp handle_event("close-survey", _params, socket),
    do: {:halt, assign(socket, survey_open?: false, survey_status: :idle)}

  defp handle_event("validate-survey", params, socket) do
    changeset = %{SurveyParams.changeset(survey_params(params)) | action: :validate}

    socket
    |> assign_form(changeset)
    |> halt()
  end

  defp handle_event("submit-survey", params, socket) do
    changeset = SurveyParams.changeset(survey_params(params))

    case Changeset.apply_action(changeset, :insert) do
      {:ok, answers} ->
        socket
        |> assign(:survey_status, :sending)
        |> assign_form(changeset)
        |> start_async(:survey_submit, fn -> Survey.submit(Map.from_struct(answers)) end)
        |> halt()

      {:error, changeset} ->
        socket
        |> assign_form(changeset)
        |> halt()
    end
  end

  defp handle_event(_event, _params, socket), do: {:cont, socket}

  defp handle_async(:survey_submit, {:ok, :ok}, socket),
    do: {:halt, assign(socket, :survey_status, :sent)}

  defp handle_async(:survey_submit, _failure, socket),
    do: {:halt, assign(socket, :survey_status, :error)}

  defp handle_async(_name, _result, socket), do: {:cont, socket}

  defp survey_params(%{"survey" => %{} = params}), do: params
  defp survey_params(_params), do: %{}

  defp reset_survey(socket) do
    socket
    |> assign(:survey_status, :idle)
    |> assign_form(SurveyParams.changeset())
  end

  defp assign_form(socket, changeset),
    do: assign(socket, :survey_form, to_form(changeset, as: :survey))
end
