defmodule Voyager.MCP.Server do
  @moduledoc """
  MCP server exposing BEAM node introspection to coding agents.
  """

  use Anubis.Server,
    name: "Voyager",
    version: Voyager.version(),
    capabilities: [:tools]

  component(Voyager.MCP.Tools.ListConnections)
  component(Voyager.MCP.Tools.ListSshConfigHosts)
  component(Voyager.MCP.Tools.Connect)
  component(Voyager.MCP.Tools.Disconnect)
  component(Voyager.MCP.Tools.StartDemo)
  component(Voyager.MCP.Tools.NodeInfo)
  component(Voyager.MCP.Tools.ProcessList)
  component(Voyager.MCP.Tools.ProcessInfo)
  component(Voyager.MCP.Tools.EtsList)
  component(Voyager.MCP.Tools.EtsReadTableChunk)
  component(Voyager.MCP.Tools.EtsSearchTable)
  component(Voyager.MCP.Tools.CreateTraceSession)
  component(Voyager.MCP.Tools.TraceConfigure)
  component(Voyager.MCP.Tools.ModuleList)
  component(Voyager.MCP.Tools.TraceHistory)
  component(Voyager.MCP.Tools.TraceStart)
  component(Voyager.MCP.Tools.TraceStop)
  component(Voyager.MCP.Tools.TraceWatch)

  @before_compile {Voyager.Services.McpAgents, :track_tool_calls}

  @impl true
  def init(_client_info, frame), do: {:ok, frame}
end
