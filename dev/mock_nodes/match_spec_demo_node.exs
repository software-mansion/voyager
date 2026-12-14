# Seeds a node whose client calls a GenServer every 500 ms with an order struct, an event tuple
# or a keyword list, to trace MatchSpecDemo.Server.handle_call/3 or handle/1 against match specs.
#
# Run:
#   dev/mock_nodes/match_spec.sh
#
# Then in Voyager connect to match_spec@127.0.0.1 with cookie "demo".

defmodule MatchSpecDemo.Order do
  defstruct [:id, :customer, :items, :total, :tags]
end

defmodule MatchSpecDemo.Server do
  use GenServer

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def handle(request), do: GenServer.call(__MODULE__, request)

  @impl true
  def init(nil), do: {:ok, %{seen: 0}}

  @impl true
  def handle_call(request, _from, state),
    do: {:reply, {:ok, elem(request, 0)}, %{state | seen: state.seen + 1}}
end

defmodule MatchSpecDemo.Client do
  use GenServer

  alias MatchSpecDemo.Order

  @interval_ms 500

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    send(self(), :tick)
    {:ok, 0}
  end

  @impl true
  def handle_info(:tick, n) do
    MatchSpecDemo.Server.handle(request(rem(n, 3), n))
    Process.send_after(self(), :tick, @interval_ms)
    {:noreply, n + 1}
  end

  defp request(0, n) do
    items =
      for i <- 1..Enum.random(1..4),
          do: %{sku: "SKU-#{i}", qty: Enum.random(1..5), price: Enum.random(100..9_999) / 100}

    {:order,
     %Order{
       id: n,
       customer: %{
         name: Enum.random(["alice", "bob", "zażółć"]),
         tier: Enum.random([:gold, :silver, :bronze])
       },
       items: items,
       total: Float.round(Enum.sum(for i <- items, do: i.qty * i.price), 2),
       tags: Enum.take_random([:express, :gift, :b2b, :fragile], Enum.random(0..2))
     }}
  end

  defp request(1, n) do
    {:event, Enum.random([:click, :login, :error]), self(), make_ref(),
     {Enum.random(200..599), "req-#{n}", <<n::32, Enum.random(0..255)>>}}
  end

  defp request(2, n) do
    {:batch,
     [
       user: Enum.random(["alice", "bob"]),
       count: n,
       ratio: :rand.uniform(),
       meta: %{"ip" => {127, 0, 0, Enum.random(1..9)}, "path" => ~c"/api/v#{rem(n, 3)}"}
     ]}
  end
end

{:ok, sup} =
  Supervisor.start_link([MatchSpecDemo.Server, MatchSpecDemo.Client],
    strategy: :one_for_one,
    name: MatchSpecDemo.Supervisor
  )

# Unlinked so the demo outlives an IEx evaluator restart.
Process.unlink(sup)

IO.puts("""
node ready: #{node()}  (cookie: demo)

example specs for MatchSpecDemo.Server.handle/1:
  fn [{:order, %{total: t, customer: %{tier: :gold}}}] when t > 50 -> true end
  fn [{:event, :error, _pid, _ref, {status, _, _}}] when status >= 500 -> return_trace() end
  fn [{:batch, [{:user, "alice"} | _]}] -> message(caller()) end
""")
