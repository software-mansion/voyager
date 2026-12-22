defmodule Voyager.MCP.Tools.HiddenProcessesIntegrationTest do
  use Voyager.ErpcCase

  alias Anubis.Server.Frame
  alias Anubis.Server.Response
  alias Voyager.Agent
  alias Voyager.Fakes
  alias Voyager.MCP.Tools.EtsList
  alias Voyager.MCP.Tools.EtsReadTableChunk
  alias Voyager.MCP.Tools.EtsSearchTable
  alias Voyager.MCP.Tools.ProcessInfo
  alias Voyager.MCP.Tools.ProcessList

  @hidden "Hidden from MCP: it holds the node's cookies"

  setup %{node: node} do
    Mox.stub_with(Voyager.ErpcMock, Voyager.Erpc.Impl)
    :ok = Agent.install(node)

    # The open connection outlives a cookie change, so the node's real cookie stays out of the test.
    true = :erpc.call(node, :erlang, :set_cookie, [:fake_node_cookie])
    true = :erpc.call(node, :erlang, :set_cookie, [:third@nohost, :fake_third_cookie])

    Fakes.connect_node!(Fakes.node_session(node: node, node_name: Atom.to_string(node)))

    auth = :erpc.call(node, :erlang, :whereis, [:auth])
    {:state, :fake_node_cookie, cookies} = :erpc.call(node, :sys, :get_state, [auth])
    [third@nohost: :fake_third_cookie] = :erpc.call(node, :ets, :tab2list, [cookies])

    %{auth: auth, cookies: cookies}
  end

  test "process_list leaves out auth and nothing else", %{node: node, auth: auth} do
    assert %{"processes" => []} = run(ProcessList, %{"search" => "auth"})

    assert %{"processes" => [%{"registered_name" => "net_kernel"}]} =
             run(ProcessList, %{"search" => "net_kernel", "attrs" => ["registered_name"]})

    listed = run(ProcessList, %{"limit" => 100})["processes"] |> Enum.map(& &1["pid"])
    assert to_string(:erlang.pid_to_list(:erpc.call(node, :erlang, :whereis, [:init]))) in listed
    refute to_string(:erlang.pid_to_list(auth)) in listed
  end

  test "process_info refuses auth by either form of its pid", %{node: node, auth: auth} do
    local = :erpc.call(node, :erlang, :pid_to_list, [auth])

    for pid <- [inspect(auth), to_string(local)] do
      assert error(ProcessInfo, %{"pid" => pid, "section" => "state"}) == @hidden
    end
  end

  test "process_info still reads the state of other processes", %{node: node} do
    pid = :erpc.call(node, :erlang, :whereis, [:kernel_sup])

    assert %{"state" => %{"term" => ["state" | _rest]}} =
             run(ProcessInfo, %{"pid" => inspect(pid), "section" => "state"})
  end

  test "process_info does not reach the cookie Voyager holds in its own processes", %{node: node} do
    pid = Process.whereis(Voyager.NodeSession)
    assert %{session: %{cookie: "secret"}} = :erpc.call(node, :sys, :get_state, [pid])

    %Response{content: [%{"text" => text}]} =
      execute(ProcessInfo, %{"pid" => inspect(pid), "section" => "state"})

    refute text =~ "secret"
  end

  test "the ETS tools neither list nor read the cookies table", %{cookies: cookies} do
    assert %{"tables" => []} = run(EtsList, %{"search" => "cookies"})
    assert %{"tables" => [_ | _]} = run(EtsList, %{})

    table = inspect(cookies)
    assert error(EtsReadTableChunk, %{"table" => table, "keypos" => 1}) == @hidden

    assert error(EtsSearchTable, %{"table" => table, "match_spec" => "[{'$1', [], ['$1']}]"}) ==
             @hidden
  end

  defp run(tool, params) do
    assert %Response{isError: false, content: [%{"text" => json}]} = execute(tool, params)
    JSON.decode!(json)
  end

  defp error(tool, params) do
    assert %Response{isError: true, content: [%{"text" => text}]} = execute(tool, params)
    text
  end

  defp execute(tool, params) do
    {:ok, validated} = tool.mcp_schema(params)
    {:reply, response, %Frame{}} = tool.execute(validated, %Frame{})
    response
  end
end
