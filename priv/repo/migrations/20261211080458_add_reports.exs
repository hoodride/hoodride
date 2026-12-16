defmodule Hoodride.Repo.Migrations.AddReports do
  use Ecto.Migration

  # Reports (admin batch 2 — owner, 2026-12-11; Hoodride.Reports): someone
  # reports someone else — a reason picked from a short list, details
  # optional — for the admins to look at. One OPEN report per reporter per
  # person (the partial unique index: a second waits until an admin has
  # dealt with the first); decided ones are deleted 90 days after
  # (Hoodride.TokenPrune's daily pass), and with either account.
  # Expand only: a new table. Never edit this file once it may have run in
  # production: add a new one.
  def change do
    create table(:reports) do
      add :reporter_id, references(:users, on_delete: :delete_all), null: false
      add :target_id, references(:users, on_delete: :delete_all), null: false
      add :reason, :string, null: false
      add :details, :string
      add :at, :integer, null: false
      add :decided_at, :integer
      # "banned" | "dismissed"
      add :decision, :string
      add :decided_by, :string
    end

    create unique_index(:reports, [:reporter_id, :target_id],
             where: "decided_at IS NULL",
             name: :reports_one_open
           )

    create index(:reports, [:target_id])
    create index(:reports, [:decided_at])
  end
end
