defmodule Voyager.MCP.Tools.StartDemo do
  @moduledoc """
  Starts Voyager's bundled demo node, `voyager_demo@127.0.0.1`, a local Elixir
  node for trying Voyager when the user has no node of their own at hand. It
  only starts the node: call `connect` with
  `node_name: "voyager_demo@127.0.0.1"` right after it to inspect the demo.

  Voyager connects to one node at a time. Already connected to the demo, the
  result is `connected` and the demo keeps running. Connected to another node,
  this tool refuses and names that node: tell the user, call `disconnect` once
  they agree (it ends the session they may be looking at), then call
  `start_demo` again.

  The demo stops when Voyager disconnects from it, connects to another node, or
  is not connected to it within 5 minutes; call `start_demo` again for a new
  one.

  Once connected, list Voyager's tools (MCP `tools/list`) and try each of them
  on it. The demo runs the `supervision_tree_demo` application, which has a
  stalled process with a queued mailbox, a GenServer with a large state,
  processes with links, monitors, a port and a socket, and ETS tables of every
  type and protection.

  Connecting to the demo starts an unsaved tracing session on every function of
  `TracingDemo.Signal`, with return values, which stops after a time limit. It
  is skipped while another session is active; then `trace_history` shows that
  one, so call `trace_stop` and `create_trace_session` to trace the demo. The demo
  calls `pulse/1,2,3` at a varying rate and, every few seconds, `parse/1`,
  `smooth/1,2`, `spectrum/1` and `calibrate/1`; `parse/1` and `calibrate/1`
  sometimes raise, and durations range from microseconds to over 150 ms. Read it with `trace_history` or `trace_watch`. Only
  one session runs at a time, so call `trace_stop` before `create_trace_session`.
  """

  use Anubis.Server.Component, type: :tool

  alias Anubis.Server.Response
  alias Voyager.NodeSession
  alias Voyager.Services.DemoNode

  schema do
  end

  @impl true
  def execute(_params, frame) do
    {:reply, start(NodeSession.current()), frame}
  end

  defp start(nil) do
    case DemoNode.start(:mcp) do
      {:ok, %{node_name: node}} ->
        Response.json(Response.tool(), %{
          status: "started",
          node: node,
          message: "Call `connect` with node_name #{inspect(node)} now."
        })

      {:error, _reason} ->
        Response.error(Response.tool(), "Could not start the demo node")
    end
  end

  defp start(session) do
    if session.node_name == DemoNode.node_name() and
         session.connector == Voyager.NodeSession.Connectors.Distribution do
      Response.json(Response.tool(), %{status: "connected", node: session.node_name})
    else
      Response.error(
        Response.tool(),
        "Connected to #{session.node_name}, call `disconnect` first, then `start_demo` again"
      )
    end
  end
end
