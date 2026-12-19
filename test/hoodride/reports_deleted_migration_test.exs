defmodule Hoodride.ReportsDeletedMigrationTest do
  @moduledoc """
  Reports about a deleted account (owner, 2026-12-17): `reports.target_id`
  may be empty (ON DELETE SET NULL — the report stays), with the account's
  id as it was, its sign-in's code and first name beside it, and a
  `deleted_accounts` table. SQLite can't loosen a column in place: the
  migration copies every report — each must survive, and an account's
  deletion must keep its open reports instead of taking them.
  """
  # (not async: it reads the test database's one connection — NoDbTagTest)
  use Hoodride.DataCase, async: false

  @migration "priv/repo/migrations/20261218031547_reports_about_deleted_accounts.exs"

  # the table as it was (the test database's sqlite_master before the
  # change, 2026-12-18 — word for word, with the chat column the
  # 20261216211016 migration added)
  @old_sql [
    "CREATE TABLE users (id INTEGER PRIMARY KEY)",
    ~s{CREATE TABLE "reports" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "reporter_id" INTEGER NOT NULL CONSTRAINT "reports_reporter_id_fkey" REFERENCES "users"("id") ON DELETE CASCADE, "target_id" INTEGER NOT NULL CONSTRAINT "reports_target_id_fkey" REFERENCES "users"("id") ON DELETE CASCADE, "reason" TEXT NOT NULL, "details" TEXT, "at" INTEGER NOT NULL, "decided_at" INTEGER, "decision" TEXT, "decided_by" TEXT, "reporter_role" TEXT, "target_role" TEXT, "chat" TEXT)},
    ~s{CREATE UNIQUE INDEX "reports_one_open" ON "reports" ("reporter_id", "target_id") WHERE decided_at IS NULL},
    ~s{CREATE INDEX "reports_target_id_index" ON "reports" ("target_id")},
    ~s{CREATE INDEX "reports_decided_at_index" ON "reports" ("decided_at")}
  ]

  defp migration do
    mod = Hoodride.Repo.Migrations.ReportsAboutDeletedAccounts
    unless Code.ensure_loaded?(mod), do: Code.require_file(@migration)
    mod
  end

  defp query(db, sql) do
    {:ok, stmt} = Exqlite.Sqlite3.prepare(db, sql)
    {:ok, rows} = Exqlite.Sqlite3.fetch_all(db, stmt)
    :ok = Exqlite.Sqlite3.release(db, stmt)
    rows
  end

  defp old_db do
    {:ok, db} = Exqlite.Sqlite3.open(":memory:")
    :ok = Exqlite.Sqlite3.execute(db, "PRAGMA foreign_keys = ON")
    for sql <- @old_sql, do: :ok = Exqlite.Sqlite3.execute(db, sql)
    for id <- 1..4, do: :ok = Exqlite.Sqlite3.execute(db, "INSERT INTO users VALUES (#{id})")

    for {r, t, at, d} <- [{1, 2, 100, "NULL"}, {3, 2, 200, "250"}, {1, 4, 300, "NULL"}],
        do:
          :ok =
            Exqlite.Sqlite3.execute(
              db,
              ~s{INSERT INTO reports (reporter_id, target_id, reason, details, at, decided_at, chat) VALUES (#{r}, #{t}, 'scam', 'd#{at}', #{at}, #{d}, '[]')}
            )

    db
  end

  @all "SELECT id, reporter_id, target_id, reason, details, at, decided_at, chat FROM reports ORDER BY id"

  test "the old shape is the test database's as it was (the earlier migrations')" do
    assert File.read!("priv/repo/migrations/20261211080458_add_reports.exs") =~
             "add :target_id, references(:users, on_delete: :delete_all), null: false"

    assert File.read!("priv/repo/migrations/20261216211016_add_chat_to_reports.exs") =~
             "add :chat, :text"
  end

  test "every report survives the copy, its id kept; new ones after it" do
    db = old_db()
    before = query(db, @all)
    for sql <- apply(migration(), :up_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)
    assert query(db, @all) == before

    :ok =
      Exqlite.Sqlite3.execute(
        db,
        "INSERT INTO reports (reporter_id, target_id, reason, at) VALUES (4, 1, 'other', 400)"
      )

    assert [[4]] = query(db, "SELECT max(id) FROM reports")
  end

  test "an account deleted: its reports stay, the person emptied — never taken with it" do
    db = old_db()
    for sql <- apply(migration(), :up_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)
    :ok = Exqlite.Sqlite3.execute(db, "DELETE FROM users WHERE id = 2")

    assert query(db, "SELECT id, target_id FROM reports ORDER BY id") == [
             [1, nil],
             [2, nil],
             [3, 4]
           ]

    # (the reporter deleted: theirs go, as before)
    :ok = Exqlite.Sqlite3.execute(db, "DELETE FROM users WHERE id = 1")
    assert query(db, "SELECT id FROM reports ORDER BY id") == [[2]]
  end

  # (owner, 2026-12-18) each account's own sign-in code — "who is this
  # person now" one lookup; gone again on the way down
  test "users get a sign_in_hash column, indexed — and lose it going down" do
    db = old_db()
    for sql <- apply(migration(), :up_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)

    assert Enum.any?(query(db, "PRAGMA table_info(users)"), fn [_, name | _] ->
             name == "sign_in_hash"
           end)

    assert [[_]] =
             query(db, "SELECT name FROM sqlite_master WHERE name = 'users_sign_in_hash_index'")

    for sql <- apply(migration(), :down_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)

    refute Enum.any?(query(db, "PRAGMA table_info(users)"), fn [_, name | _] ->
             name == "sign_in_hash"
           end)
  end

  test "the id counter survives the copy: a deleted top report's id never comes back" do
    db = old_db()
    :ok = Exqlite.Sqlite3.execute(db, "DELETE FROM reports WHERE id = 3")
    assert [[3]] = query(db, "SELECT seq FROM sqlite_sequence WHERE name = 'reports'")
    for sql <- apply(migration(), :up_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)

    :ok =
      Exqlite.Sqlite3.execute(
        db,
        "INSERT INTO reports (reporter_id, target_id, reason, at) VALUES (4, 1, 'other', 400)"
      )

    assert [[4]] = query(db, "SELECT max(id) FROM reports")
  end

  test "every column survives the copy, both ways" do
    db = old_db()

    :ok =
      Exqlite.Sqlite3.execute(
        db,
        "UPDATE reports SET decision = 'dismissed', decided_by = 'g:a', reporter_role = 'rider', target_role = 'driver' WHERE id = 2"
      )

    all =
      "SELECT id, reporter_id, target_id, reason, details, at, decided_at, decision, decided_by, reporter_role, target_role, chat FROM reports ORDER BY id"

    before = query(db, all)
    for sql <- apply(migration(), :up_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)
    assert query(db, all) == before
    for sql <- apply(migration(), :down_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)
    assert query(db, all) == before
  end

  # (round 16) the counter kept both ways — the top report gone going down;
  # and every report gone before the copy
  test "the id counter: kept going down; kept when no report is left to copy" do
    db = old_db()
    for sql <- apply(migration(), :up_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)
    :ok = Exqlite.Sqlite3.execute(db, "UPDATE reports SET target_id = NULL WHERE id = 3")
    for sql <- apply(migration(), :down_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)
    assert [[3]] = query(db, "SELECT seq FROM sqlite_sequence WHERE name = 'reports'")

    db = old_db()
    :ok = Exqlite.Sqlite3.execute(db, "DELETE FROM reports")
    for sql <- apply(migration(), :up_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)
    assert [[3]] = query(db, "SELECT seq FROM sqlite_sequence WHERE name = 'reports'")
  end

  # (round 18) his old account's report moved to his new one beside one
  # about the new: two open for one reporter and account in the old shape —
  # the first kept, never a failed rollback
  test "down: two open about one account from one reporter — the first kept" do
    db = old_db()
    for sql <- apply(migration(), :up_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)

    :ok =
      Exqlite.Sqlite3.execute(
        db,
        ~s{INSERT INTO reports (reporter_id, target_id, deleted_target_id, reason, at, chat) VALUES (1, 2, 3, 'scam', 400, '[]')}
      )

    for sql <- apply(migration(), :down_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)

    assert query(
             db,
             "SELECT reporter_id, target_id, at FROM reports WHERE decided_at IS NULL ORDER BY id"
           ) ==
             [[1, 2, 100], [1, 4, 300]]
  end

  test "down: back to the shape before — reports about deleted accounts go" do
    db = old_db()
    for sql <- apply(migration(), :up_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)
    :ok = Exqlite.Sqlite3.execute(db, "DELETE FROM users WHERE id = 2")
    for sql <- apply(migration(), :down_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)
    assert query(db, "SELECT id, target_id FROM reports") == [[3, 4]]
    [[sql]] = query(db, "SELECT sql FROM sqlite_master WHERE name = 'reports'")
    assert sql =~ ~s{"target_id" INTEGER NOT NULL}
    assert query(db, "SELECT name FROM sqlite_master WHERE name = 'deleted_accounts'") == []
    # (round 19: the kept blocks' table gone with it)
    assert query(db, "SELECT name FROM sqlite_master WHERE name = 'blocked_codes'") == []
  end
end
