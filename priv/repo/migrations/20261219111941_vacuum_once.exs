defmodule Hoodride.Repo.Migrations.VacuumOnce do
  # (round B1 — owner, 2026-12-19) secure_delete zeroes what's deleted from
  # now on; what was deleted before it was turned on still sits in the file
  # — in its free pages AND in free space inside pages still in use, which
  # no count tells apart (round B5: a freelist_count of 0 skipped it with
  # deleted rows still readable; an SQLite developer: how rows are deleted
  # is "an internal implementation detail which applications cannot
  # sensibly rely upon"). VACUUM "will clean the database of all traces of
  # deleted content" (sqlite.org/lang_vacuum.html) — run ONCE: Ecto records
  # it (schema_migrations). Its temporary copy on disk, never in memory
  # (temp_store FILE — ecto_sqlite3 sets MEMORY: a large database would ask
  # the server for its whole size in RAM; Zetetic's advice for VACUUM),
  # put back after — all on one connection (round B6). Outside a transaction (VACUUM can't run in one);
  # nothing to undo. No time limit: run in the deploy's release phase
  # (deploy/switch.sh → deploy/migrate.sh), never under a start-up check.
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # (round B6: temp_store is per connection, and each execute/1 takes any
  # of the pool's — so all three on ONE connection, Ecto's Repo.checkout/2:
  # "multiple operations against the repository in a row"; no time limit,
  # as a migration's own statements have)
  def up do
    # (no schema changed — the version before reads it as it was)
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(fn ->
      repo().checkout(
        fn ->
          repo().query!("PRAGMA temp_store = FILE")

          try do
            repo().query!("VACUUM", [], timeout: :infinity)
            # (round B7: what VACUUM wrote into the log, folded into the
            # file at once — never the old deleted rows left in it until
            # tomorrow's pass: sqlite.org/pragma.html#pragma_wal_checkpoint)
            repo().query!("PRAGMA wal_checkpoint(TRUNCATE)", [], timeout: :infinity)
          after
            repo().query!("PRAGMA temp_store = MEMORY")
          end
        end,
        timeout: :infinity
      )
    end)
  end

  def down, do: :ok
end
