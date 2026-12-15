defmodule Voyager.Application do
  @moduledoc false

  use Application

  alias Voyager.Services.DataFile

  @shell_topic "messages"

  @spec shell_topic() :: String.t()
  def shell_topic, do: @shell_topic

  @impl true
  def start(_type, _args) do
    store_active_epmd_module()
    # Elixirkit installation here: https://hexdocs.pm/elixirkit/tauri.html#phoenix-tauri
    elixirkit_pubsub = System.get_env("ELIXIRKIT_PUBSUB")

    data_file_check =
      DataFile.set_aside_if_damaged(Application.fetch_env!(:voyager, Voyager.Repo)[:database])

    children = [
      Voyager.Repo,
      {Ecto.Migrator,
       repos: Application.fetch_env!(:voyager, :ecto_repos), skip: skip_migrations?()},
      Voyager.Telemetry,
      {Phoenix.PubSub, name: Voyager.PubSub},
      {Task.Supervisor, name: Voyager.TaskSupervisor},
      Voyager.MatchSpec.Bounded,
      Voyager.ProxyEpmd.TunnelRegistry,
      Voyager.NodeSession,
      Voyager.Services.DemoNode,
      Voyager.Services.Tracer.Supervisor,
      Voyager.Services.ModuleCatalog,
      {ElixirKit.PubSub, connect: elixirkit_pubsub || :ignore, on_exit: fn -> System.stop() end},
      {Voyager.Services.RateLimiter,
       config: Application.get_env(:voyager, :rate_limiter_config, %{})},
      {Voyager.Services.AppUpdater, native?: elixirkit_pubsub != nil},
      VoyagerWeb.Endpoint,
      Voyager.Services.UsedRequestStates,
      Voyager.MCP,
      Voyager.Services.McpAgents,
      {Voyager.Services.TrayStatus, native?: elixirkit_pubsub != nil},
      {Task, fn -> if elixirkit_pubsub, do: notify_shell(data_file_check) end}
    ]

    opts = [strategy: :one_for_one, name: Voyager.Supervisor]

    case data_file_check do
      {:error, _reason} = error -> error
      _checked -> Supervisor.start_link(children, opts)
    end
  end

  @impl true
  def config_change(changed, _new, removed) do
    VoyagerWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp notify_shell(data_file_check) do
    ElixirKit.PubSub.broadcast(@shell_topic, "ready")

    with {:set_aside, copy} <- data_file_check,
         do: ElixirKit.PubSub.broadcast(@shell_topic, "data_file_damaged:" <> copy)
  end

  defp skip_migrations?, do: System.get_env("RELEASE_NAME") == nil

  defp store_active_epmd_module do
    epmd_mod =
      case :init.get_argument(:epmd_module) do
        {:ok, [[mod_name] | _]} ->
          mod_name |> List.to_string() |> String.to_atom()

        _ ->
          :erl_epmd
      end

    :persistent_term.put(:voyager_epmd_module, epmd_mod)
  end
end
