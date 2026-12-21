defmodule Hoodride.SecureDeleteTest do
  # (owner, 2026-12-19) what's deleted is gone from the database file — not
  # left readable in its free pages until something overwrites them:
  # SQLite's secure_delete, on for every connection (config/config.exs —
  # sqlite.org/pragma.html; Android's and Firefox's SQLite have it on)
  use Hoodride.DataCase, async: false

  alias Exqlite.Sqlite3
  alias Hoodride.Repo

  test "every connection of the app's has it on — and its write-ahead log emptied each time it starts over" do
    assert Application.get_env(:hoodride, Repo)[:secure_delete] == :on
    assert %{rows: [[1]]} = Repo.query!("PRAGMA secure_delete")
    assert %{rows: [[0]]} = Repo.query!("PRAGMA journal_size_limit")
    # (round B3: the daily pass empties the log — TRUNCATE, a short wait —
    # after the day's deletions: the fold tests below)
  end

  # (round B4) never PRAGMA busy_timeout on the pool's connections: exqlite
  # sets its own busy handler (cancellable — a timeout, a dead caller) and
  # that PRAGMA replaces it for good (deps/exqlite connection.ex; sqlite.org
  # c3ref/busy_timeout: it "clears any previously set handler")
  test "no code sets busy_timeout by PRAGMA" do
    # (round B5: config's custom_pragmas too — the pool's connections run
    # them; any spelling of the pragma, not only right after a quote)
    files =
      Path.wildcard("lib/**/*.ex") ++
        Path.wildcard("config/**/*.exs") ++ Path.wildcard("priv/repo/**/*.exs")

    assert Enum.any?(files, &String.ends_with?(&1, "config/config.exs"))
    assert length(files) > 50

    # (code only — comments may name it; the Repo's own `busy_timeout:`
    # option is exqlite's handler, the right way)
    offenders =
      for f <- files,
          code = f |> File.read!() |> String.replace(~r/^\s*#.*$/m, ""),
          code =~ ~r/PRAGMA\s+busy_timeout/i or
            code =~ ~r/custom_pragmas:[^\]]*busy_timeout/s,
          do: f

    assert offenders == []
  end

  # (round B4) the daily pass's fold: on its own short-lived connection,
  # a short wait of its own — the log emptied
  # (a fresh, emptied folder per test — ExUnit's tmp_dir: a name made
  # with unique_integer repeats across runs, and a leftover database broke one)
  @tag :tmp_dir
  test "the log folded and emptied, on a connection of its own", %{tmp_dir: dir} do
    File.mkdir_p!(dir)
    path = Path.join(dir, "t.db")
    {:ok, db} = Sqlite3.open(path)
    :ok = Sqlite3.execute(db, "PRAGMA journal_mode = WAL")
    :ok = Sqlite3.execute(db, "PRAGMA wal_autocheckpoint = 0")
    :ok = Sqlite3.execute(db, "CREATE TABLE t (id INTEGER PRIMARY KEY, body TEXT)")
    for i <- 1..50, do: :ok = Sqlite3.execute(db, "INSERT INTO t (body) VALUES ('row #{i}')")
    assert File.stat!(path <> "-wal").size > 0

    log = ExUnit.CaptureLog.capture_log(fn -> Hoodride.TokenPrune.fold_log(path) end)
    refute log =~ "not folded"
    assert File.stat!(path <> "-wal").size == 0
    Sqlite3.close(db)
    File.rm_rf!(dir)
  end

  # (round B5) a writer in the way: it waits half a second, no more, and
  # says so in the log; tried again tomorrow
  # (a fresh, emptied folder per test — ExUnit's tmp_dir: a name made
  # with unique_integer repeats across runs, and a leftover database broke one)
  @tag :tmp_dir
  test "a writer in the way: waits its moment, then says so", %{tmp_dir: dir} do
    File.mkdir_p!(dir)
    path = Path.join(dir, "t.db")
    {:ok, db} = Sqlite3.open(path)
    :ok = Sqlite3.execute(db, "PRAGMA journal_mode = WAL")
    :ok = Sqlite3.execute(db, "PRAGMA wal_autocheckpoint = 0")
    :ok = Sqlite3.execute(db, "CREATE TABLE t (id INTEGER PRIMARY KEY, body TEXT)")
    for i <- 1..20, do: :ok = Sqlite3.execute(db, "INSERT INTO t (body) VALUES ('row #{i}')")
    :ok = Sqlite3.execute(db, "BEGIN IMMEDIATE")
    :ok = Sqlite3.execute(db, "INSERT INTO t (body) VALUES ('held')")

    {us, log} =
      :timer.tc(fn ->
        ExUnit.CaptureLog.capture_log(fn -> Hoodride.TokenPrune.fold_log(path) end)
      end)

    assert log =~ "not folded"
    assert us >= 400_000, "waited #{div(us, 1000)} ms"
    assert us < 3_000_000, "waited #{div(us, 1000)} ms"
    :ok = Sqlite3.execute(db, "ROLLBACK")
    Sqlite3.close(db)
    File.rm_rf!(dir)
  end

  # (round B5) a wrong path never makes an empty database — it says so
  test "a missing file: not created, said in the log" do
    path = Path.join(System.tmp_dir!(), "hoodride_none_#{System.unique_integer([:positive])}.db")
    log = ExUnit.CaptureLog.capture_log(fn -> Hoodride.TokenPrune.fold_log(path) end)
    assert log =~ "not folded"
    refute File.exists?(path)
  end

  test "by default: the app's own database" do
    db = Keyword.fetch!(Application.get_env(:hoodride, Repo), :database)
    # (the sandbox's open transaction may hold the log — only that it opened
    # the app's file, never made another, and never failed to open it)
    before = File.ls!(Path.dirname(db))
    log = ExUnit.CaptureLog.capture_log(fn -> Hoodride.TokenPrune.fold_log() end)
    refute log =~ "unable to open"
    refute log =~ "not folded ("
    assert File.ls!(Path.dirname(db)) -- before == []
    assert File.exists?(db)
  end

  # (round B6) a database not in WAL mode: its counts are -1 — said so, never
  # taken as folded (sqlite.org/pragma.html#pragma_wal_checkpoint)
  # (a fresh, emptied folder per test — ExUnit's tmp_dir: a name made
  # with unique_integer repeats across runs, and a leftover database broke one)
  @tag :tmp_dir
  test "not in WAL mode: said so", %{tmp_dir: dir} do
    File.mkdir_p!(dir)
    path = Path.join(dir, "t.db")
    {:ok, db} = Sqlite3.open(path)
    :ok = Sqlite3.execute(db, "PRAGMA journal_mode = DELETE")
    :ok = Sqlite3.execute(db, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
    Sqlite3.close(db)
    log = ExUnit.CaptureLog.capture_log(fn -> Hoodride.TokenPrune.fold_log(path) end)
    assert log =~ "not folded today"
    File.rm_rf(dir)
  end

  # (round B6) the manual path for a big database: as the admin link's
  # helper — a VM of its own (never rpc into the running app), only with the
  # app stopped (systemd's "inactive" or "failed", never "activating")
  test "deploy/migrate.sh: the release's own migrate, only with the app stopped" do
    sh = File.read!("deploy/migrate.sh")
    refute sh =~ " rpc "
    assert sh =~ ~s|run_unit "$UNIT" 'Hoodride.Release.migrate()'|
    assert sh =~ ~s|-- "$rel/bin/hoodride" eval "$@"|
    # (round B8: a unit of its own, as the app runs — systemd-run; the
    # cookie read from the settings file by systemd, never on a command line)
    assert sh =~ ~s|SYSTEMD_RUN="${HOODRIDE_SYSTEMD_RUN:-systemd-run}"|
    assert sh =~ ~s|"$SYSTEMD_RUN" --unit="$name" --wait --pipe --collect|
    refute sh =~ "RELEASE_COOKIE="
    assert sh =~ ~s|"$SYSTEMCTL" show -p ActiveState --value hoodride|
    # (the real pieces by default — the tests' stand-ins only when set;
    # through sudo, env_reset drops them: every branch run on Linux in
    # DeployRollbackTest)
    assert sh =~ ~s|SYSTEMCTL="${HOODRIDE_SYSTEMCTL:-systemctl}"|
    assert sh =~ ~s|RELEASES="${HOODRIDE_RELEASES:-/opt/hoodride/releases}"|
    assert sh =~ ~s|STATE_DIR="${HOODRIDE_STATE_DIR:-/var/lib/hoodride}"|
    assert sh =~ ~s|ENV_FILE="${HOODRIDE_ENV_FILE:-/etc/hoodride/env}"|
    # (round B7 — the release phase: switch.sh gives it the new release;
    # only one under /opt/hoodride/releases, never a path from elsewhere)
    assert sh =~ ~s|case "$rel/" in\n  "$RELEASES"/*/) ;;|
    # (VACUUM's temporary copy beside the database, on its disk — never
    # /var/tmp on another: sqlite.org/tempfiles.html)
    assert sh =~ ~s|"Environment=SQLITE_TMPDIR=$STATE_DIR"|
    # (no release at all: said so — never a silent exit; BashFAQ 004)
    assert sh =~ "shopt -s nullglob"
    assert sh =~ ~r/case "\$state" in\s+inactive\|failed\) ;;/
    refute sh =~ "is-active"
  end

  # a database file as the app's (write-ahead log), a row of words written
  # and deleted — are the words still in the file?
  defp left_after_delete(secure, dir) do
    File.mkdir_p!(dir)
    path = Path.join(dir, "t.db")
    words = "a chat line no one should read again #{System.unique_integer([:positive])}"
    {:ok, db} = Sqlite3.open(path)

    try do
      :ok = Sqlite3.execute(db, "PRAGMA journal_mode = WAL")
      :ok = Sqlite3.execute(db, "PRAGMA secure_delete = #{if secure, do: "ON", else: "OFF"}")
      :ok = Sqlite3.execute(db, "CREATE TABLE t (id INTEGER PRIMARY KEY, body TEXT)")
      # (others around it: the page stays in use — never freed whole)
      for i <- 1..20, do: :ok = Sqlite3.execute(db, "INSERT INTO t (body) VALUES ('keep #{i}')")
      :ok = Sqlite3.execute(db, "INSERT INTO t (body) VALUES ('#{words}')")
      for i <- 21..40, do: :ok = Sqlite3.execute(db, "INSERT INTO t (body) VALUES ('keep #{i}')")
      :ok = Sqlite3.execute(db, "PRAGMA wal_checkpoint(TRUNCATE)")
      # (the check sees them: in the file before they're deleted)
      true = in_files?(path, words)
      :ok = Sqlite3.execute(db, "DELETE FROM t WHERE body = '#{words}'")
      :ok = Sqlite3.execute(db, "PRAGMA wal_checkpoint(TRUNCATE)")
    after
      Sqlite3.close(db)
    end

    found = in_files?(path, words)
    File.rm_rf!(dir)
    found
  end

  # (by name — a wildcard reads Windows' "\\" in the temp folder's path as
  # an escape and matches nothing: the check blind, every file "clean")
  defp in_files?(path, words) do
    [path, path <> "-wal", path <> "-journal"]
    |> Enum.filter(&File.exists?/1)
    |> Enum.any?(&(File.read!(&1) =~ words))
  end

  # (round B1) what was deleted BEFORE secure_delete was on: still in the
  # free pages — the one-time VACUUM (priv/repo/migrations/*_vacuum_once)
  # clears it
  # (a fresh, emptied folder per test — ExUnit's tmp_dir: a name made
  # with unique_integer repeats across runs, and a leftover database broke one)
  @tag :tmp_dir
  test "deleted before it was on: VACUUM, once, clears it from the file", %{tmp_dir: dir} do
    File.mkdir_p!(dir)
    path = Path.join(dir, "t.db")
    words = "deleted before the deploy #{System.unique_integer([:positive])}"
    {:ok, db} = Sqlite3.open(path)

    try do
      :ok = Sqlite3.execute(db, "PRAGMA journal_mode = WAL")
      :ok = Sqlite3.execute(db, "CREATE TABLE t (id INTEGER PRIMARY KEY, body TEXT)")
      for i <- 1..20, do: :ok = Sqlite3.execute(db, "INSERT INTO t (body) VALUES ('keep #{i}')")
      :ok = Sqlite3.execute(db, "INSERT INTO t (body) VALUES ('#{words}')")
      for i <- 21..40, do: :ok = Sqlite3.execute(db, "INSERT INTO t (body) VALUES ('keep #{i}')")
      :ok = Sqlite3.execute(db, "DELETE FROM t WHERE body = '#{words}'")
      :ok = Sqlite3.execute(db, "PRAGMA wal_checkpoint(TRUNCATE)")
      # (secure_delete off then: still readable)
      true = in_files?(path, words)
      :ok = Sqlite3.execute(db, "VACUUM")
      :ok = Sqlite3.execute(db, "PRAGMA wal_checkpoint(TRUNCATE)")
    after
      Sqlite3.close(db)
    end

    refute in_files?(path, words)
    File.rm_rf!(dir)

    [migration] = Path.wildcard("priv/repo/migrations/*_vacuum_once.exs")
    text = File.read!(migration)
    assert text =~ ~s{query!("VACUUM", [], timeout: :infinity)}
    # (in order: disk first, the VACUUM, memory back after — round B6)
    [file_at, vac_at, mem_at] =
      for w <- ["PRAGMA temp_store = FILE", ~s{query!("VACUUM"}, "PRAGMA temp_store = MEMORY"],
          do: :binary.match(text, w) |> elem(0)

    assert file_at < vac_at and vac_at < mem_at
    # (round B5: always — a freelist count of 0 left deleted rows in pages
    # still in use; its temporary copy on disk, never in memory)
    refute File.read!(migration) =~ ~s{query!("PRAGMA freelist_count")}
    assert File.read!(migration) =~ ~s{PRAGMA temp_store = FILE}
  end

  # (round B6) temp_store is per connection: the VACUUM must run on the very
  # connection told FILE — run through a real pool (the app's has 5; the
  # tests' sandbox has 1, which hid it), every connection is back on MEMORY
  # after: none left on FILE, none skipped (Ecto: Repo.checkout/2 — "multiple
  # operations against the repository in a row" on one connection)
  # (a fresh, emptied folder per test — ExUnit's tmp_dir: a name made
  # with unique_integer repeats across runs, and a leftover database broke one)
  @tag :tmp_dir
  test "the VACUUM migration: its pragmas and VACUUM on one connection — none left changed", %{
    tmp_dir: dir
  } do
    File.mkdir_p!(dir)
    path = Path.join(dir, "t.db")
    {:ok, db} = Sqlite3.open(path)
    :ok = Sqlite3.execute(db, "PRAGMA journal_mode = WAL")
    :ok = Sqlite3.execute(db, "PRAGMA secure_delete = OFF")
    :ok = Sqlite3.execute(db, "CREATE TABLE t (id INTEGER PRIMARY KEY, body TEXT)")
    # (round B7: words deleted before secure_delete, in a page still in use
    # — the migration must clear them from the database FILE itself)
    words = "deleted before it was on #{System.unique_integer([:positive])}"
    for i <- 1..40, do: :ok = Sqlite3.execute(db, "INSERT INTO t (body) VALUES ('kept #{i}')")
    :ok = Sqlite3.execute(db, "INSERT INTO t (body) VALUES ('#{words}')")
    :ok = Sqlite3.execute(db, "DELETE FROM t WHERE body = '#{words}'")
    :ok = Sqlite3.execute(db, "PRAGMA wal_checkpoint(TRUNCATE)")
    Sqlite3.close(db)
    assert File.read!(path) =~ words

    {:ok, pid} =
      Repo.start_link(
        name: nil,
        database: path,
        pool: DBConnection.ConnectionPool,
        pool_size: 3,
        temp_store: :memory
      )

    Repo.put_dynamic_repo(pid)

    try do
      [migration] = Path.wildcard("priv/repo/migrations/*_vacuum_once.exs")
      [{mod, _}] = Code.require_file(migration)
      [_, version] = Regex.run(~r{/(\d+)_vacuum_once\.exs$}, migration)

      ExUnit.CaptureLog.capture_log(fn ->
        assert Ecto.Migrator.up(Repo, String.to_integer(version), mod,
                 dynamic_repo: pid,
                 log: false
               ) == :ok
      end)

      # (all three connections held at once: each one's temp_store)
      me = self()

      holders =
        for _ <- 1..3 do
          Task.async(fn ->
            Repo.put_dynamic_repo(pid)

            Repo.checkout(fn ->
              %{rows: [[v]]} = Repo.query!("PRAGMA temp_store")
              send(me, {:store, v})

              receive do
                :go -> :ok
              end
            end)
          end)
        end

      stores =
        for _ <- 1..3 do
          assert_receive {:store, v}, 5000
          v
        end

      Enum.each(holders, &send(&1.pid, :go))
      Enum.each(holders, &Task.await/1)
      # (2 = MEMORY: sqlite.org/pragma.html#pragma_temp_store)
      assert stores == [2, 2, 2]
      # (round B7: folded in at once — the database FILE itself rewritten,
      # the deleted words gone from it, never left there until tomorrow's
      # pass; nor in the log)
      refute File.read!(path) =~ words
      refute in_files?(path, words)
    after
      Repo.put_dynamic_repo(Repo)
      Supervisor.stop(pid)
      # (Windows may hold a just-closed file a moment)
      File.rm_rf(dir)
    end
  end

  # (round B9) the release phase's check after its database changes: all
  # this release's migrations run — one left (a run stopped from outside):
  # said so
  # (round B12) the release phase's check, as migrate.sh gives it: it
  # parses, it halts with 3 when changes are left, and — every migration run
  # — it says MIGRATED (read from the script itself: never a copy that
  # drifted)
  test "the release phase's check expression: parses, and says MIGRATED when all are run" do
    [_, expr] = Regex.run(~r/^check='([^']+)'$/m, File.read!("deploy/migrate.sh"))
    ast = Code.string_to_quoted!(expr)
    assert Macro.to_string(ast) =~ "System.halt(3)"
    assert Macro.to_string(ast) =~ ~s{IO.puts("MIGRATED")}
    # (round B13: both branches run, the halt turned into a throw — never a
    # stop of this test run)
    safe =
      Macro.prewalk(ast, fn
        {{:., _, [{:__aliases__, _, [:System]}, :halt]}, _, [code]} ->
          quote(do: throw({:halt, unquote(code)}))

        other ->
          other
      end)

    assert ExUnit.CaptureIO.capture_io(fn -> Code.eval_quoted(safe) end) == "MIGRATED\n"
    [newest] = Path.wildcard("priv/repo/migrations/*.exs") |> Enum.sort() |> Enum.take(-1)
    [_, version] = Regex.run(~r{/(\d+)_[^/]+\.exs$}, newest)
    Repo.query!("DELETE FROM schema_migrations WHERE version = ?1", [String.to_integer(version)])
    assert catch_throw(Code.eval_quoted(safe)) == {:halt, 3}
  end

  test "Release.migrated?: every migration run — one left, it says so" do
    assert Hoodride.Release.migrated?()
    [newest] = Path.wildcard("priv/repo/migrations/*.exs") |> Enum.sort() |> Enum.take(-1)
    [_, version] = Regex.run(~r{/(\d+)_[^/]+\.exs$}, newest)
    Repo.query!("DELETE FROM schema_migrations WHERE version = ?1", [String.to_integer(version)])
    refute Hoodride.Release.migrated?()
  end

  @tag :tmp_dir
  test "a deleted row's words: gone from the file with it on — still there without (the check sees them)",
       %{tmp_dir: dir} do
    refute left_after_delete(
             Application.get_env(:hoodride, Repo)[:secure_delete] == :on,
             Path.join(dir, "on")
           )

    assert left_after_delete(false, Path.join(dir, "off"))
  end
end
