defmodule Voyager.Services.DataFile do
  @moduledoc false

  alias Exqlite.Sqlite3

  require Logger

  @damage_messages [
    "file is not a database",
    "database disk image is malformed",
    "malformed database schema"
  ]

  @doc """
  Call before `Voyager.Repo` starts. `{:error, reason}` means the file is damaged but could not be
  moved, and it is left in place with its `-wal` and `-shm` files, except `:enoent`, where the
  file is already gone.
  """
  @spec set_aside_if_damaged(Path.t()) :: :ok | {:set_aside, Path.t()} | {:error, File.posix()}
  def set_aside_if_damaged(path) do
    if damaged?(path), do: set_aside(path), else: :ok
  end

  defp damaged?(path) do
    # Read-only, so the check cannot checkpoint or drop the -wal the damaged copy keeps.
    case Sqlite3.open(path, mode: :readonly) do
      {:ok, conn} ->
        result = quick_check(conn)
        Sqlite3.close(conn)
        quick_check_failed?(result)

      {:error, _reason} ->
        false
    end
  end

  defp quick_check(conn) do
    with {:ok, statement} <- Sqlite3.prepare(conn, "PRAGMA quick_check") do
      result = Sqlite3.fetch_all(conn, statement)
      Sqlite3.release(conn, statement)
      result
    end
  end

  defp quick_check_failed?({:ok, [["ok"]]}), do: false
  defp quick_check_failed?({:ok, _problems}), do: true
  # Other errors, like a file it cannot read, fail the Repo instead, and the shell reports that.
  defp quick_check_failed?({:error, message}), do: String.starts_with?(message, @damage_messages)

  # The main file moves last, so a failed move never leaves the old -wal next to a new data file.
  defp set_aside(path) do
    copy = path <> ".damaged-" <> Calendar.strftime(DateTime.utc_now(), "%Y%m%dT%H%M%SZ")

    with :ok <- ensure_unused(copy),
         :ok <- move(path <> "-wal", copy <> "-wal"),
         :ok <- move(path <> "-shm", copy <> "-shm"),
         :ok <- File.rename(path, copy) do
      Logger.warning("Data file #{path} is damaged; set it aside as #{copy}")
      {:set_aside, copy}
    else
      {:error, reason} = error ->
        # :eexist moved nothing; :enoent comes only from the main rename, and a -wal put back joins a new data file.
        if reason not in [:eexist, :enoent] do
          _ = move(copy <> "-wal", path <> "-wal")
          _ = move(copy <> "-shm", path <> "-shm")
        end

        Logger.error("Data file #{path} is damaged but could not be set aside: #{reason}")
        error
    end
  end

  # File.rename/2 replaces an existing file, so an earlier damaged copy with this name would be lost.
  defp ensure_unused(copy) do
    if Enum.any?(["", "-wal", "-shm"], &File.regular?(copy <> &1)),
      do: {:error, :eexist},
      else: :ok
  end

  defp move(from, to) do
    case File.rename(from, to) do
      {:error, :enoent} -> :ok
      result -> result
    end
  end
end
