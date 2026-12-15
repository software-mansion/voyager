defmodule Voyager.ApplicationTest do
  # async: false because it changes the :voyager Repo env that other tests read.
  use ExUnit.Case, async: false

  @moduletag :tmp_dir

  test "start/2 fails when a damaged data file cannot be set aside", %{tmp_dir: dir} do
    path = Path.join(dir, "voyager.db")
    File.write!(path, :crypto.strong_rand_bytes(65_536))
    File.chmod!(dir, 0o555)
    on_exit(fn -> File.chmod!(dir, 0o755) end)
    repo_config = Application.fetch_env!(:voyager, Voyager.Repo)
    Application.put_env(:voyager, Voyager.Repo, Keyword.put(repo_config, :database, path))
    on_exit(fn -> Application.put_env(:voyager, Voyager.Repo, repo_config) end)

    assert Voyager.Application.start(:normal, []) == {:error, :eacces}
  end
end
