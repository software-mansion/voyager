defmodule VoyagerWeb.TracingSessionSuggestionsTest do
  # async: false because these tests swap the global erpc impl and drive the app's Tracer.
  use VoyagerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Voyager.Test.TracerFixture
  import Voyager.TestUtils, only: [reset_term_syntax: 1]

  alias Voyager.Services.ModuleCatalog
  alias Voyager.Services.RateLimiter
  alias Voyager.Services.TermSyntax
  alias Voyager.Services.Tracer

  setup :setup_tracer
  setup :reset_term_syntax

  setup %{conn: conn} do
    %{id: id} = create!()
    view = open(conn, id)

    view
    |> element("#session-set-parameters")
    |> render_click()

    %{view: view}
  end

  defp type(view, config, extra \\ %{}) do
    view
    |> form("#config-form", Map.put(extra, :config, config))
    |> render_change()

    render_async(view)
  end

  defp pick(view, selector) do
    view
    |> element(selector)
    |> render_click()

    render_async(view)
  end

  defp fail_remote_calls, do: stub_remote_calls(fn -> :erlang.error({:erpc, :timeout}) end)

  defp stub_remote_calls(reply) do
    Mox.set_mox_global()

    Mox.stub(Voyager.ErpcMock, :call, fn _node, _module, _function, _args, _timeout ->
      reply.()
    end)

    ModuleCatalog.refresh(Node.self())
    previous = Application.get_env(:voyager, :erpc)
    Application.put_env(:voyager, :erpc, Voyager.ErpcMock)
    on_exit(fn -> Application.put_env(:voyager, :erpc, previous) end)
  end

  describe "module suggestions" do
    test "lists the loaded modules matching what is typed", %{view: view} do
      refute has_element?(view, "#suggest-module-list")

      type(view, %{module: "Dat"})

      assert has_element?(
               view,
               "#suggest-module-list[data-answers='Dat'] [phx-value-pick='Date']"
             )

      refute has_element?(view, "#suggest-module-list [phx-value-pick='Elixir.Date']")
    end

    test "marks a hot module and leaves a refused one out", %{view: view} do
      type(view, %{module: ":lists"})

      assert has_element?(
               view,
               "#suggest-module-list [role=option][phx-value-pick=':lists'] .badge"
             )

      type(view, %{module: "DateTime"})

      refute has_element?(
               view,
               "#suggest-module-list [role=option][phx-value-pick='DateTime'] .badge"
             )

      type(view, %{module: ":trace"})

      assert has_element?(view, "#suggest-module-list [role=option]")
      refute has_element?(view, "#suggest-module-list [role=option][phx-value-pick=':trace']")
    end

    test "takes a module written as a quoted atom", %{view: view} do
      type(view, %{module: ~s(:"Elixir.Date")})

      assert has_element?(view, "#suggest-module-list [phx-value-pick='Date']")
      assert has_element?(view, "#suggest-function-list [phx-value-pick='add/2']")
    end

    test "offers at most ten modules", %{view: view} do
      type(view, %{module: "e"})

      assert has_element?(view, "#suggest-module-row-9")
      refute has_element?(view, "#suggest-module-row-10")
    end

    test "says when no module matches, and closes once the field is cleared", %{view: view} do
      type(view, %{module: "Zzqqxxjj"})

      assert has_element?(view, "#suggest-module-empty")
      refute has_element?(view, "#suggest-module-list [role=option]")

      type(view, %{module: ""})

      refute has_element?(view, "#suggest-module-list")
    end

    test "says when the modules cannot be loaded", %{view: view} do
      fail_remote_calls()

      type(view, %{module: "Dat"})

      assert has_element?(view, "#suggest-module-error")
    end

    test "fills the module with the picked one and closes the list", %{view: view} do
      type(view, %{module: "Dat"})
      pick(view, "#suggest-module-list [role=option][phx-value-pick='Date']")

      assert has_element?(view, "#config_module[value='Date']")
      refute has_element?(view, "#suggest-module-list")
      assert has_element?(view, "#suggest-function-list [role=option]")
    end
  end

  test "keeps a prefilled module cleared", %{conn: conn} do
    %{id: id} = create!()
    {:ok, _session} = configure()
    view = open(conn, id)

    view
    |> element("#session-edit")
    |> render_click()

    assert has_element?(view, "#config_module[value='Date']")

    type(view, %{module: ""})

    refute has_element?(view, "#config_module[value='Date']")
  end

  test "starts over when the form is opened again", %{view: view} do
    type(view, %{module: "Dat"})

    view
    |> element("#config-cancel")
    |> render_click()

    view
    |> element("#session-set-parameters")
    |> render_click()

    refute has_element?(view, "#suggest-module-list")
  end

  test "ignores picks and removals sent after the form closed", %{view: view} do
    view
    |> element("#config-cancel")
    |> render_click()

    render_click(view, "pick-suggestion", %{"kind" => "module", "pick" => "Date"})
    render_click(view, "remove-process", %{"pid" => "<0.1.0>"})

    refute has_element?(view, "#config-modal")
  end

  test "ignores a search that is not text", %{view: view} do
    render_change(view, "validate-config", %{
      "config" => %{"processes" => "pids"},
      "process_query" => %{"0" => "voy"}
    })

    refute has_element?(view, "#suggest-process-list")
  end

  describe "function suggestions" do
    test "asks for a loaded module first", %{view: view} do
      assert has_element?(view, "#suggest-function-no-module")

      type(view, %{module: "Nope.Missing"})

      assert has_element?(view, "#suggest-function-no-module")
    end

    test "lists the module's functions matching what is typed", %{view: view} do
      type(view, %{module: "Date"})

      assert has_element?(view, "#suggest-function-list [phx-value-pick='add/2']")

      type(view, %{module: "Date", function: "leap"})

      assert has_element?(
               view,
               "#suggest-function-list[data-answers='leap'] [phx-value-pick='leap_year?/1']"
             )

      refute has_element?(view, "#suggest-function-list [phx-value-pick='add/2']")

      type(view, %{module: "Date", function: "zzqqxxjj"})

      assert has_element?(view, "#suggest-function-empty")
    end

    test "takes a function written as a quoted atom", %{view: view} do
      type(view, %{module: "Date", function: ~s(:"leap)})

      assert has_element?(view, "#suggest-function-list [phx-value-pick='leap_year?/1']")
    end

    test "lists the functions of the module a configured session traces", %{conn: conn} do
      %{id: id} = create!()
      {:ok, _session} = configure()
      view = open(conn, id)

      view
      |> element("#session-edit")
      |> render_click()

      render_async(view)

      assert has_element?(view, "#suggest-function-list [phx-value-pick='leap_year?/1']")
    end

    test "fills the function and its arity with the picked one", %{view: view} do
      type(view, %{module: "Date", function: "leap"})
      pick(view, "#suggest-function-list [phx-value-pick='leap_year?/1']")

      assert has_element?(view, "#config_function[value='leap_year?']")
      assert has_element?(view, "#config_arity[value='1']")
      assert has_element?(view, "#config_scope_global[checked]")
    end

    test "marks a private function and traces local calls once it is picked", %{view: view} do
      type(view, %{module: "Voyager.Services.ModuleCatalog", function: "refresh"})

      assert has_element?(view, "#suggest-function-list [phx-value-pick='refresh/1']")
      refute has_element?(view, "#suggest-function-list [phx-value-pick='refresh/1'] .badge")

      type(view, %{module: "Voyager.Services.ModuleCatalog", function: "module_rank"})

      assert has_element?(view, "#suggest-function-list [phx-value-pick='module_rank/2'] .badge")

      pick(view, "#suggest-function-list [phx-value-pick='module_rank/2']")

      assert has_element?(view, "#config_function[value='module_rank']")
      assert has_element?(view, "#config_scope_local[checked]")
    end

    test "ignores a pick that is not among the listed functions", %{view: view} do
      type(view, %{module: "Date"})

      render_click(view, "pick-suggestion", %{"kind" => "function", "pick" => "nope/9"})
      render_click(view, "pick-suggestion", %{"kind" => "nope", "pick" => "x"})

      refute has_element?(view, "#config_function[value='nope']")
      refute has_element?(view, "#config_arity[value='9']")
    end

    test "hides another module's functions while the new module's load", %{view: view} do
      type(view, %{module: "Date"})

      assert has_element?(view, "#suggest-function-list [phx-value-pick='add/2']")

      test_pid = self()

      stub_remote_calls(fn ->
        send(test_pid, :lookup_waiting)
        receive(do: (:never_sent -> :ok))
      end)

      view
      |> form("#config-form", config: %{module: "DateTime"})
      |> render_change()

      assert_receive :lookup_waiting
      assert has_element?(view, "#suggest-function-loading")
      refute has_element?(view, "#suggest-function-list [role=option]")
    end

    test "says when the functions cannot be loaded", %{view: view} do
      type(view, %{module: "Date"})
      fail_remote_calls()

      type(view, %{module: "DateTime"})

      assert has_element?(view, "#suggest-function-error")
    end
  end

  test "lists, takes and saves modules and functions as Erlang writes them", %{view: view} do
    {:ok, :erlang} = TermSyntax.save_setting(:erlang)

    type(view, %{module: "Dat"})

    assert has_element?(view, ~s|#suggest-module-list [phx-value-pick="'Elixir.Date'"]|)

    type(view, %{module: "list"})

    assert has_element?(view, "#suggest-module-list [phx-value-pick='lists']")

    type(view, %{module: "'Elixir.Date'", function: "'leap"})
    pick(view, ~s|#suggest-function-list [phx-value-pick="'leap_year?'/1"]|)

    assert has_element?(view, ~s|#config_function[value="'leap_year?'"]|)

    view
    |> form("#config-form")
    |> put_submitter("#config-save")
    |> render_submit()

    settle(view)

    assert %{config: %{module: "Elixir.Date", function: "leap_year?", arity: 1}} = Tracer.active()

    view
    |> element("#session-edit")
    |> render_click()

    assert has_element?(view, ~s|#config_module[value="'Elixir.Date'"]|)
    assert has_element?(view, ~s|#config_function[value="'leap_year?'"]|)
  end

  describe "process suggestions" do
    setup do
      Process.register(self(), :voy_suggested_process)
      %{pid: Voyager.Pid.format(self())}
    end

    defp search(view, query), do: type(view, %{processes: "pids"}, %{process_query: query})

    test "finds a process by its registered name once two characters are typed", %{
      view: view,
      pid: pid
    } do
      refute has_element?(view, "#suggest-process-list")

      search(view, "v")

      refute has_element?(view, "#suggest-process-list")

      search(view, " voy_suggested")

      assert has_element?(
               view,
               "#suggest-process-list[data-answers='voy_suggested'] [phx-value-pick='#{pid}']",
               ":voy_suggested_process"
             )
    end

    test "finds a process by its pid", %{view: view, pid: pid} do
      search(view, pid)

      assert has_element?(view, "#suggest-process-list [phx-value-pick='#{pid}']")
      refute has_element?(view, "#suggest-process-list [phx-value-pick='#{pid}'] .badge")
    end

    test "finds a process by its name or pid as an inspected term shows them", %{
      view: view,
      pid: pid
    } do
      search(view, ":voy_suggested")

      assert has_element?(view, "#suggest-process-list [phx-value-pick='#{pid}']")

      search(view, "#PID#{pid}")
      pick(view, "#suggest-process-list [phx-value-pick='#{pid}']:not(:has(.badge))")

      assert has_element?(view, "#config_pids[value='#{pid}']")
      refute has_element?(view, "#suggest-process-list")
    end

    test "offers at most eight processes", %{view: view} do
      search(view, "<0.")

      assert has_element?(view, "#suggest-process-row-7")
      refute has_element?(view, "#suggest-process-row-8")
    end

    test "names a process as Erlang writes it", %{view: view, pid: pid} do
      {:ok, :erlang} = TermSyntax.save_setting(:erlang)

      search(view, "voy_suggested")

      row = "#suggest-process-list [phx-value-pick='#{pid}']"
      assert has_element?(view, row, "voy_suggested_process")
      refute has_element?(view, row, ":voy_suggested_process")
    end

    test "offers a pid typed in full that the search does not find", %{view: view} do
      {gone, ref} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^ref, :process, ^gone, _reason}
      pid = Voyager.Pid.format(gone)

      search(view, pid)
      pick(view, "#suggest-process-list [phx-value-pick='#{pid}']:has(.badge)")

      assert has_element?(view, "#config_pids[value='#{pid}']")
    end

    test "says when no process matches", %{view: view} do
      search(view, "zzqqxxjj")

      assert has_element?(view, "#suggest-process-empty")
    end

    test "says when the search is refused, and still takes a typed pid", %{view: view, pid: pid} do
      start_supervised!({RateLimiter, name: EmptyBucket, config: %{high_capacity: 0}})
      Application.put_env(:voyager, :rate_limiter, EmptyBucket)
      on_exit(fn -> Application.delete_env(:voyager, :rate_limiter) end)

      search(view, "voy_suggested")

      assert has_element?(view, "#suggest-process-error")

      search(view, pid)

      assert has_element?(view, "#suggest-process-list [phx-value-pick='#{pid}']")
    end

    test "adds the picked process once, with its name, and clears the search", %{
      view: view,
      pid: pid
    } do
      refute has_element?(view, "#config-pids-chips")

      for _twice <- 1..2 do
        search(view, "voy_suggested")
        pick(view, "#suggest-process-list [phx-value-pick='#{pid}']")
      end

      assert has_element?(
               view,
               "#suggest-process ~ #config-pids-chips li",
               ":voy_suggested_process"
             )

      assert has_element?(view, "#config_pids[value='#{pid}']")
      assert has_element?(view, "#process_query[value='']")
      refute has_element?(view, "#suggest-process-list")
    end

    test "removes a process from the selection", %{view: view, pid: pid} do
      search(view, "voy_suggested")
      pick(view, "#suggest-process-list [phx-value-pick='#{pid}']")

      assert has_element?(view, "#config_pids[value='#{pid}']")

      view
      |> element("#config-pids-chips button[phx-value-pid='#{pid}']")
      |> render_click()

      refute has_element?(view, "#config-pids-chips")
      refute has_element?(view, "#config_pids[value='#{pid}']")
    end

    test "shows a pid listed twice once, and removes it whole", %{view: view} do
      type(view, %{processes: "pids", pids: "<0.1.0>, <0.1.0>"})

      view
      |> element("#config-pids-chips button[phx-value-pid='<0.1.0>']")
      |> render_click()

      refute has_element?(view, "#config-pids-chips")
    end

    test "saves the picked processes", %{view: view, pid: pid} do
      type(view, %{module: "Date", function: "leap_year?", arity: "1"})
      search(view, "voy_suggested")
      pick(view, "#suggest-process-list [phx-value-pick='#{pid}']")

      view
      |> form("#config-form")
      |> put_submitter("#config-save")
      |> render_submit()

      settle(view)

      refute has_element?(view, "#config-modal")
      assert %{config: %{processes: :pids, pids: [^pid]}} = Tracer.active()
    end

    test "shows the processes a configured session traces", %{conn: conn, pid: pid} do
      %{id: id} = create!()
      {:ok, _session} = configure(%{processes: :pids, pids: [pid]})
      view = open(conn, id)

      view
      |> element("#session-edit")
      |> render_click()

      assert has_element?(view, "#config-pids-chips button[phx-value-pid='#{pid}']")
    end
  end
end
