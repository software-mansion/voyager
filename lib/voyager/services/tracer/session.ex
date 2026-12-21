defmodule Voyager.Services.Tracer.Session do
  @moduledoc """
  The `Voyager.Services.Tracer` session: a node and config, plus the state of its runs.

  - `id` is the `Voyager.Schemas.TraceSession` row's when saved; unsaved ids are negative,
    so the two never collide
  - `seq` numbers the next log entry
  - `started_at` is the first run's start and `stopped_at` the last run's end
  - `run_started_at` is the last run's start, `run_started_seq` its `:started` entry's seq and
    `run_traces_before` the traces of the runs before it
  - `bytes` estimates the saved rows' size, and a run stops once it passes `storage_limit`
  - `queued` is the term size of the traces the Writer holds unsaved, and `ratio` the stored
    bytes and term bytes of those it saved, `nil` before the first, so `fitting/3` counts the
    queue as stored bytes too
  - `sample` is a batch event's stored and term bytes with the `queued` it was taken at, which
    `fitting/3` reuses until a save, a new run or the traces queued since price at 1/32 of
    `storage_limit`
  """

  alias Voyager.Schemas.TraceSession
  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.Tracer.Entry

  # A save is charged whole SQLite pages, which outweigh its rows until about 64 of them are stored.
  @min_ratio_bytes 64 * 4_096

  @enforce_keys [:id, :origin, :created_at]
  defstruct [
    :id,
    :origin,
    :created_at,
    :node,
    :config,
    :tracer,
    :stop_reason,
    :started_at,
    :stopped_at,
    :run_started_at,
    save: false,
    status: :idle,
    traces: 0,
    run_traces_before: 0,
    run_started_seq: 0,
    dropped: 0,
    runs: 0,
    bytes: 0,
    queued: 0,
    ratio: nil,
    sample: nil,
    storage_limit: 0,
    seq: 0
  ]

  @type t :: %__MODULE__{
          id: integer(),
          origin: Tracer.origin(),
          save: boolean(),
          created_at: DateTime.t(),
          node: node() | nil,
          config: Config.t() | nil,
          tracer: pid() | nil,
          status: :idle | :running | :stopped,
          stop_reason: Tracer.stop_reason() | nil,
          traces: non_neg_integer(),
          run_traces_before: non_neg_integer(),
          run_started_seq: non_neg_integer(),
          dropped: non_neg_integer(),
          runs: non_neg_integer(),
          bytes: non_neg_integer(),
          queued: non_neg_integer(),
          ratio: {non_neg_integer(), pos_integer()} | nil,
          sample: {{non_neg_integer(), pos_integer()}, non_neg_integer()} | nil,
          storage_limit: non_neg_integer(),
          seq: non_neg_integer(),
          started_at: DateTime.t() | nil,
          stopped_at: DateTime.t() | nil,
          run_started_at: DateTime.t() | nil
        }

  @spec running(t(), pid(), non_neg_integer()) :: t()
  def running(%__MODULE__{} = session, tracer, storage_limit) do
    %{
      session
      | tracer: tracer,
        status: :running,
        stop_reason: nil,
        started_at: session.started_at || DateTime.utc_now(),
        stopped_at: nil,
        run_started_at: DateTime.utc_now(),
        run_traces_before: session.traces,
        run_started_seq: session.seq,
        runs: session.runs + 1,
        storage_limit: storage_limit,
        sample: nil
    }
  end

  @doc """
  How many of a batch's events, given their `:erlang.external_size/1` in order, fit what
  `storage_limit` leaves once the saved bytes and the queue are counted, at the higher of `ratio`,
  once enough stored bytes stand behind it, and `sample`, returned with the session. `sampler` returns a batch event's stored and term
  bytes, and is called only when `sample` is stale.
  """
  @spec fitting(t(), [non_neg_integer()], (-> {non_neg_integer(), pos_integer()})) ::
          {non_neg_integer(), t()}
  def fitting(%__MODULE__{} = session, sizes, sampler) do
    session =
      if stale_sample?(session),
        do: %{session | sample: {sampler.(), session.queued}},
        else: session

    {sample, _queued} = session.sample
    trusted? = match?({stored, _seen} when stored >= @min_ratio_bytes, session.ratio)
    ratio = if trusted?, do: session.ratio, else: sample
    {stored, seen} = Enum.max_by([ratio, sample], fn {stored, seen} -> stored / seen end)
    room = session.storage_limit - session.bytes - div(session.queued * stored, seen)

    fitting =
      sizes
      |> Enum.scan(&+/2)
      |> Enum.take_while(&(div(&1 * stored, seen) <= room))
      |> length()

    {fitting, session}
  end

  defp stale_sample?(%{sample: {{stored, seen}, queued}} = session),
    do: (session.queued - queued) * stored >= seen * div(session.storage_limit, 32)

  defp stale_sample?(_session), do: true

  @doc """
  The session after the Writer saved traces of `size` term bytes from its queue, `bytes` being its
  new total, and cut `cut` of them, which count as dropped. A save of control entries only, one
  that cut traces, or one sent before a reload emptied the queue, leaves the ratio as it was.
  """
  @spec saved(t(), non_neg_integer(), non_neg_integer(), non_neg_integer()) :: t()
  def saved(%__MODULE__{} = session, bytes, size, cut) do
    {stored, seen} = session.ratio || {0, 0}
    refine? = size > 0 and size <= session.queued and cut == 0
    ratio = if refine?, do: {stored + bytes - session.bytes, seen + size}, else: session.ratio

    session = %{session | bytes: bytes, queued: max(session.queued - size, 0), ratio: ratio}
    %{session | sample: nil, traces: session.traces - cut, dropped: session.dropped + cut}
  end

  @doc """
  Whether `storage_limit` leaves no more room than the session's average saved trace, as a run
  stops before its saves pass the limit.
  """
  @spec full?(t(), non_neg_integer()) :: boolean()
  def full?(%__MODULE__{bytes: bytes, traces: traces}, storage_limit) do
    room = storage_limit - bytes
    room <= 0 or (traces > 0 and room <= div(bytes, traces))
  end

  @spec stopped(t(), Tracer.stop_reason(), non_neg_integer()) :: t()
  def stopped(%__MODULE__{} = session, reason, dropped) do
    %{
      session
      | status: :stopped,
        stop_reason: reason,
        dropped: dropped,
        stopped_at: DateTime.utc_now()
    }
  end

  @doc """
  The session saved as `row`, from its newest-first control entries and the count of traces
  saved before its last run.
  """
  @spec from_row(
          TraceSession.t(),
          [Entry.t()],
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer()
        ) :: t()
  def from_row(row, controls, run_traces_before, seq, storage_limit) do
    configured = Enum.find(controls, &(&1.kind == :configured)) || %{node: nil, config: nil}
    started = Enum.find(controls, &(&1.kind == :started))

    %__MODULE__{
      id: row.id,
      origin: row.origin,
      save: true,
      created_at: DateTime.from_naive!(row.inserted_at, "Etc/UTC"),
      node: configured.node,
      config: configured.config,
      status: row.status,
      stop_reason: row.stop_reason,
      traces: row.traces,
      run_traces_before: run_traces_before,
      dropped: row.dropped,
      runs: Enum.count(controls, &(&1.kind == :started)),
      bytes: row.bytes,
      storage_limit: storage_limit,
      seq: seq,
      started_at: row.started_at,
      stopped_at: row.stopped_at,
      run_started_at: started && DateTime.from_unix!(started.at, :microsecond)
    }
  end
end
