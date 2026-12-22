defmodule Hoodride.SignInFailures do
  @moduledoc """
  Codes the providers refused, counted SITE-WIDE — to WATCH, never to
  block (RFC 6819 §4.4.1.12, "DoS Using Manufactured Authorization
  'codes'"). Only a refused CODE counts (HoodrideWeb.AuthController:
  Google's `invalid_grant`, Facebook's code 100) — never our own setup
  errors or their throttling.

    * over `alert` in `alert_window_ms`: one warning in the log
      ("sign-in: N codes refused…", deploy/errors.sh shows it) — someone
      may be trying made-up codes; the time to switch Turnstile on. A
      site-wide count that REFUSED sign-ins would be an off switch anyone
      could flip (one address makes hundreds of refused codes an hour): a
      known anti-pattern — global counts are telemetry, enforcement is per
      source (the sign-in budget, per address);
    * a provider throttling us (429, Facebook's 4/17/32/613): Google's own
      rule — its Retry-After if it gave one, else truncated exponential
      backoff with jitter (`backoff_ms` doubling to `backoff_max_ms`),
      reset by the next success. Only the providers can start this pause.

  It used to block an ADDRESS for an hour after 30 refused codes in 3
  minutes: one person on a café's Wi-Fi blocked sign-in for everyone there,
  and a Google outage counted too (review 2026-11-14 — OWASP: use IP limits
  "with caution", prefer soft limits). With the state one-time
  (Hoodride.SignInStates), each refused code needs a fresh sign-in start,
  and those are limited per address (`:sign_in_budget`).

  `config :hoodride, :sign_in_failures, alert:, alert_window_ms:,
  backoff_ms:, backoff_max_ms:`; nil = off (dev, tests). Monotonic ms.
  Rows: `{:alert, count, start}`, `{:backoff, level}`, `{:paused, until}`;
  Cloudflare's check as a circuit breaker (cleanup batch): ONE record,
  `{:cf, generation, opened_at, level, paused_until, trial_since}`, changed
  by compare-and-swap — its own, never Google's.
  """
  require Logger

  @table :sign_in_failures

  def init_table do
    Hoodride.ETS.new(@table, [:named_table, :public, :set])
    :ok
  end

  @doc "A provider refused a code: counted; past the mark, one warning for the owner."
  def record(now \\ now()) do
    case conf() do
      nil ->
        :ok

      c ->
        recent = bump(:alert, now, c[:alert_window_ms])

        # once per window: the count reaching the mark, not every one past it
        if recent == c[:alert],
          do:
            Logger.warning(
              "sign-in: #{recent} codes refused in #{div(c[:alert_window_ms], 60_000)} min — " <>
                "someone may be trying made-up codes (Turnstile stops it: GOOGLE_SETUP.md)"
            )

        :ok
    end
  end

  @doc """
  A Turnstile check failed (HoodrideWeb.Turnstile): counted the same way,
  site-wide, in its own count — one warning when it reaches the mark, never
  a block (Cloudflare: "log failed validations and unusual patterns"; a
  site-wide count that refused would be an off switch anyone could flip).
  No token, no address in the log.
  """
  def check_failed(now \\ now()) do
    check_failed_at(now)
  end

  @doc """
  Cloudflare's check unreachable, twice — the sign-in refused: said in the
  log at most once a minute (the log is capped: an outage under a flood of
  sign-ins mustn't push the older lines out), never counted as a failure.
  Off (no config: dev, most tests): said every time.
  """
  def check_unavailable(why, now \\ now()) do
    first =
      case conf() do
        nil -> true
        _ -> bump(:unavailable_log, now, Hoodride.Limits.turnstile_unavailable_log_ms()) == 1
      end

    if first,
      do:
        Logger.warning(
          "turnstile: Cloudflare's check unavailable (#{why}) — sign-ins refused (said once a minute)"
        )

    :ok
  end

  defp check_failed_at(now) do
    case conf() do
      nil ->
        :ok

      c ->
        recent = bump(:check_alert, now, c[:alert_window_ms])

        if recent == c[:alert],
          do:
            Logger.warning(
              "turnstile: #{recent} checks failed in #{div(c[:alert_window_ms], 60_000)} min — " <>
                "scripts may be trying to sign in (refused; per-address limits apply)"
            )

        :ok
    end
  end

  @doc """
  A provider throttling us: paused for its Retry-After (ms) if it gave one,
  else the next step of truncated exponential backoff with jitter
  (Google's rule: 1 s, 2 s, 4 s… at most 32 s).
  """
  def throttled(provider, retry_after_ms \\ nil, now \\ now()) do
    case conf() do
      nil ->
        :ok

      c ->
        level = :ets.update_counter(@table, :backoff, {2, 1}, {:backoff, 0})
        step = min(c[:backoff_max_ms], c[:backoff_ms] * Integer.pow(2, min(level - 1, 30)))
        wait = retry_after_ms || step + :rand.uniform(c[:backoff_ms]) - 1
        pause(wait, "#{provider} is throttling us", now)
    end
  end

  # ── Cloudflare's check as a circuit breaker (cleanup batch — Azure's
  # Circuit Breaker pattern, RFC 9110's Retry-After) ──
  #
  # (round D5 — Resilience4j's AtomicReference, a Clojure atom: the WHOLE
  # state in ONE record; every change reads it, works out the next, and
  # swaps it in only if it is still what was read — else reads again. No
  # moment where one part has changed and another not: rounds D1–D5 each
  # found a race in such a gap between separate rows.)
  #
  #   {:cf, generation, opened_at | nil (closed), level, paused_until,
  #    trial_since | nil}
  #
  # The generation (sony/gobreaker): noted as a check starts; opening and
  # closing each begin a new one — an answer from an older one counts for
  # nothing. The trial: ONE sign-in's ask once the pause is over, owning the
  # record's trial_since by when it began (gobreaker: under its lock).
  @closed {:cf, 0, nil, 0, 0, nil}

  defp cf do
    case :ets.lookup(@table, :cf) do
      [state] -> state
      [] -> @closed
    end
  end

  # read → next → swapped in only if unchanged (compare-and-swap); lost —
  # read again. `fun.(state)` → {result, next | :same}
  defp cf_change(fun) do
    old = cf()

    case fun.(old) do
      {result, :same} ->
        result

      {result, new} ->
        # (tests only: a competing change made here, before the swap lands
        # — the race, every time; nil in the app — round D6)
        if hook = Application.get_env(:hoodride, :cf_race_hook), do: hook.()

        swapped =
          case :ets.lookup(@table, :cf) do
            [] -> old == @closed and :ets.insert_new(@table, new)
            [^old] -> :ets.select_replace(@table, [{old, [], [{:const, new}]}]) == 1
            _ -> false
          end

        if swapped, do: result, else: cf_change(fun)
    end
  end

  # a trial older than a whole check (and one ask's time more — it can run a
  # moment past its own limit: round D2) is given up: another may try
  defp stale_ms do
    Application.get_env(:hoodride, :turnstile_total_ms, Hoodride.Limits.turnstile_total_ms()) +
      Application.get_env(:hoodride, :turnstile_verify_ms, Hoodride.Limits.turnstile_verify_ms())
  end

  # its Retry-After if Cloudflare gave one, else backoff that doubles (1 s,
  # 2 s, 4 s… at most 32 s) with jitter
  defp cf_wait(c, level, retry_after_ms) do
    retry_after_ms ||
      min(c[:backoff_max_ms], c[:backoff_ms] * Integer.pow(2, min(level - 1, 30))) +
        :rand.uniform(c[:backoff_ms]) - 1
  end

  @doc """
  The gate for a sign-in's check: `:closed` — ask; `:paused` — Cloudflare
  down or saying "too many" moments ago: refused at once, never asked;
  the pause over, ONE sign-in's ask is the trial (`:trial` — it owns the
  record's trial, `now` its mark), the others meanwhile `:busy`. Its own
  record: a Google pause never stops Cloudflare's checks, nor the other way
  round. Off (no config): always `:closed`.
  """
  def check_trial(now \\ now()), do: now |> check_gate() |> elem(0)

  @doc """
  The gate and the generation it was given in — from ONE read of the
  record (round D6 — sony/gobreaker reads both under one lock): what a
  sign-in's check notes as it starts.
  """
  def check_gate(now \\ now()) do
    if conf() == nil do
      {:closed, check_generation()}
    else
      stale = now - stale_ms()

      cf_change(fn
        {:cf, g, nil, _, _, _} ->
          {{:closed, g}, :same}

        {:cf, g, _, _, until, _} when until > now ->
          {{:paused, g}, :same}

        {:cf, g, _, _, _, since} when is_integer(since) and since >= stale ->
          {{:busy, g}, :same}

        {:cf, g, opened, level, until, _} ->
          {{:trial, g}, {:cf, g, opened, level, until, now}}
      end)
    end
  end

  @doc """
  The breaker's generation (round D3 — sony/gobreaker): noted as a check
  starts; every opening and closing begins a new one, and an answer from
  an older one counts for nothing.
  """
  def check_generation, do: elem(cf(), 1)

  @doc """
  Cloudflare down, or saying "too many" — `trial`: the mark check_trial
  gave (its owner), true (tests: whatever trial there is), or false.
  Closed: it opens — paused for Cloudflare's Retry-After, else the first
  step of backoff — said once. Open: the trial's failure steps the backoff
  and pauses again (its Retry-After, else a longer step). An answer from an
  older generation (a sign-in on its way as it opened), or a lost trial's
  (taken over as stale): counts for nothing — but its Retry-After, while
  open, still makes the pause longer (RFC 9110), never a step; a trial's
  own mark given back. (A failure with no generation — tests only — the
  same outage: the pause only ever made longer.)
  """
  def check_down(why, retry_after_ms \\ nil, trial \\ false, now \\ now(), gen \\ nil) do
    case conf() do
      nil ->
        :ok

      c ->
        result =
          cf_change(fn {:cf, g, opened, level, until, since} = state ->
            cond do
              # (an older sign-in's answer counts for nothing — but
              # Cloudflare's own Retry-After, while it's open, still makes
              # the pause longer: RFC 9110; never a step — round D6)
              gen != nil and gen != g ->
                {:dropped, honor_wait(give_back(state, trial), state, now, retry_after_ms)}

              opened == nil ->
                {:opened, {:cf, g + 1, now, 1, now + cf_wait(c, 1, retry_after_ms), nil}}

              trial == true or (is_integer(trial) and trial == since) ->
                next = level + 1

                {:stepped,
                 {:cf, g, opened, next, max(until, now + cf_wait(c, next, retry_after_ms)), nil}}

              # (a lost trial — taken over as stale: counts for nothing, but
              # Cloudflare's Retry-After still makes the pause longer, as an
              # older sign-in's — RFC 9110: round D7)
              is_integer(trial) ->
                {:dropped, honor_wait(:same, state, now, retry_after_ms)}

              true ->
                later = now + cf_wait(c, max(level, 1), retry_after_ms)

                {:extended,
                 if(later > until, do: {:cf, g, opened, level, later, since}, else: :same)}
            end
          end)

        # (a constant line, its facts in [how: …] — as deploy/errors.sh
        # groups them: round D3, Microsoft CA2254, Serilog)
        if result == :opened,
          do:
            Logger.warning(
              "turnstile: Cloudflare's check paused — sign-ins refused at once until it answers again [how: #{why}]"
            )

        :ok
    end
  end

  # (an answer dropped for its generation: a trial's own mark given back —
  # round D4; never another's)
  defp give_back({:cf, g, opened, level, until, since}, trial)
       when is_integer(trial) and trial == since,
       do: {:cf, g, opened, level, until, nil}

  defp give_back(_state, _trial), do: :same

  # (round D6) an older answer's Retry-After on an open breaker: the pause
  # only ever made longer
  defp honor_wait(next, {:cf, _, opened, _, until, _} = state, now, ms)
       when opened != nil and is_integer(ms) and now + ms > until do
    {:cf, g, o, l, _, since} = if next == :same, do: state, else: next
    {:cf, g, o, l, now + ms, since}
  end

  defp honor_wait(next, _state, _now, _ms), do: next

  @doc """
  Cloudflare answered (a pass or a refusal): the breaker closes — said
  once, with how long it was out (round D2 — log every transition,
  BEE-12001, Polly's OnClosed). An answer from an older generation counts
  for nothing (its trial's mark given back); any other — a lost trial's
  late one too — is Cloudflare answering: it closes.
  """
  def check_answered(now \\ now(), gen \\ nil, trial \\ false) do
    result =
      cf_change(fn {:cf, g, opened, _, _, _} = state ->
        cond do
          gen != nil and gen != g -> {:dropped, give_back(state, trial)}
          opened == nil -> {:closed_already, :same}
          true -> {{:closed, opened}, {:cf, g + 1, nil, 0, 0, nil}}
        end
      end)

    case result do
      {:closed, opened} ->
        Logger.warning(
          "turnstile: Cloudflare's check answered again — sign-ins checked as before [how: out #{div(max(now - opened, 0), 1000)} s]"
        )

      _ ->
        :ok
    end

    :ok
  end

  @doc "How long Cloudflare's pause still runs (ms), 0 when none."
  def check_wait_ms(now \\ now()) do
    case conf() != nil and cf() do
      {:cf, _, opened, _, until, _} when opened != nil and until > now -> until - now
      _ -> 0
    end
  end

  @doc "The pause's time come (tests: a pause's end without waiting it out)."
  def check_pause_over do
    t = now() - 1

    cf_change(fn
      {:cf, _, nil, _, _, _} -> {:ok, :same}
      {:cf, g, opened, level, _, since} -> {:ok, {:cf, g, opened, level, t, since}}
    end)
  end

  @doc "A provider answered: the backoff starts over."
  def answered do
    :ets.delete(@table, :backoff)
    :ok
  end

  @doc "Codes refused in the current alert window (tests, the log)."
  def count do
    case :ets.lookup(@table, :alert) do
      [{_, n, _}] -> n
      [] -> 0
    end
  end

  @doc "Are calls to the providers paused right now?"
  def paused?(now \\ now()), do: wait_ms(now) > 0

  @doc "How long the pause still runs (ms), 0 when none."
  def wait_ms(now \\ now()) do
    case conf() != nil and :ets.lookup(@table, :paused) do
      [{_, until}] when until > now -> until - now
      _ -> 0
    end
  end

  # one log line when a pause starts (not on each later failure)
  defp pause(ms, why, now) do
    until = now + ms

    case :ets.lookup(@table, :paused) do
      [{_, old}] when old >= until ->
        :ok

      [{_, old}] when old > now ->
        :ets.insert(@table, {:paused, until})

      _ ->
        :ets.insert(@table, {:paused, until})
        Logger.warning("sign-in: calls to Google and Facebook paused #{div(ms, 1000)} s — #{why}")
    end

    :ok
  end

  # ATOMIC — refusals arrive at the same instant (each its own request on
  # its own core): the first creates the row (`insert_new`, only one can);
  # a finished window is restarted only if the row still holds what was
  # read (compare-and-swap); every other one is one `update_counter`. No
  # count is lost (measured, 2026-10-29: a read-then-write lost most).
  defp bump(key, now, window) do
    if :ets.insert_new(@table, {key, 1, now}) do
      1
    else
      case :ets.lookup(@table, key) do
        [{_, _, start} = old] when now - start >= window ->
          if :ets.select_replace(@table, [{old, [], [{:const, {key, 1, now}}]}]) == 1,
            do: 1,
            else: bump(key, now, window)

        [_] ->
          :ets.update_counter(@table, key, {2, 1})

        [] ->
          bump(key, now, window)
      end
    end
  end

  @doc "Sweeper: forget a pause that's over and a window that ended."
  def sweep(now \\ now()) do
    c = conf() || [alert_window_ms: 0]

    :ets.select_delete(@table, [
      {{:paused, :"$1"}, [{:"=<", :"$1", now}], [true]},
      {{:alert, :_, :"$1"}, [{:"=<", {:+, :"$1", c[:alert_window_ms]}, now}], [true]}
    ])

    :ok
  end

  defp conf, do: Hoodride.Limits.budget(:sign_in_failures)

  defp now, do: System.monotonic_time(:millisecond)
end
