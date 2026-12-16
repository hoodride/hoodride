defmodule Hoodride.Repo.Migrations.AddAdminActions do
  use Ecto.Migration

  # What admins did (admin batch 2 — owner, 2026-12-11; Hoodride.Admin):
  # OWASP's Logging Cheat Sheet — administrative actions are logged. One
  # row per action: when, by whom (an admin identity, or "server" for the
  # server's own commands), what ("remove_admin", …), to whom (an
  # identity), and a note where the action has one.
  # Expand only: a new table. Never edit this file once it may have run in
  # production: add a new one.
  def change do
    create table(:admin_actions) do
      add :at, :integer, null: false
      add :by, :string, null: false
      add :action, :string, null: false
      add :target, :string
      add :note, :string
    end

    create index(:admin_actions, [:at])
  end
end
