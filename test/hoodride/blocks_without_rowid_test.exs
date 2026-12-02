defmodule Hoodride.BlocksWithoutRowidTest do
  @moduledoc """
  The blocks table as WITHOUT ROWID (owner, 2026-11-22; built 2026-12-01):
  (blocker_id, blocked_id) the primary key, the unused `id` gone — each
  pair stored once, not twice (table + unique index). Measured on a scratch
  copy of 1,000,000 blocks: 76.6 → 51.5 bytes a block; the Blocked list and
  "who blocked me" ~2x faster (ARCHITECTURE.md). SQLite can't convert a
  table in place: the migration copies the rows — every block, and the
  newest-first order, must survive the copy.
  """
  # (not async: it reads the test database's one connection — NoDbTagTest)
  use Hoodride.DataCase, async: false

  alias Hoodride.Repo

  @migration "priv/repo/migrations/20261202030507_blocks_without_rowid.exs"
  @old_shape "priv/repo/migrations/20261115030728_create_blocks.exs"

  # the table as the first migration made it (its SQL, as Ecto made it —
  # compared with the test database's sqlite_master before the change,
  # 2026-12-01: the same, word for word)
  @old_sql [
    "CREATE TABLE users (id INTEGER PRIMARY KEY)",
    ~s{CREATE TABLE "blocks" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "blocker_id" INTEGER NOT NULL CONSTRAINT "blocks_blocker_id_fkey" REFERENCES "users"("id") ON DELETE CASCADE, "blocked_id" INTEGER NOT NULL CONSTRAINT "blocks_blocked_id_fkey" REFERENCES "users"("id") ON DELETE CASCADE, "inserted_at" INTEGER NOT NULL)},
    ~s{CREATE UNIQUE INDEX "blocks_blocker_id_blocked_id_index" ON "blocks" ("blocker_id", "blocked_id")},
    ~s{CREATE INDEX "blocks_blocked_id_index" ON "blocks" ("blocked_id")}
  ]

  # (loaded once: require_file answers nil when it already was)
  defp migration do
    mod = Hoodride.Repo.Migrations.BlocksWithoutRowid
    unless Code.ensure_loaded?(mod), do: Code.require_file(@migration)
    mod
  end

  defp query(db, sql) do
    {:ok, stmt} = Exqlite.Sqlite3.prepare(db, sql)
    {:ok, rows} = Exqlite.Sqlite3.fetch_all(db, stmt)
    :ok = Exqlite.Sqlite3.release(db, stmt)
    rows
  end

  test "the old shape is the first migration's (this test copies it from there)" do
    src = File.read!(@old_shape)
    assert src =~ "create table(:blocks)"
    assert src =~ "create unique_index(:blocks, [:blocker_id, :blocked_id])"
    assert src =~ "create index(:blocks, [:blocked_id])"
  end

  test "every block and the newest-first order survive the copy" do
    {:ok, db} = Exqlite.Sqlite3.open(":memory:")
    :ok = Exqlite.Sqlite3.execute(db, "PRAGMA foreign_keys = ON")
    for sql <- @old_sql, do: :ok = Exqlite.Sqlite3.execute(db, sql)
    for id <- 1..6, do: :ok = Exqlite.Sqlite3.execute(db, "INSERT INTO users VALUES (#{id})")

    # (a tie on the time: the blocked id breaks it, as Blocks.page does)
    blocks = [{1, 2, 100}, {1, 3, 300}, {1, 4, 300}, {1, 5, 200}, {2, 1, 50}, {6, 1, 70}]

    for {a, b, at} <- blocks,
        do:
          :ok =
            Exqlite.Sqlite3.execute(
              db,
              "INSERT INTO blocks (blocker_id, blocked_id, inserted_at) VALUES (#{a}, #{b}, #{at})"
            )

    order =
      "SELECT blocker_id, blocked_id, inserted_at FROM blocks ORDER BY blocker_id, inserted_at DESC, blocked_id DESC"

    before = query(db, order)

    for sql <- apply(migration(), :up_sql, []), do: :ok = Exqlite.Sqlite3.execute(db, sql)

    assert query(db, order) == before
    assert length(before) == length(blocks)
    [[sql]] = query(db, "SELECT sql FROM sqlite_master WHERE name = 'blocks'")
    assert sql =~ "WITHOUT ROWID"
    # each pair once: the primary key refuses a second
    assert {:error, why} = Exqlite.Sqlite3.execute(db, "INSERT INTO blocks VALUES (1, 2, 999)")
    assert why =~ "UNIQUE constraint failed"
    # the account's deletion still takes its blocks with it
    :ok = Exqlite.Sqlite3.execute(db, "DELETE FROM users WHERE id = 1")
    assert query(db, "SELECT count(*) FROM blocks") == [[0]]
    # "who blocked me" still has its own index
    assert [_] =
             query(
               db,
               "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'blocks_blocked_id_index'"
             )

    :ok = Exqlite.Sqlite3.close(db)
  end

  test "and back (down): the first shape again, every block kept" do
    {:ok, db} = Exqlite.Sqlite3.open(":memory:")
    :ok = Exqlite.Sqlite3.execute(db, "PRAGMA foreign_keys = ON")
    for sql <- @old_sql, do: :ok = Exqlite.Sqlite3.execute(db, sql)
    for id <- 1..3, do: :ok = Exqlite.Sqlite3.execute(db, "INSERT INTO users VALUES (#{id})")

    for {a, b, at} <- [{1, 2, 10}, {1, 3, 20}, {2, 3, 30}],
        do:
          :ok =
            Exqlite.Sqlite3.execute(
              db,
              "INSERT INTO blocks (blocker_id, blocked_id, inserted_at) VALUES (#{a}, #{b}, #{at})"
            )

    order =
      "SELECT blocker_id, blocked_id, inserted_at FROM blocks ORDER BY blocker_id, inserted_at DESC"

    before = query(db, order)

    for sql <- apply(migration(), :up_sql, []) ++ apply(migration(), :down_sql, []),
        do: :ok = Exqlite.Sqlite3.execute(db, sql)

    assert query(db, order) == before
    [[sql]] = query(db, "SELECT sql FROM sqlite_master WHERE name = 'blocks'")
    refute sql =~ "WITHOUT ROWID"
    assert sql =~ ~s{"id" INTEGER PRIMARY KEY AUTOINCREMENT}

    assert [_] =
             query(
               db,
               "SELECT name FROM sqlite_master WHERE name = 'blocks_blocker_id_blocked_id_index'"
             )

    # "who blocked me"'s index, and an account's deletion taking its blocks
    assert [_] =
             query(
               db,
               "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'blocks_blocked_id_index'"
             )

    :ok = Exqlite.Sqlite3.execute(db, "DELETE FROM users WHERE id = 3")
    assert query(db, order) == [[1, 2, 10]]
    :ok = Exqlite.Sqlite3.close(db)
  end

  test "the real table: WITHOUT ROWID, no id column, the pair its key" do
    %{rows: [[sql]]} = Repo.query!("SELECT sql FROM sqlite_master WHERE name = 'blocks'")
    assert sql =~ "WITHOUT ROWID"
    %{rows: cols} = Repo.query!("PRAGMA table_info(blocks)")
    names = Enum.map(cols, &Enum.at(&1, 1))
    assert names == ["blocker_id", "blocked_id", "inserted_at"]
    pk = for c <- cols, Enum.at(c, 5) > 0, do: {Enum.at(c, 5), Enum.at(c, 1)}
    assert Enum.sort(pk) == [{1, "blocker_id"}, {2, "blocked_id"}]
  end
end
