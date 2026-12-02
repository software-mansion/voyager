defmodule Voyager.Services.Ets.MatchSpecIntegrationTest do
  use Voyager.ErpcCase

  alias Voyager.Agent
  alias Voyager.Erpc
  alias Voyager.Services.Ets.Fetch
  alias Voyager.Services.Ets.MatchSpec

  @body_andalso ~S([{'$1', [], [{element, ['$$' | {{'$_', 1}}], {'andalso', 1, {round, '$1'}}}]}])

  setup %{node: node} do
    Mox.stub_with(Voyager.ErpcMock, Voyager.Erpc.Impl)
    :ok = Agent.install(node)

    # An erpc call runs in a short-lived process, so the table passes to this heir when it exits.
    owner = Node.spawn(node, :timer, :sleep, [:infinity])
    :users = :erpc.call(node, :ets, :new, [:users, [:named_table, :public, {:heir, owner, nil}]])
    true = :erpc.call(node, :ets, :insert, [:users, [{:alice, :admin}, {:bob, :guest}]])
    :ok
  end

  test "selects with the atoms the node already has", %{node: node} do
    assert {:ok, spec} = MatchSpec.parse("[{{'$1', admin}, [], ['$1']}]")
    assert {:ok, %{records: [:alice]}} = Fetch.select_spec(node, :users, spec, 100)
  end

  test "refuses an atom the node lacks, without creating it there", %{node: node} do
    name = "voyager_no_such_atom_#{System.unique_integer([:positive])}"

    assert {:ok, spec} = MatchSpec.parse("[{{'$1', #{name}}, [], ['$1']}]")
    assert Fetch.select_spec(node, :users, spec, 100) == {:error, {:unknown_atom, name}}

    assert {:exception, :badarg, _stack} =
             catch_error(:erpc.call(node, :erlang, :binary_to_existing_atom, [name]))
  end

  test "a body andalso, which corrupts the table so the next read kills the node, never reaches it",
       %{node: node} do
    owner = Node.spawn(node, :timer, :sleep, [:infinity])
    :rows = :erpc.call(node, :ets, :new, [:rows, [:named_table, :public, {:heir, owner, nil}]])
    true = :erpc.call(node, :ets, :insert, [:rows, for(i <- 1..50, do: {i, i})])

    result =
      with {:ok, spec} <- MatchSpec.parse(@body_andalso),
           do: Fetch.select_spec(node, :rows, spec, 20)

    assert {:ok, rows} = Erpc.safe_call(node, :ets, :tab2list, [:rows], 5_000)
    assert length(rows) == 50

    assert result ==
             {:error,
              {:invalid_match_spec,
               "`andalso` is only allowed in a guard, not in a match spec body"}}
  end
end
