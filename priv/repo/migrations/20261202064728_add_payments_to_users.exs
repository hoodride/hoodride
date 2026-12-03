defmodule Hoodride.Repo.Migrations.AddPaymentsToUsers do
  use Ecto.Migration

  # A driver's payment methods — "Payment I accept" (owner, 2026-12-02;
  # Hoodride.Payments): 1 to 5 short names, kept as a JSON list (ecto_sqlite3
  # stores arrays as JSON text). Added only: a release before this one never
  # reads it, so going back a release is safe. Deleted with the account.
  # Never edit this file once it may have run in production: add a new one.
  def change do
    alter table(:users) do
      add :payments, {:array, :string}
    end
  end
end
