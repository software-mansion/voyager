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
  - `queued` is the `:erlang.external_size/1` of the entries the Writer holds unsaved, and
    `ratio` the stored bytes and term bytes seen so far, so `fitting/2` counts the queue too
  """

  alias Voyager.Schemas.TraceSession
  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.Tracer.Entry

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
    :run_started_seq,
    save: false,
    status: :idle,
    traces: 0,
    run_traces_before: 0,
    dropped: 0,
    runs: 0,
    bytes: 0,
    queued: 0,
    ratio: nil,
    refined: false,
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
          dropped: non_neg_integer(),
          runs: non_neg_integer(),
          bytes: non_neg_integer(),
          queued: non_neg_integer(),
          ratio: {non_neg_integer(), pos_integer()} | nil,
          refined: boolean(),
          storage_limit: non_neg_integer(),
          seq: non_neg_integer(),
          started_at: DateTime.t() | nil,
          stopped_at: DateTime.t() | nil,
          run_started_at: DateTime.t() | nil,
          run_started_seq: non_neg_integer() | nil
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
        run_started_seq: session.seq,
        run_traces_before: session.traces,
        runs: session.runs + 1,
        storage_limit: storage_limit
    }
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

  @doc "The session after the Writer took entries of `external` bytes."
  @spec queue(t(), non_neg_integer()) :: t()
  def queue(%__MODULE__{} = session, external),
    do: %{session | queued: session.queued + external}

  @doc """
  The session after the Writer saved `external` bytes of its queue as rows, `bytes` being its new
  total. The rows refine `ratio` once an event has set it, unless the Writer `cut?` traces: their
  bytes are in `external` but not in the rows, so the next events sample the ratio again.
  """
  @spec saved(t(), non_neg_integer(), non_neg_integer(), boolean()) :: t()
  def saved(%__MODULE__{} = session, bytes, external, cut?) do
    saved = %{session | bytes: bytes, queued: max(session.queued - external, 0)}

    case session.ratio do
      {stored, seen} when not cut? ->
        %{saved | ratio: {stored + bytes - session.bytes, seen + external}, refined: true}

      _unset_or_cut ->
        %{saved | refined: false}
    end
  end

  @doc "The session with the higher of `ratio` and one event's stored bytes per term byte."
  @spec sampled(t(), non_neg_integer(), pos_integer()) :: t()
  def sampled(%__MODULE__{ratio: {stored, seen}} = session, sample, size)
      when stored * size >= sample * seen,
      do: session

  def sampled(%__MODULE__{} = session, sample, size), do: %{session | ratio: {sample, size}}

  @doc """
  The session after the Writer cut `own` traces of its last run and `earlier` ones of the runs
  before it, all of which then count as dropped.
  """
  @spec cut(t(), non_neg_integer(), non_neg_integer()) :: t()
  def cut(%__MODULE__{} = session, own, earlier) do
    %{
      session
      | traces: session.traces - own - earlier,
        dropped: session.dropped + own + earlier,
        run_traces_before: session.run_traces_before - earlier
    }
  end

  @doc """
  How many of a batch's events, given their `:erlang.external_size/1` in order, fit in what
  `storage_limit` leaves once the saved bytes and the queue at `ratio` are counted.
  """
  @spec fitting(t(), [non_neg_integer()]) :: non_neg_integer()
  def fitting(%__MODULE__{ratio: {stored, seen}} = session, sizes) do
    room = session.storage_limit - session.bytes - div(session.queued * stored, seen)

    sizes
    |> Enum.scan(&+/2)
    |> Enum.take_while(&(div(&1 * stored, seen) <= room))
    |> length()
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
