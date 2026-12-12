defmodule Voyager.E2E.ThemeTest do
  use Voyager.E2E.Case, async: true, project: "theme"

  @auto ~s|#theme-setting [data-phx-theme="system"]|
  @light ~s|#theme-setting [data-phx-theme="light"]|
  @dark ~s|#theme-setting [data-phx-theme="dark"]|

  describe "Theme" do
    @describetag Test.use(color_scheme: :light)

    setup %{page: page} do
      Page.goto!(page, "/settings")
      wait_for_live_view(page)
      :ok
    end

    test "is dark until another theme is picked", %{page: page} do
      Expect.to_have_attribute!(Page.locator(page, "html"), "data-theme", "dark")
      Expect.to_have_class!(Page.locator(page, @dark), ~r/btn-primary/)
    end

    test "Auto follows the OS and survives a reload", %{page: page} do
      html = Page.locator(page, "html")

      page |> Page.locator(@auto) |> Locator.click!()
      Expect.to_have_attribute!(html, "data-theme", "light")
      Expect.to_have_class!(Page.locator(page, @auto), ~r/btn-primary/)

      Page.reload!(page)
      wait_for_live_view(page)
      Expect.to_have_attribute!(html, "data-theme", "light")
      Expect.to_have_class!(Page.locator(page, @auto), ~r/btn-primary/)

      Page.emulate_media!(page, color_scheme: :dark)
      Expect.to_have_attribute!(html, "data-theme", "dark")
    end

    test "a picked theme survives a reload", %{page: page} do
      html = Page.locator(page, "html")

      page |> Page.locator(@light) |> Locator.click!()
      Expect.to_have_attribute!(html, "data-theme", "light")

      Page.reload!(page)
      wait_for_live_view(page)
      Expect.to_have_attribute!(html, "data-theme", "light")
      Expect.to_have_class!(Page.locator(page, @light), ~r/btn-primary/)
    end
  end
end
