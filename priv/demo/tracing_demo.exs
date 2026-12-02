defmodule TracingDemo.Signal do
  def pulse(rate), do: Float.round(rate + :rand.normal(), 1)
  def pulse(rate, gain), do: Float.round(rate * gain, 1)
  def pulse(rate, gain, offset), do: Float.round(rate * gain + offset, 1)

  def parse(reading) do
    {value, ""} = Float.parse(reading)
    value
  end

  def smooth(samples), do: Enum.sum(samples) / length(samples)

  def smooth([first | rest], alpha),
    do: Enum.reduce(rest, first, fn x, acc -> alpha * x + (1 - alpha) * acc end)

  def spectrum(samples) do
    n = length(samples)
    indexed = Enum.with_index(samples)

    1..div(n, 2)
    |> Enum.map(fn k -> {k, TracingDemo.magnitude(indexed, k, n)} end)
    |> Enum.max_by(&elem(&1, 1))
  end

  def calibrate(rate) do
    Process.sleep(150 + :rand.uniform(200))
    if :rand.uniform(3) == 1, do: raise(ArithmeticError, "sensor drift at #{rate}")
    :math.sqrt(rate)
  end
end

defmodule TracingDemo do
  @tau 2 * :math.pi()

  # Outside Signal: a local-scope trace of Signal would get n² calls per spectrum/1 from it.
  def magnitude(indexed, k, n) do
    {re, im} =
      Enum.reduce(indexed, {0.0, 0.0}, fn {x, i}, {re, im} ->
        angle = @tau * k * i / n
        {re + x * :math.cos(angle), im - x * :math.sin(angle)}
      end)

    Float.round(:math.sqrt(re * re + im * im) / n, 3)
  end

  def start do
    {:ok, _pid} = GenServer.start(TracingDemo.Emitter, nil, name: TracingDemo.Emitter)
    {:ok, _pid} = GenServer.start(TracingDemo.Analyzer, nil, name: TracingDemo.Analyzer)
    :ok
  end

  def now, do: System.monotonic_time(:millisecond) / 1_000

  def rate(t) do
    drive =
      1.6 * :math.sin(@tau * t / 29) +
        1.1 * :math.sin(@tau * t / 17.9) +
        0.7 * :math.sin(@tau * t / 6.3 + 2.5 * :math.sin(@tau * t / 47))

    stairs = floor(5 * frac(t / 37)) / 4
    level = 0.7 * fold(drive) + 0.3 * stairs

    if frac(t / 53) > 0.9, do: 0.0, else: 0.2 + 2.8 * level * level
  end

  defp fold(x), do: abs(frac(x / 2) * 2 - 1)
  defp frac(x), do: x - floor(x)
end

defmodule TracingDemo.Emitter do
  use GenServer

  alias TracingDemo.Signal

  @max_owed 3.0

  @impl true
  def init(nil), do: {:ok, schedule({TracingDemo.now(), 0.0})}

  @impl true
  def handle_info(:tick, {last, owed}) do
    t = TracingDemo.now()
    rate = TracingDemo.rate(t)
    owed = min(owed + rate * (t - last), @max_owed)
    calls = trunc(owed)
    for _ <- 1..calls//1, do: Signal.pulse(Float.round(rate, 1))
    if calls > 0, do: scaled_pulse(rate)
    {:noreply, schedule({t, owed - calls})}
  end

  defp schedule(state) do
    Process.send_after(self(), :tick, 50)
    state
  end

  defp scaled_pulse(rate) do
    case :rand.uniform(6) do
      1 -> Signal.pulse(rate, :rand.uniform())
      2 -> Signal.pulse(rate, :rand.uniform(), :rand.normal())
      _ -> :skip
    end
  end
end

defmodule TracingDemo.Analyzer do
  use GenServer

  alias TracingDemo.Signal

  @impl true
  def init(nil), do: {:ok, schedule(nil)}

  @impl true
  def handle_info(:tick, state) do
    try do
      level = Signal.parse(reading(TracingDemo.rate(TracingDemo.now())))
      window = for _ <- 1..Enum.random(32..512), do: level + :rand.normal()

      if :rand.uniform(2) == 1,
        do: Signal.smooth(window),
        else: Signal.smooth(window, :rand.uniform())

      Signal.spectrum(window)
      Signal.calibrate(level)
    rescue
      _error in [ArithmeticError, MatchError] -> :failed
    end

    {:noreply, schedule(state)}
  end

  defp schedule(state) do
    Process.send_after(self(), :tick, 2_000 + :rand.uniform(1_000))
    state
  end

  defp reading(rate), do: if(:rand.uniform(4) == 1, do: "ERR", else: Float.to_string(rate))
end
