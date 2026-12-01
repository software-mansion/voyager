defmodule Voyager.NodeSession.Connectors.Kubernetes do
  @moduledoc false

  @behaviour Voyager.NodeSession.Connector

  import Voyager.ProxyEpmd.Guard

  alias Voyager.ProxyEpmd.TunnelRegistry
  alias Voyager.Services.Distribution
  alias Voyager.Services.EpmdClient
  alias Voyager.Services.Kubectl
  alias Voyager.Services.Kubectl.PortForward
  alias Voyager.Validate

  @epmd_port 4369

  @impl true
  def name, do: :kubernetes

  @impl true
  def connect(full_node_name, cookie, opts) do
    require_epmd do
      with {:ok, target} <- fetch_target(opts),
           :ok <- Validate.node_name(full_node_name),
           {:ok, name, _host} <- Distribution.split_node_name(full_node_name),
           :ok <- Distribution.ensure_distributed(Keyword.get(opts, :name_type, :longnames)),
           {:ok, dist_port} <- dist_port(target, name, Keyword.get(opts, :dist_port)),
           {:ok, forward, local_port} <- forward(target, dist_port) do
        establish(forward, local_port, full_node_name, name, cookie, target)
      end
    end
  end

  @impl true
  def disconnect(_node, %{forward: forward, node_key: node_key}) do
    TunnelRegistry.unregister(node_key)
    PortForward.stop(forward)
  end

  @impl true
  def subscriptions, do: [TunnelRegistry.topic()]

  @impl true
  def teardown?({:tunnel_down, forward}, %{forward: forward}), do: true
  def teardown?(_msg, _meta), do: false

  defp fetch_target(opts) do
    with {:ok, context} <- fetch_required(opts, :context),
         {:ok, namespace} <- fetch_required(opts, :namespace),
         {:ok, pod} <- fetch_required(opts, :pod) do
      {:ok, %{context: context, namespace: namespace, pod: pod}}
    end
  end

  defp fetch_required(opts, key) do
    case Keyword.get(opts, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, {:missing_option, key}}
    end
  end

  defp dist_port(_target, _name, port) when is_integer(port), do: {:ok, port}

  defp dist_port(target, name, nil) do
    with {:ok, forward, local_port} <- forward(target, @epmd_port) do
      result = EpmdClient.node_port(local_port, name)
      PortForward.stop(forward)
      result
    end
  end

  defp forward(target, remote_port) do
    Kubectl.port_forward(target.context, target.namespace, target.pod, remote_port)
  end

  defp establish(forward, local_port, full_node_name, name, cookie, target) do
    node_key = String.to_charlist(name)
    node = String.to_atom(full_node_name)

    with :ok <- TunnelRegistry.register(node_key, local_port, forward) do
      case Distribution.connect_node(node, cookie) do
        true ->
          {:ok, node, Map.merge(target, %{forward: forward, node_key: node_key})}

        result ->
          TunnelRegistry.unregister(node_key)
          PortForward.stop(forward)
          {:error, if(result == :ignored, do: :not_distributed, else: :node_connect_failed)}
      end
    end
  end
end
