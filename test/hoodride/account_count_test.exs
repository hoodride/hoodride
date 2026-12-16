defmodule Hoodride.AccountCountTest do
  # The admin's "Accounts" total in constant time (owner, 2026-12-12): a
  # one-row counter kept by SQLite triggers on `users` — +1 on every insert,
  # −1 on every delete, in the same transaction, so it can't drift
  # (sqlite-utils' enable_counts pattern). `recursive_triggers` on, so even
  # an INSERT OR REPLACE (which deletes the old row) keeps it exact
  # (sqlite.org/lang_conflict.html).
  use Hoodride.DataCase, async: false

  alias Hoodride.{AccountDeletion, Accounts, Repo, Stats}

  defp counter do
    %{rows: [[n]]} = Repo.query!("SELECT n FROM row_counts WHERE name = 'users'")
    n
  end

  defp real do
    %{rows: [[n]]} = Repo.query!("SELECT count(*) FROM users")
    n
  end

  defp user(sub) do
    {:ok, u} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: "P#{sub}"})

    u
  end

  test "recursive_triggers is on for the app's connections" do
    assert %{rows: [[1]]} = Repo.query!("PRAGMA recursive_triggers")
  end

  test "the counter equals a real count through adds, sign-ins, deletes and a delete-all" do
    assert counter() == real()
    a = user("c-a")
    _ = user("c-b")
    _ = user("c-c")
    assert counter() == real()
    # a later sign-in: an update, not a new account
    _ = user("c-a")
    assert counter() == real()
    :ok = AccountDeletion.delete(a.id)
    assert counter() == real()
    Repo.delete_all("users")
    assert counter() == 0
    assert real() == 0
  end

  test "an INSERT OR REPLACE (never used for accounts) still keeps it exact" do
    u = user("c-r")
    before = counter()

    Repo.query!(
      "INSERT OR REPLACE INTO users (id, provider, provider_id, name, inserted_at, updated_at) SELECT id, provider, provider_id, 'Renamed', inserted_at, updated_at FROM users WHERE id = ?",
      [u.id]
    )

    assert counter() == before
    assert counter() == real()
  end

  test "the Today card's Accounts is the counter's — no count of the table" do
    _ = user("c-s")
    assert Stats.summary().accounts == real()
    # (the counter set apart from the table: the card shows the counter — its
    # source, read in constant time)
    Repo.query!("UPDATE row_counts SET n = 4242 WHERE name = 'users'")
    assert Stats.summary().accounts == 4242
  end

  # (the live server's case: the migration runs on a database that already
  # has its accounts — the counter starts at their number, not 0; then the
  # triggers keep it)
  test "the migration on a database with accounts: the counter starts at their number" do
    for n <- 1..5, do: user("m-#{n}")
    # (loaded once per VM: a second run, or ecto.migrate's own, finds it)
    mod = Hoodride.Repo.Migrations.AddRowCounts

    unless Code.ensure_loaded?(mod),
      do: Code.compile_file("priv/repo/migrations/20261212032446_add_row_counts.exs")

    version = 20_261_212_032_446
    :ok = Ecto.Migrator.down(Repo, version, mod, log: false)
    refute table?("row_counts")
    for n <- 6..7, do: user("m-#{n}")
    :ok = Ecto.Migrator.up(Repo, version, mod, log: false)
    assert counter() == real()
    assert real() >= 7
    _ = user("m-8")
    assert counter() == real()
  end

  defp table?(name) do
    %{rows: rows} =
      Repo.query!("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1", [name])

    rows != []
  end

  # (coverage audit, round 37) the counter's row gone (never expected):
  # Accounts still right, counted the slow way
  test "no counter row: Accounts counted the slow way" do
    _ = user("f-1")
    Repo.query!("DELETE FROM row_counts")
    assert Stats.summary().accounts == real()
  end
end
