defmodule Voyager.Services.Kubectl.PortForward do
  @moduledoc false

  use GenServer

  alias Voyager.Services.Kubectl

  @ready_timeout 15_000

  @spec start(String.t(), [String.t()], pid()) ::
          {:ok, pid(), :inet.port_number()} | {:error, term()}
  def start(kubectl, args, owner) do
    case GenServer.start(__MODULE__, {kubectl, args, owner}, timeout: @ready_timeout * 2) do
      {:ok, pid} -> local_port(pid)
      {:error, _} = error -> error
    end
  end

  @spec stop(pid()) :: :ok
  def stop(pid) do
    GenServer.stop(pid)
  catch
    :exit, _ -> :ok
  end

  defp local_port(pid) do
    {:ok, pid, GenServer.call(pid, :local_port)}
  catch
    :exit, _ -> {:error, :port_forward_closed}
  end

  @impl true
  def init({kubectl, args, owner}) do
    Process.flag(:trap_exit, true)
    Process.monitor(owner)

    port =
      Port.open({:spawn_executable, kubectl}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        {:line, 1024},
        args: args
      ])

    case await_ready(port, "") do
      {:ok, local_port} ->
        {:ok, %{port: port, local_port: local_port}}

      {:error, reason} ->
        close(port)
        {:stop, reason}
    end
  end

  @impl true
  def handle_call(:local_port, _from, state), do: {:reply, state.local_port, state}

  @impl true
  def handle_info({port, {:exit_status, _status}}, %{port: port} = state),
    do: {:stop, :normal, state}

  def handle_info({:DOWN, _ref, :process, _owner, _reason}, state), do: {:stop, :normal, state}
  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{port: port}), do: close(port)

  defp await_ready(port, last_line) do
    receive do
      {^port, {:data, {:eol, "Forwarding from 127.0.0.1:" <> rest}}} ->
        case Integer.parse(rest) do
          {local_port, _} -> {:ok, local_port}
          :error -> {:error, {:kubectl, Kubectl.truncate(rest)}}
        end

      {^port, {:data, {_eol, line}}} ->
        await_ready(port, line)

      {^port, {:exit_status, _status}} ->
        {:error, {:kubectl, Kubectl.truncate(last_line)}}
    after
      @ready_timeout -> {:error, :port_forward_timeout}
    end
  end

  defp close(port) do
    case Port.info(port, :os_pid) do
      {:os_pid, os_pid} ->
        kill(os_pid)
        send(port, {self(), :close})
        :ok

      nil ->
        :ok
    end
  end

  defp kill(os_pid) do
    if kill = System.find_executable("kill") do
      System.cmd(kill, [Integer.to_string(os_pid)], stderr_to_stdout: true)
    end
  end
end
