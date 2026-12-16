defmodule Hoodride.TokenPruneTest do
  @moduledoc """
  Expired sign-in records deleted once a day (Hoodride.TokenPrune — owner,
  2026-12-06): before, only at start-up (every deploy) or at that person's
  next sign-in or renewal, so someone who stopped using the app kept a
  useless row until the next deploy — longer than the privacy policy
  promises ("expired records are deleted within a day"). Its own process,
  not the Sweeper (which stays memory-only and never waits on the
  database); a database that refuses is tried again an hour later; a
  jumped clock skips a pass (a wrong clock must never delete valid
  sign-ins).
  """
  use Hoodride.DataCase, async: false
  import ExUnit.CaptureLog

  alias Hoodride.{Accounts, Limits, Repo, SessionTokens, TokenPrune}
  alias Hoodride.TestHelpers

  @day 86_400_000

  defp user(key) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "dev", provider_id: key, name: key})
    u
  end

  defp rows(u), do: Repo.query!("SELECT count(*) FROM user_tokens WHERE user_id = ?", [u.id]).rows

  defp age(raw, ms, auth_ms), do: TestHelpers.age_sign_in(%{"user_token" => raw}, ms, auth_ms)

  # three sign-ins: one valid, one 31 days old, one from a real sign-in a
  # year and a day ago
  defp three(u) do
    {:ok, ok} = SessionTokens.create(u.id)
    {:ok, old} = SessionTokens.create(u.id)
    {:ok, ancient} = SessionTokens.create(u.id)
    age(old, 31 * @day, 0)
    age(ancient, 0, 366 * @day)
    ok
  end

  test "expired records go (30 days, or a year from the real sign-in); valid ones stay" do
    u = user("tp-expired")
    ok = three(u)

    assert {:ok, 2} = SessionTokens.prune_expired()
    assert rows(u) == [[1]]
    assert {:ok, _} = SessionTokens.lookup(ok)
  end

  test "the daily pass does it (no restart, no sign-in needed)" do
    u = user("tp-pass")
    three(u)
    pid = start_supervised!({TokenPrune, every_ms: :manual, name: :token_prune_test})

    send(pid, :prune)
    _ = :sys.get_state(pid)

    assert rows(u) == [[1]]
  end

  # the first pass soon after start, then daily: a server restarted at
  # least once a day (each deploy) never reached a day's wait, so nothing
  # was ever deleted (data review, admin batch 2)
  test "the first pass comes soon after start; then it wakes once a day" do
    pid =
      start_supervised!({TokenPrune, every_ms: Limits.token_prune_every_ms(), name: :tp_daily})

    %{timer: timer} = :sys.get_state(pid)
    left = Process.read_timer(timer)
    assert left > 0 and left <= Limits.token_prune_first_ms()
    assert Limits.token_prune_first_ms() < Limits.token_prune_every_ms()

    send(pid, :prune)
    %{timer: timer} = :sys.get_state(pid)
    left = Process.read_timer(timer)
    assert left > Limits.token_prune_every_ms() - 5_000 and left <= Limits.token_prune_every_ms()
  end

  test "the database refuses: logged, tried again an hour later — never a crash" do
    clock = {1_000_000, 0}
    refuse = fn -> {:error, "database or disk is full"} end

    log =
      capture_log(fn ->
        assert TokenPrune.pass(clock, clock, refuse) == {:retry, Limits.token_prune_retry_ms()}
      end)

    assert log =~ "couldn't delete expired sign-ins"
  end

  # (review round 21) the error log's trim needs no database: the database
  # refusing (a full disk, say) — the old lines still go (the privacy
  # policy's 14 days)
  test "the database refusing: the error log trimmed all the same" do
    dir = Path.join(System.tmp_dir!(), "hoodride-prune-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "errors.log")
    Application.put_env(:hoodride, :error_log, path)

    on_exit(fn ->
      Application.delete_env(:hoodride, :error_log)
      File.rm_rf(dir)
    end)

    File.write!(path, "2020-01-01 10:00:00.000 [error] ancient" <> <<10>>)
    Repo.query!("ALTER TABLE user_tokens RENAME TO user_tokens_away")
    capture_log(fn -> assert {:error, _} = TokenPrune.daily() end)
    assert File.read!(path) == ""
  end

  # (round 40: the rescue no test reached) the error log's trim failing
  # outright (a bug, a setting gone wrong): said in the log — the rest of
  # the pass goes on, never a crash
  test "the error log's trim failing: said, the rest of the pass still done" do
    Application.put_env(:hoodride, :error_log, %{not: "a path"})
    on_exit(fn -> Application.delete_env(:hoodride, :error_log) end)

    log =
      capture_log(fn ->
        assert {:ok, n} = TokenPrune.daily()
        assert is_integer(n)
      end)

    assert log =~ "error log: old lines not dropped"
  end

  test "the clock jumped since the last pass: skipped — nothing deleted on a wrong clock" do
    last = {1_000_000, 0}
    # the wall clock moved an hour while the steady one moved a minute
    now = {1_000_000 + 3_600, 60}
    never = fn -> flunk("pruned on a jumped clock") end

    log = capture_log(fn -> assert TokenPrune.pass(last, now, never) == :skipped end)
    assert log =~ "clock jumped"
  end

  test "a normal day: pruned, the next pass a day later" do
    last = {1_000_000, 0}
    now = {1_000_000 + 86_400, 86_400}
    assert TokenPrune.pass(last, now, fn -> {:ok, 3} end) == {:ok, 3}
  end

  # (round 10 — mutation: these could change and every test still passed)
  test "it runs: started with the app" do
    assert pid = Process.whereis(TokenPrune)

    assert {_, ^pid, :worker, _} =
             List.keyfind(Supervisor.which_children(Hoodride.Supervisor), TokenPrune, 0)
  end

  test "a refused pass really waits only the retry, not a day" do
    refuse = fn -> {:error, "database is locked"} end

    pid =
      start_supervised!(
        {TokenPrune, every_ms: Limits.token_prune_every_ms(), name: :tp_retry, prune: refuse}
      )

    capture_log(fn ->
      send(pid, :prune)
      _ = :sys.get_state(pid)
    end)

    %{timer: timer} = :sys.get_state(pid)
    left = Process.read_timer(timer)
    assert left > Limits.token_prune_retry_ms() - 5_000 and left <= Limits.token_prune_retry_ms()
  end

  # a pass skipped on a jumped clock tries again soon too: else expired rows
  # could wait two days (round 10 review)
  test "after each outcome: the next pass — a day, or the retry" do
    every = Limits.token_prune_every_ms()
    retry = Limits.token_prune_retry_ms()
    assert TokenPrune.next_in({:ok, 3}, every) == every
    assert TokenPrune.next_in({:retry, retry}, every) == retry
    assert TokenPrune.next_in(:skipped, every) == retry
  end

  test "a stray message: ignored, no restart (the schedule kept)" do
    pid =
      start_supervised!({TokenPrune, every_ms: Limits.token_prune_every_ms(), name: :tp_stray})

    %{timer: timer} = :sys.get_state(pid)
    send(pid, :something_else)
    assert %{timer: ^timer} = :sys.get_state(pid)
  end

  # (owner, 2026-12-06: "add the index") the daily delete finds expired rows
  # through an index on each date, not by reading every row — the database's
  # one write lock held for milliseconds at any size, not ~1 s at a million
  # accounts. SQLite answers an OR of two indexed columns with both indexes
  # ("MULTI-INDEX OR") — asked of the very query the delete runs
  # (SessionTokens.prune_query/1), as Ecto writes it
  test "the daily delete uses the indexes on both dates — never a scan of every row" do
    {sql, params} =
      Ecto.Adapters.SQL.to_sql(:delete_all, Repo, SessionTokens.prune_query(1_000_000))

    plan =
      Repo.query!("EXPLAIN QUERY PLAN " <> sql, params).rows
      |> Enum.map_join("\n", &List.last/1)

    refute plan =~ ~r/^SCAN user_tokens$/m, plan
    assert plan =~ "inserted_at", plan
    assert plan =~ "authenticated_at", plan
  end

  test "the privacy policy's promise matches: deleted within a day" do
    assert Limits.token_prune_every_ms() <= @day
    assert File.read!("priv/static/privacy.html") =~ "expired records are deleted within a day"
  end
end
