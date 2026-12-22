defmodule HoodrideWeb.TurnstileTest do
  @moduledoc """
  Cloudflare Turnstile on sign-in START (review 2026-11-14): a check that
  tells a person from a script — invisible for nearly everyone — so scripts
  can't start sign-ins in bulk from a shared address. Cloudflare's
  documented integration (server-side siteverify; tokens single-use, 5
  minutes; hostname and action checked; remoteip; an idempotency key), on
  sign-in only (tokens are per action — never the live connection or the
  API, which a sign-in already guards).

    * OFF until both keys are set (TURNSTILE_SITE_KEY, TURNSTILE_SECRET_KEY:
      GOOGLE_SETUP.md) — sign-in exactly as before;
    * ON: the app gets the pass, POSTs it (JSON — never in the address,
      which ends up in logs) to /auth/start; the server checks it with
      Cloudflare and allows ONE sign-in start for a minute. A start without
      one goes back to the sign-in screen;
    * Cloudflare unreachable (a network error, its 5xx, its internal-error):
      asked ONCE more with the same idempotency key, then REFUSED and
      logged (owner, 2026-12-20 — Cloudflare's docs: "Implement retry
      logic", its examples reject; a check skipped on an error is a check
      anyone who can cause one skips). A FAILED check is refused, counted
      site-wide, one warning past the mark ("log failed validations");
    * the silent "refresh from Google" of someone signed in needs none.
  """
  use HoodrideWeb.ConnCase
  import ExUnit.CaptureLog

  alias Hoodride.TestHelpers

  @site "0x4AAAAAAATESTSITEKEY"
  @secret "0x4AAAAAAATESTSECRET"

  setup do
    TestHelpers.scrub_live_state()
    Application.put_env(:hoodride, :google_client_id, "test-client")
    Application.put_env(:hoodride, :google_client_secret, "test-secret")

    on_exit(fn ->
      for k <- [
            :google_client_id,
            :google_client_secret,
            :turnstile_site_key,
            :turnstile_secret,
            :turnstile_req,
            :turnstile_retry_ms,
            :turnstile_verify_ms,
            :turnstile_total_ms
          ],
          do: Application.delete_env(:hoodride, k)
    end)

    :ok
  end

  defp turn_on do
    Application.put_env(:hoodride, :turnstile_site_key, @site)
    Application.put_env(:hoodride, :turnstile_secret, @secret)
    Application.put_env(:hoodride, :turnstile_req, plug: {Req.Test, HoodrideWeb.Turnstile})
    # (the second ask at once: the wait itself is Limits.turnstile_retry_ms)
    Application.put_env(:hoodride, :turnstile_retry_ms, 0)
  end

  # Cloudflare's answer; what we asked it is sent back to the test
  defp cloudflare(reply) do
    test = self()

    Req.Test.stub(HoodrideWeb.Turnstile, fn c ->
      {:ok, body, c} = Plug.Conn.read_body(c)
      send(test, {:asked, URI.decode_query(body)})
      reply.(c)
    end)
  end

  defp passes(c),
    do: Req.Test.json(c, %{"success" => true, "hostname" => "localhost", "action" => "signin"})

  defp start(conn, body), do: TestHelpers.post_json(conn, "/auth/start", body)

  describe "off (no keys)" do
    test "sign-in as before; the page offers no check" do
      assert redirected_to(get(build_conn(), "/auth/google"), 302) =~ "accounts.google.com"
      page = html_response(get(build_conn(), "/"), 200)
      refute page =~ "hoodride-turnstile"

      refute page =~ "challenges.cloudflare.com",
             "no connection to Cloudflare's check when it's off"

      assert json_response(start(build_conn(), %{"provider" => "google"}), 200) == %{
               "go" => "/auth/google"
             }
    end
  end

  describe "on" do
    setup do
      turn_on()
      :ok
    end

    test "the page carries the site key (public), never the secret" do
      page = html_response(get(build_conn(), "/"), 200)
      assert page =~ ~s(<meta name="hoodride-turnstile" content="#{@site}">)
      # the connection to Cloudflare opened early (the tap doesn't wait)
      assert page =~ ~s(<link rel="preconnect" href="https://challenges.cloudflare.com">)
      refute page =~ @secret
    end

    test "a sign-in start without a passed check goes back to the sign-in screen" do
      assert redirected_to(get(build_conn(), "/auth/google"), 302) == "/"
    end

    test "a passed check: ONE sign-in start; Cloudflare asked as documented" do
      cloudflare(&passes/1)
      conn = start(build_conn(), %{"provider" => "google", "token" => "tok-1"})
      assert json_response(conn, 200) == %{"go" => "/auth/google"}

      assert_received {:asked, asked}
      assert asked["secret"] == @secret
      assert asked["response"] == "tok-1"
      assert asked["remoteip"] == "127.0.0.1"
      assert asked["idempotency_key"] =~ ~r/\A[0-9a-f-]{36}\z/

      first = get(recycle(conn), "/auth/google")
      assert redirected_to(first, 302) =~ "accounts.google.com"
      # one start per check
      assert redirected_to(get(recycle(first), "/auth/google"), 302) == "/"
    end

    test "a failed check: refused — and no start" do
      cloudflare(
        &Req.Test.json(&1, %{"success" => false, "error-codes" => ["invalid-input-response"]})
      )

      conn = start(build_conn(), %{"provider" => "google", "token" => "bad"})
      assert json_response(conn, 403) == %{"error" => "check_failed"}
      assert redirected_to(get(recycle(conn), "/auth/google"), 302) == "/"
    end

    test "a pass for another site, or another action: refused" do
      for reply <- [
            %{"success" => true, "hostname" => "evil.example", "action" => "signin"},
            %{"success" => true, "hostname" => "localhost", "action" => "something-else"}
          ] do
        cloudflare(&Req.Test.json(&1, reply))
        conn = start(build_conn(), %{"provider" => "google", "token" => "tok"})
        assert json_response(conn, 403) == %{"error" => "check_failed"}
      end
    end

    test "no token, an empty one, or a huge one: refused without asking Cloudflare" do
      cloudflare(&passes/1)

      for body <- [
            %{"provider" => "google"},
            %{"provider" => "google", "token" => ""},
            %{"provider" => "google", "token" => String.duplicate("a", 2049)},
            %{"provider" => "google", "token" => ["x"]}
          ] do
        assert json_response(start(build_conn(), body), 403) == %{"error" => "check_failed"}
      end

      refute_received {:asked, _}
    end

    test "an unknown provider: refused" do
      cloudflare(&passes/1)
      assert start(build_conn(), %{"provider" => "myspace", "token" => "t"}).status == 404
    end

    test "Cloudflare unreachable or failing on its side, twice: REFUSED (no start), logged" do
      for reply <- [
            &Req.Test.transport_error(&1, :econnrefused),
            &(&1 |> Plug.Conn.put_status(500) |> Req.Test.json(%{})),
            &Req.Test.json(&1, %{"success" => false, "error-codes" => ["internal-error"]})
          ] do
        cloudflare(reply)

        log =
          capture_log(fn ->
            conn = start(build_conn(), %{"provider" => "google", "token" => "tok"})
            assert json_response(conn, 503) == %{"error" => "check_unavailable"}
            # no start allowed
            assert redirected_to(get(recycle(conn), "/auth/google"), 302) == "/"
          end)

        assert log =~ "turnstile: Cloudflare's check unavailable"
        assert log =~ "sign-ins refused"
        # asked twice — the second time with the SAME idempotency key
        # (Cloudflare: intentional retries with it aren't a reused pass)
        assert_received {:asked, first}
        assert_received {:asked, second}
        refute_received {:asked, _}
        assert first["idempotency_key"] == second["idempotency_key"]
        assert first["response"] == second["response"]
      end
    end

    # (review round N1 — one deadline for the whole check, set once: each
    # ask gets what's left, a retry that can't fit isn't made) Cloudflare
    # slow every time: refused as unavailable within the deadline — never
    # past it, where the app gives up first and says something else
    test "Cloudflare slow every time: refused within one overall deadline" do
      # (review round N2: numbers where the deadline decides — each ask
      # 600 ms, the whole 800: after the first, too little left for a
      # second worth making. Without the deadline: two asks, ~1200 ms —
      # margins for a loaded run: round N4)
      Application.put_env(:hoodride, :turnstile_verify_ms, 600)
      Application.put_env(:hoodride, :turnstile_total_ms, 800)

      cloudflare(fn c ->
        Process.sleep(2_000)
        passes(c)
      end)

      {us, conn} =
        :timer.tc(fn ->
          capture_log(fn ->
            send(
              self(),
              {:conn, start(build_conn(), %{"provider" => "google", "token" => "tok"})}
            )
          end)

          assert_received {:conn, conn}
          conn
        end)

      assert json_response(conn, 503) == %{"error" => "check_unavailable"}
      # (one ask — the deadline's proof — and a bound with room for a
      # loaded run: round N5)
      assert div(us, 1000) < 800 + 350, "took #{div(us, 1000)} ms"
      assert_received {:asked, _}
      refute_received {:asked, _}
    end

    # (cleanup batch — Azure's Circuit Breaker, RFC 9110's Retry-After:
    # Cloudflare down or saying "too many", every sign-in waits — refused at
    # once, never asked, for a pause (its Retry-After, else backoff that
    # doubles, at most 32 s, with jitter); then ONE trial ask: answered —
    # closed; not — paused again, longer)
    defp breaker_on do
      Application.put_env(:hoodride, :sign_in_failures,
        alert: 50,
        alert_window_ms: 600_000,
        # (a pause far longer than the test's own requests: none can
        # land after it under load — round D1)
        backoff_ms: 10_000,
        backoff_max_ms: 320_000
      )

      on_exit(fn -> Application.put_env(:hoodride, :sign_in_failures, nil) end)
    end

    defp drain_asks(n \\ 0) do
      receive do
        {:asked, _} -> drain_asks(n + 1)
      after
        0 -> n
      end
    end

    test "Cloudflare unreachable: the next sign-ins refused at once, Cloudflare not asked, during the pause" do
      breaker_on()
      cloudflare(&(&1 |> Plug.Conn.put_status(500) |> Req.Test.json(%{})))

      log =
        capture_log(fn ->
          assert json_response(
                   start(build_conn(), %{"provider" => "google", "token" => "t"}),
                   503
                 )
        end)

      assert drain_asks() == 2
      assert log =~ "Cloudflare's check paused"
      assert Hoodride.SignInFailures.check_wait_ms() > 0

      for _ <- 1..3 do
        conn = start(build_conn(), %{"provider" => "google", "token" => "t"})
        assert json_response(conn, 503) == %{"error" => "check_unavailable"}
      end

      assert drain_asks() == 0, "never asked while paused"
    end

    # (round D2 — RFC 9110 §10.2.3: Retry-After in seconds, on a 429 or a
    # 503; a date or junk: the backoff's own step; at most 10 minutes. Each
    # wait chosen outside the backoff's first step — 10–20 s here — so a
    # Retry-After ignored can never pass)
    defp say(status, retry_after) do
      fn c ->
        c =
          if retry_after,
            do: Plug.Conn.put_resp_header(c, "retry-after", retry_after),
            else: c

        c |> Plug.Conn.put_status(status) |> Req.Test.json(%{})
      end
    end

    test "Cloudflare's 429 or 503 with Retry-After: asked once, paused that long" do
      for status <- [429, 503] do
        breaker_on()
        :ets.delete_all_objects(:sign_in_failures)
        cloudflare(say(status, "60"))
        capture_log(fn -> start(build_conn(), %{"provider" => "google", "token" => "t"}) end)
        assert drain_asks() == 1, "#{status}: never asked again at once"
        wait = Hoodride.SignInFailures.check_wait_ms()
        assert wait > 55_000 and wait <= 60_000, "#{status}: #{wait}"
      end
    end

    test "a 503 without Retry-After: asked once more, as before; then the backoff's step" do
      breaker_on()
      cloudflare(say(503, nil))
      capture_log(fn -> start(build_conn(), %{"provider" => "google", "token" => "t"}) end)
      assert drain_asks() == 2
      wait = Hoodride.SignInFailures.check_wait_ms()
      assert wait >= 9_000 and wait < 20_000, inspect(wait)
    end

    test "Retry-After past 10 minutes: 10 minutes; a date or junk: the backoff's step" do
      # (round D8 — RFC 9110 §10.2.3: delay-seconds is 1*DIGIT — never a
      # sign, a fraction, or digits with junk after)
      for {value, lo, hi} <- [
            # (round D10: the cap itself, exact — never 599)
            {"99999", 599_000, 600_000},
            {"600", 599_000, 600_000},
            # (round D11: mid-range, exact — seconds to ms, never ×999)
            {"500", 499_600, 500_000},
            # (an empty one: none; spaces around: the number)
            {"", 9_000, 20_000},
            {" 60 ", 55_000, 60_000},
            # (round D9 — RFC 9110: 1*DIGIT, no upper bound: a long one capped)
            {"86400000000", 599_000, 600_000},
            # (leading zeros: still the number they spell)
            {"0060", 55_000, 60_000},
            {"Wed, 21 Oct 2026 07:28:00 GMT", 9_000, 20_000},
            {"soon", 9_000, 20_000},
            {"-5", 9_000, 20_000},
            {"+60", 9_000, 20_000},
            {"120abc", 9_000, 20_000},
            {"1.5", 9_000, 20_000}
          ] do
        breaker_on()
        :ets.delete_all_objects(:sign_in_failures)
        cloudflare(say(429, value))
        capture_log(fn -> start(build_conn(), %{"provider" => "google", "token" => "t"}) end)
        # (a 429 is never asked again at once — whatever its Retry-After says)
        assert drain_asks() == 1, value
        wait = Hoodride.SignInFailures.check_wait_ms()
        assert wait >= lo and wait <= hi, "#{value}: #{wait}"
      end
    end

    # (round D11) the cap is the setting's (Limits' 10 minutes, a test's own):
    # read through it, never a number of its own
    test "Retry-After capped by the setting: a test's 30 s" do
      breaker_on()
      Application.put_env(:hoodride, :turnstile_retry_after_max_ms, 30_000)
      on_exit(fn -> Application.delete_env(:hoodride, :turnstile_retry_after_max_ms) end)
      cloudflare(say(429, "99999"))
      capture_log(fn -> start(build_conn(), %{"provider" => "google", "token" => "t"}) end)
      wait = Hoodride.SignInFailures.check_wait_ms()
      assert wait >= 29_000 and wait <= 30_000, inspect(wait)
    end

    # (round D3) a 503's unreadable Retry-After: as none — asked once more,
    # then the backoff's step; Retry-After 0: no pause — the next sign-in
    # is the trial at once
    test "a 503 with an unreadable Retry-After: as none; Retry-After 0: the next is the trial" do
      breaker_on()
      cloudflare(say(503, "soon"))
      capture_log(fn -> start(build_conn(), %{"provider" => "google", "token" => "t"}) end)
      assert drain_asks() == 2
      wait = Hoodride.SignInFailures.check_wait_ms()
      assert wait >= 9_000 and wait < 20_000, inspect(wait)

      :ets.delete_all_objects(:sign_in_failures)
      cloudflare(say(429, "0"))
      capture_log(fn -> start(build_conn(), %{"provider" => "google", "token" => "t"}) end)
      assert drain_asks() == 1
      assert Hoodride.SignInFailures.check_trial() == :trial
    end

    test "the pause over: ONE trial asks — answered, the breaker closes; others meanwhile refused unasked" do
      breaker_on()
      cloudflare(&(&1 |> Plug.Conn.put_status(500) |> Req.Test.json(%{})))
      capture_log(fn -> start(build_conn(), %{"provider" => "google", "token" => "t"}) end)
      drain_asks()

      # (the pause over — its time come)
      Hoodride.SignInFailures.check_pause_over()
      assert Hoodride.SignInFailures.check_wait_ms() == 0

      # a trial taken (another sign-in's, still on its way): this one refused unasked
      assert Hoodride.SignInFailures.check_trial() == :trial
      conn = start(build_conn(), %{"provider" => "google", "token" => "t"})
      assert json_response(conn, 503) == %{"error" => "check_unavailable"}
      assert drain_asks() == 0

      # its answer: Cloudflare answering again — closed; every sign-in asks
      capture_log(fn -> Hoodride.SignInFailures.check_answered() end)
      cloudflare(&passes/1)

      for _ <- 1..2 do
        assert json_response(start(build_conn(), %{"provider" => "google", "token" => "t"}), 200)
      end

      assert drain_asks() == 2
    end

    # (round D1 — the trial's own answer closes it, a pass or a failed
    # check alike: Cloudflare answered)
    test "the pause over: a real trial answered — closed, every sign-in asks again" do
      breaker_on()

      for {answer, code} <- [
            {&passes/1, 200},
            {&Req.Test.json(&1, %{"success" => false, "error-codes" => ["invalid-input-response"]}),
             403}
          ] do
        cloudflare(&(&1 |> Plug.Conn.put_status(500) |> Req.Test.json(%{})))
        capture_log(fn -> start(build_conn(), %{"provider" => "google", "token" => "t"}) end)
        drain_asks()
        Hoodride.SignInFailures.check_pause_over()

        cloudflare(answer)

        capture_log(fn ->
          assert start(build_conn(), %{"provider" => "google", "token" => "t"}).status == code
        end)

        assert drain_asks() == 1
        assert Hoodride.SignInFailures.check_wait_ms() == 0
        assert Hoodride.SignInFailures.check_trial() == :closed

        for _ <- 1..2,
            do:
              assert(
                start(build_conn(), %{"provider" => "google", "token" => "t"}).status == code
              )

        assert drain_asks() == 2
      end
    end

    # (round D4 — sony/gobreaker, end to end: a sign-in's check notes the
    # generation it started in; the breaker opening or closing meanwhile
    # makes its answer count for nothing)
    test "a pass from a check that started before the breaker opened: dropped — it waits for its trial" do
      breaker_on()

      cloudflare(fn c ->
        capture_log(fn -> Hoodride.SignInFailures.check_down("timeout", nil, false) end)
        passes(c)
      end)

      capture_log(fn ->
        assert start(build_conn(), %{"provider" => "google", "token" => "t"}).status == 200
      end)

      assert Hoodride.SignInFailures.check_wait_ms() > 0, "still open, for its trial"
    end

    test "a failure from a check that started before it opened and closed: dropped — never re-opens it" do
      breaker_on()
      first = :counters.new(1, [])

      cloudflare(fn c ->
        if :counters.get(first, 1) == 0 do
          :counters.add(first, 1, 1)
          Hoodride.SignInFailures.check_down("timeout", nil, false)
          Hoodride.SignInFailures.check_answered()
        end

        c |> Plug.Conn.put_status(500) |> Req.Test.json(%{})
      end)

      log =
        capture_log(fn ->
          assert start(build_conn(), %{"provider" => "google", "token" => "t"}).status == 503
        end)

      assert Hoodride.SignInFailures.check_trial() == :closed
      assert length(Regex.scan(~r/Cloudflare's check paused/, log)) == 1, log
    end

    # (round D5 — one record, changed by compare-and-swap: Resilience4j's
    # AtomicReference) many sign-ins failing at once: it opens ONCE — one
    # line, the first step
    test "fifty failures at once: opened once, one line, the first step" do
      breaker_on()
      gen = Hoodride.SignInFailures.check_generation()

      log =
        capture_log(fn ->
          1..50
          |> Task.async_stream(
            fn _ -> Hoodride.SignInFailures.check_down("timeout", nil, false, 1_000_000, gen) end,
            max_concurrency: 50,
            timeout: :infinity
          )
          |> Stream.run()
        end)

      assert length(Regex.scan(~r/Cloudflare's check paused/, log)) == 1, log
      assert Hoodride.SignInFailures.check_generation() == gen + 1
      wait = Hoodride.SignInFailures.check_wait_ms(1_000_000)
      assert wait >= 10_000 and wait < 20_000, inspect(wait)
    end

    # (round D8 — the trial owns the trial by when IT began: verify passes
    # that mark, never "any trial") taken over while its ask runs, its late
    # failure counts for nothing — the new trial still its own
    test "a trial taken over while its ask runs: its failure no step — the new trial still its own" do
      breaker_on()
      capture_log(fn -> Hoodride.SignInFailures.check_down("timeout", nil, false) end)
      Hoodride.SignInFailures.check_pause_over()
      first = :counters.new(1, [])

      cloudflare(fn c ->
        if :counters.get(first, 1) == 0 do
          :counters.add(first, 1, 1)
          # (another sign-in, far later: this trial stale — taken over)
          assert Hoodride.SignInFailures.check_trial(System.monotonic_time(:millisecond) + 60_000) ==
                   :trial
        end

        c |> Plug.Conn.put_status(500) |> Req.Test.json(%{})
      end)

      capture_log(fn -> start(build_conn(), %{"provider" => "google", "token" => "t"}) end)
      assert Hoodride.SignInFailures.check_trial() == :busy
    end

    test "the trial not answered either: paused again, longer" do
      breaker_on()
      cloudflare(&(&1 |> Plug.Conn.put_status(500) |> Req.Test.json(%{})))
      capture_log(fn -> start(build_conn(), %{"provider" => "google", "token" => "t"}) end)
      first = Hoodride.SignInFailures.check_wait_ms()
      Hoodride.SignInFailures.check_pause_over()
      capture_log(fn -> start(build_conn(), %{"provider" => "google", "token" => "t"}) end)
      assert drain_asks() == 4, "the first sign-in's two asks, then the trial's two"
      second = Hoodride.SignInFailures.check_wait_ms()
      assert second > first, inspect({first, second})
      # (round D7: the second level's floor — never by chance of the jitter)
      assert second >= 20_000, inspect(second)
    end

    # (cleanup batch) the sign-in check's own cost bounded per ADDRESS,
    # before Cloudflare is asked (the sign-in budget on /auth/*: OWASP's
    # rate-limit on authentication): past it, refused unasked
    test "one address past the sign-in budget: refused before Cloudflare is asked" do
      Application.put_env(:hoodride, :sign_in_budget, per_minute: 60, burst: 3)
      on_exit(fn -> Application.put_env(:hoodride, :sign_in_budget, nil) end)
      cloudflare(&passes/1)

      codes =
        for _ <- 1..6, do: start(build_conn(), %{"provider" => "google", "token" => "tok"}).status

      assert 429 in codes

      asked =
        Enum.count(1..6, fn _ ->
          receive do
            {:asked, _} -> true
          after
            0 -> false
          end
        end)

      # (round C3: the burst let through and asked — never all refused; the
      # budget refills one a second, so a slow run lets one more through)
      assert 200 in codes, inspect(codes)

      assert asked == Enum.count(codes, &(&1 == 200)),
             "Cloudflare asked only for the starts let through"
    end

    # (cleanup batch — a 429 means "slow down", temporary: never retried at
    # once — Nylas, DigitalOcean, Docebo on 429s — and never a failed check)
    # Cloudflare limiting our asks: unavailable, asked ONCE, not counted
    test "Cloudflare answering 429: unavailable at once — no quick retry, never a failed check" do
      Application.put_env(:hoodride, :sign_in_failures,
        alert: 1,
        alert_window_ms: 600_000,
        backoff_ms: 1000,
        backoff_max_ms: 32_000
      )

      on_exit(fn -> Application.put_env(:hoodride, :sign_in_failures, nil) end)
      cloudflare(&(&1 |> Plug.Conn.put_status(429) |> Req.Test.json(%{})))

      log =
        capture_log(fn ->
          conn = start(build_conn(), %{"provider" => "google", "token" => "tok"})
          assert json_response(conn, 503) == %{"error" => "check_unavailable"}
        end)

      assert_received {:asked, _}
      refute_received {:asked, _}
      refute log =~ "checks failed"
      assert log =~ "Cloudflare's check unavailable (429)"
    end

    # (review round N6 — the check's own task unlinked, under a supervisor:
    # Task.Supervisor.async_nolink) the check itself crashing — a bug, a
    # bad setting: unavailable, said as that — never an error page
    test "the check itself crashing: refused as unavailable, never a crash" do
      cloudflare(fn _c -> raise "boom" end)

      capture_log(fn ->
        conn = start(build_conn(), %{"provider" => "google", "token" => "tok"})
        send(self(), {:status, conn.status, conn.resp_body})
      end)

      assert_received {:status, 503, body}
      assert Jason.decode!(body) == %{"error" => "check_unavailable"}
    end

    # (review round N2 — a retry only with time for a useful one: at least
    # half an ask's own limit left) enough left: asked again
    test "Cloudflare slow, then answering: asked again when half an ask's time is left" do
      Application.put_env(:hoodride, :turnstile_verify_ms, 600)
      Application.put_env(:hoodride, :turnstile_total_ms, 2_000)
      calls = :counters.new(1, [])

      cloudflare(fn c ->
        :counters.add(calls, 1, 1)
        if :counters.get(calls, 1) == 1, do: Process.sleep(1_500)
        passes(c)
      end)

      conn = start(build_conn(), %{"provider" => "google", "token" => "tok"})
      assert json_response(conn, 200) == %{"go" => "/auth/google"}
    end

    # the numbers fit: two asks and the pause within the deadline, the
    # deadline well inside what the app and the admin's page wait
    test "the check's deadline fits inside what the app and the admin's page wait" do
      l = Hoodride.Limits
      assert 2 * l.turnstile_verify_ms() + l.turnstile_retry_ms() <= l.turnstile_total_ms()

      [_, app_ms] =
        Regex.run(~r/const API_TIMEOUT_MS = ([\d_]+);/, File.read!("priv/static/app.js"))

      app_ms = app_ms |> String.replace("_", "") |> String.to_integer()
      assert l.turnstile_total_ms() + 3000 <= min(app_ms, l.admin_start_wait_ms())
    end

    # (owner, 2026-12-20: the log is capped — 500 MB, oldest lines go first)
    # an outage under a flood of sign-ins: one line a minute, never one each
    test "Cloudflare down for many sign-ins: logged once a minute, not each" do
      Application.put_env(:hoodride, :sign_in_failures,
        alert: 50,
        alert_window_ms: 600_000,
        backoff_ms: 1000,
        backoff_max_ms: 32_000
      )

      on_exit(fn -> Application.put_env(:hoodride, :sign_in_failures, nil) end)
      cloudflare(&Req.Test.transport_error(&1, :econnrefused))

      log =
        capture_log(fn ->
          for _ <- 1..6 do
            conn = start(build_conn(), %{"provider" => "google", "token" => "tok"})
            assert json_response(conn, 503) == %{"error" => "check_unavailable"}
          end
        end)

      assert [_] = Regex.scan(~r/turnstile: Cloudflare's check unavailable/, log)
    end

    # (round C1) the retry answered "too many": unavailable as well — never
    # a third ask, never a failed check
    test "Cloudflare failing once, then answering 429: unavailable, two asks, not counted" do
      Application.put_env(:hoodride, :sign_in_failures,
        alert: 1,
        alert_window_ms: 600_000,
        backoff_ms: 1000,
        backoff_max_ms: 32_000
      )

      on_exit(fn -> Application.put_env(:hoodride, :sign_in_failures, nil) end)
      calls = :counters.new(1, [])

      cloudflare(fn c ->
        :counters.add(calls, 1, 1)
        status = if :counters.get(calls, 1) == 1, do: 503, else: 429
        # (round D5 gap: the retry's own Retry-After honored too)
        c = if status == 429, do: Plug.Conn.put_resp_header(c, "retry-after", "60"), else: c
        c |> Plug.Conn.put_status(status) |> Req.Test.json(%{})
      end)

      log =
        capture_log(fn ->
          conn = start(build_conn(), %{"provider" => "google", "token" => "tok"})
          assert json_response(conn, 503) == %{"error" => "check_unavailable"}
        end)

      assert :counters.get(calls, 1) == 2
      refute log =~ "checks failed"
      wait = Hoodride.SignInFailures.check_wait_ms()
      assert wait > 55_000 and wait <= 60_000, inspect(wait)
    end

    test "Cloudflare unreachable once, then answering: the second answer decides" do
      calls = :counters.new(1, [])

      for {second, status, want} <- [
            {&passes/1, 200, %{"go" => "/auth/google"}},
            {&Req.Test.json(&1, %{"success" => false, "error-codes" => ["invalid-input-response"]}),
             403, %{"error" => "check_failed"}}
          ] do
        :counters.put(calls, 1, 0)

        cloudflare(fn c ->
          :counters.add(calls, 1, 1)

          if :counters.get(calls, 1) == 1,
            do: Req.Test.transport_error(c, :timeout),
            else: second.(c)
        end)

        capture_log(fn ->
          conn = start(build_conn(), %{"provider" => "google", "token" => "tok"})
          assert json_response(conn, status) == want
        end)

        assert :counters.get(calls, 1) == 2
      end
    end

    # (review round N1 test gap) Cloudflare unreachable is not a failed
    # check: never counted toward the "scripts may be trying" warning
    test "Cloudflare unreachable: never counted as a failed check" do
      Application.put_env(:hoodride, :sign_in_failures,
        alert: 2,
        alert_window_ms: 600_000,
        backoff_ms: 1000,
        backoff_max_ms: 32_000
      )

      on_exit(fn -> Application.put_env(:hoodride, :sign_in_failures, nil) end)
      cloudflare(&Req.Test.transport_error(&1, :econnrefused))

      log =
        capture_log(fn ->
          for _ <- 1..4 do
            conn = start(build_conn(), %{"provider" => "google", "token" => "tok"})
            assert json_response(conn, 503) == %{"error" => "check_unavailable"}
          end
        end)

      refute log =~ "checks failed"
    end

    test "failed checks are counted site-wide: one warning past the mark, never a block" do
      Application.put_env(:hoodride, :sign_in_failures,
        alert: 3,
        alert_window_ms: 600_000,
        backoff_ms: 1000,
        backoff_max_ms: 32_000
      )

      on_exit(fn -> Application.put_env(:hoodride, :sign_in_failures, nil) end)

      cloudflare(
        &Req.Test.json(&1, %{"success" => false, "error-codes" => ["invalid-input-response"]})
      )

      log =
        capture_log(fn ->
          for _ <- 1..5 do
            conn = start(build_conn(), %{"provider" => "google", "token" => "bad"})
            assert json_response(conn, 403) == %{"error" => "check_failed"}
          end
        end)

      # once, at the mark — not every failure (no flooding the log); no
      # token, no address in it
      assert [_] = Regex.scan(~r/turnstile: 3 checks failed/, log)
      refute log =~ "bad"
      refute log =~ "127.0.0.1"
      # junk (refused without asking Cloudflare) counts too
      capture_log(fn -> start(build_conn(), %{"provider" => "google", "token" => ""}) end)
      # and a passed check still passes: a count never blocks
      cloudflare(&passes/1)
      conn = start(build_conn(), %{"provider" => "google", "token" => "tok"})
      assert json_response(conn, 200) == %{"go" => "/auth/google"}
    end

    test "the silent refresh of someone signed in needs no check" do
      {:ok, g} =
        Hoodride.Accounts.upsert_oauth_user(%{provider: "google", provider_id: "ts-g", name: "G"})

      conn =
        build_conn()
        |> init_test_session(TestHelpers.session_for(g.id))
        |> get("/auth/google?refresh=silent")

      assert redirected_to(conn, 302) =~ "accounts.google.com"
    end
  end

  # (owner, 2026-11-14: sign-in got slower) Cloudflare's script is fetched
  # when the sign-in buttons appear — not on the tap
  # (owner, 2026-12-11) not only fetched: the check itself runs then —
  # Cloudflare's default and recommendation (HoodTurnstile.warm)
  test "the app runs Cloudflare's check as the sign-in screen shows" do
    app = File.read!("priv/static/app.js")

    [shown] =
      Regex.run(
        ~r/\$\("auth-buttons"\)\.classList\.remove\("hidden"\);[^\n]*\n(?:[^\n]*\n){0,4}/,
        app
      )

    assert shown =~ "HoodTurnstile.warm(document, window,"
  end

  test "the page's rules let Cloudflare's check run (its script and its frame)" do
    policy = HoodrideWeb.CSP.policy()
    assert policy =~ ~r/script-src [^;]*https:\/\/challenges\.cloudflare\.com/
    assert policy =~ ~r/frame-src [^;]*https:\/\/challenges\.cloudflare\.com/
  end
end
