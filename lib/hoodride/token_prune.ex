defmodule Hoodride.TokenPrune do
  @moduledoc """
  Expired sign-in records deleted once a day (owner, 2026-12-06).

  Before, everyone's were deleted only at start-up (every deploy), and one
  person's at their next sign-in or renewal: someone who stopped using the
  app kept a useless row until the next deploy — longer than the privacy
  policy promises ("expired records are deleted within a day",
  `Limits.token_prune_every_ms`). Expired rows never sign anyone in (every
  lookup checks the dates); this is about keeping the promise.

  Its own process, not the Sweeper: the Sweeper runs every minute, never
  touches the database and must never wait on it (a slow database would
  stall cars, requests and presence behind it). The delete finds expired
  rows through an index on each date (MULTI-INDEX OR — TokenPruneTest),
  never by reading every row: milliseconds on a normal day (the first pass
  after a long gap has more to delete).

    * the database refuses (a full disk, a lock): logged, tried again after
      `Limits.token_prune_retry_ms` — not a crash (anything else unexpected
      restarts this process alone);
    * the wall clock jumped since the last pass (a wrong clock corrected):
      that pass is skipped — a clock that ran ahead must never delete valid
      sign-ins (the Sweeper's own judgement: Sweeper.clock_jumped/2) — and
      tried again after `Limits.token_prune_retry_ms`;
    * memory needs nothing: the Sweeper drops expired sign-ins from it every
      minute.
  """
  use GenServer
  require Logger

  alias Hoodride.{Limits, Repo, SessionTokens, Sweeper}

  def start_link(opts) do
    every =
      Keyword.get(
        opts,
        :every_ms,
        Application.get_env(:hoodride, :token_prune_every_ms, Limits.token_prune_every_ms())
      )

    # (`prune`: the tests' stand-in for the delete — a refusal, say)
    prune = Keyword.get(opts, :prune, &daily/0)
    GenServer.start_link(__MODULE__, {every, prune}, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl true
  # the first pass soon after start (Limits.token_prune_first_ms), then
  # daily: a server restarted at least once a day (each deploy) never
  # reached a day's wait, so nothing was ever deleted (data review, admin
  # batch 2)
  def init({every, prune}) do
    first = if is_integer(every), do: min(Limits.token_prune_first_ms(), every), else: every
    {:ok, %{every: every, prune: prune, clock: clock(), timer: schedule(every, first)}}
  end

  @impl true
  def handle_info(:prune, state) do
    now = clock()
    next = next_in(pass(state.clock, now, state.prune), state.every)
    {:noreply, %{state | clock: now, timer: schedule(state.every, next)}}
  end

  # anything else: ignored — a restart would reset the day's schedule
  def handle_info(_other, state), do: {:noreply, state}

  @doc false
  # when the next pass comes after this one's outcome: a day — or the retry,
  # after a refusal AND after a pass skipped on a jumped clock (waiting a
  # whole day then, expired rows could stay two: round 10 review)
  def next_in({:ok, _}, every), do: every
  def next_in({:retry, ms}, _every), do: ms
  def next_in(:skipped, _every), do: Limits.token_prune_retry_ms()

  @doc false
  # One pass, `then` and `now` as {wall_s, mono_s}; `prune` deletes:
  # {:ok, deleted} | :skipped (the clock jumped) | {:retry, ms} (refused)
  def pass(then, now, prune) do
    case Sweeper.clock_jumped(then, now) do
      {true, jump} ->
        Logger.warning(
          "sign-in: clock jumped #{jump} s since the last pass — expired sign-ins not deleted this time"
        )

        :skipped

      {false, _} ->
        case prune.() do
          {:ok, n} ->
            {:ok, n}

          {:error, why} ->
            retry = Limits.token_prune_retry_ms()

            Logger.warning(
              "sign-in: couldn't delete expired sign-ins (#{why}) — trying again in #{div(retry, 60_000)} min"
            )

            {:retry, retry}
        end
    end
  end

  @doc """
  The day's deletions: expired sign-ins, then appeals decided longer ago
  than Limits.appeal_keep_ms and reports dealt with longer ago than
  Limits.report_keep_ms, activity-log entries older than
  Limits.admin_log_keep_ms, and the error log's lines older than
  Limits.error_log_keep_days (admin batch 2 — the privacy policy's
  promise) → `{:ok, deleted}`, or `{:error, why}` (the database refused:
  the whole pass is tried again later; each deletion is safe to repeat).
  """
  def daily do
    # (the error log's lines older than its keep time — the privacy
    # policy's 14 days: review round 19; FIRST, needing no database — a
    # database refusing (a full disk) held it back: round 21; a file it
    # can't rewrite is said in the log, the rest of the pass goes on)
    prune_error_log()

    with {:ok, tokens} <- SessionTokens.prune_expired() do
      n =
        tokens + Hoodride.Moderation.prune_appeals() + Hoodride.Reports.prune() +
          Hoodride.Reports.prune_deleted() + Hoodride.Accounts.fill_sign_in_codes() +
          Hoodride.Blocks.prune_kept() +
          Hoodride.Admin.prune_actions() + Hoodride.Admin.prune_sessions()

      fold_log()
      {:ok, n}
    end
  rescue
    e in [Exqlite.Error, DBConnection.ConnectionError] -> {:error, Exception.message(e)}
  end

  # the write-ahead log folded into the database file AND emptied, right
  # after the day's deletions — the usual practice for personal data
  # (secure_delete, then a TRUNCATE checkpoint: deleted rows' older copies
  # left in the log's frames otherwise — antonz.org "Secure delete in
  # SQLite"; sqlite.org/pragma.html wal_checkpoint). On a connection of its
  # own, opened for it and closed after, with a short wait of its own (500
  # ms, exqlite's set_busy_timeout): the pool's connections never touched —
  # `PRAGMA busy_timeout` there replaces exqlite's own busy handler for good
  # (round B4; deps/exqlite connection.ex; sqlite.org c3ref/busy_timeout).
  # Readers never wait (TRUNCATE "does not impede readers"), writers at most
  # that half second; out of time it goes on as PASSIVE — said (a warning:
  # the admin's Download shows it), tried again tomorrow. Its columns:
  # busy, frames in the log, frames folded (c3ref/wal_checkpoint_v2.html)
  @doc false
  def fold_log(path \\ Keyword.get(Application.get_env(:hoodride, Repo, []), :database)) do
    # (round B5: never created — a wrong path fails, warned, rather than an
    # empty file quietly "folded": sqlite.org/c3ref/open.html)
    {:ok, db} = Exqlite.Sqlite3.open(path, mode: :readwrite)

    result =
      try do
        :ok = Exqlite.Sqlite3.set_busy_timeout(db, 500)
        {:ok, st} = Exqlite.Sqlite3.prepare(db, "PRAGMA wal_checkpoint(TRUNCATE)")

        try do
          Exqlite.Sqlite3.fetch_all(db, st)
        after
          Exqlite.Sqlite3.release(db, st)
        end
      after
        Exqlite.Sqlite3.close(db)
      end

    case result do
      {:ok, [[0, log, log]]} when log >= 0 -> :ok
      other -> Logger.warning("database log not folded today (#{inspect(other, limit: 3)})")
    end

    :ok
  rescue
    e ->
      Logger.warning("database log not folded (#{Exception.message(e)})")
      :ok
  end

  defp prune_error_log do
    Hoodride.ErrorLog.prune()
  rescue
    e ->
      Logger.warning("error log: old lines not dropped (#{Exception.message(e)})")
      :ok
  end

  # (:manual in the tests: they send :prune on purpose)
  defp schedule(:manual, _ms), do: nil
  defp schedule(_every, ms), do: Process.send_after(self(), :prune, ms)

  defp clock, do: {System.system_time(:second), System.monotonic_time(:second)}
end
