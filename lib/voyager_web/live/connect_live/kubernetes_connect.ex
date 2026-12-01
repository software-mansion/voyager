defmodule VoyagerWeb.ConnectLive.KubernetesConnect do
  use VoyagerWeb, :live_component

  alias Voyager.NodeSession
  alias Voyager.NodeSession.ConnectError
  alias Voyager.NodeSession.Connectors.Kubernetes
  alias Voyager.Services.Kubectl
  alias VoyagerWeb.ConnectComponents
  alias VoyagerWeb.FormSchemas.KubernetesConnectionParams

  @impl true
  def mount(socket) do
    socket
    |> assign(:form, k8s_form(%{}))
    |> assign(:contexts, [])
    |> assign(:namespaces, [])
    |> assign(:pod_options, [])
    |> assign(:loaded, %{})
    |> assign(:list_error, nil)
    |> assign(:show_advanced, false)
    |> start_async(:contexts, &Kubectl.contexts/0)
    |> ok()
  end

  @impl true
  def update(assigns, socket) do
    socket
    |> assign(:id, assigns.id)
    |> assign(:disabled?, assigns.disabled?)
    |> assign(:connecting?, assigns.connecting?)
    |> ok()
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(
        assigns,
        :current_name_type,
        to_string(assigns.form[:name_type].value || "longnames")
      )

    ~H"""
    <div id={@id}>
      <.form
        for={@form}
        id="k8s-connect-form"
        phx-target={@myself}
        phx-change="validate"
        phx-submit="connect"
        class={["flex flex-col gap-4", @disabled? && "pointer-events-none"]}
      >
        <p :if={@list_error} id="k8s-list-error" role="alert" class="text-error text-xs">
          {@list_error}
        </p>

        <div>
          <.field_label field={@form[:context]} label="Context" />
          <.select
            field={@form[:context]}
            options={Enum.map(@contexts, & &1.name)}
            disabled={@disabled?}
            class="w-full"
          />
        </div>

        <ConnectComponents.form_field
          :if={@namespaces == :forbidden}
          field={@form[:namespace]}
          label="Namespace"
          phx-debounce="blur"
          disabled={@disabled?}
        />
        <div :if={@namespaces != :forbidden}>
          <.field_label field={@form[:namespace]} label="Namespace" />
          <.select
            field={@form[:namespace]}
            options={@namespaces}
            disabled={@disabled?}
            class="w-full"
          />
        </div>

        <div>
          <.field_label field={@form[:pod]} label="Pod" />
          <.select field={@form[:pod]} options={@pod_options} disabled={@disabled?} class="w-full" />
        </div>

        <ConnectComponents.form_field
          field={@form[:node_name]}
          label="Node name"
          placeholder="my_app@10.42.0.16"
          disabled={@disabled?}
        >
          <:trailing>
            <ConnectComponents.name_type_toggle
              name="k8s[name_type]"
              value={@current_name_type}
              disabled={@disabled?}
            />
          </:trailing>
        </ConnectComponents.form_field>

        <ConnectComponents.form_field
          field={@form[:cookie]}
          label="Cookie"
          type="password"
          disabled={@disabled?}
        />

        <div>
          <button
            type="button"
            id="k8s-advanced-toggle"
            phx-target={@myself}
            phx-click="toggle_advanced"
            class="font-mono tracking-label text-base-content/70 inline-flex cursor-pointer select-none items-center gap-1 text-xs uppercase transition-colors hover:text-base-content/90"
          >
            Advanced
            <.icon
              name="icon-chevron-right"
              class={["size-3.5 transition-transform", @show_advanced && "rotate-90"]}
            />
          </button>
          <div
            id="k8s-advanced"
            class={[
              "border-base-content/20 mt-3 rounded-lg border p-4",
              not @show_advanced && "hidden"
            ]}
          >
            <ConnectComponents.form_field
              field={@form[:dist_port]}
              label="Distribution port"
              type="number"
              min="1"
              max="65535"
              placeholder="from epmd"
              disabled={@disabled?}
            />
          </div>
        </div>

        <ConnectComponents.connect_submit
          id="k8s-connect-btn"
          icon="icon-network"
          label="Connect"
          loading_label="Connecting…"
          loading={@connecting?}
          disabled={@disabled?}
        />
      </.form>

      <p class="font-mono tracking-snug text-base-content/70 mt-6 text-center text-xs">
        Pods via kubectl port-forward
      </p>
    </div>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true

  defp field_label(assigns) do
    ~H"""
    <label
      id={"#{@field.id}-label"}
      for={@field.id}
      class="font-mono tracking-label text-base-content/70 mb-1.5 block text-xs uppercase"
    >
      {@label}
    </label>
    """
  end

  @impl true
  def handle_event("validate", %{"k8s" => params}, socket) do
    params = reset_on_context_change(params, socket.assigns)

    socket
    |> assign(:form, k8s_form(params))
    |> load_lists(params)
    |> noreply()
  end

  def handle_event("toggle_advanced", _params, socket) do
    {:noreply, update(socket, :show_advanced, &(!&1))}
  end

  def handle_event("connect", %{"k8s" => params}, socket) do
    changeset = KubernetesConnectionParams.changeset(params)

    case Ecto.Changeset.apply_action(changeset, :insert) do
      {:ok, %KubernetesConnectionParams{} = p} ->
        socket
        |> assign(:form, to_form(changeset, as: :k8s))
        |> start_async(:connect, fn -> connect(p) end)
        |> noreply()

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, as: :k8s))}
    end
  end

  @impl true
  def handle_async(:contexts, {:ok, {:ok, contexts, current}}, socket) do
    params =
      case Enum.find(contexts, &(&1.name == current)) || List.first(contexts) do
        nil -> %{}
        context -> %{"context" => context.name, "namespace" => context.namespace}
      end

    socket
    |> assign(:contexts, contexts)
    |> assign(:form, k8s_form(params))
    |> load_lists(params)
    |> noreply()
  end

  def handle_async(:namespaces, {:ok, {:ok, namespaces}}, socket) do
    {:noreply, assign(socket, :namespaces, namespaces)}
  end

  def handle_async(:namespaces, {:ok, {:error, {:kubectl_forbidden, _}}}, socket) do
    {:noreply, assign(socket, :namespaces, :forbidden)}
  end

  def handle_async(:pods, {:ok, {:ok, pods}}, socket) do
    socket
    |> assign(:pod_options, Enum.map(pods, &{"#{&1.name} · #{&1.phase}", &1.name}))
    |> assign(:list_error, nil)
    |> noreply()
  end

  def handle_async(:connect, {:ok, :ok}, socket) do
    {:noreply, redirect(socket, to: ~p"/open")}
  end

  def handle_async(:connect, {:ok, {:error, reason}}, socket) do
    {:noreply, put_connect_error(socket, reason)}
  end

  def handle_async(:connect, {:exit, _reason}, socket) do
    {:noreply, put_connect_error(socket, :unexpected_exit)}
  end

  def handle_async(_list, {:ok, {:error, reason}}, socket) do
    {:noreply, assign(socket, :list_error, ConnectError.message(reason))}
  end

  def handle_async(_list, {:exit, _reason}, socket) do
    {:noreply, assign(socket, :list_error, ConnectError.message(:unexpected_exit))}
  end

  defp connect(%KubernetesConnectionParams{} = p) do
    NodeSession.connect_via(Kubernetes, p.node_name, p.cookie,
      context: p.context,
      namespace: p.namespace,
      pod: p.pod,
      name_type: p.name_type,
      dist_port: p.dist_port
    )
  end

  defp reset_on_context_change(%{"context" => context} = params, assigns) do
    if context == assigns.form.params["context"] do
      params
    else
      namespace =
        Enum.find_value(assigns.contexts, "default", &(&1.name == context && &1.namespace))

      Map.merge(params, %{"namespace" => namespace, "pod" => ""})
    end
  end

  defp reset_on_context_change(params, _assigns), do: params

  defp load_lists(socket, %{"context" => context} = params) when context != "" do
    namespace = Map.get(params, "namespace", "")

    socket
    |> maybe_load(:namespaces, context, fn -> Kubectl.namespaces(context) end)
    |> maybe_load(:pods, {context, namespace}, fn -> Kubectl.pods(context, namespace) end)
  end

  defp load_lists(socket, _params), do: socket

  defp maybe_load(socket, :pods, {_context, ""}, _fun), do: socket

  defp maybe_load(socket, list, key, fun) do
    if socket.assigns.loaded[list] == key do
      socket
    else
      socket
      |> update(:loaded, &Map.put(&1, list, key))
      |> start_async(list, fun)
    end
  end

  defp put_connect_error(socket, reason) do
    form =
      socket.assigns.form.params
      |> KubernetesConnectionParams.changeset()
      |> Ecto.Changeset.add_error(:node_name, ConnectError.message(reason))
      |> Map.put(:action, :insert)
      |> to_form(as: :k8s)

    assign(socket, :form, form)
  end

  defp k8s_form(params),
    do: params |> KubernetesConnectionParams.changeset() |> to_form(as: :k8s)
end
