defmodule Voyager.MCP.Tools.RemoteTest do
  # async: false because the session and the injected rate limiter are global.
  use ExUnit.Case, async: false

  alias Anubis.Server.Frame
  alias Anubis.Server.Response
  alias Voyager.Fakes
  alias Voyager.MCP.Tools.Remote
  alias Voyager.Pid
  alias Voyager.Services.NodeInfo.RunningApplication
  alias Voyager.Services.NodeInfo.Snapshot
  alias Voyager.Services.RateLimiter

  setup do
    node = :fake@localhost
    Fakes.connect_node!(Fakes.node_session(node: node, node_name: Atom.to_string(node)))

    %{node: node}
  end

  describe "reply/2" do
    test "hands the connected node to the fetch function", %{node: node} do
      assert %{"node" => rendered} = run(fn n -> {:ok, %{node: n}} end)
      assert rendered == Atom.to_string(node)
    end

    test "renders a fetch failure" do
      assert error(fn _node -> {:error, :dead} end) == "fetch failed: :dead"
    end

    test "renders a fetch failure that is not valid UTF-8 as bytes" do
      bad = %{~U[2026-01-01 00:00:00Z] | time_zone: <<255>>}

      assert "fetch failed: <<" <> _ = error(fn _node -> {:error, {:remote_exit, bad}} end)
    end

    test "passes a message reason through as is" do
      assert error(fn _node -> {:error, "Pick another module."} end) == "Pick another module."
    end

    test "renders a message reason that is not valid UTF-8 as bytes" do
      assert error(fn _node -> {:error, <<255>>} end) == "<<255>>"
    end

    test "returns an error when no node is connected" do
      Fakes.put_session(nil)

      assert error(fn _node -> flunk("must not reach the node") end) ==
               "Not connected to any node, call `list_connections` then `connect`"
    end
  end

  describe "rate limiting" do
    setup do
      start_supervised!({RateLimiter, name: EmptyBucket, config: %{high_capacity: 0}})
      Application.put_env(:voyager, :rate_limiter, EmptyBucket)
      on_exit(fn -> Application.delete_env(:voyager, :rate_limiter) end)

      :ok
    end

    test "reports the retry delay when the bucket is spent" do
      assert error(fn _node -> {:ok, %{}} end) =~ ~r/^rate limited, retry in \d+ms$/
    end

    test "never reaches the node when the bucket is spent" do
      assert error(fn _node -> flunk("must not reach the node") end) =~ "rate limited"
    end
  end

  describe "json rendering" do
    test "renders a pid in its textual form" do
      pid = Pid.parse("<0.123.0>")

      assert run(fn _node -> {:ok, %{pid: pid}} end) == %{"pid" => "<0.123.0>"}
    end

    test "renders a tuple as an array" do
      assert run(fn _node -> {:ok, %{mfa: {Enum, :map, 2}}} end) ==
               %{"mfa" => ["Elixir.Enum", "map", 2]}
    end

    test "renders a printable charlist as a string" do
      frame = {:gen_server, :loop, 7, [file: ~c"gen_server.erl", line: 1194]}

      assert run(fn _node -> {:ok, %{stacktrace: [frame]}} end) ==
               %{
                 "stacktrace" => [
                   ["gen_server", "loop", 7, [["file", "gen_server.erl"], ["line", 1194]]]
                 ]
               }
    end

    test "keeps an empty list a list" do
      assert run(fn _node -> {:ok, %{items: [], suspending: []}} end) ==
               %{"items" => [], "suspending" => []}
    end

    test "inspects a term JSON cannot hold" do
      payload = %{binary: <<255>>, improper: [:a | :b], ref: make_ref()}

      assert %{"binary" => "<<255>>", "improper" => "[:a | :b]", "ref" => "#Reference" <> _} =
               run(fn _node -> {:ok, payload} end)
    end

    test "inspects a key JSON cannot hold" do
      assert run(fn _node -> {:ok, %{{:a, 1} => :value}} end) == %{"{:a, 1}" => "value"}
    end

    test "renders an inspected term that is not valid UTF-8 as bytes" do
      bad = %{~U[2026-01-01 00:00:00Z] | time_zone: <<255>>}

      assert %{"improper" => "<<" <> _, "keyed" => keyed} =
               run(fn _node -> {:ok, %{improper: [:a | bad], keyed: %{bad => 1}}} end)

      assert [{"<<" <> _, 1}] = Map.to_list(keyed)
    end

    test "flattens a struct that has no encoder" do
      assert run(fn _node -> {:ok, %{set: MapSet.new([1])}} end) ==
               %{"set" => %{"__struct__" => "MapSet", "map" => %{"1" => []}}}
    end

    test "leaves a struct that has an encoder to its own encoder" do
      snapshot = %Snapshot{node: :fake@localhost, collected_at: DateTime.utc_now()}

      payload = run(fn _node -> {:ok, snapshot} end)

      assert {:ok, _, _} = DateTime.from_iso8601(payload["collected_at"])
      refute Map.has_key?(payload, "__struct__")
    end

    test "flattens an Ecto schema struct with an unloaded association" do
      post = %{
        __struct__: RemoteApp.Post,
        __meta__: %Ecto.Schema.Metadata{state: :loaded, source: "posts"},
        title: "Hello",
        user: %Ecto.Association.NotLoaded{__field__: :user, __owner__: RemoteApp.Post}
      }

      assert %{
               "__struct__" => "RemoteApp.Post",
               "title" => "Hello",
               "__meta__" => %{"__struct__" => "Ecto.Schema.Metadata", "source" => "posts"},
               "user" => %{"__struct__" => "Ecto.Association.NotLoaded", "__field__" => "user"}
             } = run(fn _node -> {:ok, post} end)
    end

    test "flattens a struct the remote budget cut" do
      cut = Map.put(~U[2026-01-01 00:00:00Z], :year, :"$voyager_truncated")

      assert %{"__struct__" => "DateTime", "year" => "$voyager_truncated", "month" => 1} =
               run(fn _node -> {:ok, cut} end)
    end

    test "sanitises a struct whose encoder fails on its content" do
      app = %RunningApplication{name: :app, description: <<255>>, version: "1"}

      assert %{
               "__struct__" => "Voyager.Services.NodeInfo.RunningApplication",
               "description" => "<<255>>"
             } = run(fn _node -> {:ok, app} end)
    end
  end

  defp reply(fun) do
    Remote.reply(fun, %Frame{})
  end

  defp run(fun) do
    assert {:reply, %Response{isError: false, content: [%{"text" => json}]}, %Frame{}} =
             reply(fun)

    JSON.decode!(json)
  end

  defp error(fun) do
    assert {:reply, %Response{isError: true, content: [%{"text" => text}]}, %Frame{}} = reply(fun)

    text
  end
end
