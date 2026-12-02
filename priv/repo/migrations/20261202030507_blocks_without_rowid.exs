defmodule Hoodride.Repo.Migrations.BlocksWithoutRowid do
  use Ecto.Migration

  # The blocks table as WITHOUT ROWID (owner, 2026-11-22; built 2026-12-01):
  # (blocker_id, blocked_id) becomes the primary key and the unused `id`
  # goes — each pair stored once, not twice (table + unique index). SQLite's
  # advice (https://www.sqlite.org/withoutrowid.html): it suits a
  # two-column key with small rows. Measured on a scratch copy of 1,000,000
  # blocks: 76.6 → 51.5 bytes a block; "did A block B?" and adding a block
  # the same; the Blocked list and "who blocked me" ~2x faster. Nothing
  # reads the row number since 2026-11-27 (Hoodride.Blocks.page breaks ties
  # by the blocked id) — expand, then contract.
  #
  # SQLite can't convert a table in place: a new table, every row copied,
  # the old one dropped, the new one renamed, "who blocked me"'s index made
  # again (Hoodride.BlocksWithoutRowidTest: every block and the newest-first
  # order survive). Never edit this file once it may have run in
  # production: add a new one.

  def up_sql do
    [
      ~s{CREATE TABLE "blocks_new" ("blocker_id" INTEGER NOT NULL CONSTRAINT "blocks_blocker_id_fkey" REFERENCES "users"("id") ON DELETE CASCADE, "blocked_id" INTEGER NOT NULL CONSTRAINT "blocks_blocked_id_fkey" REFERENCES "users"("id") ON DELETE CASCADE, "inserted_at" INTEGER NOT NULL, PRIMARY KEY ("blocker_id", "blocked_id")) WITHOUT ROWID},
      ~s{INSERT INTO "blocks_new" ("blocker_id", "blocked_id", "inserted_at") SELECT "blocker_id", "blocked_id", "inserted_at" FROM "blocks"},
      ~s{DROP TABLE "blocks"},
      ~s{ALTER TABLE "blocks_new" RENAME TO "blocks"},
      ~s{CREATE INDEX "blocks_blocked_id_index" ON "blocks" ("blocked_id")}
    ]
  end

  # back to the first migration's shape (a row number for each, the pair's
  # own unique index)
  def down_sql do
    [
      ~s{CREATE TABLE "blocks_old" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "blocker_id" INTEGER NOT NULL CONSTRAINT "blocks_blocker_id_fkey" REFERENCES "users"("id") ON DELETE CASCADE, "blocked_id" INTEGER NOT NULL CONSTRAINT "blocks_blocked_id_fkey" REFERENCES "users"("id") ON DELETE CASCADE, "inserted_at" INTEGER NOT NULL)},
      ~s{INSERT INTO "blocks_old" ("blocker_id", "blocked_id", "inserted_at") SELECT "blocker_id", "blocked_id", "inserted_at" FROM "blocks" ORDER BY "inserted_at", "blocker_id", "blocked_id"},
      ~s{DROP TABLE "blocks"},
      ~s{ALTER TABLE "blocks_old" RENAME TO "blocks"},
      ~s{CREATE UNIQUE INDEX "blocks_blocker_id_blocked_id_index" ON "blocks" ("blocker_id", "blocked_id")},
      ~s{CREATE INDEX "blocks_blocked_id_index" ON "blocks" ("blocked_id")}
    ]
  end

  # (raw SQL on purpose: SQLite can't change a table's key in place, and
  # Ecto has no WITHOUT ROWID — reviewed 2026-12-01: fixed text, no input,
  # one transaction; BlocksWithoutRowidTest)
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    Enum.each(up_sql(), &execute/1)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    Enum.each(down_sql(), &execute/1)
  end
end
