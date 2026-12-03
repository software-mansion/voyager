defmodule VoyagerWeb.Components.ComingSoon do
  @moduledoc """
  Shared placeholder card for the coming-soon pages.
  """

  use VoyagerWeb, :html

  @voyager_website_url "https://voyager.swmansion.com/"

  attr :title, :string, required: true
  attr :description, :string, required: true
  attr :icon, :string, required: true

  def panel(assigns) do
    assigns = assign(assigns, :voyager_website_url, @voyager_website_url)

    ~H"""
    <div
      id="coming-soon-panel"
      class="mx-auto flex h-full max-w-screen-2xl flex-col items-center justify-center p-6 sm:p-8"
    >
      <div class="border-base-300 bg-base-100 relative flex w-full max-w-xl flex-col items-center gap-4 rounded-2xl border p-10 text-center shadow-sm">
        <span class="badge badge-primary badge-soft badge-sm absolute top-4 right-4">
          Coming soon
        </span>

        <div class="bg-primary/10 size-16 flex items-center justify-center rounded-full">
          <.icon name={@icon} class="text-primary size-7" />
        </div>

        <h1 class="text-xl font-semibold">{@title}</h1>

        <p class="text-base-content/70 max-w-sm text-sm">{@description}</p>

        <a
          href={@voyager_website_url}
          target="_blank"
          rel="noopener noreferrer"
          class="btn btn-primary btn-sm mt-2 shadow-none"
        >
          See our website
        </a>
      </div>
    </div>
    """
  end
end
