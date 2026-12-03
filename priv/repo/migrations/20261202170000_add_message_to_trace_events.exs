defmodule Voyager.Repo.Migrations.AddMessageToTraceEvents do
  use Ecto.Migration

  def change do
    alter table(:trace_events) do
      add :message, :binary
    end
  end
end
