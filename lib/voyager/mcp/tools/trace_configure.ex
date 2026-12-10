defmodule Voyager.MCP.Tools.TraceConfigure do
  @moduledoc """
  Proposes new parameters for tracing session `session_id`, the active one or a saved
  one from `trace_history`, so it can run again without creating a new session. The
  user reviews them in the `create_trace_session` form, prefilled with the session's
  current config and the arguments given here; nothing changes until they accept, so
  capturing arguments or widening the target still needs their consent. A stopped
  session goes back to idle: call `trace_start` or `trace_watch` to run it. A saved
  session that is not active is loaded, which replaces an unsaved active one (the form
  says when that discards events). Refused while a session runs, and for a session
  of another node than the connected one. The client must support forms (MCP elicitation).

  `match_spec` replaces the session's match spec: an Elixir `fn` or Erlang `fun` over the
  argument list, with the syntax, limits and refused actions of `create_trace_session`. Its
  `message(term)` values, and the returns of a clause with `return_trace()`, are sent to the
  AI. An empty one turns the match spec off; without the argument the form keeps the current one.
  """

  use Anubis.Server.Component, type: :tool

  alias Anubis.Server.Frame
  alias Anubis.Server.InputRequired
  alias Anubis.Server.Response
  alias Voyager.MCP.Tools.Remote
  alias Voyager.MCP.Tools.TraceForm
  alias Voyager.MCP.Tools.TraceReport
  alias Voyager.MCP.Tools.TraceStart
  alias Voyager.NodeSession
  alias Voyager.Services.Tracer
  alias Voyager.Services.Tracer.Config
  alias Voyager.Services.UsedRequestStates

  @form "session"
  @form_state :trace_configure
  @prefilled ~w(function return_trace match_spec max_events max_time_ms max_rate pids
                new_processes_only scope)a

  schema do
    field :session_id, :integer,
      required: true,
      min: -TraceReport.max_integer(),
      max: TraceReport.max_integer(),
      description: "Session to change, e.g. the active one or a saved one from `trace_history`."

    field :function, :string, description: ~s(Function to trace, e.g. "MyApp.Repo.insert/2".)
    field :return_trace, :boolean, description: "Also trace return values."

    field :match_spec, :string,
      description:
        "Function narrowing the traced calls, as in `create_trace_session`; empty turns the session's off."

    field :max_events, :integer, min: 1
    field :max_time_ms, :integer, min: 1, max: Config.max_time_ms()
    field :max_rate, :integer, min: 1, description: "Events per second."

    field :pids, :string, description: ~s(Comma-separated pids such as "<0.123.0>".)

    field :new_processes_only, :boolean,
      description: "Without `pids`, trace only processes spawned after the start."

    field :scope, :string, description: ~s["global" or "local", as in `create_trace_session`.]
  end

  @impl true
  def execute(%{session_id: id} = params, frame) do
    reply =
      with {:ok, %{node: node, connected_at: connected_at}} <- check_ready(frame),
           {:ok, session} <- find(id, node),
           :ok <- TraceForm.check_function(params[:function]),
           :ok <- TraceForm.check_match_spec(params[:match_spec], session.config || %Config{}),
           :ok <- TraceForm.check_prefill(defaults(params, session), session.config || %Config{}) do
        warning = TraceForm.discard_warning(Tracer.active(), id)

        case {Frame.request_state(frame), Frame.input_response(frame, @form)} do
          {{@form_state, ^node, ^connected_at, ^id, ^warning, nonce},
           %{"action" => _action} = response} ->
            answer(
              UsedRequestStates.consume(nonce),
              response,
              params,
              session,
              {node, connected_at, warning}
            )

          _unanswered_or_changed_meanwhile ->
            ask(params, session, {node, connected_at, warning})
        end
      else
        {:error, message} -> Response.error(Response.tool(), message)
      end

    {:reply, reply, frame}
  end

  defp check_ready(frame) do
    connection = NodeSession.current()

    cond do
      is_nil(connection) -> {:error, Remote.not_connected()}
      match?(%{status: :running}, Tracer.active()) -> {:error, TraceReport.start_error(:busy)}
      not TraceForm.forms?(frame) -> {:error, TraceForm.no_forms()}
      true -> {:ok, connection}
    end
  end

  defp find(id, node) do
    case Tracer.session(id) do
      {:ok, %{status: :running}, _where} ->
        {:error, TraceReport.start_error(:busy)}

      {:ok, %{node: other}, _where} when other not in [nil, node] ->
        {:error, TraceReport.other_node(other, node)}

      {:ok, session, _where} ->
        {:ok, session}

      {:error, :not_found} ->
        {:error, TraceReport.not_found(id)}
    end
  end

  defp ask(params, session, {node, connected_at, warning}) do
    InputRequired.new()
    |> InputRequired.elicit(
      @form,
      "Change tracing session #{session.id} to trace this on #{node}?" <> warning,
      TraceForm.schema(defaults(params, session), save?: false)
    )
    |> InputRequired.state(
      {@form_state, node, connected_at, session.id, warning, System.unique_integer()}
    )
  end

  defp defaults(params, session) do
    current = if session.config, do: TraceForm.defaults(session.config), else: %{}

    proposed =
      for {key, value} <- Map.take(params, @prefilled),
          not is_nil(value),
          into: %{},
          do: {Atom.to_string(key), value}

    Map.merge(current, proposed)
  end

  defp answer(:used, _response, params, session, form), do: ask(params, session, form)

  defp answer(:ok, %{"action" => "accept"} = response, _params, session, {node, _at, _warning}),
    do: configure(session, node, response["content"] || %{})

  defp answer(:ok, _declined, _params, _session, _form),
    do: Response.json(Response.tool(), %{status: "declined"})

  defp configure(%{id: id} = session, node, content) do
    with {:ok, attrs} <- TraceForm.config_attrs(content, session.config || %Config{}),
         {:ok, _active, notes} <- TraceStart.activate(id) do
      case Tracer.configure(node, attrs, :mcp, id) do
        {:ok, session} ->
          TraceReport.reply(
            session,
            Map.put(notes, :next, "Call `trace_start` or `trace_watch` to run it")
          )

        {:error, reason} ->
          TraceReport.error(reason, notes)
      end
    else
      {:error, reason} -> TraceReport.error(reason)
    end
  end
end
