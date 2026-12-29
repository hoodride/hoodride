defmodule Hoodride.Repo.Migrations.KeepAdminSessions do
  # (owner, 2026-12-29 — phx.gen.auth keeps its session tokens in a table)
  # the admin sessions kept in the database, not only in memory: an update
  # or a restart of the app no longer signs the admins out. Each row: the
  # SHA-256 of the cookie's random token, in hex (never the token itself), whose
  # admin session it is, when it opened (the Google confirmation) and when
  # it was last used (written at most once a minute) — HoodrideWeb.AdminAuth.
  # Ended rows deleted: at sign-out, and swept once past their limits.
  use Ecto.Migration

  # (raw SQL on purpose: Ecto has no WITHOUT ROWID — a table read by its
  # key alone; fixed text, no input)
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(
      ~s{CREATE TABLE "admin_sessions" ("token_hash" TEXT NOT NULL PRIMARY KEY, "identity" TEXT NOT NULL, "opened_at" INTEGER NOT NULL, "seen_at" INTEGER NOT NULL) WITHOUT ROWID}
    )
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(~s{DROP TABLE "admin_sessions"})
  end
end
