defmodule Voyager.E2E.TracingTest do
  # The Tracer holds one active session per Voyager, so a single browser runs these in order (a
  # module's tests run one at a time, and `mix e2e`'s --seed 0 keeps their definition order).
  use Voyager.E2E.Case,
    async: true,
    project: "tracing",
    devices: ["Desktop Chrome"]

  import Voyager.E2E.TreeHelpers

  @stop "#session-stop"
  @confirm_stop "#stop-session-modal-confirm"
  @resume "#session-resume"
  @rows ~s|#session-log-rows tr[id^="entry-"]|
  @live_badge "#session-log .badge-success"
  @indicator "#tracing-indicator"
  @back "#session-header-back"
  @trace_times ~s|#session-log-rows td[id$="-time"][phx-click]|
  @event_panel_close "#event-panel-close"
  @search "#log-search"
  @set_parameters "#session-set-parameters"
  @config_modal "#config-modal"
  @config_close "#config-close"
  @config_module "#config_module"
  @config_function "#config_function"
  @config_arity "#config_arity"
  @config_start "#config-start"
  @max_events "#config_max_events"
  @session_mfa "#session-mfa"
  @module_options "#suggest-module-list [role=option]"
  @function_list "#suggest-function-list"
  @lookup_option ~s|#suggest-function-list [phx-value-pick="lookup/1"]|
  @selected_processes "#config_processes_pids"
  @config_pids "#config_pids"
  @process_query "#process_query"
  @process_list "#suggest-process-list"
  @process_options "#suggest-process-list [role=option]"
  @process_chips "#config-pids-chips li"
  @config_title "#config-modal-title"
  @config_save "#config-save"
  @return_trace "#config_return_trace"
  @match_spec_enabled "#config_match_spec_enabled"
  @match_spec_elixir "#config_match_spec_syntax_elixir"
  @match_spec_text "#config-match-spec-editor-content"
  @match_spec_source "#config_match_spec_source"
  @match_spec_chip "#session-chip-match_spec"
  @session_edit "#session-edit"

  defp node_path, do: "/node/#{URI.encode(node_name(), &URI.char_unreserved?/1)}"
  defp session_url(id), do: "#{node_path()}/tracing/#{id}"

  defp open_session(page, id) do
    Page.goto!(page, session_url(id))
    wait_for_live_view(page)
  end

  defp stop_session(page) do
    page |> Page.locator(@stop) |> Locator.click!()
    page |> Page.locator(@confirm_stop) |> Locator.click!()
    Expect.to_be_visible!(Page.locator(page, @resume))
  end

  describe "TracingSessionLive" do
    setup %{page: page} do
      ensure_connected(page)
      on_exit(fn -> rpc_ok("mock_app_ctl trace_close []") end)
      :ok
    end

    test "opens a running session and streams its rows", %{page: page} do
      id = rpc("mock_app_ctl trace_session [false]")
      session_url = session_url(id)
      open_session(page, id)

      Expect.to_be_visible!(Page.locator(page, @stop))
      Expect.to_be_visible!(Page.locator(page, @live_badge))
      Expect.to_have_attribute!(Page.locator(page, @indicator), "href", session_url)

      rows = Page.locator(page, @rows)
      Expect.to_pass!(fn -> assert Locator.count!(rows) > 4 end)

      shown = Locator.count!(rows)
      Expect.to_pass!(fn -> assert Locator.count!(rows) > shown end)

      stop_session(page)
      Expect.to_be_hidden!(Page.locator(page, @live_badge))
    end

    test "configures and starts a session from the parameters modal", %{page: page} do
      open_session(page, rpc("mock_app_ctl trace_create []"))
      modal = Page.locator(page, @config_modal)

      page |> Page.locator(@set_parameters) |> Locator.click!()
      Expect.to_be_focused!(Page.locator(page, @config_module))
      Locator.click!(modal, position: %{x: 5, y: 5})
      Expect.to_be_hidden!(modal)

      page |> Page.locator(@set_parameters) |> Locator.click!()
      page |> Page.locator(@config_close) |> Locator.click!()
      Expect.to_be_hidden!(modal)

      page |> Page.locator(@set_parameters) |> Locator.click!()

      fields = [
        {@config_module, "mock_tracee"},
        {@config_function, "lookup"},
        {@config_arity, "1"}
      ]

      Expect.to_pass!(
        fn ->
          for {field, value} <- fields do
            Locator.fill!(Page.locator(page, field), value, timeout: 500)
            Expect.to_have_value!(Page.locator(page, field), value, timeout: 500)
          end
        end,
        timeout: 2000
      )

      page |> Page.locator(@config_start) |> Locator.click!()

      Expect.to_be_hidden!(modal)
      Expect.to_be_visible!(Page.locator(page, @stop))
    end

    test "highlights a typed match spec, locks Return values and saves it", %{page: page} do
      spec = "fn [key] when key > 10 -> return_trace() end"
      open_session(page, rpc("mock_app_ctl trace_create []"))

      page |> Page.locator(@set_parameters) |> Locator.click!()
      page |> Page.locator(@config_module) |> Locator.fill!("mock_tracee")
      page |> Page.locator(@config_title) |> Locator.click!()
      text = Page.locator(page, @match_spec_text)
      Expect.to_have_attribute!(text, "contenteditable", "false")
      Expect.to_have_attribute!(text, "aria-describedby", "config-match-spec-editor-errors")

      page |> Page.locator(@match_spec_enabled) |> Locator.check!()
      Expect.to_have_attribute!(text, "contenteditable", "true")
      page |> Page.locator(@match_spec_elixir) |> Locator.check!()
      Locator.click!(text)
      page |> Page.keyboard() |> Keyboard.insert_text!(spec)

      Expect.to_have_value!(Page.locator(page, @match_spec_source), spec)
      Expect.to_be_visible!(Page.locator(page, "#{@match_spec_text} span", has_text: ~r/^fn$/))

      Expect.to_have_count!(
        Page.locator(page, "#{@match_spec_text} span", has_text: ~r/^key$/),
        0
      )

      Expect.to_be_disabled!(Page.locator(page, @return_trace))
      Expect.to_be_checked!(Page.locator(page, @return_trace))

      page |> Page.locator(@config_save) |> Locator.click!()
      Expect.to_be_hidden!(Page.locator(page, @config_modal))
      Expect.to_contain_text!(Page.locator(page, @match_spec_chip), spec)

      page |> Page.locator(@session_edit) |> Locator.click!()
      Expect.to_have_text!(text, spec)

      page |> Page.locator(@match_spec_enabled) |> Locator.uncheck!()
      Expect.to_have_attribute!(text, "contenteditable", "false")
      Expect.to_have_text!(text, spec)
    end

    test "keeps a match spec within its length limit", %{page: page} do
      open_session(page, rpc("mock_app_ctl trace_create []"))

      page |> Page.locator(@set_parameters) |> Locator.click!()
      page |> Page.locator(@match_spec_enabled) |> Locator.check!()
      text = Page.locator(page, @match_spec_text)
      Expect.to_have_attribute!(text, "contenteditable", "true")
      Locator.click!(text)
      full = String.duplicate("x", 4096)
      keyboard = Page.keyboard(page)
      Keyboard.insert_text!(keyboard, full)
      Keyboard.insert_text!(keyboard, String.duplicate("y", 10_000_000))

      Expect.to_have_value!(Page.locator(page, @match_spec_source), full)
      Expect.to_be_visible!(Page.locator(page, @config_modal))
    end

    test "picks the top module and function suggestion with Enter", %{page: page} do
      open_session(page, rpc("mock_app_ctl trace_create []"))
      page |> Page.locator(@set_parameters) |> Locator.click!()

      module = Page.locator(page, @config_module)
      Locator.press_sequentially!(module, "mock_tracee")
      top_module = page |> Page.locator(@module_options) |> Locator.first()
      Expect.to_have_attribute!(top_module, "phx-value-pick", "mock_tracee")
      Expect.to_have_attribute!(top_module, "aria-selected", "true")
      Expect.to_be_visible!(Locator.locator(top_module, "kbd"))
      Locator.dispatch_event!(module, "keydown", %{key: "Enter", isComposing: true})
      Expect.to_be_visible!(top_module)
      Locator.press!(module, "Escape")
      Expect.to_be_hidden!(top_module)
      Locator.press!(module, "ArrowDown")
      Expect.to_have_attribute!(top_module, "aria-selected", "true")
      Locator.press!(module, "Enter")
      Expect.to_have_value!(module, "mock_tracee")
      Expect.to_have_count!(Page.locator(page, @module_options), 0)
      Expect.to_be_visible!(Page.locator(page, @config_modal))

      function = Page.locator(page, @config_function)
      functions = Page.locator(page, "#{@function_list} [role=option]")
      Locator.focus!(function)
      Expect.to_be_visible!(Locator.first(functions))
      Expect.to_have_count!(Page.locator(page, "#{@function_list} [aria-selected=true]"), 0)
      Locator.press_sequentially!(function, "lookup")
      Expect.to_have_count!(functions, 1)
      Expect.to_have_attribute!(Page.locator(page, @lookup_option), "aria-selected", "true")
      Locator.press!(function, "Enter")
      Expect.to_have_value!(function, "lookup")
      Expect.to_be_hidden!(Page.locator(page, @function_list))
      Expect.to_be_visible!(Page.locator(page, @config_modal))

      Locator.press!(function, "ArrowDown")
      Expect.to_be_visible!(Page.locator(page, @function_list))
      Locator.press!(function, "Escape")
      Expect.to_be_hidden!(Page.locator(page, @function_list))
      Expect.to_be_visible!(Page.locator(page, @config_modal))
      Locator.press!(function, "Enter")
      Expect.to_be_hidden!(Page.locator(page, @config_modal))
      Expect.to_contain_text!(Page.locator(page, @session_mfa), "lookup/1")
    end

    test "keeps a closed list closed when Enter fails to save", %{page: page} do
      open_session(page, rpc("mock_app_ctl trace_create []"))
      page |> Page.locator(@set_parameters) |> Locator.click!()

      for limit <- ["max_events", "max_rate", "max_time"] do
        page |> Page.locator("#config_#{limit}") |> Locator.fill!("")
      end

      module = Page.locator(page, @config_module)
      top_module = page |> Page.locator(@module_options) |> Locator.first()
      Locator.press_sequentially!(module, "mock_t")
      Expect.to_be_visible!(top_module)
      Locator.press!(module, "Escape")
      Locator.press!(module, "Enter")
      Expect.to_have_class!(Page.locator(page, @max_events), ~r/input-error/)
      Expect.to_be_hidden!(top_module)
      Locator.press!(module, "Enter")
      Expect.to_have_value!(module, "mock_t")
      Expect.to_be_visible!(Page.locator(page, @config_modal))
    end

    test "adds a process with Enter, which never saves the form", %{page: page} do
      open_session(page, rpc("mock_app_ctl trace_create []"))
      page |> Page.locator(@set_parameters) |> Locator.click!()

      page |> Page.locator(@config_module) |> Locator.press_sequentially!("mock_tracee")
      page |> Page.locator(@module_options) |> Locator.first() |> Expect.to_be_visible!()
      page |> Page.locator(@selected_processes) |> Locator.check!()
      Expect.to_be_hidden!(Page.locator(page, @config_pids))

      query = Page.locator(page, @process_query)
      options = Page.locator(page, @process_options)
      chips = Page.locator(page, @process_chips)
      # The field shows once the radio's change is patched in; keys typed before that are lost.
      Expect.to_be_visible!(query)
      Locator.press_sequentially!(query, "mock_")
      options |> Locator.nth(1) |> Expect.to_be_visible!()
      Expect.to_be_in_viewport!(Page.locator(page, @process_list), ratio: 1)
      options |> Locator.first() |> Expect.to_have_attribute!("aria-selected", "true")
      best = options |> Locator.first() |> Locator.bounding_box!()
      second = options |> Locator.nth(1) |> Locator.bounding_box!()
      assert best.y > second.y
      Locator.press!(query, "ArrowUp")
      options |> Locator.nth(1) |> Expect.to_have_attribute!("aria-selected", "true")
      Locator.press_sequentially!(query, "ets_owner")
      Expect.to_have_count!(options, 1)
      Locator.press!(query, "Enter")
      Expect.to_have_count!(chips, 1)
      Expect.to_have_value!(query, "")
      Expect.to_be_focused!(query)

      Locator.press!(query, "Enter")
      Expect.to_be_visible!(Page.locator(page, @config_modal))

      chips |> Locator.get_by_role(:button) |> Locator.click!()
      Expect.to_have_count!(chips, 0)
      Expect.to_be_visible!(Page.locator(page, @config_modal))
    end

    test "aligns a row tooltip to the call / result column", %{page: page} do
      open_session(page, rpc("mock_app_ctl trace_session [false]"))

      term = page |> Page.locator(~s|#{@rows} [id$="-term"]|) |> Locator.first()
      Expect.to_be_visible!(term)
      stop_session(page)
      # The stop row lands in a later log flush and shifts the rows under the pointer.
      Expect.to_be_visible!(Page.locator(page, @rows, has_text: "Stopped"))

      Locator.hover!(term)
      tip = Page.locator(page, "#log-term-tip")
      Expect.to_have_class!(tip, ~r/is-open/)

      column = term |> Locator.locator("xpath=ancestor::td") |> Locator.bounding_box!()
      tip_box = Locator.bounding_box!(tip)
      assert_in_delta tip_box.x, column.x, 0.5
    end

    test "marks a search match in a shown row’s tooltip", %{page: page} do
      open_session(page, rpc("mock_app_ctl trace_session [false]"))

      terms = Page.locator(page, ~s|#{@rows} [id$="-term"]|)
      Expect.to_pass!(fn -> assert Locator.count!(terms) > 2 end)
      stop_session(page)

      page |> Page.locator(@search) |> Locator.fill!("lookup")
      Expect.to_contain_text!(Page.locator(page, "#log-footer"), "matches in")
      terms |> Locator.first() |> Locator.hover!()

      page
      |> Page.locator("#log-term-tip mark")
      |> Locator.first()
      |> Expect.to_have_text!("lookup")
    end

    test "focuses the search on / and keeps a / typed into it", %{page: page} do
      open_session(page, rpc("mock_app_ctl trace_session [false]"))
      page |> Page.locator(@rows) |> Locator.first() |> Expect.to_be_visible!()
      search = Page.locator(page, @search)
      Expect.to_be_enabled!(search)

      page |> Page.keyboard() |> Keyboard.press!("/")
      Expect.to_be_focused!(search)

      page |> Page.keyboard() |> Keyboard.press!("/")
      Expect.to_have_value!(search, "/")
    end

    test "goes back to the page before, past every opened event", %{page: page} do
      id = rpc("mock_app_ctl trace_session [false]")
      processes_url = "#{node_path()}/processes"
      session_url = session_url(id)
      Page.goto!(page, processes_url)
      wait_for_live_view(page)
      page |> Page.locator(@indicator) |> Locator.click!()
      Expect.to_have_url!(page, session_url)

      times = Page.locator(page, @trace_times)
      Expect.to_pass!(fn -> assert Locator.count!(times) > 2 end)
      stop_session(page)
      Expect.to_be_visible!(Page.locator(page, @rows, has_text: "Stopped"))

      times |> Locator.last() |> Locator.click!()
      Expect.to_have_url!(page, ~r/seq=/)
      opened = Page.url(page)
      times |> Locator.first() |> Locator.click!()
      Expect.not_to_have_url!(page, opened)
      Expect.to_have_url!(page, ~r/seq=/)
      times |> Locator.first() |> Locator.click!()
      Expect.to_have_url!(page, session_url)
      times |> Locator.first() |> Locator.click!()
      Expect.to_have_url!(page, ~r/seq=/)
      page |> Page.locator(@event_panel_close) |> Locator.click!()
      Expect.to_have_url!(page, session_url)
      times |> Locator.first() |> Locator.click!()
      Expect.to_have_url!(page, ~r/seq=/)

      page |> Page.locator(@back) |> Locator.click!()
      Expect.to_have_url!(page, processes_url)
    end

    test "selects text in a row without opening its event", %{page: page} do
      id = rpc("mock_app_ctl trace_session [false]")
      session_url = session_url(id)
      open_session(page, id)

      term = page |> Page.locator(~s|#{@rows} [id$="-term"]|) |> Locator.first()
      Expect.to_be_visible!(term)
      stop_session(page)
      Expect.to_be_visible!(Page.locator(page, @rows, has_text: "Stopped"))

      box = Locator.bounding_box!(term)
      y = box.y + box.height / 2
      mouse = Page.mouse(page)
      Mouse.move!(mouse, box.x + 2, y)
      Mouse.down!(mouse)
      Mouse.move!(mouse, box.x + 60, y, steps: 5)
      Mouse.up!(mouse)
      assert Page.evaluate!(page, "() => window.getSelection().toString()") != ""

      # The server answers in order, so a click from the drag would be in the URL by now.
      page |> Page.locator(@search) |> Locator.fill!("lookup")
      Expect.to_contain_text!(Page.locator(page, "#log-footer"), "matches in")
      Expect.to_have_url!(page, session_url)

      Locator.click!(term)
      Expect.to_have_url!(page, ~r/seq=/)
    end

    test "shows an Activity bar’s value on hover and keeps it current", %{page: page} do
      rpc("mock_app_ctl trace_session [false]")
      Page.goto!(page, "#{node_path()}/tracing")
      wait_for_live_view(page)

      page |> Page.locator("#activity-bars [data-tip]") |> Locator.last() |> Locator.hover!()
      tip = Page.locator(page, "#activity-bars-tip")
      Expect.to_have_class!(tip, ~r/is-open/)
      Expect.to_contain_text!(tip, "trace")

      # The live chart slides every second, so the bar under the pointer gets a new time.
      shown = Locator.text_content!(tip)
      Expect.not_to_have_text!(tip, shown)
      Expect.to_have_class!(tip, ~r/is-open/)
    end
  end
end
