defmodule VoyagerWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use VoyagerWeb, :html

  embed_templates "layouts/*"

  alias Voyager.NodeSession.Session
  alias VoyagerWeb.Components.SurveyComponents

  @doc """
  Renders the connect layout — bare full-screen wrapper with no application
  chrome. Used by the connection screen.
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  def connect(assigns) do
    assigns = assign_popups(assigns)

    ~H"""
    {@inner_content}
    <.flash_group flash={@flash} />
    <.onboarding_modal show={assigns[:show_onboarding?]} />
    <.app_update_modal :if={@show_update?} update={assigns[:app_update]} />
    <.survey_popup
      show={@show_survey?}
      queued={@survey_popup == :queued}
      survey={@survey}
      form={@survey_form}
      status={@survey_status}
      return_focus="#connect-title"
    />
    """
  end

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :session, Session, required: true

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://hexdocs.pm/phoenix/scopes.html)"

  def app(assigns) do
    assigns = assign_popups(assigns)

    ~H"""
    <.flash_group flash={@flash} />
    <VoyagerWeb.Components.Shell.shell
      active_nav={assigns[:active_nav]}
      session={@session}
      mcp_agents={assigns[:mcp_agents]}
      tracing_session={assigns[:tracing_session]}
      survey_nudge={@survey_nudge}
    >
      {@inner_content}
    </VoyagerWeb.Components.Shell.shell>
    <SurveyComponents.feedback_modal
      :if={@feedback_open?}
      survey?={@survey != nil}
      on_survey="open-survey"
      on_close="close-feedback"
    />
    <.survey_popup
      show={@show_survey?}
      queued={@survey_popup == :queued}
      survey={@survey}
      form={@survey_form}
      status={@survey_status}
      return_focus="#sidebar-feedback"
    />
    <.onboarding_modal show={assigns[:show_onboarding?]} />
    <.app_update_modal :if={@show_update?} update={assigns[:app_update]} />
    """
  end

  attr :show, :boolean, required: true
  attr :queued, :boolean, required: true
  attr :survey, :map, default: nil
  attr :form, Phoenix.HTML.Form, required: true
  attr :status, :atom, required: true
  attr :return_focus, :string, required: true

  defp survey_popup(assigns) do
    ~H"""
    <SurveyComponents.survey_gate :if={@queued} on_open="open-queued-survey" />
    <SurveyComponents.survey_modal
      :if={@show}
      survey={@survey}
      form={@form}
      status={@status}
      on_change="validate-survey"
      on_submit="submit-survey"
      on_close="close-survey"
      on_shown="survey-shown"
      return_focus={@return_focus}
    />
    """
  end

  # An update popup and the survey can open over each other; whichever reached the screen first stays.
  defp assign_popups(assigns) do
    popup = assigns[:survey_popup]

    assign(assigns,
      show_survey?:
        popup == :shown or (popup == :open and not app_update_popup?(assigns[:app_update])),
      show_update?: !assigns[:show_onboarding?] and popup != :shown and !assigns[:feedback_open?]
    )
  end

  @doc """
  Renders the settings layout - the app topbar without its settings link, and no
  sidebar. Used by the settings screen, reachable from both the connect panel and
  the app navbar.
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  def settings(assigns) do
    ~H"""
    <.flash_group flash={@flash} />
    <div class="bg-base-200 flex h-full flex-col overflow-hidden">
      <VoyagerWeb.Components.Shell.topbar
        session={assigns[:session]}
        tracing_session={assigns[:tracing_session]}
        settings_link?={false}
      />
      <main class="flex-1 overflow-y-auto">
        {@inner_content}
      </main>
    </div>
    <.onboarding_modal show={assigns[:show_onboarding?]} />
    <.app_update_modal update={assigns[:app_update]} />
    """
  end

  defp app_update_popup?(update),
    do:
      match?(
        %{popup?: true, status: status} when status in [:available, :installing, :failed],
        update
      )

  @doc """
  Renders the popup offering the desktop app update announced by the Tauri shell.
  Its buttons send `"install-app-update"` and `"dismiss-app-update"`, handled by
  `VoyagerWeb.Hooks.AppUpdateHook`.
  """
  attr :update, :map, default: nil

  def app_update_modal(assigns) do
    ~H"""
    <div
      :if={app_update_popup?(@update)}
      id="app-update-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="app-update-modal-title"
      class="modal modal-open"
    >
      <div class="modal-box border-base-300 max-w-md border shadow-2xl">
        <div class="mb-4 flex items-center gap-3">
          <div class={[
            "rounded-box size-11 flex shrink-0 items-center justify-center",
            if(@update.status == :failed,
              do: "bg-error text-error-content",
              else: "bg-primary text-primary-content"
            )
          ]}>
            <.icon
              name={if(@update.status == :failed, do: "icon-circle-alert", else: "icon-download")}
              class="size-5"
            />
          </div>
          <h2
            id="app-update-modal-title"
            class="text-base-content text-lg font-semibold tracking-tight"
          >
            {app_update_title(@update)}
          </h2>
        </div>

        <p class="text-base-content/70 text-sm">
          <%= if @update.status == :failed do %>
            The update could not be downloaded or installed. Check your connection and try again.
          <% else %>
            Voyager v{@update.version} is ready to install. The app restarts once the update is in place.
          <% end %>
        </p>

        <div class="modal-action">
          <button
            :if={@update.status != :installing}
            type="button"
            id="dismiss-app-update"
            phx-click="dismiss-app-update"
            class="btn btn-ghost"
          >
            Not now
          </button>
          <.update_button
            id="install-app-update"
            event="install-app-update"
            icon="icon-download"
            label={app_update_action(@update)}
            busy?={@update.status == :installing}
          />
        </div>
      </div>
    </div>
    """
  end

  defp app_update_title(%{status: :available}), do: "Update available"
  defp app_update_title(%{status: :installing}), do: "Installing update"
  defp app_update_title(%{status: :failed}), do: "Update failed"

  defp app_update_action(%{status: :installing}), do: "Updating…"
  defp app_update_action(%{status: :failed}), do: "Retry"
  defp app_update_action(_update), do: "Update now"

  @doc """
  Renders an update action button whose icon turns into a spinner while `busy?`,
  so the button keeps its width.
  """
  attr :id, :string, required: true
  attr :event, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :busy?, :boolean, default: false

  def update_button(assigns) do
    ~H"""
    <button type="button" id={@id} phx-click={@event} disabled={@busy?} class="btn btn-primary">
      <.icon :if={!@busy?} name={@icon} class="size-4" />
      <span :if={@busy?} class="loading loading-spinner loading-xs"></span>
      {@label}
    </button>
    """
  end

  def dev_banner(assigns) do
    assigns = assign(assigns, :dev_build?, Application.get_env(:voyager, :dev_build?, false))

    ~H"""
    <div
      :if={@dev_build?}
      id="dev-build-banner"
      role="status"
      class="bg-warning-bg text-warning-content border-warning/30 tracking-label font-mono flex flex-none items-center justify-center gap-2 border-b px-4 py-2 text-xs uppercase"
    >
      <.icon name="icon-circle-alert" class="text-warning size-3.5" /> Dev Build
    </div>
    """
  end

  @doc """
  Renders the first-launch popup informing users about anonymous telemetry
  collection and linking to the Terms of Service. Dismissed via the
  `"dismiss-onboarding"` event, handled by `VoyagerWeb.Hooks.OnboardingHook`.
  """
  attr :show, :boolean, default: false

  def onboarding_modal(assigns) do
    assigns =
      assign(assigns, :terms_of_service_url, Application.get_env(:voyager, :terms_of_service_url))

    ~H"""
    <div
      :if={@show}
      id="onboarding-modal"
      role="dialog"
      aria-modal="true"
      aria-labelledby="onboarding-modal-title"
      class="modal modal-open"
    >
      <div class="modal-box border-base-300 max-w-xl border shadow-2xl">
        <div class="mb-4 flex items-center gap-3">
          <div class="bg-info text-info-content rounded-box size-11 flex shrink-0 items-center justify-center">
            <.icon name="icon-info" class="size-5" />
          </div>
          <h2
            id="onboarding-modal-title"
            class="text-base-content text-lg font-semibold tracking-tight"
          >
            Help improve Voyager
          </h2>
        </div>

        <div class="text-base-content/70 flex flex-col gap-3 text-sm">
          <p>
            Voyager collects anonymous usage and diagnostic telemetry to help us improve the product.
          </p>
          <p>
            No data from your connected BEAM nodes is collected as part of this telemetry. You can disable telemetry at any time in <.link
              navigate={~p"/settings"}
              class="link link-primary"
            >Settings</.link>.
          </p>
          <p>
            By continuing, you acknowledge and agree to our <.link
              href={@terms_of_service_url}
              target="_blank"
              rel="noopener noreferrer"
              class="link link-primary"
            >
              Terms of Service
            </.link>.
          </p>
        </div>

        <div class="modal-action">
          <button
            type="button"
            id="onboarding-continue"
            phx-click="dismiss-onboarding"
            class="btn btn-primary"
          >
            Continue
          </button>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages to display"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} class="toast toast-top toast-end z-50" aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title="We can't find the internet"
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        "Attempting to reconnect"
        <.icon name="icon-rotate-cw" class="size-3 ml-1 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title="Something went wrong!"
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        "Attempting to reconnect"
        <.icon name="icon-rotate-cw" class="size-3 ml-1 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end
end
