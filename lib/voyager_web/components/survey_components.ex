defmodule VoyagerWeb.Components.SurveyComponents do
  @moduledoc """
  The topbar's survey button: `survey_button/1` opens `survey_modal/1`, and
  closing the modal returns focus to the button, or to its `return_focus`.
  """

  use VoyagerWeb, :component

  alias Voyager.Services.Survey

  @button_id "open-survey"

  attr :on_open, :string, required: true
  attr :nudge, :atom, default: :none, doc: "`Voyager.Services.Survey.nudge/1`; none hides it"

  def survey_button(assigns) do
    assigns = assign(assigns, :id, @button_id)

    ~H"""
    <.tooltip :if={@nudge != :none} id={"#{@id}-tip"} position="bottom" class="ml-auto shrink-0">
      <button
        type="button"
        id={@id}
        data-nudge={@nudge}
        phx-click={@on_open}
        aria-label="Take survey, survey available"
        class={[
          "btn btn-ghost btn-sm text-base-content/70 gap-2 @max-sm/nav-status:toolbar-btn hover:text-base-content",
          @nudge == :bump && "motion-safe:animate-bump"
        ]}
      >
        <span class="relative inline-flex shrink-0">
          <.icon name="icon-pencil" class="toolbar-icon-sm" />
          <span
            id={"#{@id}-dot"}
            class="bg-info size-2 absolute -top-0.5 -right-0.5 rounded-full"
            aria-hidden="true"
          ></span>
        </span>
        <span class="@max-sm/nav-status:hidden">Take survey</span>
      </button>
      <:content>A few quick questions, about two minutes</:content>
    </.tooltip>
    """
  end

  # Returning focus to the survey button opens its tooltip via focusin; the Tooltip hook's focusout closes it.
  defp close(on_close) do
    JS.focus(to: "##{@button_id}")
    |> JS.dispatch("focusout", to: "##{@button_id}-tip")
    |> JS.push(on_close)
  end

  attr :survey, :map, required: true, doc: "`Voyager.Services.Survey.survey()`"
  attr :form, Phoenix.HTML.Form, required: true
  attr :status, :atom, values: [:idle, :sending, :sent, :error], required: true
  attr :on_change, :string, required: true
  attr :on_submit, :string, required: true
  attr :on_close, :string, required: true
  attr :on_shown, :string, required: true, doc: "pushed once the popup is on screen"

  attr :return_focus, :string,
    default: nil,
    doc: "selector focused on close, for a page without the survey button"

  def survey_modal(assigns) do
    close =
      cond do
        assigns.status == :sending -> nil
        assigns.return_focus -> JS.focus(to: assigns.return_focus) |> JS.push(assigns.on_close)
        # Sending hides the survey button, so Done moves focus to the page's main content.
        assigns.status == :sent -> JS.focus(to: "#main-content") |> JS.push(assigns.on_close)
        true -> close(assigns.on_close)
      end

    assigns = assign(assigns, :close, close)

    ~H"""
    <div
      id="survey-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="survey-title"
      phx-window-keydown={@close}
      phx-key="Escape"
      class="modal modal-open grid-rows-1"
    >
      <.focus_wrap
        id="survey-modal-box"
        phx-mounted={JS.focus(to: "#survey-title") |> JS.push(@on_shown)}
        class="modal-box border-base-300 max-h-11/12 flex max-w-2xl flex-col overflow-hidden border p-0 shadow-2xl"
      >
        <.survey_panel
          survey={@survey}
          form={@form}
          status={@status}
          close={@close}
          on_change={@on_change}
          on_submit={@on_submit}
        />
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

  attr :survey, :map, required: true
  attr :form, Phoenix.HTML.Form, required: true
  attr :status, :atom, required: true
  attr :close, JS, default: nil
  attr :on_change, :string, required: true
  attr :on_submit, :string, required: true

  defp survey_panel(assigns) do
    questions = Enum.map(assigns.survey.questions, &question_field(&1, assigns.form.params))
    count = length(questions)

    assigns = assign(assigns, count: count, steps: Enum.map(questions, &step(&1, count)))

    ~H"""
    <div class="border-base-300 flex items-start gap-4 border-b py-4 pr-4 pl-6">
      <div class="min-w-0 flex-1">
        <%!-- focus_wrap cycles Tab to any [tabindex], so the title drops it once it loses the opening focus. --%>
        <h2
          id="survey-title"
          tabindex="-1"
          phx-blur={JS.remove_attribute("tabindex")}
          class="text-base-content text-xl font-semibold tracking-tight focus:outline-none"
        >
          Help shape Voyager
        </h2>
        <p class="text-base-content/70 text-sm">
          A few quick questions. Your answers guide what we build next.
        </p>
      </div>
      <button
        type="button"
        id="survey-close"
        phx-click={@close}
        disabled={@status == :sending}
        title="Close survey"
        aria-label="Close survey"
        class="btn btn-ghost btn-square toolbar-btn text-base-content/70 hover:text-base-content"
      >
        <.icon name="icon-x" class="toolbar-icon" />
      </button>
    </div>

    <div
      :if={@status == :sent}
      id="survey-sent"
      class="flex flex-col items-center gap-3 px-6 py-12 text-center"
    >
      <span class="bg-success/15 text-success size-12 flex items-center justify-center rounded-full">
        <.icon name="icon-check" class="size-6" />
      </span>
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
      <%!-- As the form's first submit button, a disabled one keeps Enter on an answer from sending the form. --%>
      <button type="submit" disabled hidden aria-hidden="true"></button>
      <%!-- focus_wrap's Shift+Tab lands on the last [tabindex], so the steps get one only while a step changes. --%>
      <div
        id="survey-steps"
        phx-blur={JS.remove_attribute("tabindex")}
        class="grid min-h-0 flex-1 grid-rows-1 focus:outline-none"
      >
        <section
          :for={step <- @steps}
          id={"survey-step-#{step.number}"}
          aria-labelledby={"survey-step-#{step.number}-progress"}
          class={["col-start-1 row-start-1 flex min-h-0 flex-col", step.number != 1 && "invisible"]}
        >
          <progress
            class="progress progress-primary h-1 shrink-0 rounded-none"
            value={step.number - 1}
            max={@count}
            aria-hidden="true"
          ></progress>
          <div class="wrap-anywhere min-h-0 flex-1 overflow-y-auto">
            <fieldset disabled={@status == :sending} class="flex flex-col gap-4 p-6">
              <p
                id={"survey-step-#{step.number}-progress"}
                tabindex="-1"
                class="font-mono tracking-label text-base-content/70 text-xs uppercase focus:outline-none"
              >
                Step {step.number} of {@count}
              </p>
              <.question question={step} />
            </fieldset>
          </div>
          <div class="border-base-300 flex flex-col gap-3 border-t px-6 py-4">
            <div
              :if={step.last? and @status == :error}
              id="survey-error"
              role="alert"
              class="alert alert-warning text-sm"
            >
              <.icon name="icon-circle-alert" class="text-warning size-4 shrink-0" />
              <span>Couldn't send your answers. Please try again.</span>
            </div>
            <div class="flex items-center gap-3">
              <button
                :if={step.number > 1}
                type="button"
                id={"survey-step-#{step.number}-back"}
                phx-click={go_to_step(step.number, step.number - 1)}
                disabled={@status == :sending}
                class="btn btn-ghost"
              >
                Back
              </button>
              <div class="ml-auto flex items-center gap-3">
                <p
                  :if={step.hint}
                  id={"survey-step-#{step.number}-hint"}
                  class="text-base-content/70 text-sm"
                >
                  {step.hint}
                </p>
                <%!-- aria-disabled, not disabled, keeps the button focusable so its hint is read. --%>
                <button
                  :if={!step.last?}
                  type="button"
                  id={"survey-step-#{step.number}-next"}
                  phx-click={
                    if step.blocked,
                      do: show_missing(step.blocked),
                      else: go_to_step(step.number, step.number + 1)
                  }
                  disabled={@status == :sending}
                  aria-disabled={step.blocked && "true"}
                  aria-describedby={step.hint && "survey-step-#{step.number}-hint"}
                  class="btn btn-primary aria-disabled:pointer-events-auto"
                >
                  Next
                </button>
                <%!-- Chromium's Enter on a radio or checkbox skips a disabled default button and clicks the next submit button, so Send isn't one. --%>
                <button
                  :if={step.last?}
                  type="button"
                  id="survey-submit"
                  phx-click={
                    if step.blocked,
                      do: show_missing(step.blocked),
                      else: JS.dispatch("submit", to: "#survey-form")
                  }
                  aria-disabled={(step.blocked || @status == :sending) && "true"}
                  aria-describedby={step.hint && "survey-step-#{step.number}-hint"}
                  class="btn btn-primary gap-2 aria-disabled:pointer-events-auto"
                >
                  <span :if={@status == :sending} class="loading loading-spinner loading-sm"></span>
                  {if @status == :sending, do: "Sending…", else: "Send answers"}
                </button>
              </div>
            </div>
          </div>
        </section>
      </div>
    </.form>
    """
  end

  defp step(question, count) do
    blocked = if missing?(question), do: question
    hint = blocked && "Answer this question to continue"
    Map.merge(question, %{last?: question.number == count, blocked: blocked, hint: hint})
  end

  defp missing?(question), do: match?(%{required?: true, value: nil}, question)

  # JS.focus/1 retries only while focus stays put, and hiding the clicked button would blur it first.
  defp go_to_step(from, to) do
    JS.set_attribute({"tabindex", "-1"}, to: "#survey-steps")
    |> JS.focus(to: "#survey-steps")
    |> JS.add_class("invisible", to: "#survey-step-#{from}")
    |> JS.remove_class("invisible", to: "#survey-step-#{to}")
    |> JS.focus(to: "#survey-step-#{to}-progress")
  end

  defp show_missing(%{number: number, id: id}) do
    JS.remove_class("text-base-content/70", to: "#survey-step-#{number}-hint")
    |> JS.add_class("text-base-content font-medium", to: "#survey-step-#{number}-hint")
    |> JS.show(to: "#survey-#{id}-missing", display: "flex")
    |> JS.set_attribute({"aria-describedby", "survey-#{id}-missing"}, to: "#survey-#{id}")
    |> JS.focus(to: "#survey-#{id}")
  end

  attr :question, :map, required: true

  defp question(%{question: %{type: :text}} = assigns) do
    ~H"""
    <div id={"survey-#{@question.id}"}>
      <label for={@question.input_id} class="mb-3 block">
        <.question_title question={@question} />
      </label>
      <textarea
        id={@question.input_id}
        name={@question.name}
        rows="4"
        maxlength={@question.max_length}
        phx-debounce="300"
        class="textarea w-full text-base"
      >{Phoenix.HTML.Form.normalize_value("textarea", @question.value)}</textarea>
    </div>
    """
  end

  defp question(%{question: %{type: :scale}} = assigns) do
    ~H"""
    <fieldset id={"survey-#{@question.id}"} tabindex="-1" class="focus:outline-none">
      <legend class="mb-3"><.question_title question={@question} /></legend>
      <.missing_note question={@question} />
      <.segmented
        name={@question.name}
        value={@question.value}
        options={@question.choices}
        size="md"
        full_width
        tiles
        required={@question.required?}
        class="w-full *:min-h-11 *:h-auto *:px-1 *:py-2 *:text-base"
      />
      <div class="text-base-content/70 mt-2 grid grid-cols-2 gap-4 text-sm">
        <span id={"survey_#{@question.id}-min"}>{@question.scale_labels.min}</span>
        <span id={"survey_#{@question.id}-max"} class="text-right">
          {@question.scale_labels.max}
        </span>
      </div>
    </fieldset>
    """
  end

  defp question(assigns) do
    ~H"""
    <fieldset
      id={"survey-#{@question.id}"}
      tabindex="-1"
      aria-describedby={@question[:max] && "survey-#{@question.id}-limit"}
      class="focus:outline-none"
    >
      <legend class="mb-3"><.question_title question={@question} /></legend>
      <p
        :if={@question[:max]}
        id={"survey-#{@question.id}-limit"}
        class="text-base-content/70 -mt-2 mb-3 text-sm"
      >
        Pick up to {@question.max}
      </p>
      <.missing_note question={@question} />
      <div class="rounded-box border-base-300 divide-base-300 divide-y overflow-hidden border">
        <label
          :for={choice <- @question.choices}
          for={choice.id}
          class="flex cursor-pointer items-start gap-3 px-4 py-2.5 text-base has-checked:bg-primary/10 has-disabled:text-base-content/60 has-disabled:cursor-not-allowed hover:not-has-checked:not-has-disabled:bg-base-content/5"
        >
          <input
            type="checkbox"
            id={choice.id}
            name={@question.name}
            value={choice.value}
            checked={choice.checked?}
            disabled={choice.disabled?}
            class="border-base-content/60 checkbox checkbox-sm mt-0.5 shrink-0 checked:border-primary checked:bg-primary checked:text-primary-content"
          />
          <span>{choice.value}</span>
        </label>
      </div>
      <p
        :if={@question[:max]}
        id={"survey-#{@question.id}-picked"}
        aria-live="polite"
        class="text-base-content/70 mt-2 text-sm"
      >
        {@question.picked_note}
      </p>
    </fieldset>
    """
  end

  attr :question, :map, required: true

  defp missing_note(assigns) do
    ~H"""
    <p
      :if={missing?(@question)}
      id={"survey-#{@question.id}-missing"}
      class="text-base-content mb-3 hidden items-center gap-2 text-sm font-medium"
    >
      <.icon name="icon-circle-alert" class="text-error size-4 shrink-0" />
      Choose an answer to continue
    </p>
    """
  end

  attr :question, :map, required: true

  defp question_title(assigns) do
    ~H"""
    <span class="text-base-content text-lg font-semibold">
      <span class="text-primary mr-1 tabular-nums">{@question.number}.</span>&nbsp;{@question.label}
      <span class="text-base-content/70 text-sm font-normal">
        {if @question[:required?], do: "(required)", else: "(optional)"}
      </span>
    </span>
    """
  end

  defp question_field(%{type: :scale} = question, answers) do
    name = "survey[choices][#{question.id}]"

    %{choices: choices} =
      fields = choice_fields(question, name, Survey.answer(answers, question), false)

    ends = %{
      0 => "survey_#{question.id}-min",
      (length(choices) - 1) => "survey_#{question.id}-max"
    }

    choices = Enum.with_index(choices, &Map.put(&1, :describedby, ends[&2]))
    Map.merge(question, %{fields | choices: choices})
  end

  defp question_field(%{type: :multiple} = question, answers) do
    picked = Survey.answer(answers, question)
    count = length(picked)
    full? = question.max != nil and count >= question.max
    name = "survey[choices][#{question.id}][]"

    question
    |> Map.merge(choice_fields(question, name, picked, full?))
    |> Map.put(:picked_note, if(full?, do: "#{count} of #{question.max} picked"))
  end

  defp question_field(%{type: :text} = question, answers) do
    Map.merge(question, %{
      input_id: "survey_#{question.id}",
      name: "survey[#{question.id}]",
      value: Survey.answer(answers, question)
    })
  end

  defp choice_fields(question, name, picked, full?) do
    %{
      name: name,
      value: List.first(picked),
      choices:
        question.options
        |> Enum.with_index()
        |> Enum.map(fn {option, index} ->
          checked? = option in picked

          %{
            id: "survey_#{question.id}-#{index}",
            value: option,
            label: option,
            checked?: checked?,
            disabled?: full? and not checked?
          }
        end)
    }
  end
end
