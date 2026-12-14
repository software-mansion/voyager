defmodule VoyagerWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use VoyagerWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint VoyagerWeb.Endpoint

      use VoyagerWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import VoyagerWeb.ConnCase
    end
  end

  setup tags do
    Voyager.DataCase.setup_sandbox(tags)
    # Every app page fetches the survey on mount; a test that needs it stubs the website.
    Req.Test.stub(Voyager.Services.Survey, &Plug.Conn.send_resp(&1, 503, ""))
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
