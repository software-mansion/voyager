defmodule VoyagerWeb.TracingSessionEventTest do
  # async: false because these tests swap the global erpc impl and drive the app's Tracer.
  use VoyagerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Voyager.Test.TracerFixture

  alias Voyager.Services.Tracer

  @event %{pid: self(), process: nil, mfa: {Date, :leap_year?, 1}}

  setup :setup_tracer

  test "opens a clicked event's call in the panel and closes it from the same row", %{conn: conn} do
    %{id: id} = start!(%{capture: :args, return_trace: true})
    call_traced!(1, 2)
    view = open(conn, id)
    path = ~p"/node/#{node_name()}/tracing/#{id}"

    view |> element("#entry-2-time") |> render_click()
    assert_patch(view, path <> "?seq=2")
    render_async(view)

    assert has_element?(view, "#event-panel-mfa", "Date.leap_year?/1")
    assert has_element?(view, "#event-panel-arg-1", "2024")
    assert has_element?(view, "#event-panel-value", "true")
    assert has_element?(view, "#event-panel-duration", ~r/\d+ µs|\d+\.\d+ ms/)
    assert has_element?(view, "#log-selection[data-selected='entry-2'][data-partner='entry-3']")

    assert render(element(view, "#log-selection")) =~
             ~r/#entry-2 \{[^}]*12%.*\n#entry-3 \{[^}]*5%/

    view |> element("#entry-2-time") |> render_click()
    assert_patch(view, path)
    assert has_element?(view, "#event-panel.translate-x-full")
    refute has_element?(view, "#log-selection[data-selected]")
    refute render(element(view, "#log-selection")) =~ "background-color"
  end

  test "shows the same call from its outcome's row and moves the highlight", %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    call_traced!(1, 2)
    view = open(conn, id)
    path = ~p"/node/#{node_name()}/tracing/#{id}"

    view |> element("#entry-2-time") |> render_click()
    render_async(view)
    view |> element("#entry-3-time") |> render_click()
    assert_patch(view, path <> "?seq=3")
    render_async(view)

    assert has_element?(view, "#event-panel-mfa", "Date.leap_year?/1")
    assert has_element?(view, "#event-panel-value", "true")
    assert has_element?(view, "#event-panel-type-call")
    assert has_element?(view, "#event-panel-type-return")
    assert has_element?(view, "#log-selection[data-selected='entry-3'][data-partner='entry-2']")
  end

  test "keeps the shown call as it is when its other row is clicked", %{conn: conn} do
    %{id: id} = start!(%{capture: :args, return_trace: true})
    call_traced!(1, 2)
    view = open(conn, id)

    view |> element("#entry-2-time") |> render_click()
    render_async(view)
    assert has_element?(view, "#event-panel-arg-1-0")
    view |> element("#event-panel-arg-1-root-toggle") |> render_click()

    :sys.suspend(Tracer)
    view |> element("#entry-3-time") |> render_click()
    refute has_element?(view, "#event-panel-loading")
    :sys.resume(Tracer)
    render_async(view)

    assert has_element?(view, "#log-selection[data-selected='entry-3'][data-partner='entry-2']")
    assert has_element?(view, "#event-panel-value", "true")
    assert has_element?(view, "#event-panel-arg-1-root-toggle")
    refute has_element?(view, "#event-panel-arg-1-0")
  end

  test "keeps no state of terms that left the panel", %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    trace!(%{type: :call, at: 10, args: [1, 2, 3], mfa: {Date, :new, 3}})
    trace!(%{type: :call, at: 12, args: [~D[2024-01-01]]})
    view = open(conn, id)

    view |> element("#entry-2-time") |> render_click()
    render_async(view)
    assert term_ids(view) == ["event-panel-arg-1", "event-panel-arg-2", "event-panel-arg-3"]

    view |> element("#entry-3-time") |> render_click()
    render_async(view)
    assert term_ids(view) == ["event-panel-arg-1"]

    view |> element("#event-panel-close") |> render_click()
    assert term_ids(view) == []
  end

  test "copies each argument and the return value in full", %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    nested = %{a: [b: [c: [d: [e: "deep"]]]]}
    value = Enum.to_list(1..500)
    trace!(%{type: :call, at: 10, args: [nested, :second], mfa: {Map, :get, 2}})
    trace!(%{type: :return, at: 25, value: value, mfa: {Map, :get, 2}})

    {:ok, view, _html} = live(conn, ~p"/node/#{node_name()}/tracing/#{id}?seq=2")
    render_async(view)

    assert copied(view, "event-panel-arg-1") == nested
    assert copied(view, "event-panel-arg-2") == :second
    assert copied(view, "event-panel-value") == value
  end

  test "shows a call's match spec message in its own section, with or without arguments",
       %{conn: conn} do
    %{id: id} = start!()
    trace!(%{type: :call, at: 10, message: {:data, [1, 2]}})
    trace!(%{type: :call, at: 12, args: [2024], message: "zażółć"})

    {:ok, view, _html} = live(conn, ~p"/node/#{node_name()}/tracing/#{id}?seq=2")
    render_async(view)

    assert has_element?(view, "#event-panel-message", "{:data, [1, 2]}")
    refute has_element?(view, "#event-panel-args")
    assert copied(view, "event-panel-message-term") == {:data, [1, 2]}

    view |> element("#entry-3-time") |> render_click()
    render_async(view)

    assert term_ids(view) == ["event-panel-arg-1", "event-panel-message-term"]
    assert has_element?(view, "#event-panel-args #event-panel-arg-1", "2024")
    assert has_element?(view, "#event-panel-message #event-panel-message-term", "zażółć")
  end

  test "opens the event named in the URL and closes from the panel", %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    call_traced!(1, 2)
    path = ~p"/node/#{node_name()}/tracing/#{id}"

    {:ok, view, _html} = live(conn, path <> "?seq=3")
    render_async(view)
    assert has_element?(view, "#event-panel-value", "true")

    view |> element("#event-panel-close") |> render_click()
    assert_patch(view, path)
    assert has_element?(view, "#event-panel.translate-x-full")
  end

  test "closes the panel with a notice when the event is not in the session", %{conn: conn} do
    %{id: id} = start!()
    path = ~p"/node/#{node_name()}/tracing/#{id}"

    {:ok, view, _html} = live(conn, path <> "?seq=0")
    render_async(view)

    assert_patch(view, path)
    assert has_element?(view, "#event-panel.translate-x-full")
    assert has_element?(view, "#flash-info")
  end

  test "drops a seq that is not a number", %{conn: conn} do
    %{id: id} = start!()
    path = ~p"/node/#{node_name()}/tracing/#{id}"

    assert {:error, {:live_redirect, %{to: ^path}}} = live(conn, path <> "?seq=abc")
  end

  test "ignores a selection without a valid seq", %{conn: conn} do
    %{id: id} = start!()
    view = open(conn, id)

    render_click(view, "select-event", %{})
    render_click(view, "select-event", %{"seq" => "-1"})

    assert has_element?(view, "#event-panel.translate-x-full")
  end

  test "shows neither arguments nor an outcome that the session does not trace", %{conn: conn} do
    %{id: id} = start!()
    call_traced!(1, 1)

    {:ok, view, _html} = live(conn, ~p"/node/#{node_name()}/tracing/#{id}?seq=2")
    render_async(view)

    assert has_element?(view, "#event-panel-mfa", "Date.leap_year?/1")
    refute has_element?(view, "#event-panel-args")
    refute has_element?(view, "#event-panel-outcome")
    refute has_element?(view, "#event-panel-no-outcome")
  end

  test "shows an outcome traced before the session stopped tracing returns", %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    trace!(%{type: :return, at: 25, value: true})
    :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, _session, [%{kind: :stopped}]}
    {:ok, _session} = configure(%{return_trace: false})

    {:ok, view, _html} = live(conn, ~p"/node/#{node_name()}/tracing/#{id}?seq=2")
    render_async(view)

    assert has_element?(view, "#event-panel-mfa", "Date.leap_year?/1")
    assert has_element?(view, "#event-panel-value", "true")
  end

  test "misses no outcome of a call made before the session traced returns", %{conn: conn} do
    %{id: id} = start!()
    call_traced!(1, 1)
    :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, _session, [%{kind: :stopped}]}
    {:ok, _session} = configure(%{return_trace: true})

    {:ok, view, _html} = live(conn, ~p"/node/#{node_name()}/tracing/#{id}?seq=2")
    render_async(view)

    assert has_element?(view, "#event-panel-mfa", "Date.leap_year?/1")
    refute has_element?(view, "#event-panel-no-outcome")
  end

  test "misses the outcome of a call made before the session stopped tracing returns",
       %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    trace!(%{type: :call, at: 10})
    :ok = Tracer.stop(:ui)
    assert_receive {:session_entries, _session, [%{kind: :stopped}]}
    {:ok, _session} = configure(%{return_trace: false})

    {:ok, view, _html} = live(conn, ~p"/node/#{node_name()}/tracing/#{id}?seq=2")
    render_async(view)

    assert has_element?(view, "#event-panel-no-outcome")
  end

  test "opens no details from a control row", %{conn: conn} do
    %{id: id} = start!()
    view = open(conn, id)

    assert has_element?(view, "#entry-0", "Configured")
    refute has_element?(view, "#entry-0 [phx-click]")
    refute has_element?(view, "#entry-1 [phx-click]")
  end

  test "misses no outcome of a call that traces no return", %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    trace!(%{type: :call, at: 10, returns: false})

    {:ok, view, _html} = live(conn, ~p"/node/#{node_name()}/tracing/#{id}?seq=2")
    render_async(view)

    assert has_element?(view, "#event-panel-mfa", "Date.leap_year?/1")
    refute has_element?(view, "#event-panel-no-outcome")
  end

  test "shows an outcome that arrives while its call is open", %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    trace!(%{type: :call, at: 10, args: [~D[2024-01-01]]})

    {:ok, view, _html} = live(conn, ~p"/node/#{node_name()}/tracing/#{id}?seq=2")
    render_async(view)
    assert has_element?(view, "#event-panel-no-outcome")
    assert has_element?(view, "#event-panel-type-call")
    refute has_element?(view, "#event-panel-type-return")
    refute has_element?(view, "#log-selection[data-partner]")

    trace!(%{type: :return, at: 25, value: true})
    render(view)
    render_async(view)

    refute has_element?(view, "#event-panel-no-outcome")
    assert has_element?(view, "#event-panel-value", "true")
    assert has_element?(view, "#event-panel-duration", "15 µs")
    assert has_element?(view, "#event-panel-called-at", ~r/:\d\d\.\d{6} UTC/)
    assert has_element?(view, "#event-panel-outcome-at", ~r/:\d\d\.\d{6} UTC/)
    assert has_element?(view, "#event-panel-type-call")
    assert has_element?(view, "#event-panel-type-return")
    assert has_element?(view, "#log-selection[data-partner='entry-3']")
  end

  test "shows an outcome that arrives while its call is still looked up", %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    trace!(%{type: :call, at: 10, args: [~D[2024-01-01]]})
    view = open(conn, id)

    trace_lookups()
    :sys.suspend(Tracer)
    view |> element("#entry-2-time") |> render_click()
    {lookup, _tag} = lookup_from()
    # Holds the first lookup's answer back until the outcome's broadcast has reached the view.
    true = :erlang.suspend_process(lookup)
    :sys.resume(Tracer)
    trace!(%{type: :return, at: 25, value: true})
    assert has_element?(view, "#event-panel-loading")
    true = :erlang.resume_process(lookup)
    # The first lookup lands without the outcome and starts the one that finds it.
    render_async(view)
    render_async(view)

    refute has_element?(view, "#event-panel-no-outcome")
    assert has_element?(view, "#event-panel-value", "true")
  end

  test "keeps showing a call that left memory before its outcome came", %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    trace!(%{type: :call, at: 10, args: [~D[2024-01-01]]})

    {:ok, view, _html} = live(conn, ~p"/node/#{node_name()}/tracing/#{id}?seq=2")
    render_async(view)

    evicting =
      for at <- 1..Tracer.kept_traces(),
          do: event(%{type: :call, at: 10 + at, mfa: {Date, :new, 3}})

    send(Tracer, {:voyager_trace_events, Tracer.active().tracer, evicting, 0})
    trace!(%{type: :return, at: 1_000, value: true})
    render(view)
    render_async(view)

    assert has_element?(view, "#event-panel-arg-1", "2024")
    assert has_element?(view, "#event-panel-no-outcome")
    refute has_element?(view, "#flash-info")
  end

  test "notes a call event that is not in the log", %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    trace!(%{type: :return, at: 25, value: true})

    {:ok, view, _html} = live(conn, ~p"/node/#{node_name()}/tracing/#{id}?seq=2")
    render_async(view)

    assert has_element?(view, "#event-panel-no-call")
    refute has_element?(view, "#event-panel-type-call")
    assert has_element?(view, "#event-panel-type-return")
    assert has_element?(view, "#event-panel-value", "true")
    refute has_element?(view, "#event-panel-duration")
  end

  test "shows an exception as its call's outcome", %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    trace!(%{type: :call, at: 10})
    trace!(%{type: :exception, at: 25, value: {:error, :badarg}})

    {:ok, view, _html} = live(conn, ~p"/node/#{node_name()}/tracing/#{id}?seq=2")
    render_async(view)

    assert has_element?(view, "#event-panel-type-call")
    assert has_element?(view, "#event-panel-type-exception")
    refute has_element?(view, "#event-panel-type-return")
    assert has_element?(view, "#event-panel-outcome", "error")
    assert has_element?(view, "#event-panel-value", "badarg")
    assert has_element?(view, "#event-panel-duration", "15 µs")
  end

  @tag :capture_log
  test "shows an error when the lookup crashes", %{conn: conn} do
    %{id: id} = start!()
    call_traced!(1, 1)
    view = open(conn, id)

    trace_lookups()
    :sys.suspend(Tracer)
    view |> element("#entry-2-time") |> render_click()
    # Answers the lookup's request with a log that it cannot walk, so it raises.
    GenServer.reply(lookup_from(), {:ok, :not_a_log})
    render_async(view)
    :sys.resume(Tracer)

    assert has_element?(view, "#event-panel-error")
  end

  @tag :capture_log
  test "shows an error instead of the call when its refresh crashes", %{conn: conn} do
    %{id: id} = start!(%{return_trace: true})
    trace!(%{type: :call, at: 10, args: [~D[2024-01-01]]})

    {:ok, view, _html} = live(conn, ~p"/node/#{node_name()}/tracing/#{id}?seq=2")
    render_async(view)
    assert has_element?(view, "#event-panel-no-outcome")

    # Holds the outcome's broadcast in the view until the Tracer cannot answer the refresh.
    :sys.suspend(view.pid)
    trace!(%{type: :return, at: 25, value: true})
    trace_lookups()
    :sys.suspend(Tracer)
    :sys.resume(view.pid)
    GenServer.reply(lookup_from(), {:ok, :not_a_log})
    render_async(view)
    :sys.resume(Tracer)

    assert has_element?(view, "#event-panel-error")
    refute has_element?(view, "#event-panel-no-outcome")
  end

  test "ignores a lookup that ends after its panel closed", %{conn: conn} do
    %{id: id} = start!()
    call_traced!(2, 2)
    view = open(conn, id)

    trace_lookups()
    :sys.suspend(Tracer)
    view |> element("#entry-2-time") |> render_click()
    _ = lookup_from()
    view |> element("#entry-3-time") |> render_click()
    view |> element("#event-panel-close") |> render_click()
    :sys.resume(Tracer)
    render_async(view)

    assert has_element?(view, "#event-panel.translate-x-full")
    refute has_element?(view, "#event-panel-mfa")
    refute has_element?(view, "#flash-info")
    refute_lookup()
  end

  test "looks up only the newest event clicked while a lookup is out", %{conn: conn} do
    %{id: id} = start!(%{capture: :args})
    trace!(%{type: :call, at: 10, args: [~D[2021-01-01]]})
    trace!(%{type: :call, at: 12, args: [~D[2022-01-01]]})
    trace!(%{type: :call, at: 14, args: [~D[2023-01-01]]})
    view = open(conn, id)

    trace_lookups()
    :sys.suspend(Tracer)
    view |> element("#entry-2-time") |> render_click()
    _ = lookup_from()
    view |> element("#entry-3-time") |> render_click()
    view |> element("#entry-4-time") |> render_click()
    refute_lookup()
    :sys.resume(Tracer)
    render_async(view)
    _ = lookup_from()
    render_async(view)

    assert has_element?(view, "#log-selection[data-selected='entry-4']")
    assert has_element?(view, "#event-panel-arg-1", "2023")
    refute_lookup()
  end

  # Its own trace session, so the Tracer's own sessions on this VM keep theirs.
  defp trace_lookups do
    session = :trace.session_create(:lookups, self(), [])
    1 = :trace.process(session, Process.whereis(Tracer), true, [:receive])
    on_exit(fn -> :trace.session_destroy(session) end)
  end

  # The lookup's `from`, once its request reaches the suspended Tracer's mailbox.
  defp lookup_from do
    assert_receive {:trace, _tracer, :receive, {:"$gen_call", from, {:memory_log, _id}}}, 1_000
    from
  end

  # A lookup's request reaches the Tracer right after its click, so a late one is not waited for.
  defp refute_lookup,
    do:
      refute_receive({:trace, _tracer, :receive, {:"$gen_call", _from, {:memory_log, _id}}}, 100)

  defp copied(view, id) do
    assert has_element?(view, "##{id}-copy[data-copy-target='##{id}-copy-source']")
    html = view |> element("##{id}-copy-source") |> render()
    {term, _binding} = html |> LazyHTML.from_fragment() |> LazyHTML.text() |> Code.eval_string()
    term
  end

  defp term_ids(view) do
    %{term_states: states, copy_texts: texts} = :sys.get_state(view.pid).socket.assigns
    assert Map.keys(texts) == Map.keys(states)
    states |> Map.keys() |> Enum.sort()
  end

  defp trace!(fields) do
    send(Tracer, {:voyager_trace_events, Tracer.active().tracer, [event(fields)], 0})
    _ = :sys.get_state(Tracer)
  end

  # The agent marks a call whose return it traces, which every session here does.
  defp event(%{type: :call} = fields), do: @event |> Map.put(:returns, true) |> Map.merge(fields)
  defp event(fields), do: Map.merge(@event, fields)
end
