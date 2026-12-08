defmodule Hoodride.Repo.Migrations.IndexUserTokensDates do
  use Ecto.Migration

  # Expired sign-in records are deleted once a day (Hoodride.TokenPrune) and
  # at start-up: "made more than 30 days ago OR signed in more than a year
  # ago". Without these the delete read every row while holding the
  # database's one write lock (~1 s at a million accounts); with them SQLite
  # finds only the expired rows (MULTI-INDEX OR — TokenPruneTest). Owner,
  # 2026-12-06. The cost: each sign-in and renewal updates two small
  # indexes too.
  # Expand only: new indexes, nothing dropped or renamed.
  # Never edit this file once it may have run in production: add a new one.
  def change do
    create index(:user_tokens, [:inserted_at])
    create index(:user_tokens, [:authenticated_at])
  end
end
