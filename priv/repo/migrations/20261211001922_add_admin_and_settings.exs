defmodule Hoodride.Repo.Migrations.AddAdminAndSettings do
  use Ecto.Migration

  # The admin panel (owner, 2026-12-10 — Hoodride.Admin):
  #   * admins: who may open /admin — the sign-in's provider and its
  #     PERMANENT account id ("google:<sub>"), never an email (Google's
  #     rule: `sub` is the identifier, an email can change).
  #   * admin_claims: one-time admin links — only the SHA-256 of the code
  #     is kept (Phoenix's sign-in links: 32 random bytes, hashed, 15
  #     minutes, used once), so a copy of the table opens nothing.
  #   * settings: what the admin sets (the currency first); a missing key
  #     is the app's own default.
  # Expand only: new tables, nothing dropped or renamed.
  # Never edit this file once it may have run in production: add a new one.
  def change do
    create table(:admins, primary_key: false) do
      add :identity, :string, primary_key: true
      add :inserted_at, :integer, null: false
    end

    create table(:admin_claims, primary_key: false) do
      add :hash, :binary, primary_key: true
      add :inserted_at, :integer, null: false
    end

    create table(:settings, primary_key: false) do
      add :key, :string, primary_key: true
      add :value, :string, null: false
      add :updated_at, :integer, null: false
    end
  end
end
