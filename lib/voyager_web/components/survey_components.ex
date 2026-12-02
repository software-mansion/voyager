defmodule VoyagerWeb.Components.SurveyComponents do
  @moduledoc """
  The sidebar's Feedback entry: `feedback_link/1` opens `feedback_modal/1`, which
  links to GitHub issues or opens `survey_modal/1`. Closing either modal returns
  focus to the link.
  """

  use VoyagerWeb, :component

  alias Voyager.Services.Survey

  @issues_url "https://github.com/software-mansion/voyager/issues/new/choose"
  @feedback_tip_id "sidebar-feedback-tip"

  attr :on_open, :string, required: true
  attr :survey_pending?, :boolean, required: true

  def feedback_link(assigns) do
    assigns = assign(assigns, :tip_id, @feedback_tip_id)

    ~H"""
    <.tooltip id={@tip_id} position="top" class="w-full">
      <button
        type="button"
        id="sidebar-feedback"
        phx-click={JS.push_focus() |> JS.push(@on_open)}
        aria-label={if @survey_pending?, do: "Feedback, survey waiting", else: "Feedback"}
        class="sidebar-nav-row text-base-content/70 flex w-full cursor-pointer items-center justify-start gap-2 rounded-md px-2 py-1.5 hover:text-base-content"
      >
        <span class="relative inline-flex shrink-0">
          <.icon name="icon-message-square-share" class="toolbar-icon" />
          <.ping_dot :if={@survey_pending?} id="sidebar-feedback-dot" />
        </span>
        <span class="sidebar-label font-mono truncate text-xs">Feedback</span>
      </button>
      <:content>Report an issue or take the survey</:content>
    </.tooltip>
    """
  end

  attr :survey_pending?, :boolean, required: true
  attr :on_survey, :string, required: true
  attr :on_close, :string, required: true

  def feedback_modal(assigns) do
    assigns =
      assign(assigns, issues_url: @issues_url, close: close(assigns.on_close))

    ~H"""
    <div
      id="feedback-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="feedback-modal-title"
      phx-window-keydown={@close}
      phx-key="Escape"
      class="modal modal-open"
    >
      <.focus_wrap
        id="feedback-modal-box"
        phx-mounted={JS.focus_first()}
        class="modal-box border-base-300 max-w-sm border p-0 shadow-2xl"
      >
        <div class="border-base-300 flex items-center justify-between border-b py-3 pr-3 pl-5">
          <h2 id="feedback-modal-title" class="text-base-content text-lg font-semibold tracking-tight">
            Feedback
          </h2>
          <button
            type="button"
            id="feedback-modal-close"
            phx-click={@close}
            title="Close"
            aria-label="Close feedback"
            class="btn btn-ghost btn-square toolbar-btn text-base-content/70 hover:text-base-content"
          >
            <.icon name="icon-x" class="toolbar-icon" />
          </button>
        </div>
        <div class="flex flex-col gap-1 p-2">
          <.link
            id="feedback-report"
            href={@issues_url}
            target="_blank"
            rel="noopener noreferrer"
            phx-click={@close}
            class="rounded-box flex items-center gap-3 p-3 hover:bg-base-200"
          >
            <span class="bg-primary/10 text-primary rounded-box size-10 flex shrink-0 items-center justify-center">
              <.icon name="icon-github" class="size-5" />
            </span>
            <span class="min-w-0">
              <span class="text-base-content block text-sm font-medium">Report</span>
              <span class="text-base-content/70 block text-xs">
                A bug or a feature request, on GitHub
              </span>
            </span>
          </.link>
          <button
            type="button"
            id="feedback-take-survey"
            phx-click={@on_survey}
            class="rounded-box flex cursor-pointer items-center gap-3 p-3 text-left hover:bg-base-200"
          >
            <span class="bg-primary/10 text-primary rounded-box size-10 relative flex shrink-0 items-center justify-center">
              <.icon name="icon-pencil" class="size-5" />
              <.ping_dot :if={@survey_pending?} id="feedback-survey-dot" />
            </span>
            <span class="min-w-0">
              <span class="text-base-content block text-sm font-medium">Take survey</span>
              <span class="text-base-content/70 block text-xs">
                A few quick questions, about two minutes
              </span>
            </span>
          </button>
        </div>
      </.focus_wrap>

      <button
        type="button"
        id="feedback-modal-backdrop"
        phx-click={@close}
        class="modal-backdrop"
        aria-label="Close feedback"
      >
        Close
      </button>
    </div>
    """
  end

  # Returning focus to Feedback opens its tooltip via focusin; the Tooltip hook's focusout closes it.
  defp close(on_close) do
    JS.pop_focus()
    |> JS.dispatch("focusout", to: "##{@feedback_tip_id}")
    |> JS.push(on_close)
  end

  attr :id, :string, required: true

  defp ping_dot(assigns) do
    ~H"""
    <span id={@id} class="size-2 absolute -top-0.5 -right-0.5 flex" aria-hidden="true">
      <span class="bg-info size-full absolute inline-flex rounded-full opacity-75 motion-safe:animate-ping"></span>
      <span class="bg-info size-2 relative inline-flex rounded-full"></span>
    </span>
    """
  end

  attr :form, Phoenix.HTML.Form, required: true
  attr :status, :atom, values: [:idle, :sending, :sent, :error], required: true
  attr :on_change, :string, required: true
  attr :on_submit, :string, required: true
  attr :on_close, :string, required: true

  def survey_modal(assigns) do
    assigns =
      assign(assigns,
        questions: Enum.map(Survey.questions(), &question_field(&1, assigns.form)),
        send_hint: if(!assigns.form.source.valid?, do: "Answer question 1 to send"),
        close: if(assigns.status != :sending, do: close(assigns.on_close))
      )

    ~H"""
    <div
      id="survey-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="survey-modal-title"
      phx-window-keydown={@close}
      phx-key="Escape"
      class="modal modal-open"
    >
      <.focus_wrap
        id="survey-modal-box"
        phx-mounted={JS.focus_first()}
        class="modal-box border-base-300 max-h-11/12 flex max-w-3xl flex-col overflow-hidden border p-0 shadow-2xl"
      >
        <div class="border-base-300 flex items-start gap-4 border-b p-6">
          <div class="bg-primary/10 text-primary rounded-box size-11 flex shrink-0 items-center justify-center">
            <.icon name="icon-pencil" class="size-5" />
          </div>
          <div class="min-w-0 flex-1">
            <h2 id="survey-modal-title" class="text-base-content text-xl font-semibold tracking-tight">
              Help shape Voyager
            </h2>
            <p class="text-base-content/70 mt-1 text-base">
              Your answers shape what we build next.
            </p>
          </div>
          <button
            type="button"
            id="survey-modal-close"
            phx-click={@close}
            disabled={@status == :sending}
            title="Close survey"
            aria-label="Close survey"
            class="btn btn-ghost btn-square toolbar-btn text-base-content/70 hover:text-base-content"
          >
            <.icon name="icon-x" class="toolbar-icon" />
          </button>
        </div>

        <div :if={@status == :sent} id="survey-sent" class="flex flex-col items-center gap-3 p-10">
          <h3 class="text-base-content text-lg font-semibold tracking-tight">
            Thank you for your feedback
          </h3>
          <button
            type="button"
            id="survey-done"
            phx-click={@close}
            phx-mounted={JS.focus()}
            class="btn btn-primary mt-3"
          >
            Done
          </button>
        </div>

        <.form
          :if={@status != :sent}
          for={@form}
          id="survey-form"
          phx-change={@on_change}
          phx-submit={@on_submit}
          class="flex min-h-0 flex-1 flex-col"
        >
          <div class="flex min-h-0 flex-1 flex-col gap-6 overflow-y-auto p-6">
            <.question :for={question <- @questions} question={question} />
          </div>

          <div class="border-base-300 flex flex-col gap-3 border-t p-4">
            <div
              :if={@status == :error}
              id="survey-error"
              role="alert"
              class="alert alert-warning text-sm"
            >
              <.icon name="icon-circle-alert" class="text-warning size-4 shrink-0" />
              <span>Couldn't send your answers. Please try again.</span>
            </div>
            <div class="flex items-center justify-end gap-3">
              <p :if={@send_hint} id="survey-send-hint" class="text-base-content/70 text-sm">
                {@send_hint}
              </p>
              <button
                type="submit"
                id="survey-submit"
                disabled={@status == :sending or @send_hint != nil}
                aria-describedby={@send_hint && "survey-send-hint"}
                class="btn btn-primary gap-2"
              >
                <span :if={@status == :sending} class="loading loading-spinner loading-sm"></span>
                {if @status == :sending, do: "Sending…", else: "Send answers"}
              </button>
            </div>
          </div>
        </.form>
      </.focus_wrap>

      <button
        type="button"
        id="survey-modal-backdrop"
        phx-click={@close}
        class="modal-backdrop"
        aria-label="Close survey"
      >
        Close
      </button>
    </div>
    """
  end

  attr :question, :map, required: true

  defp question(%{question: %{type: :heading}} = assigns) do
    ~H"""
    <div class="-mb-3">
      <h3 class="text-base-content text-lg font-medium">
        <.question_number number={@question.number} />{@question.label} <.optional_mark />
      </h3>
      <p class="text-base-content/70 text-sm">{@question.description}</p>
    </div>
    """
  end

  defp question(%{question: %{type: :text}} = assigns) do
    ~H"""
    <div id={"survey-#{@question.key}"}>
      <label for={@question.id} class="text-base-content mb-2 block text-lg font-medium">
        <.question_number number={@question.number} />{@question.label} <.optional_mark />
      </label>
      <textarea
        id={@question.id}
        name={@question.name}
        rows="4"
        maxlength={@question.max_length}
        phx-debounce="300"
        aria-invalid={@question.errors != [] && "true"}
        aria-describedby={@question.errors != [] && @question.error_id}
        class="textarea w-full text-base"
      >{Phoenix.HTML.Form.normalize_value("textarea", @question.value)}</textarea>
      <.question_errors id={@question.error_id} errors={@question.errors} />
    </div>
    """
  end

  defp question(%{question: %{type: :scale}} = assigns) do
    ~H"""
    <fieldset
      id={"survey-#{@question.key}"}
      aria-invalid={@question.errors != [] && "true"}
      aria-describedby={@question.errors != [] && @question.error_id}
    >
      <legend class="text-base-content mb-2 text-lg font-medium">
        <.question_number number={@question.number} />{@question.label}
        <span :if={@question[:required?]} class="text-error" aria-hidden="true">*</span>
        <.optional_mark :if={!@question[:required?]} />
      </legend>
      <div class="join grid w-full auto-cols-fr grid-flow-col">
        <input
          :for={choice <- @question.choices}
          type="radio"
          id={choice.id}
          name={@question.name}
          value={choice.value}
          aria-label={choice.value}
          checked={choice.checked?}
          required={@question[:required?]}
          class="join-item btn btn-soft text-base-content/70 checked:text-primary-content"
        />
      </div>
      <div class="text-base-content/70 mt-1.5 flex justify-between text-sm">
        <span>{@question.scale_labels.min}</span>
        <span>{@question.scale_labels.max}</span>
      </div>
      <.question_errors id={@question.error_id} errors={@question.errors} />
    </fieldset>
    """
  end

  defp question(%{question: %{type: :multiple}} = assigns) do
    ~H"""
    <fieldset
      id={"survey-#{@question.key}"}
      aria-invalid={@question.errors != [] && "true"}
      aria-describedby={@question.errors != [] && @question.error_id}
    >
      <legend class="font-mono tracking-label text-base-content/70 mb-1 text-sm uppercase">
        {@question.label}
      </legend>
      <div class="grid grid-cols-2 gap-x-2">
        <label
          :for={choice <- @question.choices}
          for={choice.id}
          class="flex cursor-pointer items-center gap-2 rounded-lg px-2 py-1.5 text-base hover:bg-base-200"
        >
          <input
            type="checkbox"
            id={choice.id}
            name={@question.name}
            value={choice.value}
            checked={choice.checked?}
            class="checkbox checkbox-sm checkbox-primary"
          />
          <span>{choice.value}</span>
        </label>
      </div>
      <div :if={@question[:other_field]} class="mt-1 flex items-start gap-3 px-2">
        <label for={@question.other_field.id} class="mt-2 shrink-0 text-base">Other</label>
        <.input
          id={@question.other_field.id}
          name={@question.other_field.name}
          value={@question.other_field.value}
          errors={@question.other_field.errors}
          maxlength={@question.other_field.max_length}
          placeholder="Tell us more"
          phx-debounce="300"
        />
      </div>
      <.question_errors id={@question.error_id} errors={@question.errors} />
    </fieldset>
    """
  end

  attr :number, :integer, required: true

  defp question_number(assigns) do
    ~H"""
    <span class="text-base-content/50 mr-1.5 tabular-nums">{@number}.</span>
    """
  end

  defp optional_mark(assigns) do
    ~H"""
    <span class="text-base-content/70 font-normal">(optional)</span>
    """
  end

  attr :id, :string, required: true
  attr :errors, :list, required: true

  defp question_errors(assigns) do
    ~H"""
    <div :if={@errors != []} id={@id}>
      <p :for={error <- @errors} class="font-mono text-error mt-1.5 text-sm first-letter:uppercase">
        {error}
      </p>
    </div>
    """
  end

  defp question_field(%{type: :heading} = question, _form), do: question

  defp question_field(%{type: :multiple, other: other} = question, form) do
    question
    |> answer_field(form[question.key])
    |> Map.put(:other_field, text_field(form[other], Survey.other_max_length()))
  end

  defp question_field(%{type: :text} = question, form),
    do: Map.merge(question, text_field(form[question.key], Survey.feedback_max_length()))

  defp question_field(question, form), do: answer_field(question, form[question.key])

  defp answer_field(question, field) do
    selected = selected(question.type, field.value)

    Map.merge(question, %{
      name: if(question.type == :multiple, do: field.name <> "[]", else: field.name),
      errors: shown_errors(field),
      error_id: "#{field.id}-error",
      choices:
        question.options
        |> Enum.with_index()
        |> Enum.map(fn {option, index} ->
          %{
            id: "#{field.id}-#{index}",
            value: option,
            checked?: if(is_list(selected), do: option in selected, else: option == selected)
          }
        end)
    })
  end

  defp text_field(field, max_length) do
    %{
      id: field.id,
      name: field.name,
      value: selected(:text, field.value),
      errors: shown_errors(field),
      error_id: "#{field.id}-error",
      max_length: max_length
    }
  end

  # Errors wait until the field is touched, so answering one question never flags the others.
  defp shown_errors(field) do
    if used_input?(field), do: Enum.map(field.errors, &translate_error/1), else: []
  end

  # Raw params reach the form unchanged, so a tampered value may not be a string or list.
  defp selected(:multiple, values) when is_list(values), do: values
  defp selected(:multiple, _values), do: []
  defp selected(_type, value) when is_binary(value), do: value
  defp selected(_type, _value), do: nil
end
