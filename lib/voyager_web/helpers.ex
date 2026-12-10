defmodule VoyagerWeb.Helpers do
  @moduledoc false

  use VoyagerWeb, :verified_routes

  alias Voyager.NodeSession.Session

  @spec ok(term()) :: {:ok, term()}
  def ok(state), do: {:ok, state}

  @spec noreply(term()) :: {:noreply, term()}
  def noreply(state), do: {:noreply, state}

  @spec cont(term()) :: {:cont, term()}
  def cont(state), do: {:cont, state}

  @spec halt(term()) :: {:halt, term()}
  def halt(state), do: {:halt, state}

  @doc """
  UI connect mode for a session, connector name, or UI atom.

  `:ssh` stays `:ssh`. Everything else (`:direct`, `:distribution`, `nil`,
  or an unrecognised name) is `:direct`.
  """
  @spec connect_mode(Session.t() | atom() | nil) :: :direct | :ssh
  def connect_mode(%Session{connector: connector}), do: connect_mode(connector.name())
  def connect_mode(:ssh), do: :ssh
  def connect_mode(_other), do: :direct

  @doc """
  Connect page path for a session, UI mode (`:direct` | `:ssh`), or connector name.

  SSH (`:ssh`) is `/?mode=ssh`. Everything else is `/`.
  """
  @spec connect_path(Session.t() | atom() | nil) :: String.t()
  def connect_path(mode_source) do
    case connect_mode(mode_source) do
      :ssh -> ~p"/?#{[mode: "ssh"]}"
      :direct -> ~p"/"
    end
  end

  @doc "Settings page path that focuses the MCP server switch."
  @spec mcp_settings_path() :: String.t()
  def mcp_settings_path, do: ~p"/settings?focus=mcp_enabled#mcp-server"

  @doc """
  Shows a flash message from a `Phoenix.LiveComponent`.

  `put_flash/3` only propagates to the client from a component when paired
  with `push_navigate/2` or `push_patch/2`. This sends the flash to the
  parent LiveView instead, where `VoyagerWeb.Hooks.FlashHook` picks it up
  (mounted by default for LiveViews that `use VoyagerWeb, :live_view`).
  """
  @spec push_flash(Phoenix.LiveView.Socket.t(), atom(), String.t()) ::
          Phoenix.LiveView.Socket.t()
  def push_flash(socket, kind, msg) do
    send(self(), {:push_flash, kind, msg})
    socket
  end
end
