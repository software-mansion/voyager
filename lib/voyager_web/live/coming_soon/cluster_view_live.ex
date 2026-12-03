defmodule VoyagerWeb.ComingSoon.ClusterViewLive do
  use VoyagerWeb, :live_view

  alias VoyagerWeb.Components.ComingSoon

  @impl true
  def mount(_params, _session, socket) do
    socket
    |> assign(:active_nav, :cluster_view)
    |> ok()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <ComingSoon.panel
      title="Cluster View"
      description="Connected nodes, the links between them and the traffic on each, so netsplits stand out."
      icon="icon-graph-star"
    />
    """
  end
end
