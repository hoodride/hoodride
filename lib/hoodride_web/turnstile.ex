defmodule HoodrideWeb.Turnstile do
  @moduledoc """
  Cloudflare Turnstile — "a person, not a script?" — on sign-in START
  (review 2026-11-14): scripts can't start sign-ins in bulk from a shared
  address, and so can't make us send Google made-up codes. Invisible for
  nearly everyone; at most one checkbox. Free, no cap on checks
  (Cloudflare's plans page). Setup: GOOGLE_SETUP.md, "Turnstile".

  OFF until both keys are set (`TURNSTILE_SITE_KEY`, public — stamped on
  the page; `TURNSTILE_SECRET_KEY`, the server's only). Cloudflare's
  documented integration: the check is verified HERE (siteverify), never
  trusted from the browser; a pass is single-use and lives 5 minutes; its
  hostname and action must be ours; the visitor's address and an
  idempotency key go with it. Junk (no token, empty, over
  `turnstile_token_bytes`, not text) is refused without asking Cloudflare.

  Cloudflare itself unreachable — a network error, its 5xx, its
  "internal-error" — is asked ONCE more after `turnstile_retry_ms`, with
  the same idempotency key (Cloudflare: "Implement retry logic"; an
  intentional retry with the key isn't a reused pass); still unreachable,
  the sign-in is REFUSED — `:unavailable`, logged (owner, 2026-12-20: it
  used to let the sign-in through, reading "have fallback behavior" as
  "skip the check" — every one of Cloudflare's examples rejects, and a
  check skipped on an error is skipped by anyone who can cause one). The
  people already signed in never need a check.

  Cloudflare saying "too many" (429, or a 503 with Retry-After) is never
  asked again at once. And a circuit breaker (cleanup batch — Azure's
  pattern, Hoodride.SignInFailures `check_*`): after Cloudflare failed to
  answer, every sign-in is refused at once, unasked, for a pause (its
  Retry-After, else backoff), then ONE trial; answered — closed.

  A FAILED check — refused by Cloudflare, another site's or action's, junk
  — is counted site-wide (Hoodride.SignInFailures.check_failed): one
  warning past the mark, never a block ("log failed validations").
  """

  @verify "https://challenges.cloudflare.com/turnstile/v0/siteverify"
  @action "signin"

  @doc "Is the check on (both keys set)?"
  def on?, do: site_key() != nil and secret() != nil

  @doc "The public site key, or nil."
  def site_key, do: present(Application.get_env(:hoodride, :turnstile_site_key))

  defp secret, do: present(Application.get_env(:hoodride, :turnstile_secret))

  defp present(v) when is_binary(v) and v != "", do: v
  defp present(_), do: nil

  @doc """
  The browser's pass, checked with Cloudflare: `:ok`, `:error` (failed —
  counted), or `:unavailable` (Cloudflare couldn't answer, twice — or once
  with "too many", 429, never asked again at once).
  """
  def verify(token, remote_ip) do
    result =
      if is_binary(token) and byte_size(token) in 1..Hoodride.Limits.turnstile_token_bytes() do
        # (cleanup batch — Azure's Circuit Breaker) Cloudflare down or
        # saying "too many" moments ago: refused at once, never asked —
        # every sign-in, not each its own wait (an outage held each ~9 s).
        # Junk is refused before this: it never takes the trial
        # (round D3 — sony/gobreaker: its generation noted as the check
        # starts; an answer from an older one counts for nothing)
        # (round D4: a trial owns the trial by when it began; round D6 —
        # gobreaker: the gate and its generation from one read)
        began = now()

        case Hoodride.SignInFailures.check_gate(began) do
          {gate, _gen} when gate in [:paused, :busy] -> :unavailable
          {gate, gen} -> breaker(check(token, remote_ip), gate == :trial && began, gen)
        end
      else
        :error
      end

    if result == :error, do: Hoodride.SignInFailures.check_failed()
    result
  end

  # asked; unreachable, asked once more with the same key; still, refused —
  # all within ONE deadline set here (review round N1: each ask gets what's
  # left; a retry that can't fit isn't made — deadline budgets, gRPC's
  # deadline propagation)
  defp check(token, remote_ip) do
    form = [
      secret: secret(),
      response: token,
      remoteip: ip(remote_ip),
      idempotency_key: uuid()
    ]

    deadline = now() + setting(:turnstile_total_ms)

    case ask(form, deadline) do
      {:slow_down, why, retry_after} ->
        Hoodride.SignInFailures.check_unavailable(why)
        {:unavailable, why, retry_after}

      {:unavailable, why} ->
        # (the tests set their own: `:turnstile_retry_ms`)
        pause = setting(:turnstile_retry_ms)

        # (review round N2 — a retry only with time for a useful one: at
        # least half an ask's own limit left after the pause; less, and it
        # could only run out — deadline budgets: an attempt that can't fit
        # isn't made)
        answer =
          if deadline - now() - pause >= div(setting(:turnstile_verify_ms), 2) do
            Process.sleep(pause)
            ask(form, deadline)
          else
            {:unavailable, why}
          end

        case answer do
          {:unavailable, why} ->
            Hoodride.SignInFailures.check_unavailable(why)
            {:unavailable, why, nil}

          {:slow_down, why, retry_after} ->
            Hoodride.SignInFailures.check_unavailable(why)
            {:unavailable, why, retry_after}

          answer ->
            answer
        end

      answer ->
        answer
    end
  end

  # the breaker told of the check's end: unavailable — paused (its
  # Retry-After, if Cloudflare gave one); answered — closed
  defp breaker({:unavailable, why, retry_after_ms}, trial, gen) do
    Hoodride.SignInFailures.check_down(why, retry_after_ms, trial, now(), gen)
    :unavailable
  end

  defp breaker(answer, trial, gen) do
    Hoodride.SignInFailures.check_answered(now(), gen, trial)
    answer
  end

  defp now, do: System.monotonic_time(:millisecond)

  # a limit — the tests may set their own (`:turnstile_verify_ms`, …)
  defp setting(key),
    do: Application.get_env(:hoodride, key, apply(Hoodride.Limits, key, []))

  # one ask, connecting and answering together within the smaller of its
  # own limit and what's left of the deadline — cut off there: unavailable
  defp ask(form, deadline) do
    wait = min(setting(:turnstile_verify_ms), deadline - now())

    if wait <= 0 do
      {:unavailable, "timeout"}
    else
      # (unlinked, under the app's task supervisor — the ride lookups' own:
      # the check itself crashing is "unavailable", never the sign-in's crash
      # — review round N6, Task.Supervisor.async_nolink)
      task = Task.Supervisor.async_nolink(Hoodride.Rides.Lookups, fn -> ask_now(form, wait) end)

      case Task.yield(task, wait) || Task.shutdown(task, :brutal_kill) do
        {:ok, answer} -> answer
        {:exit, _} -> {:unavailable, "crashed"}
        nil -> {:unavailable, "timeout"}
      end
    end
  end

  defp ask_now(form, wait) do
    opts =
      [form: form, retry: false, receive_timeout: wait, connect_options: [timeout: wait]] ++
        Application.get_env(:hoodride, :turnstile_req, [])

    case Req.post(@verify, opts) do
      {:ok, %{status: 200, body: %{"success" => true} = body}} ->
        if body["hostname"] == HoodrideWeb.Endpoint.host() and body["action"] == @action,
          do: :ok,
          else: :error

      {:ok, %{status: 200, body: %{"success" => false, "error-codes" => codes}}}
      when is_list(codes) ->
        if "internal-error" in codes, do: {:unavailable, "internal-error"}, else: :error

      # (cleanup batch) Cloudflare limiting our asks: "slow down" — never
      # asked again at once (every guide on 429s), never a failed check
      # (cleanup batch — RFC 9110: its Retry-After, in seconds, honored)
      {:ok, %{status: 429} = resp} ->
        {:slow_down, "429", retry_after(resp)}

      # (round D1 — RFC 9110: a 503's Retry-After honored too)
      {:ok, %{status: 503} = resp} ->
        case retry_after(resp) do
          nil -> {:unavailable, "503"}
          ms -> {:slow_down, "503", ms}
        end

      {:ok, %{status: status}} when status >= 500 ->
        {:unavailable, "#{status}"}

      {:error, e} ->
        {:unavailable, inspect(e.__struct__)}

      _ ->
        :error
    end
  end

  # Retry-After in seconds (RFC 9110 §10.2.3), at most 10 minutes; a date
  # or junk: none (the backoff's own steps)
  # (round D8 — RFC 9110 §10.2.3: delay-seconds is 1*DIGIT: never a sign, a
  # fraction or junk after the digits; any number of them — past 10 minutes,
  # 10 minutes: round D9)
  defp retry_after(resp) do
    with [v | _] <- Req.Response.get_header(resp, "retry-after"),
         v = String.trim(v),
         true <- v =~ ~r/\A[0-9]+\z/ do
      # (Elixir's integers have no limit; the header's own length is the
      # HTTP client's to bound)
      min(String.to_integer(v) * 1000, setting(:turnstile_retry_after_max_ms))
    else
      _ -> nil
    end
  end

  defp ip(nil), do: ""
  defp ip(addr), do: addr |> :inet.ntoa() |> to_string()

  # a random (version 4) UUID — Cloudflare's idempotency key
  defp uuid do
    <<a::32, b::16, _::4, c::12, _::2, d::62>> = :crypto.strong_rand_bytes(16)
    <<u::128>> = <<a::32, b::16, 4::4, c::12, 2::2, d::62>>
    hex = u |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(32, "0")

    Enum.join(
      [
        binary_part(hex, 0, 8),
        binary_part(hex, 8, 4),
        binary_part(hex, 12, 4),
        binary_part(hex, 16, 4),
        binary_part(hex, 20, 12)
      ],
      "-"
    )
  end
end
