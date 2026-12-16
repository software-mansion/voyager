defmodule Voyager.MCP.Tools.Connect do
  @moduledoc """
  Connects Voyager to a node so the other tools can inspect it. Pass a saved
  `connection_id` from `list_connections`, or describe a node that is not saved
  with `node_name` (plus `ssh_user` and `ssh_host` to tunnel through SSH). The
  SSH fields can come from `list_ssh_config_hosts`.

  Secrets never pass through this tool, so never ask the user to paste a cookie or
  password into the chat. A saved connection with its secrets stored connects
  right away. Otherwise Voyager opens its connect form pre-filled and the result
  is `awaiting_user`: ask the user to finish in Voyager, then call `connect` again
  with the same arguments once they confirm. With `ssh_host` but no `ssh_user` or
  `node_name`, the user fills those in the form too, so call `list_connections`
  instead of `connect` once they confirm. An SSH host whose key Voyager has
  not verified, or whose key changed, is handed off the same way, so the user can
  check its fingerprint in Voyager. Calling it for the node Voyager is
  already connected to returns `connected`. Only one node can be connected at a
  time: call `disconnect` first to switch. To connect to Voyager's demo node,
  call `start_demo` first, then `connect` with its `node_name`.
  """

  use Anubis.Server.Component, type: :tool

  alias Anubis.Server.Response
  alias Voyager.NodeSession
  alias Voyager.NodeSession.ConnectError
  alias Voyager.ProxyEpmd
  alias Voyager.Queries.Connections, as: ConnectionQueries
  alias Voyager.Queries.SshConnections, as: SshConnectionQueries
  alias Voyager.Schemas.Connection
  alias Voyager.Schemas.SshConnection
  alias Voyager.Services.DemoNode
  alias Voyager.Services.SavedConnections

  @name_types %{"longnames" => :longnames, "shortnames" => :shortnames}
  @auth_methods %{"agent" => :agent, "password" => :password, "key" => :key}
  @find_in_list "call `list_connections` to find the node once they confirm"

  schema do
    field :connection_id, :string,
      description: ~s(Saved connection `id` from `list_connections`, e.g. "ssh:5".)

    field :node_name, :string,
      description: ~s(Full node name such as "shop@10.0.4.12", for a node with no saved `id`.)

    field :name_type, :enum,
      values: Map.keys(@name_types),
      default: "longnames",
      description:
        "`longnames` for a node started with `--name` (\"shop@127.0.0.1\"), " <>
          "`shortnames` for `--sname` (\"shop@localhost\")."

    field :ssh_user, :string, description: "SSH user. Set with `ssh_host` to tunnel through SSH."
    field :ssh_host, :string, description: "SSH host the node runs on."
    field :ssh_port, :integer, default: 22, min: 1, max: 65_535, description: "SSH port."

    field :epmd_port, :integer,
      default: 4369,
      min: 1,
      max: 65_535,
      description: "epmd port on the SSH host."

    field :auth_method, :enum,
      values: Map.keys(@auth_methods),
      default: "agent",
      description:
        "SSH auth: `agent` uses the local ssh-agent, `password` is typed in Voyager, " <>
          "`key` reads `key_path` (its passphrase, if any, is typed in Voyager)."

    field :key_path, :string,
      description: "Private key file for `key` auth, e.g. \"~/.ssh/id_ed25519\"."

    field :agent_socket_path, :string,
      description:
        "ssh-agent socket for `agent` auth when it is not `SSH_AUTH_SOCK`, " <>
          "e.g. \"~/.1password/agent.sock\"."
  end

  @impl true
  def execute(params, frame) do
    response =
      with {:ok, target} <- target(params),
           :ok <- check_route(target) do
        connect(target, NodeSession.current())
      else
        {:error, message} -> Response.error(Response.tool(), message)
      end

    {:reply, response, frame}
  end

  @spec id(SavedConnections.saved()) :: String.t()
  def id(%Connection{id: id}), do: "direct:#{id}"
  def id(%SshConnection{id: id}), do: "ssh:#{id}"

  defp target(%{connection_id: id}) when is_binary(id) do
    case saved(id) do
      nil -> {:error, "Unknown connection_id #{inspect(id)}, call `list_connections`"}
      saved -> {:ok, saved}
    end
  end

  defp target(%{ssh_host: host} = params) when is_binary(host), do: {:ok, ssh_target(params)}

  defp target(%{ssh_user: user}) when is_binary(user),
    do: {:error, "Pass `ssh_host` with `ssh_user` to tunnel through SSH"}

  defp target(%{node_name: node_name} = params) when is_binary(node_name),
    do: {:ok, direct_target(node_name, params)}

  defp target(_params), do: {:error, "Pass `connection_id`, `node_name` or `ssh_host`"}

  defp check_route(%SshConnection{}) do
    if ProxyEpmd.active?(),
      do: :ok,
      else: {:error, "SSH tunnels need Voyager started with its proxy epmd module"}
  end

  defp check_route(%Connection{}), do: :ok

  defp saved("direct:" <> id), do: get(id, &ConnectionQueries.get/1)
  defp saved("ssh:" <> id), do: get(id, &SshConnectionQueries.get/1)
  defp saved(_id), do: nil

  defp get(id, fun) do
    case Integer.parse(id) do
      {int_id, ""} -> fun.(int_id)
      _ -> nil
    end
  end

  defp direct_target(node_name, params) do
    ConnectionQueries.get_by_node_name(node_name) ||
      %Connection{node_name: node_name, name_type: Map.fetch!(@name_types, params.name_type)}
  end

  defp ssh_target(%{ssh_host: host, epmd_port: epmd_port} = params) do
    user = Map.get(params, :ssh_user)
    node_name = Map.get(params, :node_name)

    case user && node_name &&
           SshConnectionQueries.get_by_profile(user, host, params.ssh_port, node_name) do
      %SshConnection{epmd_port: ^epmd_port} = saved ->
        saved

      _ ->
        %SshConnection{
          ssh_user: user,
          ssh_host: host,
          ssh_port: params.ssh_port,
          node_name: node_name,
          name_type: Map.fetch!(@name_types, params.name_type),
          auth_method: Map.fetch!(@auth_methods, params.auth_method),
          key_path: Map.get(params, :key_path),
          agent_socket_path: Map.get(params, :agent_socket_path),
          epmd_port: epmd_port
        }
    end
  end

  defp connect(target, session) do
    cond do
      SavedConnections.connected?(target, session) ->
        connected(target)

      session ->
        Response.error(
          Response.tool(),
          "Already connected to #{session.node_name}, call `disconnect` first to switch"
        )

      demo?(target) ->
        connect_demo(target)

      SavedConnections.ready?(target) ->
        connect_now(target)

      true ->
        hand_off(target, "fill in the secrets and any missing fields")
    end
  end

  defp connect_now(target) do
    case SavedConnections.connect(target) do
      :ok ->
        connected(target)

      {:error, {:unknown_host_key, _fingerprint}} ->
        hand_off(target, "check and trust the SSH host key")

      {:error, {:host_key_mismatch, _mismatch}} ->
        hand_off(target, "review the changed SSH host key")

      {:error, reason} ->
        connect_failed(target, reason)
    end
  end

  defp demo?(%Connection{node_name: node_name}), do: node_name == DemoNode.node_name()
  defp demo?(_target), do: false

  defp connect_demo(target) do
    case DemoNode.connect() do
      :ok ->
        connected(target)

      {:error, :not_started} ->
        Response.error(Response.tool(), "The demo node is not running, call `start_demo` first")

      {:error, reason} ->
        connect_failed(target, reason)
    end
  end

  defp connect_failed(target, reason) do
    message = "Could not connect to #{target.node_name}: #{ConnectError.message(reason)}"
    Response.error(Response.tool(), message)
  end

  defp connected(target) do
    Response.json(Response.tool(), %{status: "connected", node: target.node_name})
  end

  defp hand_off(target, task) do
    path = "/?" <> URI.encode_query(form_params(target))

    payload =
      case open_window(path) do
        :ok ->
          %{
            status: "awaiting_user",
            message:
              "Voyager opened its connect form for #{form_label(target)}. " <>
                "Ask the user to #{task} there and connect, then #{next_step(target)}."
          }

        :no_shell ->
          url = VoyagerWeb.Endpoint.url() <> path

          %{
            status: "awaiting_user",
            url: url,
            message:
              "Ask the user to open #{url}, #{task} there and connect, " <>
                "then #{next_step(target)}."
          }
      end

    Response.json(Response.tool(), payload)
  end

  defp form_label(%SshConnection{node_name: nil, ssh_host: host}), do: host
  defp form_label(target), do: target.node_name

  # A repeat `connect` without these fields can't match the session the user opens in the form.
  defp next_step(%SshConnection{node_name: nil}), do: @find_in_list
  defp next_step(%SshConnection{ssh_user: nil}), do: @find_in_list
  defp next_step(_target), do: "call `connect` again"

  defp form_params(%Connection{id: nil} = c), do: [node_name: c.node_name, name_type: c.name_type]
  defp form_params(%Connection{id: id}), do: [connection: id]

  defp form_params(%SshConnection{id: nil} = c) do
    [
      mode: "ssh",
      node_name: c.node_name,
      name_type: c.name_type,
      ssh_user: c.ssh_user,
      ssh_host: c.ssh_host,
      ssh_port: c.ssh_port,
      epmd_port: c.epmd_port,
      auth_method: c.auth_method,
      key_path: c.key_path,
      agent_socket_path: c.agent_socket_path
    ]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp form_params(%SshConnection{id: id}), do: [mode: "ssh", connection: id]

  defp open_window(path) do
    if Process.whereis(ElixirKit.PubSub),
      do: ElixirKit.PubSub.broadcast(Voyager.Application.shell_topic(), "open:" <> path),
      else: :no_shell
  end
end
