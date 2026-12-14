defmodule Voyager.Services.Tracer.MemoryLog do
  @moduledoc """
  The active session's log, kept in memory with only its newest traces, summaries of all of
  them and of its last run, and per-second trace counts of the last minute.
  """

  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.CallPairing
  alias Voyager.Services.Tracer.Entry
  alias Voyager.Services.Tracer.Overview
  alias Voyager.Services.Tracer.Summary

  @kept_traces 500

  # `controls` keeps every configured/started/stopped entry, `traces` the newest
  # trace and dropped entries; both newest first.
  defstruct controls: [], traces: [], summary: %Summary{}, last_run_summary: %Summary{}, live: %{}

  @type t :: %__MODULE__{
          controls: [Entry.t()],
          traces: [Entry.t()],
          summary: Summary.t() | nil,
          last_run_summary: Summary.t() | nil,
          live: Overview.live_counts()
        }

  @spec kept_traces() :: pos_integer()
  def kept_traces, do: @kept_traces

  @doc "Numbers `entries` from `seq` and keeps them. Returns the numbered entries."
  @spec append(t(), [Entry.unnumbered()], non_neg_integer()) :: {[Entry.t()], t()}
  def append(%__MODULE__{} = log, entries, seq) do
    entries = Enum.with_index(entries, &Map.put(&1, :seq, seq + &2))
    {traces, controls} = Enum.split_with(entries, &(&1.kind in [:trace, :dropped]))

    # Dropped entries come with every shed batch, so they are capped with the traces.
    kept = Enum.take(Enum.reverse(traces) ++ log.traces, @kept_traces)

    {entries,
     %{
       log
       | controls: Enum.reverse(controls) ++ log.controls,
         traces: kept,
         summary: log.summary && Summary.add(log.summary, traces),
         last_run_summary: summarize_last_run(log.last_run_summary, entries),
         live: Overview.count_live(log.live, traces)
     }}
  end

  @doc """
  The log after the Writer cut the traces at `cut_seqs`: an ended run's `:stopped` entry counts
  its cut traces as dropped, and both summaries become `nil`, as only the saved rows still tell
  what they cover. A `nil` last-run summary starts over at the next run.
  """
  @spec cut(t(), [non_neg_integer()]) :: t()
  def cut(%__MODULE__{} = log, cut_seqs) do
    {controls, _start} =
      log.controls
      |> Enum.reverse()
      |> Enum.map_reduce(nil, fn
        %{kind: :started, seq: seq} = entry, _start ->
          {entry, seq}

        %{kind: :stopped, seq: seq} = entry, start ->
          cut = Enum.count(cut_seqs, &(&1 > start and &1 < seq))
          {%{entry | traces: entry.traces - cut, dropped: entry.dropped + cut}, start}

        entry, start ->
          {entry, start}
      end)

    %{log | controls: Enum.reverse(controls), summary: nil, last_run_summary: nil}
  end

  @doc "The `Voyager.Services.Tracer.entries/2` page of the kept entries, where `next_seq` is the session's."
  @spec page(t(), non_neg_integer(), keyword()) :: %{
          entries: [Entry.t()],
          truncated?: boolean()
        }
  def page(%__MODULE__{} = log, next_seq, opts) do
    since = Keyword.get(opts, :since, 0)
    before = min(Keyword.get(opts, :before, next_seq), next_seq)
    order = opts[:order]
    limit = opts[:limit]

    page =
      (log.controls ++ log.traces)
      |> Enum.filter(&(&1.seq >= since and &1.seq < before))
      |> Enum.sort_by(& &1.seq, order)
      |> Enum.take(limit)

    covered = covered_range(page, since, before, order, length(page) == limit)

    # Seqs have no gaps, so a seq in the covered range without an entry was evicted.
    %{entries: page, truncated?: length(page) < Range.size(covered)}
  end

  @doc "The call of kept trace event `seq`; nil when not kept."
  @spec find_call(t(), non_neg_integer()) :: Tracer.call() | nil
  def find_call(%__MODULE__{} = log, seq) do
    case Enum.split_while(log.traces, &(&1.seq != seq)) do
      {newer, [%{kind: :trace} = event | older]} ->
        side = if event.type == :call, do: Enum.reverse(newer), else: older

        event
        |> CallPairing.find_call(side)
        |> Map.put(:config, config_at(log, seq))

      _not_kept ->
        nil
    end
  end

  defp config_at(log, seq),
    do: Enum.find_value(log.controls, &(&1.kind == :configured and &1.seq < seq and &1.config))

  defp summarize_last_run(summary, entries) do
    Enum.reduce(entries, summary, fn
      %{kind: :started}, _summary -> %Summary{}
      entry, summary -> summary && Summary.add(summary, [entry])
    end)
  end

  # A full page covers the range up to its last entry; a short one the whole range.
  defp covered_range(page, since, _before, :asc, true), do: since..List.last(page).seq//1
  defp covered_range(page, _since, before, :desc, true), do: List.last(page).seq..(before - 1)//1
  defp covered_range(_page, since, before, _order, false), do: since..(before - 1)//1
end
