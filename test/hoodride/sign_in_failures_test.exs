defmodule Hoodride.SignInFailuresTest do
  @moduledoc """
  Codes the providers refuse, counted SITE-WIDE and watched — never a block
  (review 2026-11-14; RFC 6819 §4.4.1.12). It used to block an ADDRESS for
  an hour after 30 refused codes in 3 minutes (GitLab's numbers): one
  person on a café's Wi-Fi could lock sign-in out for everyone there. A
  site-wide count that refused sign-ins would be worse — an off switch
  anyone could flip — so it only WARNS the owner (global counts are
  telemetry; enforcement is per address: the sign-in budget). The only
  pause: Google or Facebook throttling us — their Retry-After, else
  truncated exponential backoff with jitter (Google's own rule).
  """
  use ExUnit.Case, async: false

  # (round D5: the breaker's lines said in the tests kept out of the output)
  @moduletag :capture_log
  import ExUnit.CaptureLog

  alias Hoodride.SignInFailures, as: F

  @min 60_000

  setup do
    :ets.delete_all_objects(:sign_in_failures)

    Application.put_env(:hoodride, :sign_in_failures,
      alert: 50,
      alert_window_ms: 10 * @min,
      backoff_ms: 1_000,
      backoff_max_ms: 32_000
    )

    on_exit(fn -> Application.put_env(:hoodride, :sign_in_failures, nil) end)
    :ok
  end

  test "what ships: a warning at 50 in 10 minutes; Google's backoff (1 s doubling to 32 s); off in dev" do
    assert Hoodride.Limits.sign_in_failures() == [
             alert: 50,
             alert_window_ms: 600_000,
             backoff_ms: 1_000,
             backoff_max_ms: 32_000
           ]

    prod = Config.Reader.read!("config/config.exs", env: :prod)[:hoodride]
    refute Keyword.has_key?(prod, :sign_in_failures), "prod runs Hoodride.Limits' numbers"
    dev = Config.Reader.read!("config/config.exs", env: :dev)[:hoodride]
    assert Keyword.fetch!(dev, :sign_in_failures) == nil
  end

  test "however many are refused: one warning per window — and never a pause" do
    log = capture_log(fn -> for i <- 1..120, do: F.record(i) end)
    assert length(Regex.scan(~r/sign-in: 50 codes refused in 10 min/, log)) == 1
    refute F.paused?(200)
  end

  test "spread over more than the window: they don't add up" do
    log =
      capture_log(fn ->
        for i <- 1..49, do: F.record(i)
        for i <- 1..49, do: F.record(11 * @min + i)
      end)

    refute log =~ "codes refused"
  end

  # refusals arriving at the SAME instant (each its own request on its own
  # core): each one counts — the first versions lost counts to a race
  describe "at the same instant" do
    # truly parallel: each process busy-waits for one shared moment, which
    # spreads them over every core (measured: plain spawn hid the race)
    defp at_once(n, fun) do
      parent = self()
      start = System.monotonic_time(:microsecond) + 3_000

      for _ <- 1..n do
        spawn(fn ->
          wait_until(start)
          send(parent, {:done, fun.()})
        end)
      end

      for _ <- 1..n, do: assert_receive({:done, :ok}, 5_000)
    end

    defp wait_until(t) do
      if System.monotonic_time(:microsecond) < t, do: wait_until(t)
    end

    test "50 at once are all counted" do
      for _ <- 1..10 do
        :ets.delete_all_objects(:sign_in_failures)
        at_once(50, fn -> F.record(5_000) end)
        assert F.count() == 50
      end
    end

    test "a window restart at the same instant still counts every one" do
      for _ <- 1..10 do
        :ets.delete_all_objects(:sign_in_failures)
        F.record(0)
        at_once(50, fn -> F.record(11 * @min) end)
        assert F.count() == 50
      end
    end
  end

  describe "the providers throttling us" do
    test "their Retry-After, exactly" do
      F.throttled("google", 7_000, 1_000)
      assert F.wait_ms(1_000) == 7_000
      refute F.paused?(8_000)
    end

    test "none given: backoff doubling with jitter, at most 32 s; an answer starts it over" do
      waits =
        for _ <- 1..7 do
          :ets.delete(:sign_in_failures, :paused)
          F.throttled("google", nil, 0)
          F.wait_ms(0)
        end

      assert Enum.at(waits, 0) in 1_000..1_999
      assert Enum.at(waits, 1) in 2_000..2_999
      assert Enum.at(waits, 2) in 4_000..4_999
      assert Enum.at(waits, 6) in 32_000..32_999
      F.answered()
      :ets.delete(:sign_in_failures, :paused)
      F.throttled("google", nil, 0)
      assert F.wait_ms(0) in 1_000..1_999
    end

    test "a shorter wait never cuts a longer one short" do
      F.throttled("google", 20_000, 0)
      F.throttled("google", 1_000, 0)
      assert F.wait_ms(0) == 20_000
    end
  end

  test "switched off (dev): nothing counted, never paused" do
    Application.put_env(:hoodride, :sign_in_failures, nil)
    for i <- 1..100, do: F.record(i)
    F.throttled("google", 60_000, 0)
    assert F.count() == 0
    refute F.paused?(1)
  end

  # (independent review, 2026-11-18: the exact edge had no test)
  test "the sweep's edge: a pause ending AT now is forgotten; one ending a moment later is kept" do
    F.throttled("google", 1_000, 0)
    [[until]] = :ets.match(:sign_in_failures, {:paused, :"$1"})
    F.sweep(until - 1)
    assert :ets.match(:sign_in_failures, {:paused, :"$1"}) == [[until]]
    F.sweep(until)
    assert :ets.match(:sign_in_failures, {:paused, :"$1"}) == []
  end

  test "the sweep forgets an ended pause and an old window" do
    F.record(1)
    F.throttled("google", 1_000, 0)
    F.answered()
    F.sweep(11 * @min)
    assert :ets.tab2list(:sign_in_failures) == []
  end

  # (cleanup batch — Cloudflare's check as a circuit breaker, Azure's
  # pattern; round D1 gaps)
  describe "Cloudflare's breaker" do
    test "a trial that never came back: after a whole check's time another may try — one only" do
      import ExUnit.CaptureLog
      now = 1_000_000
      capture_log(fn -> F.check_down("timeout", nil, false, now) end)
      limit = Hoodride.Limits.turnstile_total_ms() + Hoodride.Limits.turnstile_verify_ms()
      t1 = now + 3_000
      assert F.check_trial(t1) == :trial
      # (a fresh one — still on its way: never taken over)
      assert F.check_trial(t1 + 10) == :busy
      # (round D2: just inside the limit plus one ask's time — still its own)
      assert F.check_trial(t1 + Hoodride.Limits.turnstile_total_ms() + 1) == :busy
      # (past it: taken over — one only)
      t2 = t1 + limit + 1
      assert F.check_trial(t2) == :trial
      assert F.check_trial(t2) == :busy
    end

    test "sign-ins already on their way when it fails: ONE step of backoff, not one each" do
      now = 1_000_000
      for _ <- 1..10, do: F.check_down("500", nil, false, now)
      wait = F.check_wait_ms(now)
      assert wait >= 1_000 and wait < 2_000, inspect(wait)

      # (the trial's failure: the next step)
      F.check_down("500", nil, true, now)
      assert F.check_wait_ms(now) >= 2_000
    end

    # (round D2) sign-ins that started before the outage, failing later —
    # after the first pause ended: the same outage, never a step each; only
    # a failed trial steps
    test "failures spread out after it opened: no step each; only a trial steps" do
      now = 1_000_000
      F.check_down("timeout", nil, false, now)
      first = F.check_wait_ms(now)
      assert first >= 1_000 and first < 2_000

      for t <- [now + 2_500, now + 5_000, now + 7_500] do
        F.check_down("timeout", nil, false, t)
        assert F.check_wait_ms(t) < 2_000, "no step at #{t - now}"
      end

      later = now + 10_000
      F.check_down("timeout", nil, true, later)
      assert F.check_wait_ms(later) >= 2_000
    end

    # (round D2 — log every transition, BEE-12001 / Polly's OnClosed; the
    # time it opened, as Powertools' opened_at) said once as it opens, once
    # as it closes — with how long it was out
    test "said once as it opens, once as it closes — with how long" do
      import ExUnit.CaptureLog
      now = 1_000_000

      log =
        capture_log(fn ->
          for _ <- 1..5, do: F.check_down("timeout", nil, false, now)
          F.check_answered(now + 42_000)
        end)

      assert length(Regex.scan(~r/Cloudflare's check paused/, log)) == 1, log
      # (round D3 — a constant message, its facts apart, as deploy/errors.sh
      # groups them: Microsoft CA2254, Serilog's message templates)
      assert log =~
               "turnstile: Cloudflare's check answered again — sign-ins checked as before [how: out 42 s]",
             log

      assert log =~
               "turnstile: Cloudflare's check paused — sign-ins refused at once until it answers again [how: timeout]",
             log
    end

    # (round D3 — sony/gobreaker's generations: each check notes the
    # breaker's generation as it starts; every opening and closing begins a
    # new one; an answer from an older one is dropped, counted for nothing)
    test "a failure that started before the breaker closed: dropped — never re-opens it" do
      import ExUnit.CaptureLog
      now = 1_000_000
      gen0 = F.check_generation()
      F.check_down("timeout", nil, false, now, gen0)
      gen_open = F.check_generation()
      assert gen_open != gen0
      F.check_answered(now + 3_000, gen_open)
      assert F.check_trial(now + 3_000) == :closed

      log = capture_log(fn -> F.check_down("timeout", nil, false, now + 4_000, gen0) end)
      assert F.check_trial(now + 4_000) == :closed
      refute log =~ "paused"
    end

    test "an answer from before it opened: dropped — the breaker stays open for its trial" do
      now = 1_000_000
      gen0 = F.check_generation()
      F.check_down("timeout", nil, false, now, gen0)
      F.check_answered(now + 100, gen0)
      assert F.check_wait_ms(now + 100) > 0
    end

    # (round D4 — gobreaker runs its one trial under a lock; here a trial
    # OWNS its row, by when it began) a trial taken over as stale, answering
    # late: no longer the trial — no step, the new trial's row kept
    test "a stale trial taken over, failing late: no step, the new trial's row kept" do
      import ExUnit.CaptureLog
      now = 1_000_000
      capture_log(fn -> F.check_down("timeout", nil, false, now) end)
      gen = F.check_generation()
      t1 = now + 3_000
      assert F.check_trial(t1) == :trial
      t2 = t1 + Hoodride.Limits.turnstile_total_ms() + Hoodride.Limits.turnstile_verify_ms() + 1
      assert F.check_trial(t2) == :trial
      before = F.check_wait_ms(t2)
      F.check_down("timeout", nil, t1, t2 + 10, gen)
      # (the new trial still its own: another sign-in still waits)
      assert F.check_trial(t2 + 20) == :busy
      assert F.check_wait_ms(t2 + 10) <= before
    end

    test "a trial whose answer is dropped (another generation) still gives back its row" do
      now = 1_000_000
      import ExUnit.CaptureLog
      capture_log(fn -> F.check_down("timeout", nil, false, now) end)
      t1 = now + 3_000
      assert F.check_trial(t1) == :trial
      capture_log(fn -> F.check_answered(t1 + 1, F.check_generation() - 1, t1) end)
      # (given back: the next sign-in is the trial at once)
      assert F.check_trial(t1 + 2) == :trial
    end

    # (round D5 gap) the same, its answer a failure
    test "a trial whose failure is dropped (another generation) still gives back its row" do
      now = 1_000_000
      import ExUnit.CaptureLog
      capture_log(fn -> F.check_down("timeout", nil, false, now) end)
      t1 = now + 3_000
      assert F.check_trial(t1) == :trial
      capture_log(fn -> F.check_down("timeout", nil, t1, t1 + 1, F.check_generation() - 1) end)
      assert F.check_trial(t1 + 2) == :trial
    end

    # (round D5 gap) the backoff's longest step: 32 s, however many trials fail
    test "trials failing again and again: never past the longest step" do
      import ExUnit.CaptureLog
      capture_log(fn -> F.check_down("timeout", nil, false, 1_000_000) end)

      t =
        Enum.reduce(1..10, 1_000_000, fn _, t ->
          t = t + F.check_wait_ms(t) + 1
          assert F.check_trial(t) == :trial
          F.check_down("timeout", nil, t, t)
          t
        end)

      assert F.check_wait_ms(t) <= 32_000 + 1_000
      assert F.check_wait_ms(t) >= 32_000
    end

    test "a longer pause is never cut short — Cloudflare's Retry-After kept" do
      now = 1_000_000
      F.check_down("429", 600_000, false, now)
      F.check_down("500", nil, false, now)
      assert F.check_wait_ms(now) == 600_000
    end

    test "after a second pause, its end lets a trial through again" do
      now = 1_000_000
      F.check_down("500", nil, false, now)
      later = now + 3_000
      assert F.check_trial(later) == :trial
      F.check_down("500", nil, true, later)
      assert F.check_trial(later) == :paused
      assert F.check_trial(later + 10_000) == :trial
    end

    test "Google's pause and Cloudflare's: each its own" do
      now = 1_000_000
      F.throttled("Google", nil, now)
      assert F.wait_ms(now) > 0
      assert F.check_trial(now) == :closed
      :ets.delete_all_objects(:sign_in_failures)
      F.check_down("500", nil, false, now)
      assert F.check_wait_ms(now) > 0
      assert F.wait_ms(now) == 0
    end
  end

  # (round D6 gaps — each proven by breaking the code)
  describe "Cloudflare's breaker, round D6" do
    import ExUnit.CaptureLog

    # a competing change made INSIDE a swap, before it lands — the race, every
    # time (a test-only hook, as UserSocket's :cut_off_hook)
    defp race_once(competing) do
      Process.put(:raced, false)
      # (round D7: only in this test's own process — never another's)
      test = self()

      Application.put_env(:hoodride, :cf_race_hook, fn ->
        if self() == test and not Process.get(:raced) do
          Process.put(:raced, true)
          competing.()
        end
      end)

      on_exit(fn -> Application.delete_env(:hoodride, :cf_race_hook) end)
    end

    test "the race on an empty record: opened once, one line, the generation once more" do
      now = 1_000_000
      race_once(fn -> F.check_down("timeout", nil, false, now, 0) end)
      log = capture_log(fn -> F.check_down("timeout", nil, false, now, 0) end)
      assert Process.get(:raced)
      assert F.check_generation() == 1
      assert length(Regex.scan(~r/Cloudflare's check paused/, log)) == 1, log
    end

    test "the race on a record: the competing change kept, then this one on top" do
      now = 1_000_000
      capture_log(fn -> F.check_down("timeout", nil, false, now) end)
      g = F.check_generation()
      F.check_pause_over()
      t1 = now + 5_000
      assert F.check_trial(t1) == :trial
      # (the trial's failure lands inside the close: the close still wins, after it)
      race_once(fn -> F.check_down("timeout", nil, t1, t1 + 1, g) end)
      log = capture_log(fn -> F.check_answered(t1 + 2, g) end)
      assert Process.get(:raced)
      assert F.check_trial(t1 + 3) == :closed
      assert F.check_generation() == g + 1
      assert log =~ "answered again", log
    end

    # (round D7 — a competing change that must SURVIVE: a blind overwrite
    # would drop it) a trial's failure stepping, while Cloudflare's 600 s
    # Retry-After lands inside its swap: both kept
    test "the race on a record: a Retry-After landing inside a trial's step is kept" do
      now = 1_000_000
      capture_log(fn -> F.check_down("timeout", nil, false, now) end)
      g = F.check_generation()
      F.check_pause_over()
      t1 = now + 5_000
      assert F.check_trial(t1) == :trial
      race_once(fn -> F.check_down("429", 600_000, false, t1 + 1, g - 1) end)
      F.check_down("timeout", nil, t1, t1 + 2, g)
      assert Process.get(:raced)
      assert F.check_wait_ms(t1 + 2) >= 599_000, "the 600 s kept"
      # (and stepped: the next trial's failure is a level-3 wait or more)
      F.check_pause_over()
      t2 = t1 + 700_000
      assert F.check_trial(t2) == :trial
      F.check_down("timeout", nil, t2, t2)
      assert F.check_wait_ms(t2) >= 4_000
    end

    # (round D7 — the pause only ever made longer: an older sign-in's short
    # Retry-After never cuts a long one)
    test "an older sign-in's short Retry-After never shortens a long pause" do
      now = 1_000_000
      capture_log(fn -> F.check_down("429", 600_000, false, now, 0) end)
      F.check_down("429", 5_000, false, now + 1, 0)
      assert F.check_wait_ms(now + 1) >= 599_000
    end

    # (round D7 — RFC 9110: a lost trial's Retry-After honored too, as an
    # older sign-in's — never a step)
    test "a lost trial's Retry-After: the pause made longer, never a step" do
      now = 1_000_000
      capture_log(fn -> F.check_down("timeout", nil, false, now) end)
      g = F.check_generation()
      t1 = now + 3_000
      assert F.check_trial(t1) == :trial
      t2 = t1 + Hoodride.Limits.turnstile_total_ms() + Hoodride.Limits.turnstile_verify_ms() + 1
      assert F.check_trial(t2) == :trial
      F.check_down("429", 600_000, t1, t2 + 1, g)
      assert F.check_wait_ms(t2 + 1) >= 599_000
      # (the new trial still its own)
      assert F.check_trial(t2 + 2) == :paused
    end

    test "closing begins a new generation: a trial lost and failing late never re-opens it" do
      now = 1_000_000
      capture_log(fn -> F.check_down("timeout", nil, false, now) end)
      g1 = F.check_generation()
      t1 = now + 3_000
      assert F.check_trial(t1) == :trial
      t2 = t1 + Hoodride.Limits.turnstile_total_ms() + Hoodride.Limits.turnstile_verify_ms() + 1
      assert F.check_trial(t2) == :trial
      capture_log(fn -> F.check_answered(t2 + 1, g1, t2) end)
      log = capture_log(fn -> F.check_down("timeout", nil, t1, t2 + 2, g1) end)
      assert F.check_trial(t2 + 3) == :closed
      refute log =~ "paused"
    end

    test "an answer dropped for its generation never gives back ANOTHER's trial" do
      now = 1_000_000
      capture_log(fn -> F.check_down("timeout", nil, false, now, 0) end)
      t1 = now + 3_000
      assert F.check_trial(t1) == :trial

      for answer <- [
            fn -> F.check_answered(t1 + 1, 0, false) end,
            fn -> F.check_down("timeout", nil, false, t1 + 1, 0) end,
            fn -> F.check_down("timeout", nil, t1 - 5, t1 + 1, 0) end
          ] do
        capture_log(answer)
        assert F.check_trial(t1 + 2) == :busy
      end
    end

    test "a failed trial's step never shortens a longer pause set meanwhile" do
      now = 1_000_000
      capture_log(fn -> F.check_down("timeout", nil, false, now) end)
      F.check_pause_over()
      t1 = now + 5_000
      assert F.check_trial(t1) == :trial
      g = F.check_generation()
      # (a 429 with Retry-After 600 lands as the trial runs)
      F.check_down("429", 600_000, false, t1 + 1, g)
      F.check_down("timeout", nil, t1, t1 + 2, g)
      assert F.check_wait_ms(t1 + 2) >= 599_000
    end

    test "boundaries: a trial still its own at exactly its limit; a pause over at exactly its end" do
      now = 1_000_000
      capture_log(fn -> F.check_down("timeout", nil, false, now) end)
      until = now + F.check_wait_ms(now)
      assert F.check_trial(until - 1) == :paused
      assert F.check_trial(until) == :trial
      limit = Hoodride.Limits.turnstile_total_ms() + Hoodride.Limits.turnstile_verify_ms()
      assert F.check_trial(until + limit) == :busy
      assert F.check_trial(until + limit + 1) == :trial
    end

    # (round D6 — sony/gobreaker reads the gate and its generation under ONE
    # lock: here one read of the record)
    test "the gate and its generation from one read" do
      now = 1_000_000
      assert F.check_gate(now) == {:closed, 0}
      capture_log(fn -> F.check_down("timeout", nil, false, now, 0) end)
      assert {:paused, 1} = F.check_gate(now)
    end

    # (round D6 — RFC 9110: Cloudflare's Retry-After honored even from a
    # sign-in that started before it opened — never a step, only a longer
    # pause, as gobreaker counts it for nothing)
    test "an older sign-in's Retry-After: the pause made longer, never a step" do
      now = 1_000_000
      capture_log(fn -> F.check_down("timeout", nil, false, now, 0) end)
      g = F.check_generation()
      F.check_down("429", 600_000, false, now + 1, 0)
      assert F.check_wait_ms(now + 1) >= 599_000
      assert F.check_generation() == g
      # (no step: the trial after it still the first level's)
      F.check_pause_over()
      t = now + 700_000
      assert F.check_trial(t) == :trial
      capture_log(fn -> F.check_down("timeout", nil, t, t) end)
      assert F.check_wait_ms(t) < 4_000
    end
  end

  # (round D8 — the mutation run's survivors, each a test that kills it)
  describe "Cloudflare's breaker, round D8" do
    import ExUnit.CaptureLog

    test "a failure from a sign-in already on its way, while a trial runs: the trial still its own" do
      now = 1_000_000
      capture_log(fn -> F.check_down("timeout", nil, false, now) end)
      F.check_pause_over()
      t1 = now + 5_000
      assert F.check_trial(t1) == :trial
      F.check_down("timeout", nil, false, t1 + 1, F.check_generation())
      F.check_pause_over()
      assert F.check_trial(t1 + 2) == :busy
    end

    test "a pass while it's closed: no new generation — a failure begun before it still opens it" do
      now = 1_000_000
      g = F.check_generation()
      F.check_answered(now, g)
      assert F.check_generation() == g
      capture_log(fn -> F.check_down("timeout", nil, false, now + 1, g) end)
      assert F.check_wait_ms(now + 1) > 0
    end

    test "a trial's failed step: no second 'paused' line" do
      now = 1_000_000
      capture_log(fn -> F.check_down("timeout", nil, false, now) end)
      F.check_pause_over()
      t1 = now + 5_000
      assert F.check_trial(t1) == :trial
      log = capture_log(fn -> F.check_down("timeout", nil, t1, t1 + 1) end)
      refute log =~ "paused", log
    end
  end
end
