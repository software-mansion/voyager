defmodule VoyagerWeb.ComingSoon.LogsLive do
  use VoyagerWeb, :live_view

  alias VoyagerWeb.Components.ComingSoon

  @impl true
  def mount(_params, _session, socket) do
    socket
    |> assign(:active_nav, :logs)
    |> ok()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <ComingSoon.panel
      title="Logs"
      description="Live log events from the node, filtered by level and linked to the process that sent them."
      icon="icon-scroll-text"
    />
    """
  end
end
