defmodule VoyagerWeb.TracingSessionLive do
  @moduledoc """
  Shows one tracing session, active or saved, and its run controls. It follows
  `Tracer.topic/0` and reloads a saved session once it stops being the active one.
  `?seq=` opens the event details panel on that trace event.
  """

  use VoyagerWeb, :live_view

  alias Phoenix.LiveView.AsyncResult
  alias Voyager.MatchSpec
  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.CallPairing
  alias Voyager.Services.Tracer.Session
  alias Voyager.TermFormatter
  alias VoyagerWeb.Components.TraceLogComponents
  alias VoyagerWeb.Components.TracingComponents
  alias VoyagerWeb.Formatters
  alias VoyagerWeb.FormSchemas.TraceConfigParams
  alias VoyagerWeb.Hooks.TermTreeHook
  alias VoyagerWeb.Hooks.TracingStatusHook
  alias VoyagerWeb.TracingSessionLive.ConfigModal
  alias VoyagerWeb.TracingSessionLive.Log
  alias VoyagerWeb.TracingSessionLive.Stats
  alias VoyagerWeb.TracingSessionLive.Suggestions
  alias VoyagerWeb.Utils.URL

  on_mount TermTreeHook

  @actions [:stop, :start, :load, :unload, :delete]
  @term_open_depth 3

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Integer.parse(id) do
      {id, ""} ->
        socket
        |> assign(:active_nav, :tracing)
        |> assign(:id, id)
        |> assign(:mode, nil)
        |> assign(:trace_session, AsyncResult.loading())
        |> assign(:pending, nil)
        |> assign(:confirm, nil)
        |> assign(:queued_session, nil)
        |> assign(:flush_scheduled?, false)
        |> assign(:editable?, false)
        |> assign(:config_form, nil)
        |> assign(:config_error, nil)
        |> assign(:copy_texts, %{})
        |> assign(:lookup, nil)
        |> assign_call(nil, %AsyncResult{})
        |> TracingStatusHook.defer_puts()
        |> Log.init()
        |> Stats.init()
        |> Suggestions.init()
        |> subscribe_and_load()
        |> ok()

      _invalid ->
        socket
        |> leave(:error, "No such tracing session.")
        |> ok()
    end
  end

  @impl true
  def handle_params(%{"seq" => seq}, _uri, socket) do
    case parse_seq(seq) do
      nil -> patch_event(socket, nil)
      seq -> open_event(socket, seq)
    end
    |> noreply()
  end

  def handle_params(_params, _uri, socket) do
    socket
    |> assign_call(nil, %AsyncResult{})
    |> noreply()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="tracing-session" class="relative flex h-full overflow-hidden">
      <div
        id="tracing-session-page"
        class="mx-auto flex h-full min-w-0 max-w-screen-2xl flex-1 flex-col gap-3 p-6 sm:p-8"
      >
        <.async_result :let={trace_session} assign={@trace_session}>
          <:loading>
            <.loading_state id="session-loading" message="Loading session…" />
          </:loading>
          <:failed>
            <.error_state id="session-error" message="Could not load the tracing session." />
          </:failed>
          <%!-- Assigns, not the `:let` variable: a variable in any attr re-sends the whole bar on every tick and flush. --%>
          <TracingComponents.session_bar
            trace_session={@trace_session.result}
            mode={@mode}
            pending?={@pending != nil}
            show_back_arrow={@can_go_back?}
            connected_node={@session.node}
            mcp_server={@mcp_agents.server}
            stats={stats(@trace_session.result, @rates, @now, @storage_limit_mb)}
            on_stop="stop"
            on_start="start"
            on_load="load"
            on_unload="unload"
            on_delete="delete"
            on_edit="edit-config"
          />
          <TracingComponents.empty_state
            :if={@mode == :active and is_nil(trace_session.config)}
            session_id={trace_session.id}
            node_name={@session.node_name}
            mcp_server={@mcp_agents.server}
            on_edit="edit-config"
          />
          <TraceLogComponents.log
            :if={trace_session.config}
            rows={@streams.entries}
            trace_session={trace_session}
            live?={@mode == :active and trace_session.status == :running}
            paused?={@paused?}
            new_count={@new_count}
            trace_rows={Log.trace_rows(@held)}
            oldest_seq={@oldest_seq}
            node={@session.node}
            node_name={@session.node_name}
            search={@search}
            search_form={@search_form}
            selection={@selection}
            on_select="select-event"
            on_pause="pause-log"
            on_resume="resume-log"
            on_older="load-older"
            on_ack="log-ack"
            on_search="search-log"
          />
        </.async_result>

        <TracingComponents.confirm_modal
          :if={@confirm}
          id={"#{@confirm}-session-modal"}
          title={confirm_title(@confirm)}
          confirm_label={confirm_label(@confirm)}
          on_confirm={"confirm-#{@confirm}"}
          on_cancel="cancel-confirm"
        >
          <p :if={@confirm == :stop} class="text-base-content/70 mt-1 text-sm">
            Tracing
            <span class="font-mono text-base-content">{TracingComponents.traced_mfa(
              @trace_session.result.config
            )}</span>
            on <span class="font-mono text-base-content">{@trace_session.result.node}</span>
            stops. {kept_copy(@trace_session.result.traces)}, and you can resume it later.
          </p>
          <p :if={@confirm == :delete} class="text-base-content/70 mt-1 text-sm">
            {deleted_copy(@trace_session.result.traces)} This cannot be undone.
          </p>
          <p :if={@confirm == :unload} class="text-base-content/70 mt-1 text-sm">
            It is not saved, so its parameters and traces are discarded. This cannot be undone.
          </p>
          <p :if={@confirm == :load} class="text-base-content/70 mt-1 text-sm">
            The session in the tracer is not saved, so its parameters and traces are discarded. This cannot be undone.
          </p>
        </TracingComponents.confirm_modal>

        <ConfigModal.config_modal
          :if={@config_form}
          form={@config_form}
          suggestions={@suggestions}
          error={@config_error}
          pending?={@pending != nil}
          on_change="validate-config"
          on_submit="save-config"
          on_cancel="cancel-config"
          on_pick="pick-suggestion"
          on_remove_process="remove-process"
        />
      </div>
      <TraceLogComponents.event_panel
        seq={@event_seq}
        call={@call}
        node={@session.node}
        current_url={@current_url}
        term_states={@term_states}
        copy_texts={@copy_texts}
        on_close="close-event-panel"
      />
    </div>
    """
  end

  @impl true
  def handle_event(
        "stop",
        _params,
        %{assigns: %{trace_session: %AsyncResult{result: %Session{status: :running}}}} = socket
      ) do
    socket
    |> assign(:confirm, :stop)
    |> noreply()
  end

  def handle_event("stop", _params, socket), do: noreply(socket)

  def handle_event("confirm-stop", _params, socket) do
    socket
    |> assign(:confirm, nil)
    |> run(:stop, fn -> Tracer.stop(:ui) end)
    |> noreply()
  end

  def handle_event("start", _params, socket) do
    id = socket.assigns.id

    socket
    |> run(:start, fn -> Tracer.start(:ui, id) end)
    |> noreply()
  end

  # A running session refuses the load as busy, so there is nothing to confirm.
  def handle_event(
        "load",
        _params,
        %{assigns: %{tracing_session: %Session{save: false, status: status}}} = socket
      )
      when status != :running do
    socket
    |> assign(:confirm, :load)
    |> noreply()
  end

  def handle_event("load", _params, socket) do
    id = socket.assigns.id

    socket
    |> run(:load, fn -> Tracer.load(id) end)
    |> noreply()
  end

  def handle_event("confirm-load", _params, socket) do
    id = socket.assigns.id

    socket
    |> assign(:confirm, nil)
    |> run(:load, fn -> Tracer.load(id) end)
    |> noreply()
  end

  def handle_event(
        "unload",
        _params,
        %{assigns: %{trace_session: %AsyncResult{result: %Session{save: false}}}} = socket
      ) do
    socket
    |> assign(:confirm, :unload)
    |> noreply()
  end

  def handle_event("unload", _params, socket) do
    socket
    |> run(:unload, &Tracer.close/0)
    |> noreply()
  end

  def handle_event("confirm-unload", _params, socket) do
    socket
    |> assign(:confirm, nil)
    |> run(:unload, &Tracer.close/0)
    |> noreply()
  end

  def handle_event(
        "delete",
        _params,
        %{assigns: %{trace_session: %AsyncResult{result: %Session{save: true, status: status}}}} =
          socket
      )
      when status != :running do
    socket
    |> assign(:confirm, :delete)
    |> noreply()
  end

  def handle_event("delete", _params, socket), do: {:noreply, socket}

  def handle_event("edit-config", _params, %{assigns: %{editable?: true, pending: nil}} = socket) do
    form =
      socket.assigns.trace_session.result.config
      |> TraceConfigParams.from_config()
      |> TraceConfigParams.changeset(%{})
      |> to_form(as: :config)

    socket
    |> assign(config_form: form, config_error: nil)
    |> Suggestions.open(form)
    |> noreply()
  end

  def handle_event("cancel-config", _params, socket) do
    socket
    |> assign(:config_form, nil)
    |> noreply()
  end

  def handle_event(
        "validate-config",
        %{"config" => attrs} = params,
        %{assigns: %{config_form: %Phoenix.HTML.Form{} = form}} = socket
      ) do
    changed = to_form(config_changeset(form, attrs), as: :config, action: :validate)

    socket
    |> assign(:config_form, changed)
    |> Suggestions.typed(form, changed, params["process_query"])
    |> noreply()
  end

  def handle_event(
        "pick-suggestion",
        %{"kind" => kind, "pick" => pick},
        %{assigns: %{config_form: %Phoenix.HTML.Form{} = form}} = socket
      )
      when is_binary(kind) and is_binary(pick) do
    {params, socket} = Suggestions.pick(socket, form, kind, pick)

    socket
    |> put_config_params(form, params)
    |> noreply()
  end

  def handle_event(
        "remove-process",
        params,
        %{assigns: %{config_form: %Phoenix.HTML.Form{} = form}} = socket
      ) do
    # "Clear all" sends no pid.
    remove? = fn pid -> params["pid"] in [nil, pid] end
    pids = TraceConfigParams.update_pids(form[:pids].value, &Enum.reject(&1, remove?))

    socket
    |> put_config_params(form, %{"pids" => pids})
    |> noreply()
  end

  def handle_event(
        "save-config",
        %{"config" => attrs} = params,
        %{assigns: %{editable?: true, pending: nil, config_form: %Phoenix.HTML.Form{} = form}} =
          socket
      ) do
    changeset = config_changeset(form, attrs)

    socket
    |> assign(:config_form, to_form(changeset, as: :config, action: :validate))
    |> save_config(Ecto.Changeset.apply_action(changeset, :validate), params["action"] == "start")
    |> noreply()
  end

  # Sent after the form closed or while its save runs: a reply would reopen it or race the save.
  def handle_event(event, _params, socket)
      when event in [
             "edit-config",
             "validate-config",
             "save-config",
             "pick-suggestion",
             "remove-process"
           ],
      do: {:noreply, socket}

  def handle_event("cancel-confirm", _params, socket) do
    socket
    |> assign(:confirm, nil)
    |> noreply()
  end

  def handle_event("confirm-delete", _params, socket) do
    id = socket.assigns.id

    socket
    |> assign(:confirm, nil)
    |> run(:delete, fn -> Tracer.delete(id) end)
    |> noreply()
  end

  def handle_event("pause-log", _params, socket) do
    socket
    |> Log.pause()
    |> noreply()
  end

  def handle_event("resume-log", _params, socket) do
    socket
    |> Log.load()
    |> noreply()
  end

  def handle_event("load-older", _params, socket) do
    socket
    |> Log.older()
    |> noreply()
  end

  def handle_event("log-ack", _params, socket) do
    socket
    |> Log.ack()
    |> schedule_flush()
    |> noreply()
  end

  def handle_event("search-log", %{"search" => %{"query" => query} = params}, socket)
      when is_binary(query) do
    socket
    |> Log.search(params)
    |> noreply()
  end

  def handle_event("search-log", _params, socket), do: {:noreply, socket}

  def handle_event("select-event", params, socket) do
    case parse_seq(params["seq"]) do
      nil ->
        {:noreply, socket}

      seq ->
        socket
        |> select_event(seq)
        |> noreply()
    end
  end

  def handle_event("close-event-panel", _params, socket) do
    socket
    |> patch_event(nil)
    |> noreply()
  end

  @impl true
  def handle_async(:call, result, %{assigns: %{lookup: :queued}} = socket) do
    socket
    |> assign(:lookup, nil)
    |> put_queued_lookup(result)
    |> noreply()
  end

  def handle_async(:call, result, socket) do
    socket
    |> assign(:lookup, nil)
    |> put_lookup(result)
    |> noreply()
  end

  # A broadcast for our id already ended the load, and is newer than its result.
  def handle_async(
        :session,
        _result,
        %{assigns: %{trace_session: %AsyncResult{loading: nil}}} = socket
      ),
      do: noreply(socket)

  def handle_async(:session, {:ok, {:ok, session, mode}}, socket) do
    socket
    |> put_session(session, mode)
    |> noreply()
  end

  def handle_async(:session, {:ok, {:error, :not_found}}, socket) do
    socket
    |> leave(:error, "No such tracing session.")
    |> noreply()
  end

  # A fresh result, not `failed(previous)`: the previous session's `ok?` would keep
  # its bar on screen and hide the failure.
  def handle_async(:session, {:exit, _reason}, socket) do
    socket
    |> assign(:confirm, nil)
    |> assign(:trace_session, AsyncResult.failed(%AsyncResult{}, :exit))
    |> noreply()
  end

  def handle_async(:delete, {:ok, {:ok, _row}}, socket) do
    socket
    |> leave(:info, "Tracing session deleted.")
    |> noreply()
  end

  def handle_async(:configure, result, socket) do
    socket = assign(socket, :pending, nil)

    case result do
      {:ok, {:ok, _session}} -> assign(socket, :config_form, nil)
      {:ok, {:error, reason}} -> config_failed(socket, reason)
      {:exit, _reason} -> config_failed(socket, :exit)
    end
    |> noreply()
  end

  def handle_async({:suggestions, list}, result, socket) do
    socket
    |> Suggestions.loaded(list, result)
    |> noreply()
  end

  def handle_async(name, result, socket) when name in @actions do
    socket = assign(socket, :pending, nil)

    case result do
      {:ok, {:error, reason}} ->
        socket
        |> put_flash(:error, format_error(reason))
        |> noreply()

      {:exit, _reason} ->
        socket
        |> put_flash(:error, format_error(:exit))
        |> noreply()

      {:ok, _ok} ->
        noreply(socket)
    end
  end

  @impl true
  def handle_info(
        {:session_activated, %Session{id: id} = session},
        %{assigns: %{id: id}} = socket
      ) do
    socket
    |> put_session(session, :active)
    |> noreply()
  end

  def handle_info(
        {:session_entries, %Session{id: id} = session, entries},
        %{assigns: %{id: id}} = socket
      ) do
    socket
    |> queue_session(session)
    |> Log.absorb(entries)
    |> Stats.absorb(entries)
    |> refresh_call(entries)
    |> schedule_flush()
    |> noreply()
  end

  # The indicator's queued update for another session waits for this view's flush too.
  def handle_info({:session_entries, _session, _entries}, socket) do
    socket
    |> schedule_flush()
    |> noreply()
  end

  # The ack schedules the next flush, so the session bar and indicator wait with the rows.
  def handle_info(:flush, %{assigns: %{awaiting_ack?: true}} = socket) do
    socket
    |> assign(:flush_scheduled?, false)
    |> noreply()
  end

  def handle_info(:flush, socket) do
    socket
    |> assign(:flush_scheduled?, false)
    |> put_queued_session()
    |> Log.flush()
    |> TracingStatusHook.put_queued()
    |> noreply()
  end

  def handle_info({:session_closed, id}, %{assigns: %{id: id, pending: :delete}} = socket),
    do: {:noreply, socket}

  def handle_info({:session_closed, id}, %{assigns: %{id: id}} = socket) do
    socket
    |> gone()
    |> noreply()
  end

  def handle_info({:session_deleted, id}, %{assigns: %{id: id, pending: pending}} = socket)
      when pending != :delete do
    socket
    |> leave(:info, "The tracing session was deleted.")
    |> noreply()
  end

  def handle_info({:session_closed, nil}, %{assigns: %{mode: mode}} = socket)
      when mode != :saved do
    socket
    |> gone()
    |> noreply()
  end

  def handle_info({:session_activated, _other}, %{assigns: %{mode: mode}} = socket)
      when mode != :saved do
    socket
    |> gone()
    |> noreply()
  end

  # The Tracer only recomputes the active session's share.
  def handle_info(
        {:storage_limit_changed, _mb},
        %{assigns: %{mode: :saved, trace_session: %AsyncResult{result: %Session{} = session}}} =
          socket
      ) do
    session = %{session | storage_limit: Tracer.storage_limit(session.id)}

    socket
    |> assign(:trace_session, AsyncResult.ok(session))
    |> noreply()
  end

  def handle_info(_message, socket), do: noreply(socket)

  defp subscribe_and_load(socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Voyager.PubSub, Tracer.topic())
      load(socket)
    else
      socket
    end
  end

  defp load(socket) do
    id = socket.assigns.id

    socket
    |> assign(:trace_session, AsyncResult.loading(socket.assigns.trace_session))
    |> assign(:queued_session, nil)
    |> assign(:mode, nil)
    |> assign(editable?: false, config_form: nil)
    |> cancel_async(:session)
    |> start_async(:session, fn -> Tracer.session(id) end)
  end

  defp parse_seq(seq) when is_binary(seq) do
    case Integer.parse(seq) do
      {seq, ""} when seq >= 0 -> seq
      _invalid -> nil
    end
  end

  defp parse_seq(_seq), do: nil

  defp select_event(%{assigns: %{event_seq: seq}} = socket, seq), do: patch_event(socket, nil)
  defp select_event(socket, seq), do: patch_event(socket, seq)

  # Replaces, so going back leaves the session instead of stepping through opened panels.
  defp patch_event(socket, seq) do
    url = socket.assigns.current_url

    to =
      if seq,
        do: URL.put_query_param(url, "seq", Integer.to_string(seq)),
        else: URL.drop_query_param(url, "seq")

    push_patch(socket, to: to, replace: true)
  end

  defp open_event(%{assigns: %{event_seq: seq}} = socket, seq), do: socket

  defp open_event(%{assigns: %{call: call}} = socket, seq) do
    if Enum.any?(call_events(call), &(&1.seq == seq)) do
      assign_call(socket, seq, call)
    else
      socket
      |> assign_call(seq, AsyncResult.loading())
      |> look_up_call()
    end
  end

  # One lookup at a time: a scan outlasts quick clicks, and a cancel can break its Repo connection.
  defp look_up_call(%{assigns: %{lookup: nil, id: id, event_seq: seq}} = socket) do
    socket
    |> assign(:lookup, :running)
    |> start_async(:call, fn -> {seq, Tracer.find_call(id, seq)} end)
  end

  defp look_up_call(socket), do: assign(socket, :lookup, :queued)

  # The event or its log changed while this lookup was out, so it runs again for the shown event.
  defp put_queued_lookup(%{assigns: %{event_seq: nil}} = socket, _result), do: socket

  defp put_queued_lookup(%{assigns: %{event_seq: seq}} = socket, {:ok, {seq, {:ok, call}}}),
    do: socket |> put_call(call) |> look_up_call()

  defp put_queued_lookup(socket, _result), do: look_up_call(socket)

  defp put_lookup(%{assigns: %{event_seq: seq}} = socket, {:ok, {seq, {:ok, call}}}),
    do: put_call(socket, call)

  defp put_lookup(
         %{assigns: %{event_seq: seq, call: %AsyncResult{ok?: false}}} = socket,
         {:ok, {seq, {:error, :not_found}}}
       ) do
    socket
    |> put_flash(:info, "That event is no longer in this session.")
    |> patch_event(nil)
  end

  # A fresh result, not `failed(shown)`: a refresh's `ok?` would keep the stale call on screen.
  defp put_lookup(%{assigns: %{event_seq: seq}} = socket, {:exit, reason}) when is_integer(seq),
    do: assign_call(socket, seq, AsyncResult.failed(%AsyncResult{}, {:exit, reason}))

  # The panel closed since this lookup started, or its shown event left the log.
  defp put_lookup(socket, _stale), do: socket

  defp put_call(socket, call) do
    %{event_seq: seq, call: shown} = socket.assigns
    assign_call(socket, seq, AsyncResult.ok(shown, call))
  end

  defp assign_call(socket, seq, call) do
    socket
    |> put_terms(call_terms(socket.assigns[:call]), call_terms(call))
    |> assign(:event_seq, seq)
    |> assign(:call, call)
    |> assign(:selection, selection(seq, call))
  end

  # The terms that stay shown keep their open branches.
  defp put_terms(socket, shown, terms) do
    dropped = for {id, _label, _term} <- shown -- terms, do: id

    socket =
      socket
      |> TermTreeHook.drop_terms(dropped)
      |> update(:copy_texts, &Map.drop(&1, dropped))

    Enum.reduce(terms -- shown, socket, fn {id, _label, term}, acc ->
      acc
      |> TermTreeHook.put_term(id, term, depth: @term_open_depth, open_all: true)
      # Built once here, as a term at the maximum budget takes too long for every render.
      |> update(:copy_texts, &Map.put(&1, id, TermFormatter.copy_string(term)))
    end)
  end

  defp call_terms(call),
    do: call |> call_events() |> Enum.flat_map(&TraceLogComponents.panel_terms/1)

  defp call_events(%AsyncResult{result: %{call_event: call_event, outcome: outcome}}),
    do: Enum.reject([call_event, outcome], &is_nil/1)

  defp call_events(_no_call), do: []

  # Only the lookup's replay can tell this call's outcome from a nested call's with the same timing.
  defp refresh_call(
         %{
           assigns: %{
             call: %AsyncResult{ok?: true, result: %{call_event: %{} = call_event, outcome: nil}}
           }
         } = socket,
         entries
       ) do
    if Enum.any?(entries, &CallPairing.paired?(call_event, &1)),
      do: look_up_call(socket),
      else: socket
  end

  # The lookup that is out may have read the log before this outcome, so it repeats once it lands.
  defp refresh_call(%{assigns: %{call: %AsyncResult{loading: true}}} = socket, entries) do
    if Enum.any?(entries, &match?(%{kind: :trace, type: type} when type != :call, &1)),
      do: look_up_call(socket),
      else: socket
  end

  defp refresh_call(socket, _entries), do: socket

  defp selection(nil, _call), do: nil

  defp selection(seq, call) do
    partner = Enum.find(call_events(call), &(&1.seq != seq))
    %{selected: Log.entry_dom_id(%{seq: seq}), partner: partner && Log.entry_dom_id(partner)}
  end

  defp gone(%{assigns: %{id: id}} = socket) when id < 0,
    do: leave(socket, :info, "The tracing session was closed.")

  defp gone(
         %{assigns: %{trace_session: %AsyncResult{result: %Session{config: nil, seq: 0}}}} =
           socket
       ),
       do: leave(socket, :info, "The tracing session was closed.")

  defp gone(socket), do: load(socket)

  defp put_session(socket, session, mode) do
    %{mode: shown_mode, trace_session: %AsyncResult{result: shown}} = socket.assigns

    socket =
      if shown_mode == mode and shown.config == session.config,
        do: socket,
        else: Log.load(socket)

    editable? =
      mode == :active and not TracingComponents.other_node?(session, socket.assigns.session.node)

    socket
    |> assign(:trace_session, AsyncResult.ok(session))
    |> assign(:queued_session, nil)
    |> assign(:mode, mode)
    |> assign(:editable?, editable?)
    |> assign(:config_form, if(editable?, do: socket.assigns.config_form))
    |> Stats.track(shown, session)
    |> drop_stale_confirm(session)
  end

  defp queue_session(
         %{
           assigns: %{
             mode: :active,
             trace_session: %AsyncResult{result: %Session{status: status, config: config}}
           }
         } = socket,
         %Session{status: status, config: config} = session
       ),
       do: assign(socket, :queued_session, session)

  defp queue_session(socket, session), do: put_session(socket, session, :active)

  defp put_queued_session(%{assigns: %{queued_session: nil}} = socket), do: socket
  defp put_queued_session(socket), do: put_session(socket, socket.assigns.queued_session, :active)

  defp schedule_flush(%{assigns: %{flush_scheduled?: true}} = socket), do: socket

  defp schedule_flush(socket) do
    Process.send_after(self(), :flush, TracingStatusHook.throttle_ms())
    assign(socket, :flush_scheduled?, true)
  end

  defp drop_stale_confirm(%{assigns: %{confirm: :stop}} = socket, %Session{status: status})
       when status != :running,
       do: assign(socket, :confirm, nil)

  defp drop_stale_confirm(%{assigns: %{confirm: :delete}} = socket, %Session{status: :running}),
    do: assign(socket, :confirm, nil)

  defp drop_stale_confirm(socket, _session), do: socket

  defp run(socket, name, fun) do
    socket
    |> assign(:pending, name)
    |> start_async(name, fun)
  end

  defp leave(socket, kind, message) do
    socket
    |> put_flash(kind, message)
    |> push_navigate(to: sessions_path(socket.assigns.session))
  end

  defp sessions_path(%{node_name: node_name}), do: ~p"/node/#{node_name}/tracing"

  # Cast onto the parameters the form opened with, so `changes` holds only the edited fields.
  defp config_changeset(%Phoenix.HTML.Form{source: opened}, attrs),
    do: TraceConfigParams.changeset(opened.data, attrs)

  defp put_config_params(socket, form, params) do
    changeset = config_changeset(form, Map.merge(form.source.params, params))
    assign(socket, :config_form, to_form(changeset, as: :config, action: :validate))
  end

  defp save_config(socket, {:error, _changeset}, _start?), do: socket

  defp save_config(socket, {:ok, form_params}, start?) do
    config = TraceConfigParams.to_config(form_params)
    current = socket.assigns.trace_session.result.config

    if config == current and not start? do
      assign(socket, :config_form, nil)
    else
      %{id: id, session: %{node: node}} = socket.assigns

      socket
      |> assign(:config_error, nil)
      |> run(:configure, fn -> apply_config(id, node, config, current, start?) end)
    end
  end

  defp apply_config(id, node, config, current, start?) do
    with {:ok, _session} <- configure_changed(id, node, config, current) do
      if start?, do: Tracer.start(:ui, id), else: {:ok, nil}
    end
  end

  defp configure_changed(_id, _node, config, config), do: {:ok, nil}

  defp configure_changed(id, node, config, _current),
    do: Tracer.configure(node, Map.from_struct(config), :ui, id)

  # The modal is gone once cancelled while the configure ran, so the flash carries the reason.
  defp config_failed(%{assigns: %{config_form: nil}} = socket, reason),
    do: put_flash(socket, :error, format_error(reason))

  defp config_failed(socket, reason) do
    case config_error_field(reason) do
      nil ->
        assign(socket, :config_error, format_error(reason))

      field ->
        changeset =
          Ecto.Changeset.add_error(socket.assigns.config_form.source, field, format_error(reason))

        assign(socket, :config_form, to_form(changeset, as: :config, action: :validate))
    end
  end

  defp config_error_field({reason, _module}) when reason in [:refused, :not_loaded], do: :module

  # The agent's `:unknown_function` also covers a module atom the node has never seen.
  defp config_error_field(:no_function_matched), do: :function

  defp config_error_field({:unknown_atom, name}) when is_binary(name), do: :match_spec_source
  defp config_error_field(:invalid_pid), do: :pids
  defp config_error_field({:noproc, _pid}), do: :pids
  defp config_error_field(_reason), do: nil

  defp kept_copy(0), do: "No traces are kept"
  defp kept_copy(1), do: "Its 1 trace is kept"
  defp kept_copy(traces), do: "Its #{Formatters.format_integer(traces)} traces are kept"

  defp deleted_copy(0), do: "No traces are deleted."
  defp deleted_copy(1), do: "Its 1 trace is deleted too."

  defp deleted_copy(traces),
    do: "Its #{Formatters.format_integer(traces)} traces are deleted too."

  defp confirm_title(:stop), do: "Stop tracing"
  defp confirm_title(:delete), do: "Delete session"
  defp confirm_title(:unload), do: "Unload session"
  defp confirm_title(:load), do: "Replace unsaved session"

  defp confirm_label(:stop), do: "Stop"
  defp confirm_label(:delete), do: "Delete"
  defp confirm_label(:unload), do: "Unload"
  defp confirm_label(:load), do: "Load"

  defp stats(%Session{run_started_at: nil}, _rates, _now, _limit_mb), do: []
  defp stats(%Session{config: nil}, _rates, _now, _limit_mb), do: []
  defp stats(session, rates, now, limit_mb), do: Stats.cells(session, rates, now, limit_mb)

  defp format_error(:not_configured), do: "Set the session's parameters first."

  defp format_error(:storage_limit),
    do:
      "Saved sessions use all their storage. Delete a saved session or extend storage limit to resume."

  defp format_error({:refused, module}), do: "#{inspect(module)} cannot be traced."
  defp format_error({:not_loaded, module}), do: "#{inspect(module)} is not loaded on the node."

  defp format_error(reason) when reason in [:unknown_function, :no_function_matched],
    do: "No loaded function matches the traced pattern."

  defp format_error({:unknown_atom, name} = reason) when is_binary(name),
    do: "Match spec: #{MatchSpec.format_error(reason)}."

  defp format_error({:noproc, _pid}), do: "A traced process is no longer alive."
  defp format_error({:tracer_down, _reason}), do: "The remote tracer crashed."
  defp format_error(%Ecto.Changeset{}), do: "These parameters are not valid."
  defp format_error(reason), do: TracingComponents.format_error(reason)
end
