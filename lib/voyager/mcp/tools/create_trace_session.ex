defmodule Voyager.MCP.Tools.CreateTraceSession do
  @moduledoc """
  Proposes a tracing session on the connected node. The user reviews it in a
  form and the session starts only once they accept; the result is the started
  session's report, with its `session_id` (negative for an unsaved session) and
  the config the user accepted. A declined or cancelled form returns `declined`,
  a failed start an error. Only one session runs at a time, and the client must
  support forms (MCP elicitation).

  `function` prefills the form: `Mod.fun/arity`, `Mod.fun` (any arity) or `Mod`
  (every function), with Erlang modules as `:mod.fun/arity` or `mod:fun/arity`.
  Examples: "MyApp.Repo.insert/2", "MyApp.Orders.place", ":gen_tcp.send/2".

  The user chooses whether call arguments are captured; captured arguments, and
  return values with `return_trace`, are sent to the AI. `scope` `local` also sees
  calls within a module and private functions, which the default `global` misses.
  `new_processes_only` traces only processes spawned after the start, far cheaper
  than all of them. `save` keeps every event in Voyager's history; an unsaved
  session keeps only its newest #{Voyager.Services.Tracer.kept_traces()} and is replaced by the next one (the form says
  when that discards events). Set at least one limit: `max_events`,
  `max_time_ms` (1 to #{Voyager.Services.Tracer.Config.max_time_ms()}) or `max_rate` (events per second); the session
  stops at the first one reached. Calls, returns and
  exceptions each count as one event, so with `return_trace` a call takes
  two. `pids` restricts tracing to those processes ("<0.123.0>, <0.456.0>");
  empty traces all of them.

  `match_spec` narrows the traced calls: a function over the argument list, in
  Elixir ("fn [id, _] when id > 10 -> true end") or Erlang ("fun([Id, _]) when
  Id > 10 -> true end") syntax, with clauses separated by `;`, at most
  #{Voyager.Services.Tracer.Refusals.max_match_spec_clauses()} of them and #{Voyager.MatchSpec.max_bytes()} bytes. Guards take the match spec guard
  functions; a call to any other function is refused. In a body, `message(term)`
  adds `term` to the call's event and `return_trace()` traces the returns of
  that clause alone; both are sent to the AI, whatever the form's toggles say.
  `message` is refused in a clause that traces returns, and so are actions that
  change tracing or dump state, such as `trace`, `enable_trace`, `display` and
  `process_dump`. The user can edit it in the form.

  Refused modules: #{Enum.map_join(Voyager.Services.Tracer.Refusals.agent_macros()[:TRACE_ALWAYS_REFUSED], ", ", &inspect/1)} and
  Voyager's agent always. On all processes also the modules called from nearly
  every process, which need `pids`:
  #{Enum.map_join(Voyager.Services.Tracer.Refusals.agent_macros()[:TRACE_HOT], ", ", &inspect/1)},
  and modules starting with #{Enum.join(Voyager.Services.Tracer.Refusals.agent_macros()[:TRACE_HOT_PREFIXES], " or ")}.
  """

  use Anubis.Server.Component, type: :tool

  alias Anubis.Server.Frame
  alias Anubis.Server.InputRequired
  alias Anubis.Server.Response
  alias Voyager.MCP.Tools.Remote
  alias Voyager.MCP.Tools.TraceForm
  alias Voyager.MCP.Tools.TraceReport
  alias Voyager.NodeSession
  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.UsedRequestStates

  @form "session"
  @default_max_events 100
  @default_max_time_ms 60_000
  # Signed by anubis with a TTL, so an expired or forged answer is refused before `execute/2`.
  @form_state :create_trace_session

  schema do
    field :function, :string,
      description: ~s(Function to trace, e.g. "MyApp.Repo.insert/2". Prefills the form.)

    field :return_trace, :boolean, default: false, description: "Also trace return values."

    field :match_spec, :string,
      description:
        ~s(Function narrowing the traced calls, e.g. "fn [id, _] when id > 10 -> true end"; see the description.)

    field :max_events, :integer,
      min: 1,
      default: @default_max_events,
      description: "Default #{@default_max_events}."

    field :max_time_ms, :integer,
      min: 1,
      max: Config.max_time_ms(),
      default: @default_max_time_ms,
      description: "Default #{@default_max_time_ms}."

    field :max_rate, :integer, min: 1, description: "Events per second."

    field :pids, :string,
      description: ~s(Comma-separated pids such as "<0.123.0>"; empty traces all processes.)

    field :new_processes_only, :boolean,
      default: false,
      description: "Without `pids`, trace only processes spawned after the start."

    field :scope, :string, description: ~s["global" (default) or "local"; see the description.]
    field :save, :boolean, default: false, description: "Keep every event in Voyager's history."
  end

  @impl true
  def execute(params, frame) do
    reply =
      with {:ok, %{node: node, connected_at: connected_at} = session} <- check_ready(frame),
           :ok <- TraceForm.check_function(params[:function]),
           :ok <- TraceForm.check_match_spec(params[:match_spec]),
           :ok <- TraceForm.check_prefill(defaults(params)) do
        warning = TraceForm.discard_warning(Tracer.active())

        case {Frame.request_state(frame), Frame.input_response(frame, @form)} do
          {{@form_state, ^node, ^connected_at, ^warning, id}, %{"action" => _action} = response} ->
            answer(UsedRequestStates.consume(id), response, params, session)

          _unanswered_or_changed_meanwhile ->
            ask(params, session, warning)
        end
      else
        {:error, message} -> Response.error(Response.tool(), message)
      end

    {:reply, reply, frame}
  end

  defp answer(:used, _response, params, session),
    do: ask(params, session, TraceForm.discard_warning(Tracer.active()))

  defp answer(:ok, %{"action" => "accept"} = response, _params, session),
    do: start(session.node, response["content"])

  defp answer(:ok, _declined, _params, _session),
    do: Response.json(Response.tool(), %{status: "declined"})

  defp check_ready(frame) do
    session = NodeSession.current()

    cond do
      is_nil(session) ->
        {:error, Remote.not_connected()}

      match?(%{status: :running}, Tracer.active()) ->
        {:error, TraceReport.start_error(:busy)}

      not TraceForm.forms?(frame) ->
        {:error, TraceForm.no_forms()}

      true ->
        {:ok, session}
    end
  end

  defp ask(params, %{node: node, connected_at: connected_at}, warning) do
    InputRequired.new()
    |> InputRequired.elicit(
      @form,
      "Start this tracing session on #{node}?" <> warning,
      TraceForm.schema(defaults(params))
    )
    |> InputRequired.state({@form_state, node, connected_at, warning, System.unique_integer()})
  end

  defp defaults(params) do
    params
    |> Map.take(
      ~w(function return_trace match_spec max_events max_time_ms max_rate pids new_processes_only
         scope save)a
    )
    |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
  end

  defp start(node, content) do
    with {:ok, attrs} <- TraceForm.config_attrs(content),
         {:ok, session} <-
           Tracer.create_and_start(node, attrs, :mcp, save: content["save"] == true) do
      TraceReport.reply(session, %{
        next: "Call `trace_watch` to wait for the session to end and read its report"
      })
    else
      {:error, reason} -> TraceReport.error(reason)
    end
  end
end
