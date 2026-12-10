defmodule VoyagerWeb.ConnectLive do
  use VoyagerWeb, :live_view

  alias Voyager.NodeSession
  alias Voyager.NodeSession.ConnectError
  alias Voyager.Queries.Connections, as: ConnectionQueries
  alias Voyager.Queries.SshConnections, as: SshConnectionQueries
  alias VoyagerWeb.ConnectComponents
  alias VoyagerWeb.ConnectLive.DemoBanner

  @prefill_keys ~w(connection node_name name_type ssh_user ssh_host ssh_port epmd_port auth_method key_path agent_socket_path)

  @impl true
  def mount(_params, _session, socket) do
    socket
    |> assign(:proxy_epmd_active?, Voyager.ProxyEpmd.active?())
    |> assign(:connected_session, NodeSession.current())
    |> assign(:connecting?, false)
    |> assign_unreadable_secrets()
    |> ok()
  end

  @impl true
  def handle_params(params, _uri, socket) do
    mode =
      resolve_mode(socket.assigns.connected_session, params, socket.assigns.proxy_epmd_active?)

    socket
    |> assign(:mode, mode)
    |> assign(:prefill, prefill(params))
    |> maybe_sync_mode_url(mode, params)
    |> maybe_start_demo(params)
    |> noreply()
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :mode_disabled_reason, mode_disabled_reason(assigns))

    ~H"""
    <div class="bg-base-200 scrollbar-gutter-both h-full overflow-y-auto">
      <div class="min-w-132 pt-13 flex min-h-full items-center justify-center px-4 pb-4">
        <div class="min-w-124 relative w-full max-w-lg">
          <div class="absolute inset-x-10 bottom-full -mb-3.5 flex items-end gap-2">
            <.live_component
              :if={is_nil(@connected_session)}
              module={DemoBanner}
              id="demo-banner"
              connect_id="direct-connect"
              disabled?={@connecting?}
            />
            <ConnectComponents.card_tab :if={@survey_nudge != :none} id="survey-tab" class="ml-auto">
              <button
                id="take-survey-btn"
                phx-click={JS.push_focus() |> JS.push("open-survey")}
                aria-haspopup="dialog"
                class="btn btn-link group h-6 pr-2 pl-0 text-xs no-underline hover:underline focus:underline"
                disabled={@connecting?}
              >
                <.icon
                  name="icon-pencil"
                  class="text-warning size-3.5 shrink-0 group-disabled:text-base-content/40"
                />
                <span class="text-base-content group-disabled:text-base-content/40">Take survey</span>
              </button>
            </ConnectComponents.card_tab>
          </div>
          <div class="card bg-base-100 relative z-10 w-full shadow-xl">
            <div class="card-body group gap-0 p-10">
              <div class="mb-7 flex items-center gap-3">
                <.logo />
                <div class="text-base-content text-lg font-semibold tracking-tight">Voyager</div>
                <.link
                  id="open-settings"
                  href={~p"/settings"}
                  title="Settings"
                  class="btn btn-ghost btn-square toolbar-btn text-base-content/60 ml-auto hover:text-base-content"
                >
                  <.icon name="icon-settings" class="toolbar-icon" />
                </.link>
              </div>
              <ConnectComponents.connected_indicator session={@connected_session} />

              <div class="mb-6">
                <h1
                  id="connect-title"
                  tabindex="-1"
                  class="text-base-content mb-1 text-2xl font-semibold tracking-tight focus:outline-none"
                >
                  Connect to a node
                </h1>
                <.link
                  id="connect-tutorial-link"
                  href="https://github.com/software-mansion/voyager/blob/main/docs/connecting_to_a_node.md"
                  target="_blank"
                  rel="noopener"
                  class={[
                    "mb-4 inline-flex items-center gap-1 text-xs hover:underline",
                    "group-has-[.phx-submit-loading]:text-base-content/50",
                    if(@connected_session || @connecting?,
                      do: "text-base-content/50",
                      else: "text-primary"
                    )
                  ]}
                >
                  How to prepare your node <.icon name="icon-circle-help" class="size-3.5" />
                </.link>
                <h4 class="font-mono tracking-label text-base-content/70 mb-2 text-xs uppercase">
                  Connection type:
                </h4>
                <ConnectComponents.mode_toggle
                  mode={@mode}
                  disabled={not is_nil(@mode_disabled_reason)}
                  reason={@mode_disabled_reason}
                >
                  <:disabled_reason :if={@mode_disabled_reason == :connected}>
                    Cannot change mode while connected
                  </:disabled_reason>
                  <:disabled_reason :if={@mode_disabled_reason == :connecting}>
                    Cannot change mode while connecting
                  </:disabled_reason>
                  <:disabled_reason :if={@mode_disabled_reason == :proxy_epmd_inactive}>
                    Cannot change to SSH tunnel mode while <strong>proxy_epmd</strong>
                    module is not active
                  </:disabled_reason>
                </ConnectComponents.mode_toggle>
                <p
                  :if={@mode == :direct}
                  class="text-base-content/70 text-sm"
                >
                  Inspect node on your machine.
                </p>
                <p
                  :if={@mode == :ssh}
                  class="text-base-content/70 text-sm"
                >
                  Tunnel into a remote machine to reach its node.
                </p>
              </div>

              <div
                :if={@prefill && is_nil(@connected_session)}
                id="mcp-connect-request"
                role="note"
                class="alert alert-info mb-4 text-xs"
              >
                <.icon name="icon-info" class="text-info size-4 shrink-0" />
                <span>
                  An AI agent asked to connect to this node. Enter the secrets here, they never reach the agent.
                </span>
              </div>

              <div
                :if={
                  is_nil(@connected_session) and
                    if(@mode == :ssh, do: @unreadable_ssh_secrets?, else: @unreadable_direct_secrets?)
                }
                id="unreadable-secrets"
                role="alert"
                class="alert alert-warning mb-4 text-xs"
              >
                <.icon name="icon-circle-alert" class="text-warning size-4 shrink-0" />
                <span>
                  Some saved secrets can't be decrypted, the encryption key probably changed. Enter them again or delete those connections.
                </span>
              </div>

              <div class={@mode != :direct && "hidden"}>
                <.live_component
                  module={VoyagerWeb.ConnectLive.DirectConnect}
                  id="direct-connect"
                  disabled?={not is_nil(@connected_session) or @connecting?}
                  connecting?={@connecting?}
                  prefill={if(@mode == :direct, do: @prefill)}
                />
              </div>
              <div class={(@mode != :ssh or !@proxy_epmd_active?) && "hidden"}>
                <.live_component
                  module={VoyagerWeb.ConnectLive.SshConnect}
                  id="ssh-connect"
                  disabled?={not is_nil(@connected_session) or @connecting?}
                  connecting?={@connecting?}
                  prefill={if(@mode == :ssh, do: @prefill)}
                />
              </div>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end

  @impl true
  def handle_event("switch_mode", %{"mode" => "direct"}, socket) do
    socket
    |> push_patch(to: connect_path(:direct))
    |> noreply()
  end

  def handle_event("switch_mode", %{"mode" => "ssh"}, socket) do
    socket
    |> push_patch(to: connect_path(:ssh))
    |> noreply()
  end

  @impl true
  def handle_info({:node_connecting, _node_name}, socket) do
    {:noreply, assign(socket, :connecting?, true)}
  end

  def handle_info({:node_connect_failed, _node_name, {tag, _details}}, socket)
      when tag in [:unknown_host_key, :host_key_mismatch] do
    {:noreply, assign(socket, :connecting?, false)}
  end

  def handle_info({:node_connect_failed, _node_name, reason}, socket) do
    socket
    |> assign(:connecting?, false)
    |> put_flash(:error, ConnectError.message(reason))
    |> noreply()
  end

  def handle_info({:node_connected, _node}, socket) do
    session = NodeSession.current()

    socket
    |> assign(:connected_session, session)
    |> assign(:connecting?, false)
    |> maybe_patch_connected_session(session)
    |> noreply()
  end

  def handle_info({event, _node, _reason}, socket)
      when event in [:node_disconnected, :nodedown] do
    {:noreply, assign(socket, :connected_session, nil)}
  end

  def handle_info(:saved_connection_deleted, socket) do
    send_update(DemoBanner, id: "demo-banner", refresh: true)

    socket
    |> assign_unreadable_secrets()
    |> noreply()
  end

  def handle_info(_, socket), do: {:noreply, socket}

  defp assign_unreadable_secrets(socket) do
    socket
    |> assign(:unreadable_direct_secrets?, ConnectionQueries.unreadable_secrets?())
    |> assign(:unreadable_ssh_secrets?, SshConnectionQueries.unreadable_secrets?())
  end

  defp mode_disabled_reason(assigns) do
    cond do
      not is_nil(assigns.connected_session) -> :connected
      assigns.connecting? -> :connecting
      not assigns.proxy_epmd_active? -> :proxy_epmd_inactive
      true -> nil
    end
  end

  defp resolve_mode(%NodeSession.Session{} = session, _params, _proxy_epmd_active?) do
    connect_mode(session)
  end

  defp resolve_mode(nil, params, proxy_epmd_active?) do
    if proxy_epmd_active?, do: param_mode(params), else: :direct
  end

  defp maybe_patch_connected_session(socket, nil), do: socket

  defp maybe_patch_connected_session(socket, session) do
    mode = connect_mode(session)

    if socket.assigns.mode != mode do
      push_patch(socket, to: connect_path(mode), replace: true)
    else
      socket
    end
  end

  defp maybe_sync_mode_url(socket, mode, params) do
    if connected?(socket) && params["mode"] != mode_param(mode) do
      push_patch(socket, to: connect_path(mode), replace: true)
    else
      socket
    end
  end

  defp maybe_start_demo(socket, %{"demo" => "start"}) do
    if connected?(socket) do
      if is_nil(socket.assigns.connected_session) do
        send_update(DemoBanner, id: "demo-banner", start: true)
      end

      push_patch(socket, to: connect_path(socket.assigns.mode), replace: true)
    else
      socket
    end
  end

  defp maybe_start_demo(socket, _params), do: socket

  defp prefill(params) do
    case Map.take(params, @prefill_keys) do
      prefill when map_size(prefill) == 0 -> nil
      prefill -> prefill
    end
  end

  defp param_mode(params) do
    if params["mode"] == mode_param(:ssh), do: :ssh, else: :direct
  end

  defp mode_param(:ssh), do: "ssh"
  defp mode_param(:direct), do: nil
end
