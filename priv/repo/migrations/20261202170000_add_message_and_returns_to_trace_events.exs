defmodule Voyager.Repo.Migrations.AddMessageAndReturnsToTraceEvents do
  use Ecto.Migration

  def change do
    alter table(:trace_events) do
      add :message, :binary
      add :returns, :boolean
    end
  end
end
