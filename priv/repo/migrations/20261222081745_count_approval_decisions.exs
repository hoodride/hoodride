defmodule Hoodride.Repo.Migrations.CountApprovalDecisions do
  # (cleanup batch — Rails' lock_version, Fowler's optimistic offline lock)
  # each account's approval decisions counted: every approve, turn-down and
  # take-back adds one. An Approve carries the count its page saw — two
  # turn-downs in the same second (times are whole seconds) told apart,
  # never one taken for the other.
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :decision_version, :integer, null: false, default: 0
    end
  end
end
