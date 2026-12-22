defmodule Hoodride.Repo.Migrations.RememberTurnDownForUndo do
  # (next batch, owner OK 2026-12-20) an approval of someone turned down
  # before keeps that turn-down — when and the reason — so its Undo puts it
  # back as it was (the command pattern's undo; NN/g's user control). The
  # privacy page already lists "the reason if you were turned down" until
  # the account is deleted. Cleared by any later decision.
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :undo_rejected_at, :integer
      add :undo_reject_reason, :string
    end
  end
end
