defmodule VoyagerWeb.TracingSessionLive.Suggestions do
  @moduledoc """
  Owns the `suggestions` assign of the session parameters form: the modules, functions and
  processes matching what is typed, the process `query` and the registered names (`labels`)
  of the processes picked. A list is `nil` while closed, `:loading`, `:error` or its rows;
  the functions are `:no_module` until the typed module is a loaded one. `answers` holds the
  text each list's rows answer, which lags behind the input while a lookup runs.

  Lookups run as `{:suggestions, list}` async tasks; the LiveView passes their results to
  `loaded/3`.
  """

  import Phoenix.Component
  import Phoenix.LiveView

  alias Phoenix.HTML.Form
  alias Phoenix.LiveView.Socket
  alias Voyager.Agent
  alias Voyager.Services.ModuleCatalog
  alias Voyager.Services.ProcessList
  alias Voyager.Services.RateLimiter
  alias Voyager.Services.Tracer.Config
  alias VoyagerWeb.Formatters
  alias VoyagerWeb.FormSchemas.TraceConfigParams

  @lists [:modules, :functions, :processes]
  @closed %{
    modules: nil,
    functions: :no_module,
    processes: nil,
    query: "",
    labels: %{},
    answers: %{}
  }
  @limit 10
  # The process list opens upwards, and a longer one would cover the Module field.
  @process_limit 8
  # A shorter query matches most pids, and every search walks all the node's processes.
  @min_query 2

  @type row :: %{
          required(:value) => String.t(),
          required(:fill) => String.t(),
          required(:hint) => String.t() | nil,
          required(:note) => String.t() | nil,
          optional(:arity) => arity(),
          optional(:private?) => boolean()
        }

  @spec init(Socket.t()) :: Socket.t()
  def init(socket), do: assign(socket, :suggestions, @closed)

  @doc "Starts over for a form that has just opened."
  @spec open(Socket.t(), Form.t()) :: Socket.t()
  def open(socket, form) do
    @lists
    |> Enum.reduce(socket, &cancel_async(&2, {:suggestions, &1}))
    |> init()
    |> lookup_functions(text(form[:module]), text(form[:function]))
  end

  @doc """
  Looks up again the lists whose text differs between the `before` form and `form`, and the
  processes when `query` is a new one.
  """
  @spec typed(Socket.t(), Form.t(), Form.t(), term()) :: Socket.t()
  def typed(socket, before, form, query) do
    module = text(form[:module])
    function = text(form[:function])
    module? = text(before[:module]) != module
    function? = module? or text(before[:function]) != function

    socket = if module?, do: socket |> lookup_modules(module) |> forget_functions(), else: socket
    socket = if function?, do: lookup_functions(socket, module, function), else: socket
    lookup_processes(socket, query)
  end

  @doc "The form params a picked row sets. A pick the lists cannot explain sets none."
  @spec pick(Socket.t(), Form.t(), String.t(), String.t()) :: {map(), Socket.t()}
  def pick(socket, form, "module", module) do
    socket =
      socket
      |> close(:modules)
      |> forget_functions()
      |> lookup_functions(module, text(form[:function]))

    {%{"module" => module}, socket}
  end

  def pick(%{assigns: %{suggestions: %{functions: rows}}} = socket, form, "function", value)
      when is_list(rows) do
    case Enum.find(rows, &(&1.value == value)) do
      %{fill: name, arity: arity, private?: private?} ->
        params = %{"function" => name, "arity" => Integer.to_string(arity)}

        # Rows left answering the typed text would never match the filled name, so Enter would wait.
        socket = lookup_functions(socket, text(form[:module]), name)
        # A global trace never sees a private function: only calls from other modules match.
        {if(private?, do: Map.put(params, "scope", "local"), else: params), socket}

      nil ->
        {%{}, socket}
    end
  end

  def pick(socket, form, "process", pid) do
    %{processes: rows, labels: labels} = socket.assigns.suggestions

    labels =
      case is_list(rows) && Enum.find(rows, &(&1.value == pid)) do
        %{hint: name} when is_binary(name) -> Map.put(labels, pid, name)
        _unnamed_or_unlisted -> labels
      end

    socket =
      socket
      |> put(:labels, labels)
      |> put(:query, "")
      |> close(:processes)

    {%{"pids" => TraceConfigParams.update_pids(form[:pids].value, &(&1 ++ [pid]))}, socket}
  end

  def pick(socket, _form, _kind, _value), do: {%{}, socket}

  @spec loaded(Socket.t(), atom(), {:ok, {String.t(), [row()] | atom()}} | {:exit, term()}) ::
          Socket.t()
  def loaded(socket, _list, {:exit, {:shutdown, :cancel}}), do: socket

  def loaded(socket, list, {:ok, {text, rows}}) do
    socket
    |> put(list, rows)
    |> put(:answers, Map.put(socket.assigns.suggestions.answers, list, text))
  end

  def loaded(socket, list, {:exit, _reason}), do: put(socket, list, :error)

  defp lookup_modules(socket, ""), do: close(socket, :modules)

  defp lookup_modules(socket, typed) do
    node = socket.assigns.session.node
    lookup(socket, :modules, typed, fn -> modules(node, typed) end)
  end

  defp modules(node, typed) do
    case ModuleCatalog.modules(node, bare(typed)) do
      {:ok, entries} ->
        entries
        |> Stream.reject(&(&1.traceability == :refused))
        |> Enum.take(@limit)
        |> Enum.map(fn %{name: name, traceability: traceability} ->
          module = TraceConfigParams.typed_module(name)

          %{
            value: module,
            fill: module,
            hint: nil,
            note: if(traceability == :hot, do: "selected pids only")
          }
        end)

      {:error, _reason} ->
        :error
    end
  end

  # Another module's functions must not be picked for the new one while its own load.
  defp forget_functions(socket), do: put(socket, :functions, :loading)

  defp lookup_functions(socket, typed, filter) do
    case Config.module_name(typed) do
      nil ->
        socket
        |> close(:functions)
        |> put(:functions, :no_module)

      module_name ->
        node = socket.assigns.session.node
        lookup(socket, :functions, filter, fn -> functions(node, module_name, filter) end)
    end
  end

  # The catalog holds the atom, so the typed name never has to become one.
  defp functions(node, module_name, filter) do
    with {:ok, modules} <- ModuleCatalog.modules(node),
         %{module: module} <- Enum.find(modules, &(&1.name == module_name)),
         {:ok, entries} <- ModuleCatalog.functions(node, module, bare(filter)) do
      for %{name: name, arity: arity, exported?: exported?} <- Enum.take(entries, @limit) do
        function = TraceConfigParams.typed_function(Atom.to_string(name))

        %{
          value: "#{function}/#{arity}",
          fill: function,
          arity: arity,
          private?: not exported?,
          hint: nil,
          note: if(not exported?, do: "private")
        }
      end
    else
      nil -> :no_module
      {:error, _reason} -> :error
    end
  end

  defp lookup_processes(%{assigns: %{suggestions: %{query: shown}}} = socket, query)
       when not is_binary(query) or query == shown,
       do: socket

  defp lookup_processes(socket, query) do
    socket = put(socket, :query, query)
    search = String.trim(query)

    if String.length(search) < @min_query do
      close(socket, :processes)
    else
      node = socket.assigns.session.node
      lookup(socket, :processes, search, fn -> processes(node, search) end)
    end
  end

  # A pid typed in full can always be added: the search may fail or leave its process out.
  defp processes(node, search) do
    search =
      search
      |> String.trim_leading("#PID")
      |> bare()
      |> String.replace(~r/\A\d+\.\d+\.\d+\z/, "<\\0>")

    typed = for pid <- [search], Voyager.Pid.parse(pid), do: process_row(pid, nil, "as typed")

    # The node knows its processes by the `<0.X.Y>` form only.
    case found_processes(node, local_pid(search)) do
      :error when typed == [] -> :error
      :error -> typed
      found -> Enum.uniq_by(found ++ typed, &local_pid(&1.value))
    end
  end

  defp local_pid(pid), do: Voyager.Pid.format(pid, :local)

  defp found_processes(node, search) do
    scan = fn ->
      ProcessList.top(
        node,
        [:registered_name],
        :memory,
        @process_limit,
        Agent.default_timeout(),
        :desc,
        search
      )
    end

    case RateLimiter.run(:high, scan) do
      {:ok, {:ok, {entries, _scanned}}, _elapsed_us} ->
        for %{pid: pid} = entry <- entries,
            do:
              process_row(Voyager.Pid.format(pid), registered_name(entry[:registered_name]), nil)

      _failed_or_rate_limited ->
        :error
    end
  end

  defp process_row(pid, name, note), do: %{value: pid, fill: "", hint: name, note: note}

  # The agent sends `[]` for a process with no name.
  defp registered_name(name) when is_atom(name) and not is_nil(name),
    do: Formatters.format_term(name)

  defp registered_name(_unregistered), do: nil

  # A name as the catalog and the node hold it: a whole quoted atom read like a function name,
  # the start of one without the colon and quotes of either syntax.
  defp bare(typed) do
    with ^typed <- Config.function_name(typed) do
      typed |> String.trim_leading(":") |> String.trim("\"") |> String.trim("'")
    end
  end

  # The shown rows stay until the new ones arrive, so the list does not blink on every key.
  defp lookup(socket, list, text, fun) do
    shown = socket.assigns.suggestions[list]

    socket
    |> put(list, if(is_list(shown), do: shown, else: :loading))
    |> cancel_async({:suggestions, list})
    |> start_async({:suggestions, list}, fn -> {text, fun.()} end)
  end

  defp close(socket, list) do
    socket
    |> cancel_async({:suggestions, list})
    |> put(list, nil)
  end

  defp put(socket, list, value),
    do: assign(socket, :suggestions, Map.put(socket.assigns.suggestions, list, value))

  defp text(%Phoenix.HTML.FormField{value: value}) when is_binary(value), do: String.trim(value)
  defp text(_field), do: ""
end
