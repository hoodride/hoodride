defmodule Hoodride.Repo.Migrations.IndexAdminLists do
  use Ecto.Migration

  # The admin panel's lists of accounts, each read from an index instead of
  # the whole table (owner, 2026-12-30; AdminScansTest asks SQLite):
  # - users_waiting: only the accounts waiting for approval, oldest first
  #   (the menu's badge, the Approvals page). The index on applied_at held
  #   everyone and SQLite would go on choosing it: gone, nothing else used it.
  # - users_unapproved: only the not approved (Home's count of them).
  # - users(name, id): People, A to Z.
  # - users_approved, users_rejected: People's two filters, A to Z — a few of
  #   them looked for among everyone took seconds (review, 200,000 accounts).
  # - reports(reporter_id): SQLite's own look for a deleted account's reports.
  # - deleted_accounts(hash, at): one person's, by their code (Blocks).
  # Never edit this file once it may have run in production: add a new one.
  def change do
    create index(:users, [:applied_at, :id],
             name: :users_waiting,
             where:
               "applied_at IS NOT NULL AND approved_at IS NULL AND rejected_at IS NULL AND banned_at IS NULL"
           )

    create index(:users, [:provider, :provider_id],
             name: :users_unapproved,
             where: "approved_at IS NULL"
           )

    create index(:users, [:name, :id])

    create index(:users, [:name, :id],
             name: :users_approved,
             where: "approved_at IS NOT NULL"
           )

    create index(:users, [:name, :id],
             name: :users_rejected,
             where: "rejected_at IS NOT NULL"
           )

    create index(:reports, [:reporter_id])
    create index(:deleted_accounts, [:hash, :at])
    drop index(:users, [:applied_at])
  end
end
