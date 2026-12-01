defmodule TracingDemo.Signal do
  def pulse(rate), do: {:ok, rate}
end

defmodule TracingDemo do
  @tau 2 * :math.pi()

  def start do
    emitter = spawn(fn -> emit(now(), 0.0) end)
    true = Process.register(emitter, TracingDemo.Emitter)
    :ok
  end

  defp emit(last, owed) do
    Process.sleep(50)
    t = now()
    rate = rate(t)
    owed = owed + rate * (t - last)
    calls = trunc(owed)
    for _ <- 1..calls//1, do: TracingDemo.Signal.pulse(Float.round(rate, 1))
    emit(t, owed - calls)
  end

  defp now, do: System.monotonic_time(:millisecond) / 1_000

  defp rate(t) do
    drive =
      1.6 * :math.sin(@tau * t / 29) +
        1.1 * :math.sin(@tau * t / 17.9) +
        0.7 * :math.sin(@tau * t / 6.3 + 2.5 * :math.sin(@tau * t / 47))

    stairs = floor(5 * frac(t / 37)) / 4
    level = 0.7 * fold(drive) + 0.3 * stairs

    if frac(t / 53) > 0.9, do: 0.0, else: 3 + 42 * level * level
  end

  defp fold(x), do: abs(frac(x / 2) * 2 - 1)
  defp frac(x), do: x - floor(x)
end
