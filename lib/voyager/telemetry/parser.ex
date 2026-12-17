defmodule Voyager.Telemetry.Parser do
  @moduledoc """
  Parses telemetry event names and whitelists the measurements and metadata
  collected per event, giving a clean, explicit view into captured telemetry.

  Raw socket structs, session data, and user-supplied params are all excluded. Of a stacktrace
  only two frames of local code are kept, without their arguments.
  """

  alias Voyager.Telemetry.Events

  # Connection-failure reasons that carry no sensitive data — safe to export verbatim.
  @safe_reasons ~w(
    not_distributed
    connection_failed
    name_type_mismatch
    bad_cookie
    node_connect_failed
    invalid_name_type
    invalid_epmd_response
    epmd_timeout
    node_not_registered
  )a

  # Tagged reasons whose category is useful but whose payload may embed a host,
  # node name, cookie, raw remote output, or a nested error — keep only the tag.
  @safe_reason_tags ~w(
    invalid_host
    invalid_node_name
    invalid_node_format
    node_not_found
    net_kernel
    net_kernel_stop
    already_started
    connector_crashed
    agent_install_failed
    node_unreachable
    epmd_error
    unknown_host_key
    host_key_mismatch
    host_key_revoked
    known_hosts_unreadable
    known_hosts_unwritable
  )a

  # Option keys are a bounded, non-sensitive set — safe to keep alongside the tag.
  @safe_option_keys ~w(ssh_user ssh_host)a

  # The parser takes the first word of any config line as a keyword, so it can be free text.
  @ssh_config_keywords ~w(
    proxyjump proxycommand match include certificatefile
    stricthostkeychecking userknownhostsfile hostkeyalias
    connecttimeout serveraliveinterval serveralivecountmax
    ciphers macs kexalgorithms hostkeyalgorithms pubkeyacceptedalgorithms
    addressfamily bindaddress preferredauthentications identitiesonly
    identityfile hostname
  )

  @doc "Converts an event atom list into a dotted string, e.g. `[:voyager, :vm, :memory]` → `\"voyager.vm.memory\"`."
  @spec parse_event(Events.event()) :: String.t()
  def parse_event(event) do
    Enum.map_join(event, ".", &Atom.to_string/1)
  end

  @doc """
  Whitelists and normalizes measurements for a known events.
  """
  @spec parse_measurements(Events.event(), map()) :: map()

  def parse_measurements([:phoenix, :live_view, _, :stop], m) do
    %{duration_ms: native_to_ms(m[:duration])}
  end

  def parse_measurements([:phoenix, :live_view, _, :exception], m) do
    %{duration_ms: native_to_ms(m[:duration])}
  end

  def parse_measurements([:voyager, :vm, :memory], m) do
    Map.take(m, [:total, :processes, :atom, :ets, :binary, :code, :system])
  end

  def parse_measurements([:voyager, :node, :connect], _m), do: %{}
  def parse_measurements([:voyager, :node, :connect_failed], _m), do: %{}
  def parse_measurements([:voyager, :node, :disconnect], _m), do: %{}
  def parse_measurements([:voyager, :mcp, :start], _m), do: %{}
  def parse_measurements([:voyager, :mcp, :stop], _m), do: %{}

  def parse_measurements([:voyager, :trace, :stop], m) do
    Map.take(m, [:events, :dropped, :duration_ms])
  end

  def parse_measurements([:voyager, :ssh_config, :import], m) do
    Map.take(m, [:hosts, :unsupported])
  end

  def parse_measurements([:voyager, :demo, event], m)
      when event in [:start, :start_failed, :stop] do
    Map.take(m, [:duration_ms])
  end

  def parse_measurements([:voyager, :demo, :connect], m), do: Map.take(m, [:time_to_connect_ms])

  def parse_measurements([:anubis_mcp, :server, :tool_call, :start], _m), do: %{}

  def parse_measurements([:anubis_mcp, :server, :tool_call, :stop], m) do
    %{duration_ms: native_to_ms(m[:duration])}
  end

  def parse_measurements([:anubis_mcp, :server, :tool_call, :exception], m) do
    %{duration_ms: native_to_ms(m[:duration])}
  end

  def parse_measurements(_event, _m), do: %{}

  @doc """
  Whitelists and normalizes metadata for a known events
  """
  @spec parse_metadata(Events.event(), map()) :: map()

  def parse_metadata([:phoenix, :live_view, _, :stop], %{socket: socket, event: event}) do
    %{view: inspect(socket.view), event: event}
  end

  def parse_metadata([:phoenix, :live_view, _, :stop], %{socket: socket}) do
    %{view: inspect(socket.view)}
  end

  def parse_metadata([:phoenix, :live_view, _, :exception], %{socket: socket} = meta) do
    Map.put(failure(meta), :view, inspect(socket.view))
  end

  def parse_metadata([:voyager, :vm, :memory], _meta), do: %{}

  def parse_metadata([:voyager, :node, :connect], meta) do
    %{connected_via: meta[:connected_via]}
  end

  def parse_metadata([:voyager, :node, :connect_failed], meta) do
    %{connected_via: meta[:connected_via], reason: sanitize_reason(meta[:reason])}
  end

  def parse_metadata([:voyager, :node, :disconnect], meta) do
    %{reason: meta[:reason], nodedown_reason: meta[:nodedown_reason]}
  end

  def parse_metadata([:voyager, :mcp, :start], meta), do: %{reason: meta[:reason]}
  def parse_metadata([:voyager, :mcp, :stop], meta), do: %{reason: meta[:reason]}

  def parse_metadata([:voyager, :trace, :start], meta) do
    Map.take(meta, [:origin, :capture, :scope, :return_trace, :processes])
  end

  def parse_metadata([:voyager, :trace, event], meta) when event in [:start_failed, :stop] do
    %{origin: meta[:origin], reason: reason_tag(meta[:reason])}
  end

  def parse_metadata([:voyager, :demo, event], meta) when event in [:start_failed, :stop] do
    %{reason: reason_tag(meta[:reason])}
  end

  def parse_metadata([:voyager, :ssh_config, :import], meta) do
    %{keywords: meta[:keywords] |> Enum.map(&ssh_config_keyword/1) |> Enum.uniq()}
  end

  def parse_metadata([:anubis_mcp, :server, :tool_call, :start], meta) do
    %{tool: meta[:tool]}
  end

  def parse_metadata([:anubis_mcp, :server, :tool_call, :stop], meta) do
    %{tool: meta[:tool]}
  end

  def parse_metadata([:anubis_mcp, :server, :tool_call, :exception], meta) do
    Map.put(failure(meta), :tool, meta[:tool])
  end

  def parse_metadata(_event, _meta), do: %{}

  defp native_to_ms(nil), do: nil
  defp native_to_ms(native), do: System.convert_time_unit(native, :native, :millisecond)

  # Maps a connection-failure reason to a non-sensitive category string. Anything
  # not explicitly allow-listed collapses to "unknown".
  defp sanitize_reason(reason) when is_atom(reason) and reason in @safe_reasons do
    Atom.to_string(reason)
  end

  defp sanitize_reason({:missing_option, key}) when key in @safe_option_keys do
    "missing_option:#{key}"
  end

  defp sanitize_reason(reason)
       when is_tuple(reason) and tuple_size(reason) > 0 and
              is_atom(elem(reason, 0)) and elem(reason, 0) in @safe_reason_tags do
    reason |> elem(0) |> Atom.to_string()
  end

  defp sanitize_reason(_reason), do: "unknown"

  # Tuple payloads can carry module names or pids.
  defp reason_tag(reason) when is_atom(reason), do: Atom.to_string(reason)

  defp reason_tag(%{__exception__: true, __struct__: module}) when is_atom(module) do
    if Application.get_application(module), do: inspect(module), else: "unknown"
  end

  defp reason_tag(reason) when is_tuple(reason) and is_atom(elem(reason, 0)),
    do: reason |> elem(0) |> Atom.to_string()

  defp reason_tag(_reason), do: "unknown"

  defp failure(meta) do
    frames = local_frames(meta[:stacktrace])

    %{
      kind: meta[:kind],
      reason: reason_tag(meta[:reason]),
      raised_in: format_frame(List.first(frames)),
      called_from: format_frame(Enum.find(frames, &(frame_app(&1) == :voyager)))
    }
  end

  defp local_frames(stacktrace) when is_list(stacktrace),
    do: Enum.filter(stacktrace, &frame_app/1)

  defp local_frames(_stacktrace), do: []

  defp frame_app({module, function, arity, location})
       when is_atom(module) and is_atom(function) and (is_integer(arity) or is_list(arity)) and
              is_list(location),
       do: Application.get_application(module)

  defp frame_app(_frame), do: nil

  defp format_frame(nil), do: nil

  defp format_frame({module, function, arity, location}) do
    arity = if is_list(arity), do: length(arity), else: arity
    mfa = Exception.format_mfa(module, function, arity)

    case List.keyfind(location, :line, 0) do
      {:line, line} when is_integer(line) -> "#{mfa}:#{line}"
      _other -> mfa
    end
  end

  defp ssh_config_keyword(keyword) when keyword in @ssh_config_keywords, do: keyword
  defp ssh_config_keyword(_keyword), do: "other"
end
