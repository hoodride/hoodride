defmodule Hoodride.Repo.Migrations.AddAppealKeptToBans do
  use Ecto.Migration

  # One appeal per ban, across an account deleted and made again with the
  # same sign-in (review round 1 — Hoodride.Moderation): the ban's hash
  # row notes when its appeal was kept (the decision stands). The appeal
  # itself goes with the account; this time stays with the ban, and goes
  # with it when lifted. Expand only.
  def change do
    alter table(:bans) do
      add :appeal_kept_at, :integer
    end
  end
end
