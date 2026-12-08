defmodule Hoodride.Repo.Migrations.AddRenewalSaltToUserTokens do
  use Ecto.Migration

  # A replaced token keeps the random value its replacement was made with:
  # the replacement is HMAC(server key, renewal_salt <> old token), so a
  # retry with the old token inside the rescue window is handed the SAME
  # replacement again without it being stored anywhere
  # (Hoodride.SessionTokens.rotate/1). Random and kept only here, so the
  # server's key plus an old cookie is not enough to work out a later
  # sign-in (sign-in review round 2, 2026-12-06: derived from the old token
  # alone, the tokens made a fixed chain). A copy of the table still has
  # no token: only hashes and these values.
  # Expand only: a new column, nothing dropped or renamed.
  # Never edit this file once it may have run in production: add a new one.
  def change do
    alter table(:user_tokens) do
      add :renewal_salt, :binary
    end
  end
end
