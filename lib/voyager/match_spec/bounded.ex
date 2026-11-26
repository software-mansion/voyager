defmodule Voyager.MatchSpec.Bounded do
  @moduledoc false

  use GenServer

  @atom_headroom 10_000
  @max_heap_megabytes 8
  @timeout 2_000

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Runs `parse` in a process capped at 8 MiB and 2 seconds, one call at a time on the node, so
  the caps and the atom headroom hold for the node. A caller waits for the calls queued before it.
  """
  @spec run((-> result)) :: result | {:error, :atom_table_full | :limit_exceeded}
        when result: term()
  def run(parse), do: GenServer.call(__MODULE__, {:run, parse}, :infinity)

  @spec max_heap_megabytes() :: pos_integer()
  def max_heap_megabytes, do: @max_heap_megabytes

  @spec timeout() :: pos_integer()
  def timeout, do: @timeout

  @impl true
  def init(nil), do: {:ok, nil}

  # ponytail: one parse per node; a semaphore with N × per-parse headroom if queueing hurts
  @impl true
  def handle_call({:run, parse}, {caller, _tag}, nil) do
    cond do
      not Process.alive?(caller) -> {:noreply, nil}
      atom_headroom?() -> {:reply, bounded(parse), nil}
      true -> {:reply, {:error, :atom_table_full}, nil}
    end
  end

  defp bounded(parse) do
    max_heap = %{
      size: div(@max_heap_megabytes * 1_048_576, :erlang.system_info(:wordsize)),
      kill: true,
      error_logger: false,
      # Binaries over 64 bytes live off-heap, so the size would not count them otherwise.
      include_shared_binaries: true
    }

    {pid, ref} =
      :erlang.spawn_opt(fn -> exit({:shutdown, parse.()}) end, [:monitor, max_heap_size: max_heap])

    receive do
      {:DOWN, ^ref, :process, ^pid, {:shutdown, result}} -> result
      {:DOWN, ^ref, :process, ^pid, _killed} -> {:error, :limit_exceeded}
    after
      @timeout ->
        # `exit/2` returns before the heap is freed, and the next parse must not overlap it.
        Process.exit(pid, :kill)
        receive do: ({:DOWN, ^ref, :process, ^pid, _reason} -> {:error, :limit_exceeded})
    end
  end

  # Parsing interns every atom the input names, and a full atom table aborts the VM.
  defp atom_headroom? do
    :erlang.system_info(:atom_limit) - :erlang.system_info(:atom_count) > @atom_headroom
  end
end
