defmodule Voyager.Repo.Migrations.AddReturnsToTraceEvents do
  use Ecto.Migration

  def change do
    alter table(:trace_events) do
      add :returns, :boolean
    end
  end
end
