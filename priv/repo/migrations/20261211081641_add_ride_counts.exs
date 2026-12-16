defmodule Hoodride.Repo.Migrations.AddRideCounts do
  use Ecto.Migration

  # How many rides started each day (admin batch 2 — owner, 2026-12-11;
  # Hoodride.Stats, the admin's Home): a number per UTC day, nothing else —
  # no one, no place (trips themselves are kept only on the phones).
  # Expand only: a new table. Never edit this file once it may have run in
  # production: add a new one.
  def change do
    create table(:ride_counts, primary_key: false) do
      add :day, :string, primary_key: true
      add :rides, :integer, null: false
    end
  end
end
