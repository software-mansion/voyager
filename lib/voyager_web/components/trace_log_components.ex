defmodule VoyagerWeb.Components.TraceLogComponents do
  @moduledoc """
  The tracing session page's Events card: the streamed table of a session's log
  entries, newest first, with its live/paused controls, its search form and its
  footer.
  """

  use VoyagerWeb, :component

  alias Phoenix.LiveView.AsyncResult
  alias Voyager.Services.TermSyntax
  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.Session
  alias VoyagerWeb.Components.DataTableComponents
  alias VoyagerWeb.Components.DetailsPanelComponents
  alias VoyagerWeb.Components.ProcessComponents
  alias VoyagerWeb.Components.ProcessInfoComponents
  alias VoyagerWeb.Components.TermComponents
  alias VoyagerWeb.Components.TracingComponents
  alias VoyagerWeb.Formatters
  alias VoyagerWeb.TermHighlight
  alias VoyagerWeb.TermTree.Segment
  alias VoyagerWeb.TermTree.State

  @row_cap 100
  @mark_lead 16
  @muted_glyph "bg-base-content/10 text-base-content/70"
  # The tooltip renders for every row and cannot scroll, so its terms share a line budget.
  @tip_lines 16
  @tip_width 90
  @kept_traces Tracer.kept_traces()
  @message_id "event-panel-message-term"

  @doc "The session's Events card: a streamed table of its log entries, newest first."
  attr :rows, :any, required: true, doc: "the `@streams` entry of the log entries"
  attr :trace_session, Session, required: true
  attr :live?, :boolean, required: true, doc: "whether new entries are still arriving"
  attr :paused?, :boolean, required: true
  attr :new_count, :integer, required: true, doc: "traces that arrived while paused"
  attr :trace_rows, :integer, required: true, doc: "trace rows the stream holds"
  attr :oldest_seq, :integer, required: true

  attr :node_name, :string,
    default: nil,
    doc: "the connected node's name, whose process pages its pids link to; nil for plain pids"

  attr :node, :atom, default: nil, doc: "the connected node"

  attr :search, :map,
    default: nil,
    doc:
      "the shown search: `query`, `total`, `shown`, `oldest_seq` and the `traces` it covered; nil for the live list"

  attr :search_form, Phoenix.HTML.Form, required: true

  attr :selection, :map,
    default: nil,
    doc: "the DOM ids of the `selected` row and its `partner` (nil when not shown); nil for none"

  attr :on_select, :string, required: true, doc: "clicked on a trace row with its `seq`"
  attr :on_pause, :string, required: true
  attr :on_resume, :string, required: true
  attr :on_older, :string, required: true
  attr :on_ack, :string, required: true, doc: "pushed once the browser applied a live flush"
  attr :on_search, :string, required: true

  def log(assigns) do
    config = assigns.trace_session.config

    assigns =
      assigns
      |> assign(:durations?, config.return_trace)
      |> assign(:wildcard?, config.function == "_")
      |> assign(:syntax, TermSyntax.current())

    ~H"""
    <div
      id="session-log"
      class="card bg-base-100 border-base-200 text-base-content flex min-h-0 flex-1 flex-col border shadow-sm"
    >
      <%!-- A hook push locks its element until the reply, so an empty one keeps the rows out of it. --%>
      <span id="session-log-ack" phx-hook=".LogAck" data-ack-event={@on_ack} hidden></span>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".LogAck">
        export default {
          mounted() {
            this.handleEvent("log-flushed", () => this.pushEvent(this.el.dataset.ackEvent, {}))
          }
        }
      </script>
      <%!-- Streamed rows keep their markup when the selection moves, so it is styled from outside them. --%>
      <style
        :if={@selection}
        id="log-selection"
        data-selected={@selection.selected}
        data-partner={@selection.partner}
      >
        <%= selection_css(@selection) %>
      </style>
      <%!-- One tip for all rows: a hidden tip still takes part in layout, and each patch walks it. --%>
      <.tooltip_portal id="log-term" interactive tip_class="max-w-3xl!">
        <div id="log-term-slot" phx-update="ignore" data-tooltip-slot></div>
      </.tooltip_portal>
      <ProcessComponents.pid_tip :if={@node_name} id="log-pid" />
      <.tooltip_portal id="log-truncated">
        <span id="log-truncated-slot" phx-update="ignore" data-tooltip-slot></span>
      </.tooltip_portal>
      <div class="border-base-200 flex flex-none items-center justify-between gap-3 border-b px-5 py-2.5">
        <div class="flex items-center gap-2">
          <h2 class="text-sm font-semibold">Events</h2>
          <span
            :if={@live? and not @paused? and is_nil(@search)}
            id="log-live"
            class="badge badge-sm badge-soft badge-success gap-1.5 font-medium"
          >
            <span class="size-1.5 relative flex">
              <span class="bg-success size-full absolute inline-flex animate-ping rounded-full opacity-75"></span>
              <span class="bg-success size-1.5 relative inline-flex rounded-full"></span>
            </span>
            Live
          </span>
          <span
            :if={@live? and @paused? and is_nil(@search)}
            id="log-paused"
            class="badge badge-sm badge-soft badge-warning gap-1 font-medium"
          >
            <.icon name="icon-pause" class="size-3" /> Paused
          </span>
          <span
            :if={@search && @search.total}
            id="log-matches"
            class="badge badge-sm badge-soft badge-primary font-mono font-medium"
          >
            {TracingComponents.count(@search.total, "match", "matches")}
          </span>
        </div>
        <div class="flex items-center gap-2">
          <.form
            for={@search_form}
            id="log-search-form"
            phx-change={@on_search}
            phx-submit={@on_search}
          >
            <label
              id="log-search-field"
              phx-hook=".SearchShortcut"
              class="input input-sm w-80 transition-shadow focus-within:shadow-sm"
            >
              <.icon name="icon-search" class="text-base-content/60 size-4" />
              <input
                id="log-search"
                type="search"
                name={@search_form[:query].name}
                value={@search_form[:query].value}
                phx-debounce="300"
                disabled={@trace_session.traces == 0 and is_nil(@search)}
                placeholder={search_placeholder(@trace_session)}
                aria-label="Search traces"
                class="peer"
              />
              <kbd
                :if={@trace_session.traces > 0}
                class="bg-base-content/10 text-base-content/70 min-w-5 font-sans hidden h-5 items-center justify-center rounded-sm px-1 text-xs peer-placeholder-shown:inline-flex"
              >
                /
              </kbd>
            </label>
            <script :type={Phoenix.LiveView.ColocatedHook} name=".SearchShortcut">
              export default {
                mounted() {
                  this.onKey = (e) => {
                    if (e.key !== "/" || e.target.closest("input, textarea, select, [contenteditable]")) return
                    e.preventDefault()
                    this.el.querySelector("input").focus()
                  }
                  window.addEventListener("keydown", this.onKey)
                },
                destroyed() {
                  window.removeEventListener("keydown", this.onKey)
                }
              }
            </script>
          </.form>
          <button
            :if={@live? and not @paused? and is_nil(@search)}
            type="button"
            id="log-pause"
            phx-click={@on_pause}
            class="btn btn-sm"
          >
            <.icon name="icon-pause" class="size-3.5" /> Pause view
          </button>
          <button
            :if={@paused? and is_nil(@search)}
            type="button"
            id="log-resume"
            phx-click={@on_resume}
            class="btn btn-sm btn-primary"
          >
            <%= if @live? do %>
              <.icon name="icon-play" class="size-3.5" /> Resume view
            <% else %>
              <.icon name="icon-rotate-cw" class="size-3.5" /> Load newest
            <% end %>
            <span
              :if={@new_count > 0}
              id="log-new-count"
              class="badge badge-xs bg-primary-content/20 text-primary-content font-mono border-0"
            >
              {Formatters.format_integer(@new_count)} new
            </span>
          </button>
        </div>
      </div>
      <div class="min-h-0 flex-1 overflow-auto px-5">
        <table class="table-pin-rows table-md table w-full table-fixed">
          <thead>
            <tr class="font-mono tracking-label text-base-content/70 text-xs font-semibold uppercase">
              <th class="bg-base-100 w-36 py-3">Time</th>
              <th class="bg-base-100 w-38 py-3">PID</th>
              <th class="bg-base-100 py-3">
                {if @wildcard?, do: "Call / result", else: "Arguments / result"}
              </th>
              <th :if={@durations?} id="log-duration" class="bg-base-100 w-28 py-3 text-right">
                Duration
              </th>
            </tr>
          </thead>
          <tbody id="session-log-rows" phx-update="stream" phx-hook=".RowSelection">
            <.log_row
              :for={{dom_id, entry} <- @rows}
              id={dom_id}
              entry={entry}
              durations?={@durations?}
              wildcard?={@wildcard?}
              syntax={@syntax}
              node={@node}
              node_name={@node_name}
              query={@search && @search.query}
              on_select={@on_select}
            />
          </tbody>
        </table>
        <script :type={Phoenix.LiveView.ColocatedHook} name=".RowSelection">
          export default {
            mounted() {
              // LiveView runs phx-click on window, so a click that ends a text selection stops here.
              this.el.addEventListener("click", (e) => {
                const cell = e.target.closest("td[phx-click]")
                const selection = window.getSelection()
                if (cell && e.detail > 0 && !selection.isCollapsed && selection.containsNode(cell, true))
                  e.stopPropagation()
              })
            }
          }
        </script>
        <p
          :if={@search && @search.total == 0}
          id="log-no-matches"
          class="text-base-content/70 py-6 text-center text-sm"
        >
          No traces match the search.
        </p>
      </div>
      <div
        id="log-footer"
        class="border-base-200 min-h-11 flex flex-none items-center justify-between gap-3 border-t px-5 py-1.5"
      >
        <p class="text-base-content/70 min-w-0 truncate text-xs">
          {if @search,
            do: search_footer(@search, @trace_session),
            else: footer(@trace_session, @trace_rows, @oldest_seq, @new_count)}
        </p>
        <div class="flex shrink-0 items-center gap-4">
          <span id="log-legend" class="text-base-content/70 flex items-center gap-3 text-xs">
            <span
              :for={type <- [:call, :return, :exception]}
              class="flex items-center gap-1"
            >
              <.icon name={glyph(type)} class={["size-3.5", glyph_class(type)]} />
              {type_label(type)}
            </span>
          </span>
          <button
            :if={older?(@search, @oldest_seq)}
            type="button"
            id="log-older"
            phx-click={@on_older}
            class="btn btn-sm"
          >
            <.icon name="icon-move-down" class="size-3.5" /> Load older
          </button>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  The event details panel: the call the selected event belongs to, as `Tracer.find_call/2` found it,
  with its call event's arguments and its outcome.
  """
  attr :seq, :integer, default: nil, doc: "the selected event's seq; closed when nil"
  attr :call, AsyncResult, required: true
  attr :node, :atom, default: nil, doc: "the connected node; only its pids link to their page"
  attr :current_url, :string, required: true
  attr :term_states, :map, required: true, doc: "`VoyagerWeb.Hooks.TermTreeHook`'s states"
  attr :copy_texts, :map, required: true, doc: "what each term's button copies, by inspector id"
  attr :on_close, :string, required: true

  def event_panel(assigns) do
    # A lookup still out has a nil result, which reads as neither half.
    call_event = assigns.call.result[:call_event]
    outcome = assigns.call.result[:outcome]
    event = call_event || outcome
    types = for %{type: type} <- [call_event, outcome], do: type

    {outcome_title, outcome_at_label} =
      if match?(%{type: :exception}, outcome),
        do: {"Exception", "Raised at"},
        else: {"Return value", "Returned at"}

    assigns =
      assigns
      |> assign(:open?, assigns.seq != nil)
      |> assign(
        :return_trace?,
        match?(%{config: %{return_trace: true}}, assigns.call.result) and
          call_event[:returns] != false
      )
      |> assign(:call_event, call_event)
      |> assign(:outcome, outcome)
      |> assign(:event, event)
      |> assign(:types, if(event, do: types, else: [:call]))
      |> assign(:args?, is_list(call_event[:args]))
      |> assign(:message?, match?(%{message: _message}, call_event))
      |> assign(:outcome_title, outcome_title)
      |> assign(:outcome_at_label, outcome_at_label)
      |> assign(:process, event && process_label(event[:process]))
      |> assign(:link?, event && node(event.pid) == assigns.node)

    ~H"""
    <DetailsPanelComponents.panel id="event-panel" open?={@open?}>
      <div :if={@open?} class="border-base-200 flex items-start gap-3 border-b px-5 py-4">
        <div class="flex min-w-0 flex-1 flex-col gap-1.5">
          <div class="font-mono text-base-content flex items-center gap-3 text-xs uppercase">
            <span
              :for={type <- @types}
              id={"event-panel-type-#{type}"}
              class="flex items-center gap-2"
            >
              <.icon name={glyph(type)} class={["size-3.5", glyph_class(type)]} />
              {type_label(type)}
            </span>
          </div>
          <DetailsPanelComponents.copyable
            :if={@event}
            id="event-panel-mfa"
            class="font-mono text-base-content break-all text-sm font-medium"
            text={Formatters.format_mfa(@event.mfa)}
            label="Copy MFA"
          />
        </div>
        <DetailsPanelComponents.close_button panel_id="event-panel" on_close={@on_close} />
      </div>

      <div :if={@open?} class="flex flex-1 flex-col overflow-y-auto px-5 py-4">
        <.async_result assign={@call}>
          <:loading>
            <.loading_state id="event-panel-loading" message="Loading event…" />
          </:loading>
          <:failed>
            <.error_state id="event-panel-error" message="Could not load the event." />
          </:failed>
          <div :if={@event} class="flex flex-col gap-5">
            <DetailsPanelComponents.section title="Overview">
              <DetailsPanelComponents.kv label="PID">
                <ProcessComponents.process_link
                  :if={@link?}
                  id="event-panel-pid"
                  pid={@event.pid}
                  current_url={@current_url}
                />
                <span :if={!@link?} id="event-panel-pid" class="text-primary">
                  {Formatters.pid(@event.pid)}
                </span>
              </DetailsPanelComponents.kv>
              <DetailsPanelComponents.kv :if={@process} label="Process" value={@process} />
              <DetailsPanelComponents.kv
                :if={@call_event}
                id="event-panel-called-at"
                label="Called at"
                value={panel_at(@call_event.at)}
              />
              <DetailsPanelComponents.kv
                :if={@outcome}
                id="event-panel-outcome-at"
                label={@outcome_at_label}
                value={panel_at(@outcome.at)}
              />
              <DetailsPanelComponents.kv :if={@call_event && @outcome} label="Duration">
                <span id="event-panel-duration">{format_duration(@outcome.duration_us)}</span>
              </DetailsPanelComponents.kv>
              <p
                :if={!@call_event}
                id="event-panel-no-call"
                class="text-base-content/70 py-2.5 text-xs"
              >
                Call not found
              </p>
              <p
                :if={@return_trace? and !@outcome}
                id="event-panel-no-outcome"
                class="text-base-content/70 py-2.5 text-xs"
              >
                No return found
              </p>
            </DetailsPanelComponents.section>

            <DetailsPanelComponents.section :if={@args?} title="Arguments">
              <.event_terms
                id="event-panel-args"
                event={@call_event}
                term_states={@term_states}
                copy_texts={@copy_texts}
                copy_label="Copy argument"
              />
            </DetailsPanelComponents.section>

            <DetailsPanelComponents.section :if={@message?} title="Message">
              <.event_terms
                id="event-panel-message"
                event={@call_event}
                message?
                term_states={@term_states}
                copy_texts={@copy_texts}
                copy_label="Copy message"
              />
            </DetailsPanelComponents.section>

            <DetailsPanelComponents.section :if={@outcome} title={@outcome_title}>
              <.event_terms
                id="event-panel-outcome"
                event={@outcome}
                term_states={@term_states}
                copy_texts={@copy_texts}
                copy_label="Copy value"
              />
            </DetailsPanelComponents.section>
          </div>
        </.async_result>
      </div>
    </DetailsPanelComponents.panel>
    """
  end

  @doc "The `{inspector_id, label, term}` of each term `event_panel/1` shows of `event`."
  @spec panel_terms(map()) :: [{String.t(), String.t() | nil, term()}]
  def panel_terms(%{type: :call} = call) do
    args = for {label, arg} <- labelled_args(call), do: {"event-panel-arg-#{label}", label, arg}
    args ++ for(%{message: message} <- [call], do: {@message_id, nil, message})
  end

  def panel_terms(outcome),
    do: for({label, term} <- labelled_terms(outcome), do: {"event-panel-value", label, term})

  attr :id, :string, required: true
  attr :event, :map, required: true
  attr :term_states, :map, required: true
  attr :copy_texts, :map, required: true
  attr :copy_label, :string, required: true
  attr :message?, :boolean, default: false, doc: "show the call's message, not its arguments"

  defp event_terms(assigns) do
    terms =
      Enum.filter(
        panel_terms(assigns.event),
        &(match?({@message_id, _, _}, &1) == assigns.message?)
      )

    assigns = assign(assigns, :terms, terms)

    ~H"""
    <div id={@id} class="flex flex-col gap-2">
      <div :for={{id, label, term} <- @terms} class="flex items-start gap-3">
        <span :if={label} class="font-mono text-base-content/50 min-w-5 shrink-0 text-right text-xs">
          {label}
        </span>
        <ProcessInfoComponents.copyable_term
          id={id}
          term={term}
          text={@copy_texts[id]}
          state={Map.get(@term_states, id, %State{})}
          label={@copy_label}
          size={:sm}
          class="min-w-0 overflow-x-auto"
        />
      </div>
      <p :if={@event[:truncated]} id={"#{@id}-truncated"} class="text-base-content/50 text-xs">
        Truncated on the remote node to fit the capture budget
      </p>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :entry, :map, required: true
  attr :durations?, :boolean, required: true
  attr :wildcard?, :boolean, required: true
  attr :syntax, :atom, required: true
  attr :node, :atom, default: nil
  attr :node_name, :string, default: nil
  attr :query, :string, default: nil
  attr :on_select, :string, required: true

  defp log_row(%{entry: %{kind: :trace}} = assigns) do
    assigns =
      assigns
      |> assign(:process, process_label(assigns.entry[:process]))
      # A reconfigure can move a session to another node, so each pid links only to its own.
      |> assign(:link?, assigns.node_name && node(assigns.entry.pid) == assigns.node)

    ~H"""
    <%!-- A blocking fade holds back every patch, and rows stream in faster than it ends. --%>
    <tr
      id={@id}
      phx-mounted={
        @entry[:live] &&
          JS.transition(
            {"transition-colors duration-1000",
             if(@entry.type == :exception, do: "bg-error/15", else: "bg-success/10"), ""},
            time: 1000,
            blocking: false
          )
      }
      class={[
        "h-11",
        if(@entry.type == :exception,
          do: "bg-error/5 hover:bg-error/10",
          else: "hover:bg-base-content/3"
        )
      ]}
    >
      <.time_cell id={"#{@id}-time"} at={@entry.at} on_select={@on_select} seq={@entry.seq} />
      <td class="py-2">
        <ProcessComponents.pid_cell
          :if={@link?}
          pid={@entry.pid}
          row_id={@id}
          href={~p"/node/#{@node_name}/processes/#{Formatters.format_pid(@entry.pid)}"}
          tip="#log-pid-tip"
        />
        <DataTableComponents.value_cell
          :if={!@link?}
          id={"#{@id}-pid"}
          value={Formatters.pid(@entry.pid)}
          class="text-primary"
        />
      </td>
      <td class="cursor-pointer py-2" phx-click={@on_select} phx-value-seq={@entry.seq}>
        <div class="flex items-center gap-2">
          <.icon
            name={glyph(@entry.type)}
            class={["size-3.5 shrink-0", glyph_class(@entry.type)]}
            role="img"
            aria-label={type_label(@entry.type)}
          />
          <.tooltip
            id={"#{@id}-term"}
            interactive
            pinnable={false}
            align_to="td"
            class="min-w-0 flex-1"
            tip="#log-term-tip"
          >
            <span tabindex="0" class="font-mono block min-w-0 truncate text-sm">
              <span :if={mfa_prefix?(@entry, @wildcard?)} class="text-base-content/50 mr-1">
                {fun_arity(@entry.mfa)}
              </span>
              <span class={term_class(@entry.type)}>
                <.highlighted
                  text={term_text(@entry, @wildcard?, @query)}
                  syntax={if plain?(@entry), do: nil, else: @syntax}
                  query={@query}
                  clip?
                />
              </span>
            </span>
            <:content>
              <div class="border-base-200 font-mono mb-2 flex flex-col gap-1 border-b pb-2">
                <div class="flex items-center gap-2">
                  <.icon
                    name={glyph(@entry.type)}
                    class={["size-3.5 shrink-0", glyph_class(@entry.type)]}
                  />
                  <span class="min-w-0 truncate font-semibold">
                    <.highlighted
                      text={Formatters.format_mfa(@entry.mfa)}
                      syntax={@syntax}
                      query={@query}
                    />
                  </span>
                  <span class="text-base-content/60 font-sans ml-auto shrink-0">
                    {tip_meta(@entry)}
                  </span>
                </div>
                <div class="flex items-center gap-2">
                  <span class="text-primary shrink-0">{Formatters.pid(@entry.pid)}</span>
                  <span :if={@process} class="min-w-0 truncate">
                    <.highlighted text={@process} syntax={@syntax} query={@query} />
                  </span>
                  <span class="text-base-content/60 font-sans ml-auto shrink-0">
                    {full_at(@entry.at)}
                  </span>
                </div>
              </div>
              <div
                :for={{label, text, cut?} <- tip_terms(@entry)}
                class="font-mono flex gap-3"
              >
                <span :if={label} class="text-base-content/50 min-w-5 shrink-0 text-right">
                  {label}
                </span>
                <span class="min-w-0 flex-1 whitespace-pre-wrap break-all"><.highlighted
                  text={text}
                  syntax={@syntax}
                  query={@query}
                /><span :if={cut?} class="text-base-content/50">…</span></span>
              </div>
            </:content>
          </.tooltip>
          <.tooltip
            :if={@entry[:truncated]}
            id={"#{@id}-truncated"}
            class="shrink-0"
            tip="#log-truncated-tip"
          >
            <.icon
              name="icon-circle-alert"
              class="text-base-content/40 size-3.5 transition-colors hover:text-warning"
              tabindex="0"
              role="img"
              aria-label="Truncated on the remote node"
            />
            <:content>Truncated on the remote node to fit the capture budget</:content>
          </.tooltip>
        </div>
      </td>
      <td
        :if={@durations?}
        class="font-mono cursor-pointer truncate py-2 text-right text-sm tabular-nums"
        phx-click={@on_select}
        phx-value-seq={@entry.seq}
      >
        {format_duration(@entry[:duration_us])}
      </td>
    </tr>
    """
  end

  defp log_row(%{entry: %{kind: :configured}} = assigns) do
    ~H"""
    <tr id={@id} class="bg-base-200 h-9">
      <.time_cell at={@entry.at} />
      <td class="py-2">
        <div class="flex items-center gap-2">
          <.control_glyph icon="icon-settings" class="bg-base-content/10 text-base-content/70" />
          <span class="text-sm font-medium">Configured</span>
        </div>
      </td>
      <td colspan={if @durations?, do: 2, else: 1} class="py-2">
        <div class="flex items-center gap-2">
          <.tooltip
            :if={@entry.config}
            id={"#{@id}-config"}
            position="bottom"
            align_to="td"
            class="min-w-0"
            tip_class="max-w-3xl!"
          >
            <span
              id={"#{@id}-changes"}
              tabindex="0"
              class="font-mono text-base-content/60 block truncate text-xs"
            >
              <span :if={by(@entry.origin)}>{by(@entry.origin)} · </span>
              <TracingComponents.config_changes config={@entry.config} previous={@entry[:previous]} />
            </span>
            <:content>
              <TracingComponents.config_table config={@entry.config} previous={@entry[:previous]} />
            </:content>
          </.tooltip>
        </div>
      </td>
    </tr>
    """
  end

  defp log_row(assigns) do
    {icon, glyph_class, row_class, title, detail} = control(assigns.entry)

    assigns =
      assign(assigns,
        icon: icon,
        glyph_class: glyph_class,
        row_class: row_class,
        title: title,
        detail: detail
      )

    ~H"""
    <tr id={@id} class={["h-9", @row_class]}>
      <.time_cell at={@entry[:at]} />
      <td colspan={if @durations?, do: 3, else: 2} class="py-2">
        <div class="flex items-center">
          <div class="min-w-38 flex shrink-0 items-center gap-2 pr-4">
            <.control_glyph icon={@icon} class={@glyph_class} />
            <span class="whitespace-nowrap text-sm font-medium">{@title}</span>
          </div>
          <span :if={@detail} class="font-mono text-base-content/70 min-w-0 truncate text-xs">
            {@detail}
          </span>
        </div>
      </td>
    </tr>
    """
  end

  attr :text, :string, required: true
  attr :syntax, :atom, required: true, doc: "nil renders the text unkinded"
  attr :query, :string, default: nil
  attr :clip?, :boolean, default: false, doc: "cuts the text to a row's length around its mark"

  defp highlighted(assigns) do
    ~H"""
    <span
      :for={{kind, marked?, text} <- highlight_parts(@text, @syntax, @query, @clip?)}
      class={kind && TermComponents.segment_class(%Segment{kind: kind})}
    ><mark :if={marked?} class="bg-warning/30 rounded-sm text-inherit">{text}</mark>{if !marked?,
      do: text}</span>
    """
  end

  defp highlight_parts(text, syntax, query, false), do: TermHighlight.parts(text, syntax, query)

  defp highlight_parts(text, syntax, query, true),
    do: text |> TermHighlight.parts(syntax, query) |> TermHighlight.clip(@mark_lead, @row_cap)

  attr :at, :integer, default: nil
  attr :id, :string, default: nil
  attr :on_select, :string, default: nil, doc: "clicked with `seq`; the time becomes its button"
  attr :seq, :integer, default: nil

  defp time_cell(%{at: nil} = assigns), do: ~H"<td></td>"

  defp time_cell(assigns) do
    {clock, millis} =
      assigns.at
      |> format_at()
      |> String.split_at(8)

    assigns = assign(assigns, clock: clock, millis: millis)

    ~H"""
    <td
      id={@id}
      class={["font-mono truncate py-2 text-sm tabular-nums", @on_select && "cursor-pointer"]}
      title={full_at(@at)}
      phx-click={@on_select}
      phx-value-seq={@seq}
    >
      <button
        :if={@on_select}
        type="button"
        class="cursor-pointer focus-visible:underline focus-visible:outline-none"
      >
        <.clock clock={@clock} millis={@millis} />
      </button>
      <.clock :if={!@on_select} clock={@clock} millis={@millis} />
    </td>
    """
  end

  attr :clock, :string, required: true
  attr :millis, :string, required: true

  defp clock(assigns) do
    ~H"""
    <span class="text-base-content/50">{@clock}</span><span class="text-base-content">{@millis}</span>
    """
  end

  attr :icon, :string, required: true
  attr :class, :string, required: true

  defp control_glyph(assigns) do
    ~H"""
    <span class={["size-5 flex shrink-0 items-center justify-center rounded-full", @class]}>
      <.icon name={@icon} class="size-3" />
    </span>
    """
  end

  defp control(%{kind: :started, origin: origin}),
    do: {"icon-play", "bg-success/15 text-success", "bg-base-200", "Started", by(origin)}

  defp control(%{kind: :stopped, reason: :stopped, origin: origin}),
    do: {"icon-square-filled", @muted_glyph, "bg-base-200", "Stopped", by(origin)}

  defp control(%{kind: :stopped, reason: reason}) do
    label = TracingComponents.stop_reason_label(reason)

    if TracingComponents.reason_tone(reason) == :error,
      do: {"icon-square-filled", "bg-error/15 text-error", "bg-error/10", "Stopped", label},
      else:
        {"icon-square-filled", "bg-warning/20 text-warning", "bg-warning/10", "Stopped", label}
  end

  defp control(%{kind: :dropped, count: count}),
    do:
      {"icon-circle-alert", "bg-warning/20 text-warning", "bg-warning/10",
       TracingComponents.count(count, "event", "events") <> " dropped", nil}

  defp control(%{kind: :evicted}),
    do:
      {"icon-info", "bg-info/15 text-info", "bg-info/10", "Older events evicted",
       "only the newest #{@kept_traces} stay in memory"}

  defp by(:mcp), do: "by MCP"
  defp by(_origin), do: nil

  defp glyph(:call), do: "icon-arrow-right"
  defp glyph(:return), do: "icon-arrow-left"
  defp glyph(:exception), do: "icon-x"

  defp glyph_class(:call), do: "text-base-content/50"
  defp glyph_class(:return), do: "text-success"
  defp glyph_class(:exception), do: "text-error"

  defp term_class(:exception), do: "text-error"
  defp term_class(_type), do: "text-base-content"

  defp term_text(%{type: :call, message: message}, _wildcard?, query),
    do: format_term(message, query)

  defp term_text(%{type: :call, args: args, mfa: {_module, function, _arity}}, wildcard?, query)
       when is_list(args) do
    name = if wildcard?, do: Atom.to_string(function), else: ""
    name <> "(" <> Enum.map_join(args, ", ", &format_term(&1, query)) <> ")"
  end

  defp term_text(%{type: :call, mfa: mfa}, _wildcard?, _query), do: fun_arity(mfa)

  defp term_text(%{type: :exception, value: {class, reason}}, _wildcard?, query),
    do: format_term(class, query) <> ", " <> format_term(reason, query)

  defp term_text(%{value: value}, _wildcard?, query), do: format_term(value, query)

  defp fun_arity({_module, function, arity}), do: "#{function}/#{arity}"

  defp mfa_prefix?(%{message: _message}, _wildcard?), do: true
  defp mfa_prefix?(entry, wildcard?), do: wildcard? and entry.type != :call

  defp format_term(term, nil),
    do: Formatters.format_term(term, limit: 20, printable_limit: @row_cap)

  # The search text is uncut, so a match can lie past the row's limits; clip/3 shortens the row.
  defp format_term(term, _query),
    do: Formatters.format_term(term, limit: :infinity, printable_limit: :infinity)

  defp tip_terms(entry) do
    terms = labelled_terms(entry)
    max_lines = max(2, div(@tip_lines, max(length(terms), 1)))
    Enum.map(terms, fn {label, term} -> tip_term(label, term, max_lines) end)
  end

  defp labelled_terms(%{type: :call} = entry) do
    message = if Map.has_key?(entry, :message), do: [{"Message", entry.message}], else: []
    labelled_args(entry) ++ message
  end

  defp labelled_terms(%{type: :exception, value: {class, reason}}),
    do: [{Formatters.format_term(class), reason}]

  defp labelled_terms(%{value: value}), do: [{nil, value}]

  defp labelled_args(entry) do
    args = if is_list(entry[:args]), do: entry.args, else: []
    Enum.with_index(args, fn arg, index -> {Integer.to_string(index + 1), arg} end)
  end

  defp tip_term(label, term, max_lines) do
    lines =
      term
      |> Formatters.format_term(limit: 50, printable_limit: 256, pretty: true, width: @tip_width)
      |> String.split("\n")

    {label, lines |> Enum.take(max_lines) |> Enum.join("\n"), length(lines) > max_lines}
  end

  defp process_label(name) when is_atom(name) and name not in [nil, :undefined],
    do: Formatters.format_term(name)

  defp process_label({_module, _function, _arity} = mfa), do: Formatters.format_mfa(mfa)
  defp process_label(_label), do: nil

  defp type_label(:call), do: "Call"
  defp type_label(:return), do: "Return"
  defp type_label(:exception), do: "Exception"

  defp plain?(%{type: :call, message: _message}), do: false
  defp plain?(%{type: :call, args: args}) when is_list(args), do: false
  defp plain?(%{type: type}), do: type != :return

  defp search_placeholder(%Session{traces: 0}), do: "No traces to search yet"

  defp search_placeholder(%Session{id: id, traces: traces}) when id > 0,
    do: "Search all #{Formatters.format_integer(traces)} traces"

  defp search_placeholder(_session), do: "Search newest #{@kept_traces} events"

  defp selection_css(selection) do
    [{selection.selected, 12}, {selection.partner, 5}]
    |> Enum.reject(fn {id, _percent} -> is_nil(id) end)
    |> Enum.map_join("\n", fn {id, percent} ->
      "##{id} { background-color: color-mix(in oklab, var(--color-primary) #{percent}%, transparent); }"
    end)
  end

  defp panel_at(at) do
    at
    |> DateTime.from_unix!(:microsecond)
    |> Calendar.strftime("%-d %b %Y, %H:%M:%S.%f UTC")
  end

  defp format_at(at) do
    at
    |> datetime()
    |> Calendar.strftime("%H:%M:%S.%f")
  end

  defp full_at(at) do
    at
    |> datetime()
    |> Calendar.strftime("%a %-d %b %Y, %H:%M:%S UTC")
  end

  defp datetime(at) do
    at
    |> DateTime.from_unix!(:microsecond)
    |> DateTime.truncate(:millisecond)
  end

  defp tip_meta(entry) do
    [type_label(entry.type), format_duration(entry[:duration_us])]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp format_duration(nil), do: nil
  defp format_duration(us) when us < 1_000, do: "#{us} µs"

  defp format_duration(us) when us < 10_000,
    do: :erlang.float_to_binary(us / 1_000, decimals: 2) <> " ms"

  defp format_duration(us) when us < 100_000,
    do: :erlang.float_to_binary(us / 1_000, decimals: 1) <> " ms"

  defp format_duration(us), do: Formatters.format_integer(round(us / 1_000)) <> " ms"

  defp older?(nil, oldest_seq), do: oldest_seq > 0
  defp older?(%{total: total, shown: shown}, _oldest_seq), do: is_integer(total) and shown < total

  defp search_footer(%{total: nil}, _session), do: "Searching…"

  defp search_footer(%{total: 0} = search, session),
    do: "No matches in #{search_scope(session, search)}"

  defp search_footer(%{total: total, shown: shown} = search, session) when shown < total,
    do:
      "Newest #{Formatters.format_integer(shown)} of #{Formatters.format_integer(total)} matches in #{search_scope(session, search)}"

  defp search_footer(%{total: total} = search, session),
    do:
      "#{TracingComponents.count(total, "match", "matches")} in #{search_scope(session, search)}"

  defp footer(%Session{traces: 0}, _trace_rows, _oldest_seq, _new_count), do: "No traces yet"

  defp footer(session, trace_rows, _oldest_seq, new_count) when new_count > 0,
    do:
      "#{Formatters.format_integer(trace_rows)} of #{Formatters.format_integer(session.traces)} traces shown"

  defp footer(session, trace_rows, oldest_seq, _new_count) when oldest_seq > 0,
    do:
      "Newest #{Formatters.format_integer(trace_rows)} of #{Formatters.format_integer(session.traces)} traces"

  defp footer(%Session{save: false, traces: traces}, trace_rows, _oldest_seq, _new_count)
       when trace_rows < traces,
       do:
         "All #{Formatters.format_integer(trace_rows)} kept events shown · #{Formatters.format_integer(traces)} traced"

  defp footer(session, _trace_rows, _oldest_seq, _new_count),
    do: "All #{TracingComponents.count(session.traces, "trace", "traces")} shown"

  defp search_scope(%Session{id: id}, %{traces: traces}) when id > 0,
    do: TracingComponents.count(traces, "trace", "traces")

  defp search_scope(_session, %{traces: traces}) when traces > @kept_traces,
    do: "the newest #{@kept_traces} events · older traces are no longer in memory"

  defp search_scope(_session, _search), do: "the newest #{@kept_traces} events"
end
