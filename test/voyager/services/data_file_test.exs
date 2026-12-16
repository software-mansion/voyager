defmodule Voyager.Services.DataFileTest do
  use ExUnit.Case, async: true

  alias Exqlite.Sqlite3
  alias Voyager.Services.DataFile

  @moduletag :tmp_dir

  @page_size 4096

  describe "set_aside_if_damaged/1" do
    test "sets a file of random bytes aside with its -wal and -shm files", %{tmp_dir: dir} do
      path = Path.join(dir, "voyager.db")
      File.write!(path, :crypto.strong_rand_bytes(65_536))
      File.write!(path <> "-wal", "old wal")
      File.write!(path <> "-shm", "")

      assert {:set_aside, copy} = DataFile.set_aside_if_damaged(path)

      assert copy =~ ~r"/voyager\.db\.damaged-\d{8}T\d{6}Z$"
      assert dir_files(dir) == Enum.map(["", "-shm", "-wal"], &(Path.basename(copy) <> &1))
      assert File.read!(copy <> "-wal") == "old wal"
    end

    test "leaves a healthy data file alone", %{tmp_dir: dir} do
      path = Path.join(dir, "voyager.db")
      write_data_file(path)
      contents = File.read!(path)

      assert DataFile.set_aside_if_damaged(path) == :ok

      assert File.read!(path) == contents
    end

    test "sets aside a data file with a wrong freelist count", %{tmp_dir: dir} do
      path = Path.join(dir, "voyager.db")
      write_data_file(path)
      {:ok, file} = :file.open(path, [:read, :write, :binary])
      :ok = :file.pwrite(file, 36, <<3::32>>)
      :ok = :file.close(file)

      assert {:set_aside, copy} = DataFile.set_aside_if_damaged(path)

      refute File.exists?(path)
      assert File.exists?(copy)
    end

    test "sets aside a truncated data file", %{tmp_dir: dir} do
      path = Path.join(dir, "voyager.db")
      write_data_file(path)
      File.write!(path, binary_part(File.read!(path), 0, 20 * @page_size))

      assert {:set_aside, copy} = DataFile.set_aside_if_damaged(path)

      refute File.exists?(path)
      assert File.exists?(copy)
    end

    test "sets aside a data file whose schema cannot be parsed", %{tmp_dir: dir} do
      path = Path.join(dir, "voyager.db")
      write_data_file(path)
      contents = File.read!(path)
      File.write!(path, String.replace(contents, "CREATE TABLE events", "CREATE TABLE ev(nts"))

      assert {:set_aside, copy} = DataFile.set_aside_if_damaged(path)

      refute File.exists?(path)
      assert File.exists?(copy)
    end

    for blocked <- ["-shm", ""] do
      test "keeps the damaged file with its -wal and -shm when #{inspect(blocked)} cannot move",
           %{tmp_dir: dir} do
        path = Path.join(dir, "voyager.db")
        File.write!(path, :crypto.strong_rand_bytes(65_536))
        File.write!(path <> "-wal", "old wal")
        File.write!(path <> "-shm", "")
        now = DateTime.utc_now()

        for seconds <- 0..3 do
          stamp = Calendar.strftime(DateTime.add(now, seconds), "%Y%m%dT%H%M%SZ")
          File.mkdir!(path <> ".damaged-" <> stamp <> unquote(blocked))
        end

        assert DataFile.set_aside_if_damaged(path) == {:error, :eisdir}

        assert File.exists?(path)
        assert File.read!(path <> "-wal") == "old wal"
        assert File.exists?(path <> "-shm")
      end
    end

    test "keeps an earlier damaged copy with the same name", %{tmp_dir: dir} do
      path = Path.join(dir, "voyager.db")
      File.write!(path, :crypto.strong_rand_bytes(65_536))
      File.write!(path <> "-wal", "old wal")
      now = DateTime.utc_now()

      earlier =
        for seconds <- 0..3, suffix <- ["", "-wal", "-shm"] do
          stamp = Calendar.strftime(DateTime.add(now, seconds), "%Y%m%dT%H%M%SZ")
          path <> ".damaged-" <> stamp <> suffix
        end

      Enum.each(earlier, &File.write!(&1, "earlier copy"))

      assert DataFile.set_aside_if_damaged(path) == {:error, :eexist}

      assert Enum.map(earlier, &File.read!/1) == List.duplicate("earlier copy", length(earlier))
      assert File.read!(path <> "-wal") == "old wal"
    end

    test "keeps a healthy data file when SQLite cannot open it read-only", %{tmp_dir: dir} do
      path = Path.join(dir, "voyager.db")
      write_data_file(path)
      File.chmod!(dir, 0o555)
      on_exit(fn -> File.chmod!(dir, 0o755) end)

      assert DataFile.set_aside_if_damaged(path) == :ok
    end

    test "does nothing when there is no data file yet", %{tmp_dir: dir} do
      assert DataFile.set_aside_if_damaged(Path.join(dir, "voyager.db")) == :ok

      assert dir_files(dir) == []
    end

    test "keeps an empty data file", %{tmp_dir: dir} do
      path = Path.join(dir, "voyager.db")
      File.write!(path, "")

      assert DataFile.set_aside_if_damaged(path) == :ok

      assert File.read!(path) == ""
    end

    test "keeps a data file it cannot read", %{tmp_dir: dir} do
      path = Path.join(dir, "voyager.db")
      File.write!(path, :crypto.strong_rand_bytes(65_536))
      File.chmod!(path, 0o000)
      on_exit(fn -> File.chmod!(path, 0o644) end)

      assert DataFile.set_aside_if_damaged(path) == :ok

      assert dir_files(dir) == ["voyager.db"]
    end
  end

  defp write_data_file(path) do
    {:ok, conn} = Sqlite3.open(path)

    :ok =
      Sqlite3.execute(conn, """
      PRAGMA journal_mode = WAL;
      CREATE TABLE events (id INTEGER PRIMARY KEY, body TEXT);
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2000)
      INSERT INTO events (body) SELECT printf('%0200d', i) FROM n;
      """)

    :ok = Sqlite3.close(conn)
  end

  defp dir_files(dir), do: dir |> File.ls!() |> Enum.sort()
end
