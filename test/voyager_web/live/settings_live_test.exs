defmodule VoyagerWeb.SettingsLiveTest do
  use VoyagerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  import Voyager.TestUtils,
    only: [reset_pid_format: 1, reset_term_syntax: 1, start_demo_node!: 0]

  alias Voyager.Fakes
  alias Voyager.Services.DemoNode
  alias Voyager.Services.McpAgents
  alias Voyager.Services.TermSyntax
  alias Voyager.Services.Tracer
  alias Voyager.Settings

  setup do
    previous_state = :sys.get_state(Voyager.NodeSession)
    Fakes.put_session(nil)

    on_exit(fn ->
      :sys.replace_state(Voyager.NodeSession, fn _ -> previous_state end)
      Application.delete_env(:voyager, :distribution_suffix)
    end)

    :ok
  end

  describe "layout" do
    test "renders no sidebar and a back link to the connect page", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      refute has_element?(view, "aside")
      assert has_element?(view, ~s|a#settings-back[href="/"]|)
    end

    test "shows the connected node in the topbar and disconnects from it", %{conn: conn} do
      Fakes.connect_node!(Fakes.node_session(node_name: "demo@localhost"))

      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, "#node-status", "demo@localhost")
      refute has_element?(view, "#open-settings")

      view |> element("#disconnect") |> render_click()

      assert has_element?(view, "#flash-info", "Node disconnected: demo@localhost")
      refute has_element?(view, "#node-status")
      refute has_element?(view, "#distribution-settings-connected")
    end

    test "goes back in history when opened from inside the app", %{conn: conn} do
      {:ok, view, _html} =
        conn
        |> put_req_header("referer", "http://#{conn.host}/")
        |> live(~p"/settings")

      assert has_element?(view, "button#settings-back")
    end

    test "ignores a referer from another origin", %{conn: conn} do
      {:ok, view, _html} =
        conn
        |> put_req_header("referer", "https://evil.example/")
        |> live(~p"/settings")

      assert has_element?(view, ~s|a#settings-back[href="/"]|)
    end
  end

  describe "demo node" do
    test "links to the connect screen to start the demo", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")
      render_async(view)

      assert has_element?(view, ~s|a#start-demo-setting[href="/?demo=start"]|)
    end

    test "disables the start button while a node is connected", %{conn: conn} do
      Fakes.connect_node!(Fakes.node_session(node_name: "demo@localhost"))

      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, "#demo-settings-blocked")
      assert has_element?(view, "button#start-demo-setting[disabled]")
      refute has_element?(view, "a#start-demo-setting")
    end

    test "offers a restart while the demo node runs, until it stops", %{conn: conn} do
      start_demo_node!()
      {:ok, _params} = DemoNode.start(:ui)

      {:ok, view, _html} = live(conn, ~p"/settings")
      render_async(view)

      assert has_element?(view, "#demo-settings-running a#start-demo-setting")

      send(view.pid, {:demo_stopped, :idle_timeout})

      refute has_element?(view, "#demo-settings-running")
      assert has_element?(view, ~s|a#start-demo-setting[href="/?demo=start"]|)
    end

    test "offers a restart once the demo node starts", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")
      render_async(view)

      send(view.pid, :demo_started)

      assert has_element?(view, "#demo-settings-running a#start-demo-setting")
    end

    test "hides the start button while the demo node does not answer", %{conn: conn} do
      start_demo_node!()
      :sys.suspend(DemoNode)

      {:ok, view, _html} = live(conn, ~p"/settings")

      refute has_element?(view, "#start-demo-setting")

      :sys.resume(DemoNode)
      render_async(view)

      assert has_element?(view, ~s|a#start-demo-setting[href="/?demo=start"]|)
    end

    test "shows the demo node as connected without a start button", %{conn: conn} do
      Fakes.connect_node!(Fakes.node_session(node_name: DemoNode.node_name()))

      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, "#demo-settings-connected")
      refute has_element?(view, "#demo-settings-blocked")
      refute has_element?(view, "#start-demo-setting")
    end
  end

  describe "appearance" do
    test "renders theme options", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, ~s|button[data-phx-theme="light"]|)
      assert has_element?(view, ~s|button[data-phx-theme="dark"]|)
      assert has_element?(view, ~s|button[data-phx-theme="system"]|)
    end
  end

  describe "distribution settings" do
    test "saves the distribution suffix setting", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> form("#distribution-settings-form", %{
        "distribution_settings" => %{"distribution_suffix" => "_test"}
      })
      |> render_submit()

      assert Settings.get(:distribution_suffix, "") == "_test"
      assert render(view) =~ "Distribution suffix saved"
    end

    test "disables the form while a node is connected", %{conn: conn} do
      Fakes.connect_node!(Fakes.node_session(node_name: "demo@localhost"))

      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, "#distribution-settings-connected")

      assert has_element?(
               view,
               ~s|#distribution_settings_distribution_suffix[disabled]|
             )

      assert has_element?(
               view,
               ~s|#distribution-settings-form button[type="submit"][disabled]|
             )
    end

    test "disables the form when locked by application config", %{conn: conn} do
      Application.put_env(:voyager, :distribution_suffix, "_locked")

      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, "#distribution-settings-locked")

      assert has_element?(
               view,
               ~s|#distribution_settings_distribution_suffix[disabled]|
             )
    end
  end

  describe "mcp settings" do
    @describetag capture_log: true

    setup do
      Voyager.MCPCase.stop_mcp()
      port = Voyager.MCPCase.unique_port()
      {:ok, _} = Settings.put(:mcp_port, port)
      start_supervised!({Voyager.MCP, enabled: true})
      on_exit(fn -> Voyager.MCPCase.stop_mcp() end)
      %{mcp_port: port}
    end

    test "shows the running status and toggles the server off/on", %{conn: conn, mcp_port: port} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      assert render(view) =~ "Running at http://127.0.0.1:#{port}/mcp"

      view |> element("#mcp-toggle") |> render_click()
      _ = :sys.get_state(McpAgents)
      assert render(view) =~ "Stopped"

      view |> element("#mcp-toggle") |> render_click()
      _ = :sys.get_state(McpAgents)
      assert render(view) =~ "Running at http://127.0.0.1:#{port}/mcp"
    end

    test "focuses the toggle only when the link asks for it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings?focus=mcp_enabled")
      assert has_element?(view, "#mcp-toggle[phx-mounted]")

      {:ok, view, _html} = live(conn, ~p"/settings")
      refute has_element?(view, "#mcp-toggle[phx-mounted]")
    end

    test "re-renders the toggle when starting the server fails", %{conn: conn, mcp_port: port} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      view |> element("#mcp-toggle") |> render_click()
      _ = :sys.get_state(McpAgents)
      assert render(view) =~ "Stopped"

      {:ok, socket} = :gen_tcp.listen(port, [:binary, active: false, ip: {127, 0, 0, 1}])
      on_exit(fn -> :gen_tcp.close(socket) end)

      view |> element("#mcp-toggle") |> render_click()

      assert render(view) =~ "Stopped"
      refute has_element?(view, "#mcp-toggle[checked]")
      assert has_element?(view, ~s|#mcp-toggle[data-toggle-revision="1"]|)
    end

    test "updates the port", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      new_port = Voyager.MCPCase.unique_port()

      view
      |> form("#mcp-port-form", %{"mcp_port" => %{"port" => to_string(new_port)}})
      |> render_submit()

      _ = :sys.get_state(McpAgents)
      assert Settings.get(:mcp_port) == new_port
      assert render(view) =~ "MCP port updated"
      assert render(view) =~ "Running at http://127.0.0.1:#{new_port}/mcp"
    end

    test "shows an error when the port is already in use", %{conn: conn} do
      busy_port = Voyager.MCPCase.unique_port()
      {:ok, socket} = :gen_tcp.listen(busy_port, [:binary, active: false, ip: {127, 0, 0, 1}])
      on_exit(fn -> :gen_tcp.close(socket) end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> form("#mcp-port-form", %{"mcp_port" => %{"port" => to_string(busy_port)}})
      |> render_submit()

      assert render(view) =~ "That port is already in use"
    end

    test "disables the port field when locked by application config", %{
      conn: conn,
      mcp_port: port
    } do
      Application.put_env(:voyager, :mcp_port, port)
      on_exit(fn -> Application.delete_env(:voyager, :mcp_port) end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(
               view,
               "#mcp-locked",
               "The MCP port is controlled by application config, so it cannot be changed here."
             )

      assert has_element?(view, ~s|#mcp_port_port[disabled]|)
    end

    test "disables the toggle when mcp_enabled is locked by application config", %{
      conn: conn
    } do
      Application.put_env(:voyager, :mcp_enabled, true)
      on_exit(fn -> Application.delete_env(:voyager, :mcp_enabled) end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(
               view,
               "#mcp-locked",
               "The MCP server is controlled by application config, so it cannot be turned on or off here."
             )

      assert has_element?(view, ~s|#mcp-toggle[disabled]|)
    end

    @tag :tmp_dir
    test "lists detected agents and folds the rest", %{conn: conn, tmp_dir: home} do
      use_agents_home(home)
      File.mkdir_p!(Path.join(home, ".claude"))

      {:ok, view, _html} = live(conn, ~p"/settings")
      _ = :sys.get_state(McpAgents)

      assert has_element?(view, "#mcp-agent-list #mcp-agent-claude_code")
      assert has_element?(view, "#mcp-more-agents #mcp-agent-codex")
      assert has_element?(view, "#mcp-more-agents summary", "Show 7 more agents")
    end

    @tag :tmp_dir
    test "adds Voyager to an agent in one click", %{conn: conn, tmp_dir: home, mcp_port: port} do
      use_agents_home(home)
      File.mkdir_p!(Path.join(home, ".claude"))
      File.write!(Path.join(home, ".claude.json"), "{}")

      {:ok, view, _html} = live(conn, ~p"/settings")
      _ = :sys.get_state(McpAgents)

      view |> element("#mcp-agent-claude_code-add") |> render_click()

      config = home |> Path.join(".claude.json") |> File.read!() |> JSON.decode!()
      assert config["mcpServers"]["voyager"]["url"] == "http://127.0.0.1:#{port}/mcp"
      assert has_element?(view, "#mcp-agent-claude_code-added")
      assert render(view) =~ "Voyager added to Claude Code"
    end

    @tag :tmp_dir
    test "asks before creating a missing config file", %{conn: conn, tmp_dir: home} do
      use_agents_home(home)
      File.mkdir_p!(Path.join(home, ".claude"))
      path = Path.join(home, ".claude.json")

      {:ok, view, _html} = live(conn, ~p"/settings")
      _ = :sys.get_state(McpAgents)

      view |> element("#mcp-agent-claude_code-add") |> render_click()

      refute File.exists?(path)
      assert has_element?(view, "#mcp-agent-claude_code-confirm-create", "~/.claude.json")

      view |> element("#mcp-agent-claude_code-cancel-create") |> render_click()

      refute File.exists?(path)
      refute has_element?(view, "#mcp-agent-claude_code-confirm-create")

      view |> element("#mcp-agent-claude_code-add") |> render_click()
      view |> element("#mcp-agent-claude_code-create") |> render_click()

      assert File.read!(path) |> JSON.decode!() |> get_in(["mcpServers", "voyager"])
      assert has_element?(view, "#mcp-agent-claude_code-added")
      refute has_element?(view, "#mcp-agent-claude_code-confirm-create")
    end

    @tag :tmp_dir
    test "removes Voyager from an agent", %{conn: conn, tmp_dir: home} do
      use_agents_home(home)
      File.mkdir_p!(Path.join(home, ".claude"))
      File.write!(Path.join(home, ".claude.json"), "{}")

      {:ok, view, _html} = live(conn, ~p"/settings")
      _ = :sys.get_state(McpAgents)

      view |> element("#mcp-agent-claude_code-add") |> render_click()
      view |> element("#mcp-agent-claude_code-remove") |> render_click()

      config = home |> Path.join(".claude.json") |> File.read!() |> JSON.decode!()
      refute Map.has_key?(config["mcpServers"], "voyager")
      assert has_element?(view, "#mcp-agent-claude_code-add")
      refute has_element?(view, "#mcp-agent-claude_code-remove")
      assert render(view) =~ "Voyager removed from Claude Code"
    end

    @tag :tmp_dir
    test "shows a config to copy when the file has comments", %{conn: conn, tmp_dir: home} do
      use_agents_home(home)
      File.mkdir_p!(Path.join(home, ".config/zed"))
      File.write!(Path.join(home, ".config/zed/settings.json"), "// mine\n{}")

      {:ok, view, _html} = live(conn, ~p"/settings")
      _ = :sys.get_state(McpAgents)

      assert has_element?(view, "#mcp-agent-zed-snippet", "context_servers")
      refute has_element?(view, "#mcp-agent-zed-add")
    end

    test "names both locked values in a single alert", %{conn: conn, mcp_port: port} do
      Application.put_env(:voyager, :mcp_port, port)
      Application.put_env(:voyager, :mcp_enabled, true)

      on_exit(fn ->
        Application.delete_env(:voyager, :mcp_port)
        Application.delete_env(:voyager, :mcp_enabled)
      end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(
               view,
               "#mcp-locked",
               "The MCP server and its port are controlled by application config, so changes are disabled."
             )
    end
  end

  describe "tracing settings" do
    test "saves the trace storage limit", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, "#trace_storage_limit_mb[value='100']")

      view
      |> form("#trace-storage-form", trace_storage: %{limit_mb: "250"})
      |> render_submit()

      _ = :sys.get_state(Tracer)
      assert Tracer.storage_limit_mb() == 250
      assert render(view) =~ "Storage limit saved"
    end

    test "saves the trace storage limit while the Tracer is busy", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")
      :ok = :sys.suspend(Tracer)
      on_exit(fn -> :sys.resume(Tracer) end)

      view
      |> form("#trace-storage-form", trace_storage: %{limit_mb: "250"})
      |> render_submit()

      assert Tracer.storage_limit_mb() == 250
      assert render(view) =~ "Storage limit saved"

      :ok = :sys.resume(Tracer)
      _ = :sys.get_state(Tracer)
    end

    test "focuses the storage limit only when the link asks for it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings?focus=trace_storage_limit_mb")
      assert has_element?(view, "#trace_storage_limit_mb[phx-mounted]")

      {:ok, view, _html} = live(conn, ~p"/settings")
      refute has_element?(view, "#trace_storage_limit_mb[phx-mounted]")
    end

    test "keeps a limit under 1 MB on the field instead of saving it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      view
      |> form("#trace-storage-form", trace_storage: %{limit_mb: "0"})
      |> render_change()

      assert has_element?(view, "#trace_storage_limit_mb.input-error")

      view
      |> form("#trace-storage-form", trace_storage: %{limit_mb: "0"})
      |> render_submit()

      assert has_element?(view, "#trace_storage_limit_mb.input-error")
      assert Tracer.storage_limit_mb() == 100
    end

    test "disables the field when application config locks it after the page opened", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/settings")

      Application.put_env(:voyager, :trace_storage_limit_mb, 50)
      on_exit(fn -> Application.delete_env(:voyager, :trace_storage_limit_mb) end)

      view
      |> form("#trace-storage-form", trace_storage: %{limit_mb: "250"})
      |> render_submit()

      assert render(view) =~ "Could not save the storage limit"
      assert has_element?(view, "#trace-storage-locked")
      assert has_element?(view, "#trace_storage_limit_mb[value='50'][disabled]")
    end

    test "disables the field when locked by application config", %{conn: conn} do
      Application.put_env(:voyager, :trace_storage_limit_mb, 50)
      on_exit(fn -> Application.delete_env(:voyager, :trace_storage_limit_mb) end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, "#trace-storage-locked")
      assert has_element?(view, "#trace_storage_limit_mb[value='50'][disabled]")
    end
  end

  describe "telemetry settings" do
    setup do
      on_exit(fn -> Voyager.Telemetry.set_enabled(true) end)
      :ok
    end

    test "shows telemetry as enabled by default and toggles it off/on", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, ~s|#telemetry-toggle[checked]|)

      view |> element("#telemetry-toggle") |> render_click()

      refute has_element?(view, ~s|#telemetry-toggle[checked]|)
      refute Settings.get(:telemetry_enabled, true)
      refute Voyager.Telemetry.enabled?()

      view |> element("#telemetry-toggle") |> render_click()

      assert has_element?(view, ~s|#telemetry-toggle[checked]|)
      assert Settings.get(:telemetry_enabled, true)
    end

    test "disables the toggle when locked by application config", %{conn: conn} do
      Application.put_env(:voyager, :telemetry_enabled, false)
      on_exit(fn -> Application.delete_env(:voyager, :telemetry_enabled) end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, "#telemetry-locked")
      assert has_element?(view, ~s|#telemetry-toggle[disabled]|)
    end
  end

  describe "pid format settings" do
    setup :reset_pid_format

    test "saves the chosen format and caches it for formatting", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, ~s|#pid-format-distribution[aria-pressed="true"]|)

      view |> element("#pid-format-local") |> render_click()

      assert has_element?(view, ~s|#pid-format-local[aria-pressed="true"]|)
      assert Settings.get(:pid_format) == :local
      assert Voyager.Pid.get_setting() == :local

      view |> element("#pid-format-distribution") |> render_click()

      assert has_element?(view, ~s|#pid-format-distribution[aria-pressed="true"]|)
      assert Settings.get(:pid_format) == :distribution
      assert Voyager.Pid.get_setting() == :distribution
    end

    test "disables the buttons when locked by application config", %{conn: conn} do
      Application.put_env(:voyager, :pid_format, :local)
      on_exit(fn -> Application.delete_env(:voyager, :pid_format) end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, "#pid-format-locked")
      assert has_element?(view, ~s|#pid-format-local[aria-pressed="true"][disabled]|)
      assert has_element?(view, ~s|#pid-format-distribution[disabled]|)
    end
  end

  describe "term syntax settings" do
    setup :reset_term_syntax

    test "saves the chosen syntax and caches it for formatting", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, ~s|#term-syntax-auto[aria-pressed="true"]|)

      view |> element("#term-syntax-erlang") |> render_click()

      assert has_element?(view, ~s|#term-syntax-erlang[aria-pressed="true"]|)
      assert Settings.get(:term_syntax) == :erlang
      assert TermSyntax.current() == :erlang

      view |> element("#term-syntax-elixir") |> render_click()

      assert has_element?(view, ~s|#term-syntax-elixir[aria-pressed="true"]|)
      assert Settings.get(:term_syntax) == :elixir
      assert TermSyntax.current() == :elixir
    end

    test "disables the buttons when locked by application config", %{conn: conn} do
      Application.put_env(:voyager, :term_syntax, :erlang)
      on_exit(fn -> Application.delete_env(:voyager, :term_syntax) end)

      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, "#term-syntax-locked")
      assert has_element?(view, ~s|#term-syntax-erlang[aria-pressed="true"][disabled]|)
      assert has_element?(view, ~s|#term-syntax-auto[disabled]|)
    end
  end

  defp use_agents_home(home) do
    previous = Application.get_env(:voyager, :coding_agents_home)
    Application.put_env(:voyager, :coding_agents_home, home)

    on_exit(fn ->
      Application.put_env(:voyager, :coding_agents_home, previous)
      McpAgents.refresh()
    end)
  end
end
