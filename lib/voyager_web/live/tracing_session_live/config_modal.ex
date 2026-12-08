defmodule VoyagerWeb.TracingSessionLive.ConfigModal do
  @moduledoc false

  use VoyagerWeb, :html

  alias Phoenix.HTML.Form
  alias Voyager.MatchSpec
  alias Voyager.Services.Tracer.Config
  alias VoyagerWeb.FormSchemas.TraceConfigParams

  @processes [
    {"all", "All processes", "Every process, including ones spawned during the run"},
    {"existing", "Existing processes", "Processes alive when the run starts"},
    {"new", "New processes", "Processes spawned after the run starts"},
    {"pids", "Selected processes", "Only the processes you add"}
  ]

  attr :form, Phoenix.HTML.Form, required: true
  attr :suggestions, :map, required: true
  attr :error, :string, default: nil
  attr :pending?, :boolean, required: true
  attr :on_change, :string, required: true
  attr :on_submit, :string, required: true
  attr :on_cancel, :string, required: true
  attr :on_pick, :string, required: true
  attr :on_remove_process, :string, required: true

  def config_modal(assigns) do
    form = assigns.form
    selected = to_string(form[:processes].value)
    # The browser marks inputs never typed in as `_unused_`; their errors wait for a submit.
    errors = Enum.filter(form.errors, fn {field, _} -> used_input?(form[field]) end)

    match_spec_source? = String.trim(to_string(form[:match_spec_source].value)) != ""

    # Pids kept for another process set, and a syntax with no match spec, stay out of the config.
    unchanged = [selected != "pids" && :pids, not match_spec_source? && :match_spec_syntax]

    match_spec_return_trace? =
      form.source
      |> Ecto.Changeset.apply_changes()
      |> TraceConfigParams.to_config()
      |> Config.match_spec_return_trace?()

    assigns =
      assign(assigns,
        form: %{form | errors: errors},
        changed?: Enum.any?(Map.keys(form.source.changes), &(&1 not in unchanged)),
        processes: @processes,
        selected: selected,
        pids: form[:pids].value |> TraceConfigParams.split_pids() |> Enum.uniq(),
        module_examples: TraceConfigParams.module_examples(),
        return_trace?: Form.normalize_value("checkbox", form[:return_trace].value),
        match_spec_return_trace?: match_spec_return_trace?,
        return_values_hint:
          if(match_spec_return_trace?,
            do: "Traced, with exceptions, only by the match spec clauses that ask for them.",
            else: "Also traces returns and exceptions, which gives call durations."
          ),
        match_spec_enabled?: Form.normalize_value("checkbox", form[:match_spec_enabled].value),
        match_spec_placeholder: match_spec_placeholder(form[:match_spec_syntax].value),
        match_spec_max_length: MatchSpec.max_bytes()
      )

    ~H"""
    <div
      id="config-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="config-modal-title"
      phx-window-keydown={@on_cancel}
      phx-key="Escape"
      class="modal modal-middle modal-open"
    >
      <.focus_wrap
        id="config-modal-box"
        phx-mounted={JS.focus(to: "#config_module")}
        class="modal-box border-base-300 flex max-w-5xl flex-col border p-0 shadow-2xl"
      >
        <.form
          for={@form}
          id="config-form"
          phx-change={@on_change}
          phx-submit={@on_submit}
          class="flex min-h-0 flex-1 flex-col"
        >
          <div class="border-base-200 flex items-center justify-between gap-4 border-b py-4 pr-5 pl-8">
            <h2 id="config-modal-title" class="text-lg font-semibold tracking-tight">
              Session parameters
            </h2>
            <button
              type="button"
              id="config-close"
              phx-click={@on_cancel}
              title="Close"
              aria-label="Close session parameters"
              class="btn btn-ghost btn-square toolbar-btn text-base-content/60 hover:text-base-content"
            >
              <.icon name="icon-x" class="toolbar-icon" />
            </button>
          </div>

          <div class="min-h-0 flex-1 space-y-10 overflow-y-auto px-8 pt-7 pb-10">
            <section>
              <.section_title>What to trace</.section_title>
              <div class="grid grid-cols-5 gap-4">
                <.suggest
                  id="suggest-module"
                  field={@form[:module]}
                  label="Module"
                  placeholder={@module_examples}
                  kind="module"
                  rows={@suggestions.modules}
                  answers={@suggestions.answers[:modules]}
                  empty="No matching modules"
                  on_pick={@on_pick}
                  class="col-span-2"
                />
                <.suggest
                  id="suggest-function"
                  field={@form[:function]}
                  label="Function"
                  placeholder="any"
                  kind="function"
                  rows={@suggestions.functions}
                  answers={@suggestions.answers[:functions]}
                  empty="No matching functions"
                  on_pick={@on_pick}
                  class="col-span-2"
                />
                <.field field={@form[:arity]} label="Arity" type="number" placeholder="any" min="0" />
              </div>
            </section>
            <div class="grid gap-x-12 gap-y-12 lg:grid-cols-2">
              <div class="min-w-0 space-y-10">
                <section>
                  <.section_title>Where</.section_title>
                  <div class="grid grid-cols-2 gap-3">
                    <label
                      :for={{value, label, hint} <- @processes}
                      for={"config_processes_#{value}"}
                      class={[
                        "border-base-300 rounded-box flex cursor-pointer gap-3 border p-4",
                        @selected == value && "border-primary bg-primary/5"
                      ]}
                    >
                      <input
                        type="radio"
                        id={"config_processes_#{value}"}
                        name={@form[:processes].name}
                        value={value}
                        checked={@selected == value}
                        class="radio radio-primary radio-sm mt-0.5"
                      />
                      <span>
                        <span class="block text-sm font-medium">{label}</span>
                        <span class="text-base-content/60 block text-xs">{hint}</span>
                      </span>
                    </label>
                  </div>
                  <div class={["mt-4", @selected != "pids" && "hidden"]}>
                    <.suggest
                      id="suggest-process"
                      name="process_query"
                      value={@suggestions.query}
                      label="Add process"
                      placeholder="Registered name or pid"
                      kind="process"
                      rows={@suggestions.processes}
                      answers={@suggestions.answers[:processes]}
                      empty="No matching processes. Type a full pid, like <0.123.0>, to add it anyway."
                      on_pick={@on_pick}
                      debounce="300"
                      never_submits
                      above
                    />
                    <ul
                      :if={@pids != []}
                      id="config-pids-chips"
                      aria-label="Selected processes"
                      class="mt-3 flex flex-wrap gap-1.5"
                    >
                      <li
                        :for={pid <- @pids}
                        class="border-base-content/70 bg-base-200 inline-flex max-w-full items-center gap-1.5 rounded-md border px-2.5 py-1 text-xs"
                      >
                        <.display_pid pid={pid} />
                        <span
                          :if={@suggestions.labels[pid]}
                          title={@suggestions.labels[pid]}
                          class="font-mono text-base-content/60 truncate"
                        >
                          {@suggestions.labels[pid]}
                        </span>
                        <button
                          type="button"
                          aria-label={"Remove #{pid}"}
                          phx-click={@on_remove_process}
                          phx-value-pid={pid}
                          class="flex shrink-0 cursor-pointer hover:text-error"
                        >
                          <.icon name="icon-x" class="size-3" />
                        </button>
                      </li>
                    </ul>
                    <button
                      :if={@pids != []}
                      type="button"
                      id="config-pids-clear"
                      phx-click={@on_remove_process}
                      class="btn btn-soft btn-primary btn-xs mt-2 gap-1.5"
                    >
                      <.icon name="icon-x" class="size-3" /> Clear all
                    </button>
                    <%!-- Not type="hidden": LiveView counts that as used and would show its error before a submit. --%>
                    <.input field={@form[:pids]} class="hidden" />
                  </div>
                </section>

                <section>
                  <.section_title hint="At least one is required">Stop after</.section_title>
                  <div class="grid grid-cols-3 gap-4">
                    <.field field={@form[:max_events]} label="Max events" type="number" min="1" />
                    <.field field={@form[:max_rate]} label="Max events / s" type="number" min="1" />
                    <div>
                      <label for={@form[:max_time].id} class="mb-1 block text-sm font-medium">
                        Max time
                      </label>
                      <.input_with_units
                        field={@form[:max_time]}
                        unit_field={@form[:max_time_unit]}
                        units={["s", "ms"]}
                        min="1"
                        side={:top}
                        float_errors
                      />
                    </div>
                  </div>
                </section>
              </div>
              <div class="space-y-10">
                <section>
                  <.section_title>Capture</.section_title>
                  <div class="border-base-300 divide-base-300 rounded-box divide-y border">
                    <.capture_row title="Calls record" hint="Arguments cost more than arity.">
                      <.segmented
                        name={@form[:capture].name}
                        value={@form[:capture].value}
                        size="sm"
                        options={[
                          %{value: "arity", label: "Arity", id: "config_capture_arity"},
                          %{value: "args", label: "Arguments", id: "config_capture_args"}
                        ]}
                      />
                    </.capture_row>
                    <.capture_row
                      title="Which calls"
                      hint="Global traces calls from other modules. Local also traces calls from inside the module."
                    >
                      <.segmented
                        name={@form[:scope].name}
                        value={@form[:scope].value}
                        size="sm"
                        options={[
                          %{value: "global", label: "Global", id: "config_scope_global"},
                          %{value: "local", label: "Local", id: "config_scope_local"}
                        ]}
                      />
                    </.capture_row>
                    <.capture_row title="Return values" hint={@return_values_hint}>
                      <%!-- A disabled checkbox sends nothing, so this carries the choice kept for when the match spec lets go. --%>
                      <input
                        type="hidden"
                        name={@form[:return_trace].name}
                        value={to_string(@match_spec_return_trace? and @return_trace?)}
                      />
                      <input
                        type="checkbox"
                        id={@form[:return_trace].id}
                        name={@form[:return_trace].name}
                        value="true"
                        checked={@return_trace? or @match_spec_return_trace?}
                        disabled={@match_spec_return_trace?}
                        aria-label="Return values"
                        class="toggle toggle-primary disabled:opacity-60"
                      />
                    </.capture_row>
                  </div>
                </section>

                <section>
                  <.section_title>Advanced</.section_title>
                  <div class="grid grid-cols-2 gap-4">
                    <div>
                      <div class="mb-1 flex items-center gap-1.5">
                        <label for={@form[:budget].id} class="text-sm font-medium">
                          Max size per captured term
                        </label>
                        <.tooltip id="config-budget-tip" position="top" tip_class="max-w-sm">
                          <button
                            type="button"
                            class="text-base-content/60 hover:text-base-content"
                            aria-label="About the term size limit"
                          >
                            <.icon name="icon-circle-help" class="size-3.5" />
                          </button>
                          <:content>
                            <div class="space-y-1.5 text-left text-xs leading-relaxed">
                              <p>
                                Caps each captured term on its own: a call's arguments, a return value, an exception.
                              </p>
                              <p>
                                Atoms, small integers, list cells, tuples and map entries cost 1 each. Strings and binaries cost 1 per byte, so a long binary is cut at the limit.
                              </p>
                              <p>
                                What doesn't fit is replaced with a marker, and the event shows as truncated in the log.
                              </p>
                              <p>
                                It only matters when arguments or return values are captured. A higher limit costs the traced node more memory and network. Maximum 100,000.
                              </p>
                            </div>
                          </:content>
                        </.tooltip>
                      </div>
                      <.input field={@form[:budget]} type="number" min="0" />
                    </div>
                    <div class="col-span-2">
                      <div class="mb-1 flex h-6 items-center gap-2">
                        <label for={@form[:match_spec_enabled].id} class="text-sm font-medium">
                          Match spec
                        </label>
                        <input type="hidden" name={@form[:match_spec_enabled].name} value="false" />
                        <input
                          type="checkbox"
                          id={@form[:match_spec_enabled].id}
                          name={@form[:match_spec_enabled].name}
                          value="true"
                          checked={@match_spec_enabled?}
                          class="toggle toggle-primary toggle-sm"
                        />
                        <.segmented
                          name={@form[:match_spec_syntax].name}
                          value={@form[:match_spec_syntax].value}
                          class={["ml-auto", not @match_spec_enabled? && "hidden"]}
                          options={[
                            %{
                              value: "elixir",
                              label: "Elixir",
                              id: "config_match_spec_syntax_elixir"
                            },
                            %{value: "erlang", label: "Erlang", id: "config_match_spec_syntax_erlang"}
                          ]}
                        />
                      </div>
                      <div
                        id="config-match-spec-editor"
                        phx-hook="CodeEditor"
                        data-syntax={@form[:match_spec_syntax].value}
                        data-placeholder={@match_spec_placeholder}
                        data-label="Match spec"
                        data-max-length={@match_spec_max_length}
                        data-disabled={not @match_spec_enabled?}
                      >
                        <div
                          id="config-match-spec-frame"
                          class={[
                            "textarea font-mono h-auto w-full p-0",
                            not @match_spec_enabled? && "cursor-not-allowed opacity-60",
                            @form[:match_spec_source].errors != [] && "textarea-error"
                          ]}
                        >
                          <div id="config-match-spec-code" phx-update="ignore" data-editor></div>
                        </div>
                        <%!-- phx-update="ignore": the editor owns the text, a patch would put back an older one. --%>
                        <div id="config-match-spec-editor-errors" aria-live="polite">
                          <.input
                            field={@form[:match_spec_source]}
                            type="textarea"
                            class="hidden"
                            phx-debounce="300"
                            phx-update="ignore"
                          />
                        </div>
                      </div>
                    </div>
                  </div>
                </section>
              </div>
            </div>
          </div>

          <div class="border-base-200 flex items-center gap-2 border-t px-8 py-4">
            <p :if={@error} id="config-error" class="text-error mr-auto text-sm">{@error}</p>
            <button
              type="button"
              id="config-cancel"
              phx-click={@on_cancel}
              class="btn btn-ghost ml-auto"
            >
              Cancel
            </button>
            <button
              type="submit"
              id="config-save"
              name="action"
              value="save"
              disabled={@pending?}
              class={["btn", @changed? && "btn-success dark:text-base-100"]}
            >
              Save
            </button>
            <button
              type="submit"
              id="config-start"
              name="action"
              value="start"
              disabled={@pending?}
              class="btn btn-primary"
            >
              <.icon name="icon-play" class="size-3.5" /> Save and start
            </button>
          </div>
        </.form>
      </.focus_wrap>

      <button
        type="button"
        id="config-backdrop"
        phx-click={@on_cancel}
        class="modal-backdrop"
        aria-label="Close session parameters"
      >
        Close
      </button>
    </div>
    """
  end

  defp match_spec_placeholder(syntax) when syntax in [:erlang, "erlang"],
    do: "fun([A, _]) when A > 10 -> true end"

  defp match_spec_placeholder(_elixir), do: "fn [a, _] when a > 10 -> true end"

  attr :hint, :string, default: nil
  slot :inner_block, required: true

  defp section_title(assigns) do
    ~H"""
    <div class="mb-2 flex items-baseline gap-2">
      <h3 class="font-mono tracking-label text-base-content/60 text-xs font-semibold uppercase">
        {render_slot(@inner_block)}
      </h3>
      <span :if={@hint} class="text-base-content/60 text-xs">{@hint}</span>
    </div>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :type, :string, required: true
  attr :rest, :global, include: ~w(min placeholder)

  defp field(assigns) do
    ~H"""
    <div>
      <label for={@field.id} class="mb-1 block text-sm font-medium">{@label}</label>
      <.input
        field={@field}
        type={@type}
        float_errors
        {@rest}
      />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :kind, :string, required: true
  attr :on_pick, :string, required: true

  attr :rows, :any,
    default: nil,
    doc: "`nil` while closed, `:loading`, `:error`, `:no_module` or the rows"

  attr :empty, :string, required: true
  attr :field, Phoenix.HTML.FormField, default: nil
  attr :name, :string, default: nil
  attr :value, :string, default: nil
  attr :placeholder, :string, default: nil
  attr :class, :string, default: nil
  attr :debounce, :string, default: "200"
  attr :answers, :string, default: nil, doc: "the text the rows answer"
  attr :never_submits, :boolean, default: false, doc: "Enter with no row to pick does nothing"
  attr :above, :boolean, default: false, doc: "the list opens above the input, best row lowest"

  defp suggest(assigns) do
    {rows, status, message} =
      case assigns.rows do
        nil -> {nil, nil, nil}
        :loading -> {[], "loading", "Searching…"}
        :error -> {[], "error", "Couldn't load suggestions"}
        :no_module -> {[], "no-module", "Choose a loaded module first"}
        [] -> {[], "empty", assigns.empty}
        rows -> {Enum.with_index(rows), nil, nil}
      end

    assigns =
      assign(assigns,
        rows: rows,
        status: status,
        message: message,
        input_id: if(assigns.field, do: assigns.field.id, else: assigns.name),
        # A `value` passed next to a field never counts as changed, so a cleared field keeps its text.
        input:
          if(assigns.field,
            do: %{field: assigns.field},
            else: %{id: assigns.name, name: assigns.name, value: assigns.value}
          )
      )

    ~H"""
    <div
      id={@id}
      phx-hook=".Suggest"
      data-never-submits={@never_submits}
      data-above={@above}
      class={["group", @class]}
    >
      <label for={@input_id} class="mb-1 block text-sm font-medium">{@label}</label>
      <div class="relative">
        <.input
          class="font-mono"
          role="combobox"
          aria-autocomplete="list"
          aria-controls={"#{@id}-list"}
          aria-expanded="false"
          placeholder={@placeholder}
          phx-debounce={@debounce}
          float_errors
          {@input}
        />
        <ul
          :if={@rows}
          id={"#{@id}-list"}
          role="listbox"
          aria-label={"#{@label} suggestions"}
          data-answers={@answers}
          class={[
            "bg-base-100 border-base-300 rounded-box absolute right-0 left-0 z-40 hidden flex-col border p-1 shadow-lg group-focus-within:flex",
            if(@above, do: "bottom-full mb-1 flex-col-reverse", else: "top-full mt-1")
          ]}
        >
          <li
            :if={@status}
            id={"#{@id}-#{@status}"}
            role="presentation"
            class="text-base-content/60 px-3 py-2 text-sm"
          >
            {@message}
          </li>
          <li :for={{row, index} <- @rows} role="presentation">
            <button
              type="button"
              id={"#{@id}-row-#{index}"}
              role="option"
              tabindex="-1"
              data-fill={row.fill}
              phx-click={@on_pick}
              phx-value-kind={@kind}
              phx-value-pick={row.value}
              class="group/row font-mono flex w-full cursor-pointer items-center gap-3 rounded px-3 py-1.5 text-left text-sm aria-selected:bg-primary/10 hover:bg-base-200 hover:aria-selected:bg-primary/10"
            >
              <span class="min-w-12 truncate">{row.value}</span>
              <span :if={row.hint} class="text-base-content/60 min-w-0 truncate">{row.hint}</span>
              <span class="font-sans ml-auto flex min-w-0 items-center gap-2">
                <span :if={row.note} class="badge badge-ghost badge-sm min-w-0 shrink">
                  <span class="min-w-0 truncate">{row.note}</span>
                </span>
                <kbd
                  aria-hidden="true"
                  class="kbd kbd-xs hidden shrink-0 group-aria-selected/row:inline-flex"
                >
                  ↵
                </kbd>
              </span>
            </button>
          </li>
        </ul>
      </div>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Suggest">
      // Drives a suggestion list from its text input: arrows, Enter, Escape and filling the pick.
      export default {
        mounted() {
          this.active = -1
          this.closed = false
          this.typed = false
          this.el.addEventListener("keydown", (e) => this.onKeydown(e))
          // WebKit moves focus off the input on mousedown, which would close the list before the click.
          this.el.addEventListener("mousedown", (e) => {
            if (e.target.closest("[role=option]")) e.preventDefault()
          })
          this.el.addEventListener("click", (e) => {
            const row = e.target.closest("[role=option]")
            if (row) this.fill(row)
          })
          this.el.addEventListener("input", () => {
            this.typed = true
            this.toggle(false)
          })
          // Not reopened on focus: LiveView blurs and refocuses the input around a submit.
          for (const event of ["focusin", "focusout"]) {
            this.el.addEventListener(event, () => this.toggle(this.closed))
          }
          this.onResize = () => this.paint()
          window.addEventListener("resize", this.onResize)
        },
        destroyed() {
          window.removeEventListener("resize", this.onResize)
        },
        updated() {
          this.typed = false
          this.active = Math.min(Math.max(this.active, this.rest()), this.rows().length - 1)
          this.paint()
        },
        input() {
          return this.el.querySelector("[role=combobox]")
        },
        list() {
          return this.el.querySelector("[role=listbox]")
        },
        rows() {
          return Array.from(this.el.querySelectorAll("[role=option]"))
        },
        // Enter picks the top row of typed text; a blank field has to keep saving the form.
        rest() {
          return this.input().value.trim() ? 0 : -1
        },
        // Rows for an older text stay up until the debounced one is answered.
        stale() {
          return this.list()?.dataset.answers !== this.input().value.trim()
        },
        target() {
          return this.stale() ? undefined : this.rows()[this.active]
        },
        open() {
          const list = this.list()
          return !!list && list.offsetParent !== null
        },
        toggle(closed) {
          this.closed = closed
          this.active = this.rest()
          this.paint()
        },
        fill(row) {
          const input = this.input()
          // LiveView sends a debounced change on blur; sent after the pick, it would undo it.
          input.dispatchEvent(new Event("blur"))
          // LiveView never patches the value of a focused input.
          input.value = row.dataset.fill
          this.toggle(true)
        },
        paint() {
          const list = this.list()
          if (list) list.style.display = this.closed ? "none" : ""
          const input = this.input()
          const active = this.target()
          this.rows().forEach((row) => row.setAttribute("aria-selected", row === active))
          const open = this.open()
          input.setAttribute("aria-expanded", open)
          if (active) input.setAttribute("aria-activedescendant", active.id)
          else input.removeAttribute("aria-activedescendant")
          // The modal body scrolls; when all three do not fit, the later one wins.
          if (open) for (const el of [list, input, active]) el?.scrollIntoView({ block: "nearest" })
        },
        onKeydown(e) {
          // WebKit reports the Enter that ends a composition as not composing, with keyCode 229.
          if (e.isComposing || e.keyCode === 229) return
          const rows = this.rows()
          if (e.key === "ArrowDown" || e.key === "ArrowUp") {
            if (!rows.length) return
            e.preventDefault()
            const forward = (e.key === "ArrowDown") !== ("above" in this.el.dataset)
            const reopensOnMarkedRow = this.closed && this.active >= 0
            if (!reopensOnMarkedRow) {
              this.active = forward
                ? (this.active + 1) % rows.length
                : (this.active <= 0 ? rows.length : this.active) - 1
            }
            this.closed = false
            this.paint()
          } else if (e.key === "Enter") {
            const open = this.open()
            const row = open && this.target()
            const waiting = this.typed || (open && this.stale())
            if (row || waiting || "neverSubmits" in this.el.dataset) e.preventDefault()
            if (row) row.click()
          } else if (e.key === "Escape" && this.open()) {
            e.stopPropagation()
            this.toggle(true)
          }
        }
      }
    </script>
    """
  end

  attr :title, :string, required: true
  attr :hint, :string, required: true
  slot :inner_block, required: true

  defp capture_row(assigns) do
    ~H"""
    <div class="flex items-center justify-between gap-6 px-5 py-4">
      <div>
        <div class="text-sm font-medium">{@title}</div>
        <div class="text-base-content/60 mt-0.5 text-xs">{@hint}</div>
      </div>
      <div class="shrink-0">{render_slot(@inner_block)}</div>
    </div>
    """
  end
end
