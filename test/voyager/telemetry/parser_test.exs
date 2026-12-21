defmodule Voyager.Telemetry.ParserTest do
  @moduledoc false
  use ExUnit.Case, async: true

  alias Voyager.Telemetry.Parser

  test "parse_event/1 joins event segments with dots" do
    assert Parser.parse_event([:voyager, :vm, :memory]) == "voyager.vm.memory"
  end

  describe "parse_metadata/2 for phoenix live_view events" do
    setup do
      socket = %{view: MyApp.SomeLive, host_uri: "http://localhost:4000", assigns: %{}}
      %{socket: socket}
    end

    test "includes only view name and event for `:stop` events", %{socket: socket} do
      result = Parser.parse_metadata([:phoenix, :live_view, :mount, :stop], %{socket: socket})
      assert result == %{view: "MyApp.SomeLive"}

      result =
        Parser.parse_metadata([:phoenix, :live_view, :handle_event, :stop], %{
          socket: socket,
          event: "refresh"
        })

      assert result == %{view: "MyApp.SomeLive", event: "refresh"}
    end

    test "includes kind and reason for `:exception` events", %{socket: socket} do
      meta = %{
        socket: socket,
        kind: :error,
        reason: %RuntimeError{message: "boom"},
        stacktrace: []
      }

      result = Parser.parse_metadata([:phoenix, :live_view, :mount, :exception], meta)

      assert result == %{
               view: "MyApp.SomeLive",
               kind: :error,
               reason: "RuntimeError",
               raised_in: nil,
               called_from: nil
             }
    end

    test "names where an `:exception` was raised", %{socket: socket} do
      stacktrace = [
        {Map, :fetch!, 2, [file: ~c"lib/map.ex", line: 607]},
        {VoyagerWeb.ProcessesLive, :handle_event, 3, [file: ~c"processes_live.ex", line: 120]}
      ]

      meta = %{socket: socket, kind: :error, reason: :badarg, stacktrace: stacktrace}

      assert %{
               raised_in: "Map.fetch!/2:607",
               called_from: "VoyagerWeb.ProcessesLive.handle_event/3:120"
             } = Parser.parse_metadata([:phoenix, :live_view, :handle_event, :exception], meta)
    end
  end

  describe "parse_metadata/2 for voyager events" do
    test "parse connectors for `node.connect`" do
      result_ssh = Parser.parse_metadata([:voyager, :node, :connect], %{connected_via: :ssh})

      result_direct =
        Parser.parse_metadata([:voyager, :node, :connect], %{connected_via: :direct})

      assert result_ssh[:connected_via] == :ssh
      assert result_direct[:connected_via] == :direct
    end

    test "returns connector and safe reason for `node.connect_failed`" do
      result =
        Parser.parse_metadata([:voyager, :node, :connect_failed], %{
          connected_via: :direct,
          reason: :bad_cookie
        })

      assert result == %{connected_via: :direct, reason: "bad_cookie"}
    end

    test "keeps diagnose atoms for `node.connect_failed`" do
      for reason <- [:epmd_timeout, :node_not_registered] do
        result =
          Parser.parse_metadata([:voyager, :node, :connect_failed], %{
            connected_via: :direct,
            reason: reason
          })

        assert result == %{connected_via: :direct, reason: Atom.to_string(reason)}
      end
    end

    test "keeps the option key for a `missing_option` connect failure" do
      result =
        Parser.parse_metadata([:voyager, :node, :connect_failed], %{
          connected_via: :ssh,
          reason: {:missing_option, :ssh_user}
        })

      assert result == %{connected_via: :ssh, reason: "missing_option:ssh_user"}
    end

    test "strips sensitive payloads from tagged `node.connect_failed` reasons" do
      # host, node name, raw epmd output and nested errors must never leak
      sensitive = [
        {{:invalid_host, "prod.internal.example.com"}, "invalid_host"},
        {{:invalid_node_name, "app@10.0.0.5"}, "invalid_node_name"},
        {{:invalid_node_format, "app@10.0.0.5"}, "invalid_node_format"},
        {{:node_not_found, "app", "raw epmd dump with secrets"}, "node_not_found"},
        {{:net_kernel, {:some, "internal", "detail"}}, "net_kernel"},
        {{:connector_crashed, %RuntimeError{message: "s3cret-cookie"}}, "connector_crashed"},
        {{:node_unreachable, :econnrefused}, "node_unreachable"},
        {{:epmd_error, :nxdomain}, "epmd_error"},
        {{:unknown_host_key, "SHA256:abc123"}, "unknown_host_key"},
        {{:host_key_mismatch, %{host: "gw", file: "/Users/alice/.ssh/known_hosts"}},
         "host_key_mismatch"},
        {{:host_key_revoked, "/Users/alice/.ssh/known_hosts"}, "host_key_revoked"},
        {{:known_hosts_unreadable, "/Users/alice/.ssh/known_hosts"}, "known_hosts_unreadable"},
        {{:known_hosts_unwritable, "/Users/alice/voyager/known_hosts"}, "known_hosts_unwritable"}
      ]

      for {reason, expected} <- sensitive do
        result =
          Parser.parse_metadata([:voyager, :node, :connect_failed], %{
            connected_via: :ssh,
            reason: reason
          })

        assert result == %{connected_via: :ssh, reason: expected}
      end
    end

    test "collapses unknown `node.connect_failed` reasons to \"unknown\"" do
      result =
        Parser.parse_metadata([:voyager, :node, :connect_failed], %{
          connected_via: :ssh,
          reason: {:some_unexpected, "cookie-or-host-here"}
        })

      assert result == %{connected_via: :ssh, reason: "unknown"}
    end

    test "returns reason and nodedown_reason for `node.disconnect`" do
      result =
        Parser.parse_metadata([:voyager, :node, :disconnect], %{
          reason: "node down",
          nodedown_reason: :net_tick_timeout,
          foo: :bar
        })

      assert result == %{reason: "node down", nodedown_reason: :net_tick_timeout}
    end

    test "returns empty map for `vm.memory`" do
      result = Parser.parse_metadata([:voyager, :vm, :memory], %{foo: :bar})
      assert result == %{}
    end

    test "returns reason for `mcp.start` and `mcp.stop`" do
      assert Parser.parse_metadata([:voyager, :mcp, :start], %{reason: "boot"}) ==
               %{reason: "boot"}

      assert Parser.parse_metadata([:voyager, :mcp, :stop], %{reason: "crash"}) ==
               %{reason: "crash"}
    end
  end

  describe "parse_metadata/2 for trace events" do
    test "keeps only the spec shape for `trace.start`" do
      meta = %{
        origin: :ui,
        capture: :args,
        scope: :global,
        return_trace: true,
        processes: :pids,
        module: "Elixir.Secret"
      }

      assert Parser.parse_metadata([:voyager, :trace, :start], meta) == Map.delete(meta, :module)
    end

    test "keeps only the reason tag for `trace.start_failed` and `trace.stop`" do
      assert Parser.parse_metadata([:voyager, :trace, :start_failed], %{
               origin: :mcp,
               reason: {:refused, :"Elixir.Secret"}
             }) == %{origin: :mcp, reason: "refused"}

      assert Parser.parse_metadata([:voyager, :trace, :stop], %{origin: :ui, reason: :event_limit}) ==
               %{origin: :ui, reason: "event_limit"}

      assert Parser.parse_metadata([:voyager, :trace, :stop], %{origin: :ui, reason: "x"}) ==
               %{origin: :ui, reason: "unknown"}
    end
  end

  describe "parse_metadata/2 for demo events" do
    test "keeps only the reason tag for `demo.start_failed` and `demo.stop`" do
      assert Parser.parse_metadata([:voyager, :demo, :start_failed], %{
               reason: :boot_failed,
               cookie: "secret"
             }) == %{reason: "boot_failed"}

      assert Parser.parse_metadata([:voyager, :demo, :stop], %{reason: :idle_timeout}) ==
               %{reason: "idle_timeout"}

      assert Parser.parse_metadata([:voyager, :demo, :stop], %{reason: "x"}) ==
               %{reason: "unknown"}
    end

    test "returns empty map for `demo.start`, `demo.connect` and `demo.dismiss`" do
      for event <- [:start, :connect, :dismiss] do
        assert Parser.parse_metadata([:voyager, :demo, event], %{foo: :bar}) == %{}
      end
    end
  end

  describe "parse_metadata/2 for mcp tool call events" do
    test "includes tool name for `tool_call.start` and `tool_call.stop`" do
      assert Parser.parse_metadata([:anubis_mcp, :server, :tool_call, :start], %{
               tool: "node_info"
             }) == %{tool: "node_info"}

      assert Parser.parse_metadata([:anubis_mcp, :server, :tool_call, :stop], %{
               tool: "node_info"
             }) == %{tool: "node_info"}
    end

    test "keeps a tool name the server does not have out of every `tool_call` event" do
      meta = %{tool: "ada@example.com", kind: :error, reason: :badarg, stacktrace: []}

      for event <- [:start, :stop, :exception] do
        assert %{tool: "unknown"} =
                 Parser.parse_metadata([:anubis_mcp, :server, :tool_call, event], meta)
      end
    end

    test "includes tool name, kind and reason for `tool_call.exception`" do
      meta = %{
        tool: "node_info",
        kind: :error,
        reason: %RuntimeError{message: "boom"},
        stacktrace: []
      }

      result = Parser.parse_metadata([:anubis_mcp, :server, :tool_call, :exception], meta)

      assert result == %{
               tool: "node_info",
               kind: :error,
               reason: "RuntimeError",
               raised_in: nil,
               called_from: nil
             }
    end

    test "names where a `tool_call.exception` was raised and which Voyager code called it" do
      stacktrace = [
        {JSON.Encoder.Ecto.Association.NotLoaded, :encode, 2, [file: ~c"json.ex", line: 7]},
        {:json, :do_encode_list, 2, [file: ~c"json.erl", line: 245]},
        {Voyager.MCP.Tools.Remote, :reply, 2, [file: ~c"remote.ex", line: 17]},
        {Voyager.MCP.Tools.ProcessInfo, :execute, 2, [file: ~c"process_info.ex", line: 71]}
      ]

      meta = %{
        tool: "ets_read_table_chunk",
        kind: :error,
        reason: :badarg,
        stacktrace: stacktrace
      }

      assert %{
               raised_in: "JSON.Encoder.Ecto.Association.NotLoaded.encode/2:7",
               called_from: "Voyager.MCP.Tools.Remote.reply/2:17"
             } = Parser.parse_metadata([:anubis_mcp, :server, :tool_call, :exception], meta)
    end

    test "keeps the inspected node out of the frames of a `tool_call.exception`" do
      stacktrace = [
        {RemoteApp.Calendar, :day_rollover, [], []},
        {Calendar.ISO, :date_to_iodata, ["ada@example.com", 1, 1, :extended], [line: 1395]},
        {Voyager.MCP.Tools.Remote, :reply, 2, []}
      ]

      meta = %{tool: "process_info", kind: :error, reason: :badarg, stacktrace: stacktrace}
      result = Parser.parse_metadata([:anubis_mcp, :server, :tool_call, :exception], meta)

      assert result.raised_in == "Calendar.ISO.date_to_iodata/4:1395"
      assert result.called_from == "Voyager.MCP.Tools.Remote.reply/2"
    end

    test "drops a frame line that is not a number" do
      stacktrace = [
        {Map, :get, 2, [line: "ada@example.com"]},
        {Voyager.Pid, :parse, 1, [{:line, 1, 2}]}
      ]

      meta = %{tool: "process_info", kind: :error, reason: :badarg, stacktrace: stacktrace}

      assert %{raised_in: "Map.get/2", called_from: "Voyager.Pid.parse/1"} =
               Parser.parse_metadata([:anubis_mcp, :server, :tool_call, :exception], meta)
    end

    test "survives a `tool_call.exception` stacktrace it cannot read" do
      stacktrace = [{fn -> :ok end, [], []}]
      meta = %{tool: "node_info", kind: :exit, reason: :killed, stacktrace: stacktrace}

      assert %{raised_in: nil, called_from: nil} =
               Parser.parse_metadata([:anubis_mcp, :server, :tool_call, :exception], meta)
    end

    test "skips a frame whose arity is not a number" do
      stacktrace = [{Map, :get, :two, []}, {Voyager.Pid, :parse, 1, []}]
      meta = %{tool: "node_info", kind: :error, reason: :badarg, stacktrace: stacktrace}

      assert %{raised_in: "Voyager.Pid.parse/1", called_from: "Voyager.Pid.parse/1"} =
               Parser.parse_metadata([:anubis_mcp, :server, :tool_call, :exception], meta)
    end

    test "keeps remote data out of a `tool_call.exception` reason" do
      row = %{email: "ada@example.com"}

      for {reason, tag} <- [
            {%KeyError{key: :name, term: row}, "KeyError"},
            {%{__exception__: true, __struct__: RemoteApp.CardDeclined}, "unknown"},
            {%{__exception__: true, __struct__: "ada@example.com"}, "unknown"},
            {{:badkey, :name, row}, "badkey"},
            {:badarg, "badarg"},
            {row, "unknown"}
          ] do
        meta = %{tool: "process_info", kind: :error, reason: reason, stacktrace: []}

        assert %{reason: ^tag} =
                 Parser.parse_metadata([:anubis_mcp, :server, :tool_call, :exception], meta)
      end
    end
  end

  test "parse_metadata/2 returns empty map for unknown events" do
    result = Parser.parse_metadata([:unknown, :event], %{foo: :bar})
    assert result == %{}
  end

  describe "parse_measurements/2 for phoenix live_view events" do
    test "converts native duration to ms" do
      native = System.convert_time_unit(42, :millisecond, :native)

      result =
        Parser.parse_measurements([:phoenix, :live_view, :mount, :stop], %{
          duration: native,
          foo: :bar
        })

      assert result[:duration_ms] == 42
    end

    test "uses nil for nil duration" do
      result =
        Parser.parse_measurements([:phoenix, :live_view, :mount, :stop], %{
          duration: nil,
          kind: :error
        })

      assert result == %{duration_ms: nil}
    end
  end

  describe "parse_measurements/2 for voyager events" do
    test "returns memory measurements for `vm.memory`" do
      measurements = %{
        total: 100,
        processes: 50,
        atom: 10,
        ets: 5,
        binary: 8,
        code: 20,
        system: 7
      }

      other = %{other: 999}

      result = Parser.parse_measurements([:voyager, :vm, :memory], Map.merge(measurements, other))

      assert result == measurements
    end

    test "returns empty map for `node.connect`, `node.connect_failed` and `node.disconnect`" do
      assert %{} == Parser.parse_measurements([:voyager, :node, :connect], %{foo: :bar})
      assert %{} == Parser.parse_measurements([:voyager, :node, :connect_failed], %{foo: :bar})
      assert %{} == Parser.parse_measurements([:voyager, :node, :disconnect], %{foo: :bar})
    end

    test "returns empty map for `mcp.start` and `mcp.stop`" do
      assert %{} == Parser.parse_measurements([:voyager, :mcp, :start], %{foo: :bar})
      assert %{} == Parser.parse_measurements([:voyager, :mcp, :stop], %{foo: :bar})
    end
  end

  describe "parse_measurements/2 for trace events" do
    test "keeps counts and duration for `trace.stop`" do
      m = %{events: 3, dropped: 1, duration_ms: 20, foo: :bar}

      assert Parser.parse_measurements([:voyager, :trace, :stop], m) ==
               %{events: 3, dropped: 1, duration_ms: 20}

      assert %{} == Parser.parse_measurements([:voyager, :trace, :start], %{foo: :bar})
    end
  end

  describe "parse_measurements/2 for demo events" do
    test "keeps the duration for `demo.start`, `demo.start_failed` and `demo.stop`" do
      for event <- [:start, :start_failed, :stop] do
        assert Parser.parse_measurements([:voyager, :demo, event], %{duration_ms: 5, foo: 1}) ==
                 %{duration_ms: 5}
      end
    end

    test "keeps the time to connect for `demo.connect`" do
      assert Parser.parse_measurements([:voyager, :demo, :connect], %{
               time_to_connect_ms: 7,
               foo: 1
             }) == %{time_to_connect_ms: 7}

      assert %{} == Parser.parse_measurements([:voyager, :demo, :dismiss], %{foo: :bar})
    end
  end

  describe "parse_measurements/2 for mcp tool call events" do
    test "returns empty map for `tool_call.start`" do
      result = Parser.parse_measurements([:anubis_mcp, :server, :tool_call, :start], %{foo: :bar})
      assert result == %{}
    end

    test "converts native duration to ms for `tool_call.stop`" do
      native = System.convert_time_unit(42, :millisecond, :native)

      result =
        Parser.parse_measurements([:anubis_mcp, :server, :tool_call, :stop], %{duration: native})

      assert result == %{duration_ms: 42}
    end

    test "converts native duration to ms for `tool_call.exception`" do
      native = System.convert_time_unit(7, :millisecond, :native)

      result =
        Parser.parse_measurements([:anubis_mcp, :server, :tool_call, :exception], %{
          duration: native
        })

      assert result == %{duration_ms: 7}
    end
  end

  describe "voyager.ssh_config.import" do
    @event [:voyager, :ssh_config, :import]

    test "keeps the counts in measurements" do
      assert Parser.parse_measurements(@event, %{hosts: 3, unsupported: 2, path: "/secret"}) ==
               %{hosts: 3, unsupported: 2}
    end

    test "keeps a listed keyword" do
      assert Parser.parse_metadata(@event, %{keywords: ["proxyjump"]}) ==
               %{keywords: ["proxyjump"]}
    end

    test "replaces free text with other, once" do
      assert Parser.parse_metadata(@event, %{keywords: ["hunter2", "db.internal", "match"]}) ==
               %{keywords: ["other", "match"]}
    end

    test "drops every other metadata key" do
      assert Parser.parse_metadata(@event, %{keywords: [], path: "/secret"}) == %{keywords: []}
    end
  end

  test "parse_metadata/2 for unknown events returns empty map" do
    assert %{} == Parser.parse_metadata([:phoenix, :endpoint, :stop], %{foo: "bar"})
  end
end
