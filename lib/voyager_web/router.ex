defmodule VoyagerWeb.Router do
  use VoyagerWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {VoyagerWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", VoyagerWeb do
    pipe_through :browser

    get "/open", OpenController, :show

    live_session :connect,
      layout: {VoyagerWeb.Layouts, :connect},
      on_mount: [
        {VoyagerWeb.Hooks.NodeSessionHook, :observe_node_session},
        {VoyagerWeb.Hooks.DemoNodeHook, :notify_stopped},
        VoyagerWeb.Hooks.OnboardingHook,
        VoyagerWeb.Hooks.AppUpdateHook,
        VoyagerWeb.Hooks.SurveyHook
      ] do
      live "/", ConnectLive, :index
    end

    live_session :settings,
      layout: {VoyagerWeb.Layouts, :settings},
      session: {VoyagerWeb.Hooks.UrlHook, :referer_session, []},
      on_mount: [
        {VoyagerWeb.Hooks.NodeSessionHook, :observe_node_session},
        VoyagerWeb.Hooks.DemoNodeHook,
        VoyagerWeb.Hooks.McpAgentsHook,
        VoyagerWeb.Hooks.TracingStatusHook,
        VoyagerWeb.Hooks.AppUpdateHook
      ] do
      live "/settings", SettingsLive, :index
    end

    live_session :app,
      layout: {VoyagerWeb.Layouts, :app},
      session: {VoyagerWeb.Hooks.UrlHook, :referer_session, []},
      on_mount: [
        {VoyagerWeb.Hooks.NodeSessionHook, :require_connected_node},
        VoyagerWeb.Hooks.OnboardingHook,
        VoyagerWeb.Hooks.McpAgentsHook,
        VoyagerWeb.Hooks.TracingStatusHook,
        VoyagerWeb.Hooks.AppUpdateHook,
        VoyagerWeb.Hooks.SurveyHook
      ] do
      live "/node/:node", NodeInfoLive, :index
      live "/node/:node/supervision-tree", SupervisionTreeLive, :index
      live "/node/:node/processes", ProcessesLive, :index
      live "/node/:node/processes/:pid", ProcessInfoLive, :show

      live "/node/:node/ets-tables", EtsTablesLive, :index
      live "/node/:node/ets-tables/:table", EtsTableLive, :show
      live "/node/:node/tracing", TracingSessionsLive, :index
      live "/node/:node/tracing/:id", TracingSessionLive, :show
      live "/node/:node/sockets", ComingSoon.SocketsLive, :index
      live "/node/:node/ports", ComingSoon.PortsLive, :index
      live "/node/:node/charts", ComingSoon.ChartsLive, :index
      live "/node/:node/memory-allocators", ComingSoon.MemoryAllocatorsLive, :index
      live "/node/:node/logs", ComingSoon.LogsLive, :index
      live "/node/:node/cluster-view", ComingSoon.ClusterViewLive, :index
    end
  end

  if Application.compile_env(:voyager, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser
      live_dashboard "/dashboard", metrics: Voyager.Telemetry.Metrics
    end
  end
end
