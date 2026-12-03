defmodule VoyagerWeb.ComingSoonLiveTest do
  # async: false because connect_node! swaps the global NodeSession state.
  use VoyagerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Voyager.Fakes

  setup do
    Fakes.connect_node!(Fakes.node_session(node_name: "demo@localhost"))
    :ok
  end

  for {feature, path, icon} <- [
        {"logs", "logs", "icon-scroll-text"},
        {"cluster_view", "cluster-view", "icon-graph-star"}
      ] do
    test "#{path} shows the coming-soon panel and marks its sidebar entry active", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/node/demo@localhost/#{unquote(path)}")

      assert has_element?(view, "#coming-soon-panel .#{unquote(icon)}")

      assert has_element?(
               view,
               "#sidebar-nav-#{unquote(feature)}.menu-active[href^='/node/demo@localhost/#{unquote(path)}?']"
             )
    end
  end
end
