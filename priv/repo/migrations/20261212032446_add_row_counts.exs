defmodule Hoodride.Repo.Migrations.AddRowCounts do
  # The admin's "Accounts" total in constant time (owner, 2026-12-12):
  # SQLite keeps no row count — count(*) walks every page of an index — so a
  # one-row counter kept by triggers, +1 per insert, −1 per delete, in the
  # same transaction as the change (sqlite-utils' enable_counts pattern).
  # Seeded from one real count here. Expand-only: a new table and triggers
  # (raw SQL: Ecto has no trigger or WITHOUT ROWID commands — reviewed).
  use Ecto.Migration

  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("CREATE TABLE row_counts (name TEXT PRIMARY KEY, n INTEGER NOT NULL) WITHOUT ROWID")
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("INSERT INTO row_counts (name, n) SELECT 'users', count(*) FROM users")

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TRIGGER users_count_insert AFTER INSERT ON users
    BEGIN UPDATE row_counts SET n = n + 1 WHERE name = 'users'; END
    """)

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("""
    CREATE TRIGGER users_count_delete AFTER DELETE ON users
    BEGIN UPDATE row_counts SET n = n - 1 WHERE name = 'users'; END
    """)
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TRIGGER IF EXISTS users_count_insert")
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TRIGGER IF EXISTS users_count_delete")
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute("DROP TABLE IF EXISTS row_counts")
  end
end
