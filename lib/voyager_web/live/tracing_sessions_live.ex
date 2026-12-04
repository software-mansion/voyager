defmodule VoyagerWeb.TracingSessionsLive do
  @moduledoc """
  Landing page for Tracing (`/node/:node/tracing`): lists the active tracing
  session pinned above paginated saved history, with a node filter and an
  overview of the selected session.
  """

  use VoyagerWeb, :live_view

  alias Phoenix.LiveView.AsyncResult
  alias Voyager.Queries.TraceSessions, as: TraceSessionQueries
  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.Tracer.Session
  alias Voyager.Services.Tracer.Writer
  alias VoyagerWeb.Components.TracingBrowserComponents
  alias VoyagerWeb.Components.TracingComponents
  alias VoyagerWeb.Formatters
  alias VoyagerWeb.Hooks.TracingStatusHook
  alias VoyagerWeb.Utils.URL

  @page_size 20
  @tick_ms 1_000
  @actions [:create, :stop, :unload, :load, :copy, :delete]
  # SQLite raises on an integer bind past int64.
  @max_row_id 0x7FFFFFFFFFFFFFFF

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:active_nav, :tracing)
      |> assign(:loaded?, false)
      |> assign(:pending, nil)
      |> assign(:confirm, nil)
      |> assign(:active_session, nil)
      |> assign(:queued_active, nil)
      |> assign(:flush_scheduled?, false)
      |> assign(:tick_scheduled?, false)
      |> assign(:node_filter, nil)
      |> assign(:node_counts, %{})
      |> assign(:total_history, 0)
      |> assign(:shown_history_count, 0)
      |> assign(:has_more?, false)
      |> assign(:history_by_id, %{})
      |> assign(:extra_selected, nil)
      |> assign(:selected_id, nil)
      |> assign(:selected_param, nil)
      |> assign(:overview, AsyncResult.ok(nil))
      |> assign(:used_bytes, 0)
      |> assign(:storage_limit_mb, Tracer.storage_limit_mb())
      |> assign(:now, DateTime.utc_now())
      |> TracingStatusHook.defer_puts()
      |> stream(:history, [])

    socket =
      if connected?(socket) do
        Phoenix.PubSub.subscribe(Voyager.PubSub, Tracer.topic())

        # Tracer.active/0 queues behind a run's start and Writer.flush/0 behind pending writes.
        start_async(socket, :initial_load, fn ->
          active = Tracer.active()
          Writer.flush()
          active
        end)
      else
        socket
      end

    {:ok, socket}
  end

  @impl true
  def handle_params(_params, uri, socket) do
    query = URI.decode_query(URI.parse(uri).query || "")
    next_filter = parse_node_filter(query, socket.assigns.session.node_name)
    selected_param = parse_selected_id(query)
    filter_changed? = next_filter != socket.assigns.node_filter

    socket =
      socket
      |> assign(:node_filter, next_filter)
      |> assign(:selected_param, selected_param)

    cond do
      not (connected?(socket) and socket.assigns.loaded?) -> {:noreply, socket}
      filter_changed? -> {:noreply, reload_history(socket)}
      true -> {:noreply, resolve_selection(socket)}
    end
  end

  @impl true
  def render(assigns) do
    selected = selected_item(assigns)
    selected_active? = match?(%Session{}, selected)

    assigns =
      assign(assigns,
        selected_item: selected,
        selected_active?: selected_active?,
        busy?: match?(%Session{status: :running}, assigns.active_session),
        history_empty?: map_size(assigns.history_by_id) == 0,
        displayed_count: displayed_count(assigns),
        hidden_count: hidden_count(assigns),
        runtime_seconds: item_runtime_seconds(selected, assigns.overview.result, assigns.now)
      )

    ~H"""
    <div
      id="tracing-sessions-page"
      class="mx-auto flex h-full max-w-screen-2xl gap-4 p-6 sm:p-8"
    >
      <div :if={!@loaded?} class="flex-1">
        <.loading_state id="sessions-loading" message="Loading sessions…" />
      </div>
      <section
        :if={@loaded?}
        id="sessions-list-card"
        class="card bg-base-100 border-base-200 min-w-64 flex w-1/3 max-w-md flex-none flex-col border shadow-sm"
      >
        <div class="border-base-200 flex flex-col gap-3 border-b px-5 py-4">
          <TracingBrowserComponents.list_header
            count={@displayed_count}
            busy?={@busy?}
            pending?={@pending != nil}
            on_create="create-session"
          />
          <TracingBrowserComponents.node_filter_bar
            node_filter={@node_filter}
            connected_node={@session.node_name}
            node_counts={@node_counts}
            total_history={@total_history}
            on_filter="filter-node"
          />
        </div>

        <div id="tiles" class="flex min-h-0 flex-1 flex-col gap-1.5 overflow-y-auto p-3">
          <TracingBrowserComponents.session_tile
            :if={@active_session}
            id="active-session-tile"
            item={@active_session}
            active?
            selected?={@selected_id == @active_session.id}
            connected_node={@session.node_name}
            now={@now}
            on_select="select-session"
          />
          <div class="font-mono tracking-label text-base-content/60 px-3.5 pt-3 pb-1 text-xs font-semibold uppercase">
            History
          </div>
          <TracingBrowserComponents.empty_tiles
            :if={@history_empty?}
            hidden_count={@hidden_count}
            node_filter={@node_filter}
            connected_node={@session.node_name}
            on_filter="filter-node"
          />
          <div id="history-tiles" phx-update="stream" class="flex flex-col gap-1.5">
            <TracingBrowserComponents.session_tile
              :for={{dom_id, row} <- @streams.history}
              id={dom_id}
              item={row}
              selected?={@selected_id == row.id}
              connected_node={@session.node_name}
              now={@now}
              on_select="select-session"
            />
          </div>
          <button
            :if={@has_more?}
            type="button"
            id="show-older"
            phx-click="show-older"
            class="btn btn-ghost btn-sm text-base-content/70 mt-1 w-full"
          >
            Show older
          </button>
        </div>

        <TracingBrowserComponents.storage_footer
          used_bytes={@used_bytes}
          limit_mb={@storage_limit_mb}
        />
      </section>

      <section
        :if={@loaded?}
        id="overview"
        class="@container/overview flex min-w-0 flex-1 flex-col gap-4 overflow-y-auto"
      >
        <TracingBrowserComponents.no_selection_state :if={is_nil(@selected_item)} />
        <TracingBrowserComponents.overview_session_card
          :if={@selected_item}
          item={@selected_item}
          active?={@selected_active?}
          busy?={@busy?}
          pending?={@pending != nil}
          connected_node={@session.node_name}
          runtime_seconds={@runtime_seconds}
          storage_limit_mb={@storage_limit_mb}
          open_href={session_path(@session, @selected_item.id)}
          on_stop="stop-session"
          on_unload="unload-session"
          on_load="load-session"
          on_copy="copy-session"
          on_delete="delete-session"
        />
        <TracingBrowserComponents.idle_overview_state :if={
          @selected_item != nil and @selected_item.started_at == nil
        } />
        <div
          :if={@overview.failed}
          id="overview-error"
          role="alert"
          class="alert alert-error flex-none"
        >
          <.icon name="icon-circle-alert" class="text-error size-5" />
          <span>Could not load session overview.</span>
          <button type="button" id="retry-overview" phx-click="retry-overview" class="btn btn-sm">
            Retry
          </button>
        </div>
        <.async_result
          :let={overview}
          :if={@selected_item != nil and @selected_item.started_at != nil}
          assign={@overview}
        >
          <:loading>
            <.loading_state id="overview-loading" message="Loading session overview…" />
          </:loading>
          <TracingBrowserComponents.overview_charts
            :if={overview}
            item={@selected_item}
            overview={overview}
          />
        </.async_result>
      </section>

      <.browser_confirm_modal
        :if={@confirm}
        confirm={@confirm}
        active_session={@active_session}
        selected_item={@selected_item}
      />
    </div>
    """
  end

  attr :confirm, :any, required: true
  attr :active_session, Session, default: nil
  attr :selected_item, :map, default: nil

  defp browser_confirm_modal(assigns) do
    kind = confirm_kind(assigns.confirm)
    assigns = assign(assigns, kind: kind, save_choice?: kind in [:create, :copy])

    ~H"""
    <TracingComponents.confirm_modal
      id={"#{@kind}-session-modal"}
      title={confirm_title(@kind)}
      confirm_label={confirm_label(@kind)}
      confirm_class={confirm_class(@kind)}
      cancel_label={if @save_choice?, do: "No", else: "Cancel"}
      on_confirm={
        if @save_choice?,
          do: JS.push("confirm-action", value: %{save: true}),
          else: "confirm-action"
      }
      on_cancel={
        if @save_choice?,
          do: JS.push("confirm-action", value: %{save: false}),
          else: "cancel-confirm"
      }
      on_dismiss="cancel-confirm"
    >
      <p :if={@kind == :stop and @active_session != nil} class="text-base-content/70 mt-1 text-sm">
        Tracing <span class="font-mono">{TracingComponents.traced_mfa(@active_session.config)}</span>
        on <span class="font-mono">{@active_session.node}</span>
        stops. Its {Formatters.format_integer(@active_session.traces)} traces {if @active_session.save,
          do: "stay saved",
          else: "are kept"}, and you can resume it from the session page.
      </p>
      <p :if={@kind == :delete and @selected_item != nil} class="text-base-content/70 mt-1 text-sm">
        <span :if={@selected_item.config}>
          The
          <span class="text-base-content font-mono">
            {TracingComponents.traced_mfa(@selected_item.config)}
          </span>
          session
        </span>
        <span :if={!@selected_item.config}>This session</span>
        {removed_copy(@selected_item.traces)}
      </p>
      <p :if={@kind == :unload} class="text-base-content/70 mt-1 text-sm">
        This session is not saved, so its traces are lost.
      </p>
      <p :if={@kind == :load} class="text-base-content/70 mt-1 text-sm">
        Loading discards the unsaved active session.
      </p>
      <p :if={@save_choice?} class="text-base-content/70 mt-1 text-sm">
        A saved session is stored on disk with all its traces and stays in History. An unsaved one keeps only the newest {Tracer.kept_traces()} traces in memory and is gone once unloaded.
      </p>
      <p
        :if={@save_choice? and unsaved_active?(@active_session)}
        id="replace-unsaved-warning"
        class="text-warning mt-2 text-sm"
      >
        The active session is not saved. Creating a new one discards it.
      </p>
    </TracingComponents.confirm_modal>
    """
  end

  @impl true
  def handle_event(_event, _params, %{assigns: %{loaded?: false}} = socket),
    do: {:noreply, socket}

  def handle_event("filter-node", %{"node" => node}, socket) do
    current_url = socket.assigns.current_url

    url =
      if node == socket.assigns.session.node_name,
        do: URL.drop_query_param(current_url, "node"),
        else: URL.put_query_param(current_url, "node", node)

    socket
    |> push_patch(to: URL.drop_query_param(url, "session"))
    |> noreply()
  end

  def handle_event("select-session", %{"id" => raw_id}, socket) do
    case Integer.parse(raw_id) do
      {_id, ""} ->
        socket
        |> push_patch(to: URL.put_query_param(socket.assigns.current_url, "session", raw_id))
        |> noreply()

      _invalid ->
        {:noreply, socket}
    end
  end

  def handle_event("show-older", _params, %{assigns: %{has_more?: false}} = socket),
    do: {:noreply, socket}

  def handle_event("show-older", _params, socket) do
    %{node_filter: node_filter, active_session: active, history_by_id: by_id} = socket.assigns

    page =
      TraceSessionQueries.page(
        before_id: by_id |> Map.keys() |> Enum.min(fn -> nil end),
        limit: @page_size,
        node: query_node(node_filter),
        exclude_id: active && active.id
      )

    new_map = Map.new(page.rows, &{&1.id, &1})

    socket
    |> update(:history_by_id, &Map.merge(&1, new_map))
    |> assign(:has_more?, page.has_more?)
    |> stream(:history, page.rows)
    |> noreply()
  end

  def handle_event("create-session", _params, socket) do
    socket
    |> assign(:confirm, :create)
    |> noreply()
  end

  def handle_event(
        "stop-session",
        _params,
        %{assigns: %{active_session: %Session{id: id}}} = socket
      ) do
    socket
    |> assign(:confirm, {:stop, id})
    |> noreply()
  end

  def handle_event(
        "unload-session",
        _params,
        %{assigns: %{active_session: %Session{id: id}}} = socket
      ) do
    socket
    |> confirm_or_run({:unload, id})
    |> noreply()
  end

  def handle_event(event, _params, socket) when event in ["stop-session", "unload-session"],
    do: {:noreply, socket}

  def handle_event("load-session", _params, socket) do
    case selected_item(socket.assigns) do
      %{id: id} = item when not is_struct(item, Session) and id > 0 ->
        socket
        |> confirm_or_run({:load, id})
        |> noreply()

      _other ->
        {:noreply, socket}
    end
  end

  def handle_event("copy-session", _params, socket) do
    case selected_item(socket.assigns) do
      %{status: status, config: config} = item when status != :running ->
        other_node? =
          TracingComponents.other_node?(item, socket.assigns.session.node_name)

        socket
        |> assign(:confirm, {:copy, {config, other_node?}})
        |> noreply()

      _other ->
        {:noreply, socket}
    end
  end

  def handle_event("delete-session", _params, socket) do
    case selected_item(socket.assigns) do
      %{id: id, status: status} when id > 0 and status != :running ->
        socket
        |> assign(:confirm, {:delete, id})
        |> noreply()

      _other ->
        {:noreply, socket}
    end
  end

  def handle_event("retry-overview", _params, socket) do
    socket
    |> fetch_overview()
    |> noreply()
  end

  def handle_event("cancel-confirm", _params, socket) do
    socket
    |> assign(:confirm, nil)
    |> noreply()
  end

  def handle_event("confirm-action", params, socket) do
    confirm = socket.assigns.confirm
    socket = assign(socket, :confirm, nil)

    socket
    |> execute_confirmed(confirm, params["save"] == true)
    |> noreply()
  end

  @impl true
  def handle_async(:initial_load, {:exit, {:shutdown, :cancel}}, socket), do: {:noreply, socket}

  def handle_async(:initial_load, _result, %{assigns: %{loaded?: true}} = socket),
    do: {:noreply, socket}

  def handle_async(:initial_load, {:ok, active}, socket) do
    socket
    |> assign(:loaded?, true)
    |> assign(:active_session, active)
    |> reload_history()
    |> schedule_tick()
    |> noreply()
  end

  def handle_async(:initial_load, {:exit, _reason}, socket) do
    socket
    |> assign(:loaded?, true)
    |> reload_history()
    |> put_flash(:error, format_error(:exit))
    |> noreply()
  end

  def handle_async(:overview, {:ok, {id, result}}, %{assigns: %{selected_id: id}} = socket) do
    overview =
      case result do
        {:ok, data} -> AsyncResult.ok(data)
        {:error, :not_found} -> AsyncResult.failed(socket.assigns.overview, :not_found)
      end

    socket
    |> assign(:overview, overview)
    |> noreply()
  end

  def handle_async(:overview, {:ok, {_stale_id, _result}}, socket), do: {:noreply, socket}

  def handle_async(
        :overview,
        {:exit, reason},
        %{assigns: %{overview: %AsyncResult{loading: true}}} = socket
      ) do
    socket
    |> assign(:overview, AsyncResult.failed(socket.assigns.overview, reason))
    |> noreply()
  end

  # cancel_async/2 keeps the task's ref, so its exit still arrives once nothing is loading.
  def handle_async(:overview, {:exit, _reason}, socket), do: {:noreply, socket}

  def handle_async(name, {:ok, {:ok, %Session{id: id}}}, socket) when name in [:create, :copy] do
    socket
    |> assign(:pending, nil)
    |> push_navigate(to: session_path(socket.assigns.session, id))
    |> noreply()
  end

  def handle_async(:copy, {:ok, {:ok, %Session{id: id}, :config_dropped}}, socket) do
    socket
    |> assign(:pending, nil)
    |> put_flash(:error, "Parameters could not be copied to this node.")
    |> push_navigate(to: session_path(socket.assigns.session, id))
    |> noreply()
  end

  def handle_async(:delete, {:ok, {:ok, _deleted}}, socket) do
    socket
    |> assign(:pending, nil)
    |> put_flash(:info, "Tracing session deleted.")
    |> noreply()
  end

  def handle_async(name, result, socket) when name in @actions do
    socket = assign(socket, :pending, nil)

    case result do
      {:ok, {:error, :not_found}} ->
        socket
        |> reload_history()
        |> put_flash(:error, format_error(:not_found))
        |> noreply()

      {:ok, {:error, reason}} ->
        socket
        |> put_flash(:error, format_error(reason))
        |> noreply()

      {:exit, _reason} ->
        socket
        |> put_flash(:error, format_error(:exit))
        |> noreply()

      {:ok, _ok} ->
        {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:session_activated, %Session{} = session}, socket) do
    socket
    |> apply_active_change(session)
    |> noreply()
  end

  def handle_info({:session_closed, _id}, socket) do
    socket
    |> apply_active_change(nil)
    |> noreply()
  end

  def handle_info({:session_deleted, id}, %{assigns: %{loaded?: true}} = socket) do
    socket
    |> remove_deleted_row(id)
    |> noreply()
  end

  def handle_info({:session_written, id}, %{assigns: %{loaded?: true}} = socket) do
    socket
    |> refresh_listed(id)
    |> refresh_history_counts()
    |> noreply()
  end

  def handle_info({:storage_limit_changed, mb}, socket) do
    socket
    |> assign(:storage_limit_mb, mb)
    |> noreply()
  end

  def handle_info(
        {:session_entries, %Session{} = session, _entries},
        %{assigns: %{loaded?: false}} = socket
      ) do
    socket
    |> apply_active_change(session)
    |> schedule_flush()
    |> noreply()
  end

  def handle_info({:session_entries, %Session{} = session, _entries}, socket) do
    socket
    |> queue_or_put_active(session)
    |> schedule_flush()
    |> noreply()
  end

  def handle_info(:flush, socket) do
    socket
    |> assign(:flush_scheduled?, false)
    |> put_queued_active()
    |> TracingStatusHook.put_queued()
    |> noreply()
  end

  def handle_info(:tick, socket) do
    socket
    |> assign(:tick_scheduled?, false)
    |> assign(:now, DateTime.utc_now())
    |> refresh_running_overview()
    |> schedule_tick()
    |> noreply()
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp execute_confirmed(socket, :create, save?),
    do: run_action(socket, :create, fn -> Tracer.create(:ui, save: save?) end)

  defp execute_confirmed(socket, {:copy, {config, other_node?}}, save?) do
    node = socket.assigns.session.node

    run_action(socket, :copy, fn -> copy_session(node, config, other_node?, save?) end)
  end

  defp execute_confirmed(socket, {:stop, id}, _save?),
    do: run_action(socket, :stop, fn -> Tracer.stop(:ui, id) end)

  defp execute_confirmed(socket, {:unload, id}, _save?),
    do: run_action(socket, :unload, fn -> Tracer.close(id) end)

  defp execute_confirmed(socket, {:load, id}, _save?),
    do: run_action(socket, :load, fn -> Tracer.load(id) end)

  defp execute_confirmed(socket, {:delete, id}, _save?),
    do: run_action(socket, :delete, fn -> Tracer.delete(id) end)

  defp execute_confirmed(socket, _nil, _save?), do: socket

  defp confirm_or_run(socket, confirm) do
    if unsaved_active?(socket.assigns.active_session),
      do: assign(socket, :confirm, confirm),
      else: execute_confirmed(socket, confirm, false)
  end

  defp copy_session(_node, nil, _other_node?, save?), do: create_without_config(save?)

  # Pid strings resolve on any node, so another node's would select unrelated processes.
  defp copy_session(_node, %Config{processes: :pids}, true, save?),
    do: create_without_config(save?)

  defp copy_session(node, %Config{} = config, _other_node?, save?) do
    case Tracer.create_configured(node, Map.from_struct(config), :ui, save: save?) do
      {:error, %Ecto.Changeset{}} -> create_without_config(save?)
      result -> result
    end
  end

  defp create_without_config(save?) do
    with {:ok, session} <- Tracer.create(:ui, save: save?), do: {:ok, session, :config_dropped}
  end

  defp run_action(socket, name, fun) do
    socket
    |> assign(:pending, name)
    |> start_async(name, fun)
  end

  defp apply_active_change(socket, next_active) do
    prev_active = socket.assigns.active_session

    select =
      if socket.assigns.loaded?,
        do: &adjust_selection_after_active_change(&1, prev_active, next_active),
        else: &resolve_selection/1

    socket
    |> cancel_async(:initial_load)
    |> assign(:loaded?, true)
    |> assign(:active_session, next_active)
    |> assign(:queued_active, nil)
    |> drop_stale_confirm(next_active)
    |> reload_history(select)
    |> schedule_tick()
  end

  defp adjust_selection_after_active_change(socket, _prev, %Session{id: next_id})
       when is_nil(socket.assigns.selected_id),
       do: update_selected_tile(socket, next_id)

  defp adjust_selection_after_active_change(socket, %Session{id: prev_id}, %Session{id: next_id})
       when socket.assigns.selected_id == prev_id and prev_id != next_id,
       do: update_selected_tile(socket, next_id)

  defp adjust_selection_after_active_change(socket, %Session{id: prev_id} = prev, nil)
       when socket.assigns.selected_id == prev_id do
    socket =
      if Map.has_key?(socket.assigns.history_by_id, prev_id),
        do: socket,
        else: resolve_selection(socket)

    # Only a Tracer restart closes a running session, and its overview is still the live one.
    if prev.status == :running and socket.assigns.selected_id == prev_id,
      do: fetch_overview(socket),
      else: socket
  end

  defp adjust_selection_after_active_change(socket, _prev, _next), do: resolve_selection(socket)

  defp queue_or_put_active(
         %{assigns: %{active_session: %Session{id: id, status: status, config: config}}} = socket,
         %Session{id: id, status: status, config: config} = session
       ) do
    assign(socket, :queued_active, session)
  end

  defp queue_or_put_active(
         %{assigns: %{active_session: %Session{id: id}}} = socket,
         %Session{id: id} = session
       ) do
    socket =
      socket
      |> assign(:active_session, session)
      |> assign(:queued_active, nil)
      |> assign(:used_bytes, TraceSessionQueries.bytes_except(0))
      |> drop_stale_confirm(session)
      |> schedule_tick()

    if socket.assigns.selected_id == session.id,
      do: fetch_overview(socket),
      else: socket
  end

  # The view missed this session's activation, so history may still list its row.
  defp queue_or_put_active(socket, %Session{} = session),
    do: apply_active_change(socket, session)

  defp put_queued_active(%{assigns: %{queued_active: nil}} = socket), do: socket

  defp put_queued_active(socket) do
    session = socket.assigns.queued_active
    other_bytes = TraceSessionQueries.bytes_except(session.id)

    socket
    |> assign(:active_session, session)
    |> assign(:queued_active, nil)
    |> assign(:used_bytes, other_bytes + if(session.save, do: session.bytes, else: 0))
  end

  defp schedule_flush(%{assigns: %{flush_scheduled?: true}} = socket), do: socket

  defp schedule_flush(socket) do
    Process.send_after(self(), :flush, TracingStatusHook.throttle_ms())
    assign(socket, :flush_scheduled?, true)
  end

  defp schedule_tick(
         %{assigns: %{tick_scheduled?: false, active_session: %Session{status: :running}}} =
           socket
       ) do
    Process.send_after(self(), :tick, @tick_ms)
    assign(socket, :tick_scheduled?, true)
  end

  defp schedule_tick(socket), do: socket

  defp drop_stale_confirm(%{assigns: %{confirm: {kind, id}}} = socket, active)
       when kind in [:stop, :unload, :delete] do
    if stale_confirm?(kind, id, active),
      do: assign(socket, :confirm, nil),
      else: socket
  end

  defp drop_stale_confirm(socket, _active), do: socket

  defp stale_confirm?(:stop, id, active),
    do: not match?(%Session{id: ^id, status: :running}, active)

  defp stale_confirm?(:unload, id, active), do: not match?(%Session{id: ^id}, active)

  defp stale_confirm?(:delete, id, active),
    do: match?(%Session{id: ^id, status: :running}, active)

  defp remove_deleted_row(socket, id) do
    {removed, by_id} = Map.pop(socket.assigns.history_by_id, id)

    selected? = socket.assigns.selected_id == id
    socket = if selected?, do: assign(socket, :selected_param, nil), else: socket
    select = if selected?, do: &resolve_selection/1, else: & &1

    if map_size(by_id) == 0 do
      reload_history(socket, select)
    else
      socket =
        socket
        |> assign(:history_by_id, by_id)
        |> refresh_history_counts()

      socket =
        if removed,
          do: stream_delete(socket, :history, removed),
          else: socket

      socket
      |> assign(:has_more?, map_size(by_id) < socket.assigns.shown_history_count)
      |> select.()
    end
  end

  defp refresh_listed(socket, id) do
    %{history_by_id: by_id, extra_selected: extra} = socket.assigns
    listed? = is_map_key(by_id, id)

    with true <- listed? or match?(%{id: ^id}, extra),
         %{} = row <- TraceSessionQueries.find_listed(id, nil) do
      if listed? do
        socket
        |> assign(:history_by_id, Map.put(by_id, id, row))
        |> stream_insert(:history, row)
      else
        assign(socket, :extra_selected, row)
      end
    else
      _not_shown -> socket
    end
  end

  # LiveStream renders an id at its latest insert, so a tile re-inserted after the reset sinks to the end.
  defp reload_history(socket, select \\ &resolve_selection/1) do
    %{node_filter: node_filter, active_session: active} = socket.assigns
    exclude_id = active && active.id

    page =
      TraceSessionQueries.page(
        limit: @page_size,
        node: query_node(node_filter),
        exclude_id: exclude_id
      )

    socket
    |> refresh_history_counts()
    |> assign(:has_more?, page.has_more?)
    |> assign(:history_by_id, Map.new(page.rows, &{&1.id, &1}))
    |> assign(:now, DateTime.utc_now())
    |> select.()
    |> stream(:history, page.rows, reset: true)
  end

  defp refresh_history_counts(socket) do
    %{node_filter: node_filter, active_session: active} = socket.assigns
    exclude_id = active && active.id
    node_counts = TraceSessionQueries.counts_by_node(exclude_id)
    total_history = TraceSessionQueries.total_count(exclude_id)
    used_bytes = TraceSessionQueries.bytes_except(0)

    shown_history =
      if node_filter == "all",
        do: total_history,
        else: Map.get(node_counts, node_filter, 0)

    socket
    |> assign(:node_counts, node_counts)
    |> assign(:total_history, total_history)
    |> assign(:shown_history_count, shown_history)
    |> assign(:used_bytes, used_bytes)
  end

  defp resolve_selection(socket) do
    %{
      selected_param: param_id,
      active_session: active,
      history_by_id: by_id,
      node_filter: node_filter
    } = socket.assigns

    {id, extra_row} = target_selection(param_id, active, by_id, node_filter)

    socket
    |> assign(:extra_selected, extra_row)
    |> update_selected_tile(id)
  end

  defp target_selection(nil, active, by_id, _node_filter),
    do: {default_selected_id(active, by_id), nil}

  defp target_selection(id, %Session{id: id}, _by_id, _node_filter), do: {id, nil}

  defp target_selection(id, active, by_id, node_filter) do
    cond do
      Map.has_key?(by_id, id) ->
        {id, nil}

      id > 0 ->
        case TraceSessionQueries.find_listed(id, query_node(node_filter)) do
          nil -> {default_selected_id(active, by_id), nil}
          row -> {row.id, row}
        end

      true ->
        {default_selected_id(active, by_id), nil}
    end
  end

  defp update_selected_tile(%{assigns: %{selected_id: id}} = socket, id), do: socket

  defp update_selected_tile(socket, next_id) do
    prev_id = socket.assigns.selected_id
    by_id = socket.assigns.history_by_id

    socket =
      socket
      |> assign(:selected_id, next_id)
      |> drop_selected_item_confirm()

    Enum.reduce([prev_id, next_id], socket, fn id, acc ->
      if row = by_id[id], do: stream_insert(acc, :history, row), else: acc
    end)
    |> assign(:overview, AsyncResult.ok(nil))
    |> fetch_overview()
  end

  defp drop_selected_item_confirm(%{assigns: %{confirm: {_kind, _item}}} = socket),
    do: assign(socket, :confirm, nil)

  defp drop_selected_item_confirm(socket), do: socket

  defp fetch_overview(socket) do
    case selected_item(socket.assigns) do
      %{started_at: %DateTime{}, id: id} ->
        socket
        |> cancel_async(:overview)
        |> assign(:overview, loading_overview(socket.assigns.overview))
        |> start_async(:overview, fn -> {id, Tracer.overview(id)} end)

      _none_or_not_started ->
        socket
        |> cancel_async(:overview)
        |> assign(:overview, AsyncResult.ok(nil))
    end
  end

  # AsyncResult.loading/1 resets `failed`, which would hide the error on every retry.
  defp loading_overview(%AsyncResult{result: %{}} = overview), do: %{overview | loading: true}

  defp loading_overview(%AsyncResult{failed: failed}),
    do: %AsyncResult{loading: true, failed: failed}

  defp refresh_running_overview(
         %{
           assigns: %{
             selected_id: id,
             active_session: %Session{id: id, status: :running},
             overview: %{loading: nil}
           }
         } = socket
       ),
       do: fetch_overview(socket)

  defp refresh_running_overview(socket), do: socket

  defp default_selected_id(%Session{id: id}, _by_id), do: id

  defp default_selected_id(nil, by_id) do
    by_id
    |> Map.keys()
    |> Enum.max(fn -> nil end)
  end

  defp selected_item(%{selected_id: nil}), do: nil
  defp selected_item(%{selected_id: id, active_session: %Session{id: id} = active}), do: active

  defp selected_item(%{selected_id: id, history_by_id: by_id}) when is_map_key(by_id, id),
    do: by_id[id]

  defp selected_item(%{selected_id: id, extra_selected: %{id: id} = extra}), do: extra
  defp selected_item(_assigns), do: nil

  defp item_runtime_seconds(item, %{runs: [_ | _] = runs}, now) do
    if Enum.any?(runs, &unbounded_run?/1),
      do: nil,
      else: runs |> Enum.sum_by(&run_ms(&1, item, now)) |> div(1_000)
  end

  defp item_runtime_seconds(
         %Session{status: :running, runs: runs, run_started_at: %DateTime{} = at},
         _overview,
         now
       )
       when runs <= 1,
       do: max(DateTime.diff(now, at, :second), 0)

  # interrupt_running/0 stamps stopped_at at boot, so an interrupted span includes the downtime.
  defp item_runtime_seconds(%{stop_reason: :interrupted}, _overview, _now), do: nil

  defp item_runtime_seconds(
         %Session{run_started_at: %DateTime{} = from, stopped_at: %DateTime{} = to},
         _overview,
         _now
       ),
       do: max(DateTime.diff(to, from, :second), 0)

  defp item_runtime_seconds(
         %{runs: runs, started_at: %DateTime{} = from, stopped_at: %DateTime{} = to},
         _overview,
         _now
       )
       when runs <= 1,
       do: max(DateTime.diff(to, from, :second), 0)

  defp item_runtime_seconds(_item, _overview, _now), do: nil

  # A run cut off by a restart has no stop entry, so only its last trace bounds its duration.
  defp unbounded_run?(%{stopped_at: nil, traces: 0, reason: reason}), do: reason != :running
  defp unbounded_run?(_run), do: false

  defp run_ms(%{reason: :running, started_at: at}, %Session{status: :running}, now),
    do: max(DateTime.diff(now, at, :millisecond), 0)

  defp run_ms(run, _item, _now), do: run.duration_ms

  defp displayed_count(assigns) do
    assigns.shown_history_count + if(assigns.active_session, do: 1, else: 0)
  end

  defp hidden_count(%{node_filter: "all"}), do: 0

  defp hidden_count(%{total_history: total, shown_history_count: shown}),
    do: max(total - shown, 0)

  defp unsaved_active?(%Session{save: false, config: %Config{}}), do: true
  defp unsaved_active?(_active), do: false

  defp session_path(%{node_name: node_name}, id), do: ~p"/node/#{node_name}/tracing/#{id}"

  defp confirm_kind({kind, _payload}), do: kind
  defp confirm_kind(kind), do: kind

  defp removed_copy(0), do: "will be removed from history."
  defp removed_copy(1), do: "and its 1 trace will be removed from history."

  defp removed_copy(traces),
    do: "and its #{Formatters.format_integer(traces)} traces will be removed from history."

  defp confirm_title(:stop), do: "Stop session"
  defp confirm_title(:delete), do: "Delete session"
  defp confirm_title(:unload), do: "Unload session"
  defp confirm_title(:load), do: "Load session"
  defp confirm_title(kind) when kind in [:create, :copy], do: "Save the new session?"

  defp confirm_label(:stop), do: "Stop"
  defp confirm_label(:delete), do: "Delete"
  defp confirm_label(:unload), do: "Unload"
  defp confirm_label(:load), do: "Load anyway"
  defp confirm_label(kind) when kind in [:create, :copy], do: "Yes"

  defp confirm_class(kind) when kind in [:load, :create, :copy], do: "btn-primary"
  defp confirm_class(_kind), do: "btn-error dark:text-base-100"
  defp query_node("all"), do: nil
  defp query_node(node), do: node

  defp parse_node_filter(%{"node" => "all"}, _connected), do: "all"

  defp parse_node_filter(%{"node" => node}, _connected) when is_binary(node) and node != "",
    do: node

  defp parse_node_filter(_params, connected), do: connected

  defp parse_selected_id(%{"session" => raw}) when is_binary(raw) do
    case Integer.parse(raw) do
      {id, ""} when id <= @max_row_id -> id
      _invalid -> nil
    end
  end

  defp parse_selected_id(_params), do: nil

  defp format_error(%Ecto.Changeset{}), do: "The session could not be deleted."

  defp format_error({kind, _detail})
       when kind in [
              :erpc,
              :remote_error,
              :remote_exception,
              :remote_exit,
              :remote_throw,
              :unknown_error
            ],
       do: "The node could not resolve the traced PIDs."

  defp format_error(reason), do: TracingComponents.format_error(reason)
end
