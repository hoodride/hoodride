defmodule Hoodride.Repo.Migrations.AddReportRolesAndReportsOff do
  use Ecto.Migration

  # (owner, 2026-12-12) Each report notes whether each side was riding or
  # driving when it was sent ("Cy (rider) reported Bo (driver)"); and an
  # admin can turn reporting off for an account that misuses it, and on
  # again (the EU DSA's article 23: suspend the processing of notices from
  # someone who often sends manifestly unfounded ones). Expand only: new
  # nullable columns — older reports have no roles, every account reports.
  def change do
    alter table(:reports) do
      add :reporter_role, :string
      add :target_role, :string
    end

    alter table(:users) do
      add :reports_off_at, :integer
    end
  end
end
