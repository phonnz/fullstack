defmodule Fullstack.Repo.Migrations.AddObanJobsTable do
  use Ecto.Migration

  # Pinned so a fresh install always gets the schema this was tested with;
  # later Oban upgrades add their own migrations.
  def up, do: Oban.Migration.up(version: 14)

  # `version: 1` rolls back every Oban migration version, not just the latest.
  def down, do: Oban.Migration.down(version: 1)
end
