defmodule Voyager.MCP.Tools.HiddenProcesses do
  @moduledoc false

  alias Voyager.Erpc
  alias Voyager.Services.Ets.TableId

  # `auth` keeps the node's cookie in its state and other nodes' cookies in an ETS table it owns.
  @names [:auth]
  @refusal "Hidden from MCP: it holds the node's cookies"

  @spec pids(node()) :: {:ok, [pid()]} | {:error, Erpc.erpc_error()}
  def pids(node) do
    with {:ok, found} <- Erpc.safe_call(node, :lists, :map, [&:erlang.whereis/1, @names]) do
      {:ok, Enum.filter(found, &is_pid/1)}
    end
  end

  @spec check_pid(node(), pid()) :: :ok | {:error, String.t() | Erpc.erpc_error()}
  def check_pid(node, pid) do
    with {:ok, hidden} <- pids(node) do
      if pid in hidden, do: {:error, @refusal}, else: :ok
    end
  end

  @doc "Refuses a table owned by a hidden process. A table that does not exist passes."
  @spec check_table(node(), TableId.t()) :: :ok | {:error, String.t() | Erpc.erpc_error()}
  def check_table(node, table) do
    case Erpc.safe_call(node, :ets, :info, [table, :owner]) do
      {:ok, owner} when is_pid(owner) -> check_pid(node, owner)
      {:ok, :undefined} -> :ok
      {:error, _} = err -> err
    end
  end
end
