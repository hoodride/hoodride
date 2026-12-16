defmodule Hoodride.Repo.Migrations.AddApprovals do
  use Ecto.Migration

  # Approvals (admin batch 2 — owner, 2026-12-11; Hoodride.Approvals): when
  # the admin turns them on (Drivers only / Everyone), an account needs an
  # admin's OK. On the account: when it asked (applied_at — opening the
  # app with Everyone on, or "Apply to be a driver"), when an admin
  # approved it and who, or when one turned it down (and why, if they
  # wrote it). An index on applied_at: the Approvals page's queue.
  # Expand only: new columns. Never edit this file once it may have run in
  # production: add a new one.
  def change do
    alter table(:users) do
      add :applied_at, :integer
      add :approved_at, :integer
      add :approved_by, :string
      add :rejected_at, :integer
      add :reject_reason, :string
    end

    create index(:users, [:applied_at])
  end
end
