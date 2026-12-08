defmodule VoyagerWeb.Components.SurveyComponents do
  @moduledoc false

  use VoyagerWeb, :component

  alias Voyager.Services.Survey

  @issues_url "https://github.com/software-mansion/voyager/issues/new/choose"

  attr :on_open, :string, required: true
  attr :nudge, :atom, default: :none, doc: "`Voyager.Services.Survey.nudge/1`; none hides it"

  def survey_button(assigns) do
    ~H"""
    <.tooltip :if={@nudge != :none} id="open-survey-tip" position="bottom" class="ml-auto shrink-0">
      <button
        type="button"
        id="open-survey"
        phx-click={JS.push_focus() |> JS.push(@on_open)}
        aria-label="Take survey, survey available"
        class={[
          "btn btn-ghost btn-sm text-base-content/70 gap-2 @max-sm/nav-status:toolbar-btn hover:text-base-content",
          @nudge == :bump && "motion-safe:animate-bump"
        ]}
      >
        <span class="relative inline-flex shrink-0">
          <.icon name="icon-pencil" class="toolbar-icon-sm" />
          <span
            id="open-survey-dot"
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

  @doc "Stands in for an automatically opened survey and pushes `on_open` once no other modal is open."
  attr :on_open, :string, required: true

  def survey_gate(assigns) do
    ~H"""
    <div
      id="survey-gate"
      phx-hook=".SurveyGate"
      data-on-open={@on_open}
      data-push-focus={JS.push_focus()}
      hidden
    >
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".SurveyGate">
      export default {
        mounted() {
          this.observer = new MutationObserver(() => this.open())
          this.observer.observe(document.body, {childList: true, subtree: true, attributeFilter: ["class"]})
          this.open()
        },
        open() {
          if (document.querySelector(".modal-open")) return
          this.observer.disconnect()
          // The survey's close pops it, returning focus to where it was.
          const previous = document.activeElement
          if (previous && previous !== document.body) this.liveSocket.js().exec(previous, this.el.dataset.pushFocus)
          this.pushEvent(this.el.dataset.onOpen, {})
        },
        destroyed() {
          this.observer.disconnect()
        }
      }
    </script>
    """
  end

  attr :survey?, :boolean, required: true, doc: "whether a survey is loaded to fill"
  attr :on_survey, :string, required: true
  attr :on_close, :string, required: true

  def feedback_modal(assigns) do
    assigns =
      assign(assigns,
        issues_url: @issues_url,
        close: JS.pop_focus() |> hide_tooltip() |> JS.push(assigns.on_close)
      )

    ~H"""
    <div
      id="feedback-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="feedback-title"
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
          <h2 id="feedback-title" class="text-base-content text-lg font-semibold tracking-tight">
            Feedback
          </h2>
          <button
            type="button"
            id="feedback-close"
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
            id="feedback-report-issue"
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
              <span class="text-base-content block text-sm font-medium">Report issue</span>
              <span class="text-base-content/70 block text-xs">
                A bug or a feature request, on GitHub
              </span>
            </span>
          </.link>
          <button
            type="button"
            id="feedback-fill-survey"
            phx-click={@on_survey}
            disabled={!@survey?}
            class="rounded-box flex items-center gap-3 p-3 text-left enabled:cursor-pointer enabled:hover:bg-base-200 disabled:opacity-60"
          >
            <span class="bg-primary/10 text-primary rounded-box size-10 flex shrink-0 items-center justify-center">
              <.icon name="icon-pencil" class="size-5" />
            </span>
            <span class="min-w-0">
              <span class="text-base-content block text-sm font-medium">Fill survey</span>
              <span id="feedback-fill-survey-note" class="text-base-content/70 block text-xs">
                {if @survey?,
                  do: "A few quick questions, about two minutes",
                  else: "Not available right now"}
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

  attr :survey, :map, required: true, doc: "`Voyager.Services.Survey.survey()`"
  attr :form, Phoenix.HTML.Form, required: true
  attr :status, :atom, values: [:idle, :sending, :sent, :error], required: true
  attr :on_change, :string, required: true
  attr :on_submit, :string, required: true
  attr :on_close, :string, required: true
  attr :on_shown, :string, required: true, doc: "pushed once the popup is on screen"

  attr :return_focus, :string,
    required: true,
    doc: "selector focused on close when no opener pushed its focus, and after a send"

  def survey_modal(assigns) do
    close =
      cond do
        assigns.status == :sending ->
          nil

        # Sending completes the survey, which hides the survey button that may have opened it.
        assigns.status == :sent ->
          JS.pop_focus()
          |> JS.focus(to: assigns.return_focus)
          |> hide_tooltip()
          |> JS.push(assigns.on_close)

        true ->
          JS.focus(to: assigns.return_focus)
          |> JS.pop_focus()
          |> hide_tooltip()
          |> JS.push(assigns.on_close)
      end

    questions = Enum.map(assigns.survey.questions, &question_field(&1, assigns.form.params))
    count = length(questions)

    assigns =
      assign(assigns, close: close, count: count, steps: Enum.map(questions, &step(&1, count)))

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
          <h3 id="survey-sent-title" class="text-base-content text-lg font-semibold tracking-tight">
            Thank you for your feedback
          </h3>
          <button
            type="button"
            id="survey-done"
            aria-describedby="survey-sent-title"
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
          <button type="submit" disabled hidden></button>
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
              hidden={step.number != 1}
              class="flex min-h-0 flex-col"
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
                  <.icon name="icon-circle-alert" class="size-4 shrink-0" />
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
                      :if={step.blocked?}
                      id={"survey-step-#{step.number}-hint"}
                      class="text-base-content/70 text-sm"
                    >
                      Answer this question to continue
                    </p>
                    <%!-- aria-disabled, not disabled, keeps the button focusable so its hint is read. --%>
                    <button
                      :if={!step.last?}
                      type="button"
                      id={"survey-step-#{step.number}-next"}
                      phx-click={
                        if step.blocked?,
                          do: show_missing(step),
                          else: go_to_step(step.number, step.number + 1)
                      }
                      disabled={@status == :sending}
                      aria-disabled={step.blocked? && "true"}
                      aria-describedby={step.blocked? && "survey-step-#{step.number}-hint"}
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
                        if step.blocked?,
                          do: show_missing(step),
                          else: JS.dispatch("submit", to: "#survey-form")
                      }
                      aria-disabled={(step.blocked? || @status == :sending) && "true"}
                      aria-describedby={step.blocked? && "survey-step-#{step.number}-hint"}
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

  defp step(question, count) do
    Map.merge(question, %{
      last?: question.number == count,
      blocked?: match?(%{required?: true, value: nil}, question)
    })
  end

  # JS.focus/1 retries only while focus stays put, and hiding the clicked button would blur it first.
  defp go_to_step(from, to) do
    JS.set_attribute({"tabindex", "-1"}, to: "#survey-steps")
    |> JS.focus(to: "#survey-steps")
    |> JS.set_attribute({"hidden", ""}, to: "#survey-step-#{from}")
    |> JS.remove_attribute("hidden", to: "#survey-step-#{to}")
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
      <p
        :if={@question.blocked?}
        id={"survey-#{@question.id}-missing"}
        class="text-base-content mb-3 hidden items-center gap-2 text-sm font-medium"
      >
        <.icon name="icon-circle-alert" class="text-error size-4 shrink-0" />
        Choose an answer to continue
      </p>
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
        <span id={"survey_#{@question.id}-low"}>{@question.low_label}</span>
        <span id={"survey_#{@question.id}-high"} class="text-right">{@question.high_label}</span>
      </div>
    </fieldset>
    """
  end

  defp question(assigns) do
    ~H"""
    <fieldset id={"survey-#{@question.id}"} aria-describedby={"survey-#{@question.id}-limit"}>
      <legend class="mb-3"><.question_title question={@question} /></legend>
      <p
        id={"survey-#{@question.id}-limit"}
        class="text-base-content/70 -mt-2 mb-3 text-sm"
      >
        Pick up to {@question.max}
      </p>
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
        id={"survey-#{@question.id}-picked"}
        aria-live="polite"
        class="text-base-content/70 mt-2 text-sm"
      >
        {@question.picked_note}
      </p>
    </fieldset>
    """
  end

  # Returned focus opens the target's tooltip via focusin; the Tooltip hook hides it on focusout.
  defp hide_tooltip(js), do: JS.dispatch(js, "focusout", to: ":focus")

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
    picked = Survey.answer(answers, question)

    ends = %{
      0 => "survey_#{question.id}-low",
      (length(question.options) - 1) => "survey_#{question.id}-high"
    }

    Map.merge(question, %{
      name: "survey[choices][#{question.id}]",
      choices:
        question
        |> choices(picked, false)
        |> Enum.with_index(&Map.put(&1, :describedby, ends[&2])),
      value: List.first(picked)
    })
  end

  defp question_field(%{type: :multiple} = question, answers) do
    picked = Survey.answer(answers, question)
    count = length(picked)
    full? = count >= question.max

    Map.merge(question, %{
      name: "survey[choices][#{question.id}][]",
      choices: choices(question, picked, full?),
      picked_note: if(full?, do: "#{count} of #{question.max} picked")
    })
  end

  defp question_field(%{type: :text} = question, answers) do
    Map.merge(question, %{
      input_id: "survey_#{question.id}",
      name: "survey[#{question.id}]",
      value: Survey.answer(answers, question)
    })
  end

  defp choices(question, picked, full?) do
    Enum.with_index(question.options, fn option, index ->
      checked? = option in picked

      %{
        id: "survey_#{question.id}-#{index}",
        value: option,
        label: option,
        checked?: checked?,
        disabled?: full? and not checked?
      }
    end)
  end
end
