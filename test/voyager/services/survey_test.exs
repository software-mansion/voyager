defmodule Voyager.Services.SurveyTest do
  # async: false because concurrent Settings writes hit SQLite's "Database busy".
  use Voyager.DataCase, async: false

  alias Voyager.Services.Survey
  alias Voyager.Telemetry
  alias Voyager.Telemetry.InstallId

  test "posts the answers to the website and marks this version completed only on success" do
    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 502, ""))
    assert Survey.submit(%{rating: "5"}) == {:error, {:http_status, 502}}

    Req.Test.stub(Survey, &Plug.Conn.send_resp(&1, 200, "<html>Log in to Wi-Fi</html>"))
    assert Survey.submit(%{rating: "5"}) == {:error, {:http_status, 200}}
    refute Survey.completed?()

    stub_website()

    assert :ok =
             Survey.submit(%{
               rating: "3",
               features: ["No runtime charts"],
               reasons_other: "Tracing",
               feedback: "Nice"
             })

    assert_receive {:request, "/api/survey", payload}
    assert payload["choices"]["rating"] == ["3"]
    assert payload["choices"]["features"] == ["No runtime charts"]
    assert payload["other"] == %{"reasons" => "Tracing"}
    assert payload["feedback"] == "Nice"
    assert payload["app"]["version"] == Voyager.version()
    assert Survey.completed?()
  end

  test "sends the install id only while telemetry is enabled" do
    on_exit(fn -> Telemetry.set_enabled(true) end)
    stub_website()

    assert Telemetry.enabled?()
    assert :ok = Survey.submit(%{rating: "5"})
    assert_receive {:request, _path, %{"app" => %{"install_id" => install_id}}}
    assert install_id == InstallId.get()

    {:ok, _setting} = Telemetry.set_enabled(false)
    assert :ok = Survey.submit(%{rating: "5"})
    assert_receive {:request, _path, %{"app" => %{"install_id" => ""}}}
  end

  defp stub_website do
    test_pid = self()

    Req.Test.stub(Survey, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:request, conn.request_path, Jason.decode!(body)})
      Req.Test.json(conn, %{ok: true})
    end)
  end
end
