defmodule Hoodride.Repo.Migrations.AddBansAndAppeals do
  use Ecto.Migration

  # Bans and appeals (admin batch 2 — owner, 2026-12-11; Hoodride.Moderation):
  #   * users: banned_at / ban_reason / banned_by — the ban ON THE ACCOUNT
  #     (Mastodon's and Discourse's way: read with the account at sign-in);
  #   * bans: only a keyed hash (HMAC-SHA256 under the server's ban key —
  #     Moderation) of the sign-in's provider and permanent id —
  #     so an account deleted and made again with the same Google or
  #     Facebook account is still banned — with the ban's time and reason
  #     (shown to them again). No name, no id in it; without the server's
  #     key, nobody can match it to a person;
  #   * appeals: one per ban (the unique index: two sent at once, one
  #     stays), the message, the decision; deleted 30 days after it
  #     (Hoodride.TokenPrune's daily pass), and with the account.
  # Expand only: new columns and tables. Never edit this file once it may
  # have run in production: add a new one.
  def change do
    alter table(:users) do
      add :banned_at, :integer
      add :ban_reason, :string
      add :banned_by, :string
    end

    create table(:bans, primary_key: false) do
      add :hash, :binary, primary_key: true
      add :at, :integer, null: false
      add :reason, :string, null: false
    end

    create table(:appeals) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      # which ban it answers: the account's banned_at then
      add :ban_at, :integer, null: false
      add :message, :string, null: false
      add :at, :integer, null: false
      add :decided_at, :integer
      # "lifted" | "kept"
      add :decision, :string
      add :decided_by, :string
    end

    create unique_index(:appeals, [:user_id, :ban_at])
    create index(:appeals, [:decided_at])
  end
end
