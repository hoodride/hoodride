defmodule Hoodride.Repo.Migrations.ReportsAboutDeletedAccounts do
  use Ecto.Migration

  # Reports about a deleted account (owner, 2026-12-17): someone who deletes
  # their account can still be reported for 14 days by the people they were
  # chatting with (their phones keep the chat that long, to report it), and
  # reports about them stay until an admin has dealt with them — kept by a
  # one-way code of their sign-in and their first name, as a ban's code is
  # (Hoodride.Moderation); linked to a new account made with the same
  # sign-in.
  #
  # `reports.target_id` may now be empty (the account gone — ON DELETE SET
  # NULL, never the report with it); `deleted_target_id` the account's id
  # as it was (random 64-bit ids: never one again — Hoodride.Accounts), `target_hash` its
  # sign-in's code, `target_name` its first name (one open report per
  # reporter per person: Hoodride.Reports checks it by the code).
  # `deleted_accounts`: the code and first name of an account deleted in
  # the last Limits.ended_chat_keep_ms — what a new report about it needs —
  # deleted after (Hoodride.TokenPrune). `users.sign_in_hash`: each
  # account's own code (owner, 2026-12-18 — "who is this person now" one
  # lookup: an account made again with the same sign-in IS them; filled at
  # sign-in and by the daily pass for accounts from before).
  #
  # SQLite can't loosen a column in place: a new table, every row copied,
  # the old one dropped, the new one renamed, its indexes made again, the
  # id counter kept (report ids only grow: Dismiss's `upto` — round 15)
  # (Hoodride.ReportsDeletedMigrationTest: every report survives). Never
  # edit this file once it may have run in production: add a new one.

  @cols ~s{"id", "reporter_id", "target_id", "reason", "details", "at", "decided_at", "decision", "decided_by", "reporter_role", "target_role", "chat"}

  def up_sql do
    [
      ~s{CREATE TABLE "reports_new" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "reporter_id" INTEGER NOT NULL CONSTRAINT "reports_reporter_id_fkey" REFERENCES "users"("id") ON DELETE CASCADE, "target_id" INTEGER CONSTRAINT "reports_target_id_fkey" REFERENCES "users"("id") ON DELETE SET NULL, "reason" TEXT NOT NULL, "details" TEXT, "at" INTEGER NOT NULL, "decided_at" INTEGER, "decision" TEXT, "decided_by" TEXT, "reporter_role" TEXT, "target_role" TEXT, "chat" TEXT, "deleted_target_id" INTEGER, "target_hash" BLOB, "target_name" TEXT)},
      ~s{INSERT INTO "reports_new" (#{@cols}) SELECT #{@cols} FROM "reports"},
      ~s{CREATE TEMP TABLE "reports_seq" AS SELECT "seq" FROM "sqlite_sequence" WHERE "name" = 'reports'},
      ~s{DROP TABLE "reports"},
      ~s{ALTER TABLE "reports_new" RENAME TO "reports"},
      ~s{UPDATE "sqlite_sequence" SET "seq" = (SELECT "seq" FROM "reports_seq") WHERE "name" = 'reports' AND (SELECT "seq" FROM "reports_seq") > "seq"},
      ~s{INSERT INTO "sqlite_sequence" ("name", "seq") SELECT 'reports', "seq" FROM "reports_seq" WHERE NOT EXISTS (SELECT 1 FROM "sqlite_sequence" WHERE "name" = 'reports')},
      ~s{DROP TABLE "reports_seq"},
      # (one open per reporter and ACCOUNT REPORTED — the id their phone
      # sent: an account deleted and made again with the same sign-in is
      # reported once from each — owner, 2026-12-18)
      ~s{CREATE UNIQUE INDEX "reports_one_open" ON "reports" ("reporter_id", coalesce("deleted_target_id", "target_id")) WHERE decided_at IS NULL},
      ~s{CREATE INDEX "reports_target_id_index" ON "reports" ("target_id")},
      ~s{CREATE INDEX "reports_decided_at_index" ON "reports" ("decided_at")},
      ~s{CREATE INDEX "reports_deleted_target_id_index" ON "reports" ("deleted_target_id")},
      ~s{CREATE INDEX "reports_target_hash_index" ON "reports" ("target_hash")},
      ~s{CREATE TABLE "deleted_accounts" ("user_id" INTEGER PRIMARY KEY, "hash" BLOB NOT NULL, "name" TEXT, "at" INTEGER NOT NULL)},
      ~s{ALTER TABLE "users" ADD COLUMN "sign_in_hash" BLOB},
      ~s{CREATE INDEX "users_sign_in_hash_index" ON "users" ("sign_in_hash")},
      ~s{CREATE INDEX "deleted_accounts_at_index" ON "deleted_accounts" ("at")},
      # (blocks on a deleted account, by its sign-in — a new account with it
      # blocked again: owner, 2026-12-19)
      ~s{CREATE TABLE "blocked_codes" ("blocker_id" INTEGER NOT NULL CONSTRAINT "blocked_codes_blocker_id_fkey" REFERENCES "users"("id") ON DELETE CASCADE, "hash" BLOB NOT NULL, "at" INTEGER NOT NULL, PRIMARY KEY ("blocker_id", "hash")) WITHOUT ROWID},
      ~s{CREATE INDEX "blocked_codes_hash_index" ON "blocked_codes" ("hash")},
      ~s{CREATE INDEX "blocked_codes_at_index" ON "blocked_codes" ("at")}
    ]
  end

  # back to the shape before: reports about a deleted account have no
  # person to belong to there — they go
  def down_sql do
    [
      ~s{DROP TABLE "blocked_codes"},
      ~s{DROP TABLE "deleted_accounts"},
      ~s{DROP INDEX "users_sign_in_hash_index"},
      ~s{ALTER TABLE "users" DROP COLUMN "sign_in_hash"},
      ~s{CREATE TABLE "reports_old" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "reporter_id" INTEGER NOT NULL CONSTRAINT "reports_reporter_id_fkey" REFERENCES "users"("id") ON DELETE CASCADE, "target_id" INTEGER NOT NULL CONSTRAINT "reports_target_id_fkey" REFERENCES "users"("id") ON DELETE CASCADE, "reason" TEXT NOT NULL, "details" TEXT, "at" INTEGER NOT NULL, "decided_at" INTEGER, "decision" TEXT, "decided_by" TEXT, "reporter_role" TEXT, "target_role" TEXT, "chat" TEXT)},
      # (one open per reporter and account there: his old account's report,
      # moved to his new one, beside one about the new — the first kept,
      # round 18)
      ~s{INSERT INTO "reports_old" (#{@cols}) SELECT #{@cols} FROM "reports" WHERE "target_id" IS NOT NULL AND ("decided_at" IS NOT NULL OR "id" IN (SELECT min("id") FROM "reports" WHERE "target_id" IS NOT NULL AND "decided_at" IS NULL GROUP BY "reporter_id", "target_id"))},
      ~s{CREATE TEMP TABLE "reports_seq" AS SELECT "seq" FROM "sqlite_sequence" WHERE "name" = 'reports'},
      ~s{DROP TABLE "reports"},
      ~s{ALTER TABLE "reports_old" RENAME TO "reports"},
      ~s{UPDATE "sqlite_sequence" SET "seq" = (SELECT "seq" FROM "reports_seq") WHERE "name" = 'reports' AND (SELECT "seq" FROM "reports_seq") > "seq"},
      ~s{INSERT INTO "sqlite_sequence" ("name", "seq") SELECT 'reports', "seq" FROM "reports_seq" WHERE NOT EXISTS (SELECT 1 FROM "sqlite_sequence" WHERE "name" = 'reports')},
      ~s{DROP TABLE "reports_seq"},
      ~s{CREATE UNIQUE INDEX "reports_one_open" ON "reports" ("reporter_id", "target_id") WHERE decided_at IS NULL},
      ~s{CREATE INDEX "reports_target_id_index" ON "reports" ("target_id")},
      ~s{CREATE INDEX "reports_decided_at_index" ON "reports" ("decided_at")}
    ]
  end

  # (raw SQL on purpose: SQLite can't loosen a column or change a foreign
  # key in place — as 20261202030507: fixed text, no input, one transaction)
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    Enum.each(up_sql(), &execute/1)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    Enum.each(down_sql(), &execute/1)
  end
end
