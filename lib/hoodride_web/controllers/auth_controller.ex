defmodule HoodrideWeb.AuthController do
  use HoodrideWeb, :controller
  require Logger

  alias Hoodride.{Accounts, Avatars}
  alias HoodrideWeb.Auth

  @google_auth "https://accounts.google.com/o/oauth2/v2/auth"
  @google_token "https://oauth2.googleapis.com/token"
  @google_userinfo "https://www.googleapis.com/oauth2/v3/userinfo"

  # Facebook: one Graph API version, pinned here (Meta retires old ones)
  @fb_graph "v25.0"
  @fb_auth "https://www.facebook.com/#{@fb_graph}/dialog/oauth"
  @fb_token "https://graph.facebook.com/#{@fb_graph}/oauth/access_token"
  @fb_me "https://graph.facebook.com/#{@fb_graph}/me"

  @providers ~w(google facebook)
  @auth_urls %{"google" => @google_auth, "facebook" => @fb_auth}
  # no email from either: nothing uses it (the narrowest scopes). Facebook's
  # PKCE lives in its OIDC manual flow, hence `openid`.
  @scopes %{"google" => "openid profile", "facebook" => "openid public_profile"}

  @doc """
  The sign-ins the login screen offers (PageController stamps them on the
  page): Google always; Facebook only once configured (its keys set). No
  dead button.
  """
  def providers do
    # Facebook only with its keys set — not for this machine's dev login
    # either: the owner dropped Facebook sign-in (2026-11-02)
    if client_id("facebook"), do: ["google", "facebook"], else: ["google"]
  end

  # GET /auth/:provider — kick off the OAuth dance
  # sobelow_skip ["XSS.SendResp"]
  def request(conn, %{"provider" => p} = params) when p in @providers do
    # the admin's confirming sign-in (HoodrideWeb.AdminAuth): someone
    # already signed in, back from Google as the SAME account — as a refresh
    someone = conn.assigns[:current_user] != nil
    # (owner, 2026-12-31) …but "Switch accounts": signed in to the app as
    # someone who isn't the admin, the hint above left no way to pick the
    # admin's — as signed out, any account, Google's picker shown
    switch = params["admin"] == "1" and params["switch"] == "1" and p == "google" and someone
    admin = params["admin"] == "1" and someone and not switch
    # …or someone NOT signed in, from /admin (a computer: the app itself is
    # phone-only — owner, 2026-12-11): a whole sign-in, any account, then
    # the admin step — back to /admin, never the app
    admin_new = switch or (params["admin"] == "1" and not someone)

    conn =
      conn
      |> assign(:admin_sign_in, admin or admin_new)
      |> assign(:admin_new, admin_new)

    refreshing =
      (params["refresh"] in ["1", "silent"] or admin) and conn.assigns[:current_user] != nil

    # (no address is blocked any more — one person on a café's Wi-Fi could
    # block sign-in there for an hour: the start budget per address and
    # the one-time state limit made-up codes instead; review 2026-11-14)
    cond do
      is_nil(client_id(p)) ->
        send_resp(conn, 503, not_configured(p))

      # Turnstile on: a start needs a passed check (POST /auth/start) — one
      # each; without, back to the sign-in screen, whose tap runs it. The
      # silent refresh of someone signed in is already known: none needed
      HoodrideWeb.Turnstile.on?() and not refreshing and not switch and not checked?(conn) ->
        if admin_new, do: back(conn, "failed"), else: redirect(conn, to: "/")

      # the providers asked us to wait (throttling): said now, not after a
      # trip to Google that would end the same way
      Hoodride.SignInFailures.paused?() ->
        busy(conn, refreshing, Hoodride.SignInFailures.wait_ms())

      admin ->
        start(conn, p, admin_start(conn, p))

      switch ->
        start(conn, p, switch_start(conn.assigns.current_user.id))

      true ->
        start(conn, p, refresh(conn, p, params["refresh"]))
    end
  end

  def request(conn, _), do: send_resp(conn, 404, "unknown provider")

  # POST /auth/start — {provider, token}: the app's Turnstile pass, checked
  # with Cloudflare (HoodrideWeb.Turnstile); passed, ONE sign-in start is
  # allowed for a minute, and the app goes there. Off: straight there.
  def checked_start(conn, %{"provider" => p} = params) when p in @providers do
    cond do
      not HoodrideWeb.Turnstile.on?() ->
        json(conn, %{go: "/auth/" <> p})

      true ->
        case HoodrideWeb.Turnstile.verify(params["token"], conn.remote_ip) do
          :ok ->
            conn
            |> put_session(
              :turnstile_ok,
              System.os_time(:second) + div(Hoodride.Limits.sign_in_check_ms(), 1000)
            )
            |> json(%{go: "/auth/" <> p})

          # (Cloudflare couldn't answer — twice, or once with "too many"
          # (429), never asked again at once; or its check paused a moment
          # after it failed, the circuit breaker: refused — said as that, the
          # app's "Couldn't check right now — try again in a moment")
          :unavailable ->
            conn |> put_status(503) |> json(%{error: "check_unavailable"})

          :error ->
            conn |> put_status(403) |> json(%{error: "check_failed"})
        end
    end
  end

  def checked_start(conn, _), do: conn |> put_status(404) |> json(%{error: "unknown_provider"})

  defp checked?(conn) do
    case get_session(conn, :turnstile_ok) do
      until when is_integer(until) -> until >= System.os_time(:second)
      _ -> false
    end
  end

  # back to the app with the refresh's outcome (googlerefresh.js shows it) —
  # the admin's sign-in back to /admin, which says it
  defp back(%{assigns: %{admin_sign_in: true}} = conn, why),
    do: redirect(conn, to: "/admin?signin=" <> why)

  defp back(conn, why), do: redirect(conn, to: "/?refresh=" <> why)

  # the admin's confirming sign-in: Google, as the account signed in now
  # (its id as the hint — Google's "login_hint"), the refresh budget
  # (Hoodride.Limits :refresh_budget); no ride check (refresh's) — /admin
  # isn't the app's page
  defp admin_start(conn, "google") do
    with %{id: id} <- conn.assigns[:current_user],
         %Accounts.User{provider: "google", provider_id: sub} <- Accounts.profile(id) do
      if refresh_allowed?(id), do: {"admin", %{login_hint: sub}}, else: {:back, "limit"}
    else
      {:error, :unavailable} -> {:back, "failed"}
      _ -> {:back, "not_admin"}
    end
  end

  defp admin_start(_conn, _p), do: {:back, "not_admin"}

  # Switch accounts: this browser signs in as whoever is picked — not in a
  # ride or with a request out, as signing out (logout_refusal); Google's
  # picker asked for (`prompt=select_account`), no hint: one hides it
  defp switch_start(id) do
    case logout_refusal(id) do
      :in_ride ->
        {:back, "ride"}

      :request_waiting ->
        {:back, "request"}

      nil ->
        if refresh_allowed?(id), do: {nil, %{prompt: "select_account"}}, else: {:back, "limit"}
    end
  end

  # "Refresh from Google" (owner, 2026-10-29): Hood Ride keeps its own copy
  # of the name and photo, made at sign-in, so a changed Google profile
  # needs a Google round trip — no sign-out. `refresh=1` (the button) or
  # `silent` (the app on return: `prompt=none`, Google shows nothing; a
  # failure comes back still signed in). The hint is the account's Google
  # ID from the SERVER's session, never the request (Google: login_hint is
  # "either an email address or the sub string"). Not during a ride — the
  # page reload would interrupt it — and 5 per 10 minutes per account.
  # The database not answering: back to the app ("Couldn't refresh") —
  # it used to crash the request onto a bare error page.
  # → {mode | nil, extra params} | {:back, why}
  defp refresh(conn, "google", mode) when mode in ["1", "silent"] do
    with %{id: id} <- conn.assigns[:current_user],
         %Accounts.User{provider: "google", provider_id: sub} <- Accounts.profile(id) do
      cond do
        in_ride?(id) -> {:back, "ride"}
        not refresh_allowed?(id) -> {:back, "limit"}
        mode == "silent" -> {mode, %{login_hint: sub, prompt: "none"}}
        true -> {mode, %{login_hint: sub}}
      end
    else
      {:error, :unavailable} -> {:back, "failed"}
      _ -> {nil, %{}}
    end
  end

  defp refresh(_conn, _p, _mode), do: {nil, %{}}

  # a ride, or a request waiting on a driver (the app's "in a ride")
  defp in_ride?(user_id),
    do:
      Hoodride.Rides.ride_id_of_user(user_id) != nil or
        Hoodride.Requests.open_request_of(user_id) != nil

  defp refresh_allowed?(user_id) do
    case Hoodride.Limits.budget(:refresh_budget) do
      nil ->
        true

      l ->
        match?({:ok, _}, Hoodride.RateBudget.spend(user_id, :refresh, l[:per_minute], l[:burst]))
    end
  end

  # Google or Facebook can't be asked right now (they're throttling us, or
  # the used-state table is full): someone signed in goes back to the app;
  # anyone else gets a short page in their language, with Retry-After. The
  # session is left as it is — the same return works again after the wait
  # (its state was given back).
  # sobelow_skip ["XSS.SendResp"]
  defp busy(conn, refreshing, wait_ms) do
    conn = configure_session(conn, ignore: true)
    signed_in = conn.assigns[:current_user] != nil

    cond do
      # (Switch accounts too: told on /admin, not dropped on the app)
      signed_in and (refreshing or conn.assigns[:admin_sign_in] == true) ->
        back(conn, "blocked")

      signed_in ->
        redirect(conn, to: "/")

      true ->
        HoodrideWeb.SignInPage.busy(conn, 503, wait_ms)
    end
  end

  defp start(conn, _p, {:back, why}), do: back(conn, why)

  defp start(conn, p, {mode, extra}) do
    # anti login-CSRF: random state round-trips through the session
    state = Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
    # PKCE (RFC 7636, S256): recommended for server apps too (RFC 9700 —
    # a stolen or injected code is useless without the verifier); Google's
    # discovery document lists S256, Facebook's OIDC flow supports it —
    # and DEFAULTS to "plain" unless the method is sent. Sent WITH the
    # client secret.
    verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    params =
      %{
        client_id: client_id(p),
        redirect_uri: redirect_uri(conn, p),
        response_type: "code",
        scope: @scopes[p],
        state: state,
        code_challenge: Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false),
        code_challenge_method: "S256"
      }
      |> Map.merge(extra)
      |> URI.encode_query()

    conn
    # a passed check allows one start: this one
    |> delete_session(:turnstile_ok)
    |> put_session(:oauth_state, state)
    |> put_session(:oauth_verifier, verifier)
    # which provider it's for, and when it started: a state is good once,
    # for 15 minutes, at its own provider's return (Hoodride.SignInStates)
    |> put_session(:oauth_provider, p)
    |> put_session(:oauth_at, System.os_time(:second))
    # a refresh's outcome is reported back to the app ("/?refresh=failed")
    |> put_session(:oauth_refresh, mode)
    # (a signed-out sign-in from /admin: its return does the admin step)
    |> put_session(:oauth_admin, conn.assigns[:admin_new] == true)
    |> redirect(external: @auth_urls[p] <> "?" <> params)
  end

  # GET /auth/:provider/callback — state-checked, then code → token → profile → session
  # sobelow_skip ["XSS.SendResp"]
  def callback(conn, %{"provider" => p, "code" => code, "state" => state}) when p in @providers do
    conn =
      assign(
        conn,
        :admin_sign_in,
        get_session(conn, :oauth_refresh) == "admin" or get_session(conn, :oauth_admin) == true
      )

    expected = get_session(conn, :oauth_state)
    verifier = get_session(conn, :oauth_verifier)
    refreshing = get_session(conn, :oauth_refresh) != nil
    issued = get_session(conn, :oauth_at)

    # the provider isn't asked anything without the state this browser was
    # given (RFC 6819 §4.4.1.12) — for THIS provider, under 15 minutes old.
    # Only TEXT: a crafted `state[]=x` or `code[]=x` used to crash the
    # request (server review, 2026-11-08)
    if is_binary(expected) and is_binary(verifier) and is_binary(state) and is_binary(code) and
         get_session(conn, :oauth_provider) == p and Hoodride.SignInStates.fresh?(issued) and
         Plug.Crypto.secure_compare(expected, state) do
      once(conn, p, code, state, issued, verifier, refreshing)
    else
      failed(forget_sign_in(conn), refreshing, 403)
    end
  end

  # no code: cancelled at Google, or a silent refresh Google couldn't do
  # (prompt=none: not signed into Google there, consent needed) — the app
  # is told, and whoever was signed in still is
  def callback(conn, _params) do
    refresh = get_session(conn, :oauth_refresh)
    admin = refresh == "admin" or get_session(conn, :oauth_admin) == true
    conn = conn |> assign(:admin_sign_in, admin) |> forget_sign_in()
    if refresh || admin, do: back(conn, "failed"), else: redirect(conn, to: "/")
  end

  # The state, used up ONCE (RFC 9700) before the provider is asked: the
  # session is a cookie the browser keeps, so a saved copy replayed the same
  # state — each time a call to Google (Hoodride.SignInStates). A repeat (a
  # double submit, a lost reply and a retry) goes home and leaves the
  # session alone: rewriting it could sign out the one that won.
  defp once(conn, p, code, state, issued, verifier, refreshing) do
    case Hoodride.SignInStates.consume(state, issued) do
      # (the admin's sign-in back to /admin, which shows where it stands —
      # a double tap there landed on the app: review round 2)
      :used ->
        conn
        |> configure_session(ignore: true)
        |> redirect(to: if(conn.assigns[:admin_sign_in], do: "/admin", else: "/"))

      :full ->
        busy(conn, refreshing, 5_000)

      :ok ->
        if Hoodride.SignInFailures.paused?() do
          # the providers asked us to wait: not used after all
          Hoodride.SignInStates.give_back(state)
          busy(conn, refreshing, Hoodride.SignInFailures.wait_ms())
        else
          exchanged(forget_sign_in(conn), p, code, verifier, refreshing)
        end
    end
  end

  defp exchanged(conn, p, code, verifier, refreshing) do
    case exchange(conn, p, code, verifier, refresh_only(conn, refreshing)) do
      # a REFRESH completes only as the account signed in NOW (A2,
      # 2026-11-11): the hint is only a hint — at Google's picker someone
      # with two Google accounts can pick the other. Then no one is
      # signed in and no account is made or changed (exchange stops
      # before writing). Signed out everywhere meanwhile (another
      # device): no one — the refresh mustn't sign this browser back in
      :other_account when conn.assigns.current_user != nil ->
        back(conn, "other")

      :other_account ->
        redirect(conn, to: "/")

      # (Switch accounts, in a ride or with a request out by now)
      why when is_binary(why) ->
        back(conn, why)

      # an ACCOUNT, nothing else: a provider's error reply also comes back
      # as {:ok, response} (Req), and was once signed in — a crash (500)
      # instead of the friendly page when Google was down
      {:ok, %Accounts.User{} = user} ->
        before = {conn.assigns[:current_user], get_session(conn, :user_token)}

        case Auth.sign_in(conn, user) do
          {:ok, %{assigns: %{admin_sign_in: true}} = conn} ->
            end_other(before, user)
            HoodrideWeb.AdminAuth.after_sign_in(conn, user)

          {:ok, conn} ->
            redirect(conn, to: "/")

          :error ->
            failed(conn, refreshing, 503)
        end

      # our database couldn't save you: the same friendly page, not a raw error
      :db_failed ->
        failed(conn, refreshing, 503)

      # the provider refused THE CODE (made up, used, expired): counted
      # site-wide — watched, never blocking (Hoodride.SignInFailures)
      {:error, :rejected} ->
        Hoodride.SignInFailures.record()
        failed(conn, refreshing, 403)

      # the provider throttling us: its wait, or backoff (Google's rule)
      {:throttled, retry_ms} ->
        Hoodride.SignInFailures.throttled(p, retry_ms)
        busy(conn, refreshing, Hoodride.SignInFailures.wait_ms())

      # OUR request refused (a wrong secret, a changed redirect…): never
      # counted against anyone — the owner must look (deploy/errors.sh)
      {:setup, status, error} ->
        Logger.error(
          "sign-in: #{p} refused our request (#{status} #{error}) — " <>
            "check its keys and settings (GOOGLE_SETUP.md)"
        )

        failed(conn, refreshing, 503)

      _ ->
        failed(conn, refreshing, 503)
    end
  end

  # the admin's sign-in back as someone else while the one signed in here is
  # in a ride or has a request out (asked again on the way back: up to 15
  # minutes at Google): refused, as signing out — before anything is written
  # → why | nil | :db_failed (who's signed in here can't be read: try again)
  defp switch_refusal(
         %{assigns: %{admin_sign_in: true, current_user: %{id: was}}},
         {provider, sub}
       ) do
    with why when why != nil <- logout_refusal(was) do
      case Accounts.profile(was) do
        %Accounts.User{provider: ^provider, provider_id: ^sub} -> nil
        {:error, :unavailable} -> :db_failed
        _another -> refusal_note(why)
      end
    end
  end

  defp switch_refusal(_conn, _picked), do: nil

  defp refusal_note(:in_ride), do: "ride"
  defp refusal_note(:request_waiting), do: "request"

  # Switched accounts: this browser's sign-in as the one before is over —
  # never left good in an old copy of its cookie. Signed in nowhere else:
  # all that signing out does — a ride or request that slipped past the
  # check ended, off the map, every connection closed. On another device
  # too: that one left alone, only this browser's open app taken down and
  # closed (OWASP: a session over, its WebSockets closed — UserChannel). The
  # database refusing: it runs out by itself
  defp end_other({%{id: was}, raw}, %{id: now}) when was != now and is_binary(raw) do
    case Hoodride.SessionTokens.revoke(was, raw) do
      :ok ->
        if Hoodride.SessionTokens.any?(was),
          do: HoodrideWeb.Endpoint.broadcast("user:#{was}", "sign_in_ended", %{}),
          else: signed_out_everywhere(was)

      {:error, :failed} ->
        Logger.warning("switch accounts: the sign-in before couldn't be ended (the database)")
    end
  end

  defp end_other(_, _), do: :ok

  # A sign-in that didn't work. Someone still signed in goes back to the app
  # — "Couldn't refresh" when it was a refresh — never to a bare page
  # outside it: the silent refresh runs on its own when one is due (after
  # "Change on Google") and the app comes back to the front, and a second
  # tab refreshing at the same moment replaces
  # the first one's state (server review, 2026-11-08). Anyone else: the page.
  # (`status`: never 502 or 504 — SignInPage)
  defp failed(conn, refreshing, status) do
    signed_in = conn.assigns[:current_user] != nil

    cond do
      # (the admin's sign-in, signed in or not: told on /admin)
      conn.assigns[:admin_sign_in] -> back(conn, "failed")
      signed_in and refreshing -> back(conn, "failed")
      signed_in -> redirect(conn, to: "/")
      true -> HoodrideWeb.SignInPage.failed(conn, status)
    end
  end

  defp forget_sign_in(conn) do
    conn
    |> delete_session(:oauth_state)
    |> delete_session(:oauth_verifier)
    |> delete_session(:oauth_refresh)
    |> delete_session(:oauth_admin)
    |> delete_session(:oauth_provider)
    |> delete_session(:oauth_at)
  end

  # The token endpoint's answer (review 2026-11-14 — only a refused CODE
  # counts; anything else said what it is):
  #   * a token (TEXT only: anything else crashed the next request);
  #   * THE CODE refused — Google's `invalid_grant` (RFC 6749 §5.2), and
  #     Facebook's code 100 (it never says invalid_grant): {:error, :rejected};
  #   * throttling — a 429, Facebook's 4, 17, 32, 613: {:throttled, ms | nil};
  #   * any other 4xx: OUR request refused (a wrong secret, a changed
  #     redirect address) — {:setup, status, error};
  #   * anything else (the provider down, a network error): as it is.
  defp token(_p, {:ok, %{status: 200, body: %{"access_token" => token}}}) when is_binary(token) do
    Hoodride.SignInFailures.answered()
    {:token, token}
  end

  defp token(_p, {:ok, %{status: 200}} = malformed), do: malformed
  defp token(_p, {:ok, %{status: 429} = r}), do: {:throttled, retry_after_ms(r)}

  defp token("google", {:ok, %{status: 400, body: %{"error" => "invalid_grant"}}}),
    do: {:error, :rejected}

  defp token("facebook", {:ok, %{status: 400, body: %{"error" => %{"code" => 100}}}}),
    do: {:error, :rejected}

  defp token("facebook", {:ok, %{body: %{"error" => %{"code" => c}}} = r})
       when c in [4, 17, 32, 613],
       do: {:throttled, retry_after_ms(r)}

  defp token(_p, {:ok, %{status: status, body: body}}) when status in 400..499,
    do: {:setup, status, error_word(body)}

  defp token(_p, other), do: other

  # The profile's answer: as it is — but the provider throttling us (a 429,
  # Facebook's 4, 17, 32, 613) is throttling, as for the token: told to
  # SignInFailures, "busy, try again in a moment" — it read "sign-in failed"
  # (review, 2026-11-20)
  defp profile(_p, {:ok, %{status: 429} = r}), do: {:throttled, retry_after_ms(r)}

  defp profile("facebook", {:ok, %{body: %{"error" => %{"code" => c}}} = r})
       when c in [4, 17, 32, 613],
       do: {:throttled, retry_after_ms(r)}

  defp profile(_p, other), do: other

  # the provider's Retry-After (seconds), as ms — or nil
  defp retry_after_ms(r) do
    with [v | _] <- Req.Response.get_header(r, "retry-after"),
         {s, ""} when s >= 0 and s <= 3600 <- Integer.parse(String.trim(v)) do
      s * 1000
    else
      _ -> nil
    end
  end

  # the provider's error, as one plain word for the log (never its text)
  defp error_word(%{"error" => e}) when is_binary(e), do: safe_word(e)
  defp error_word(%{"error" => %{"code" => c}}) when is_integer(c), do: "code #{c}"
  defp error_word(_), do: "?"

  defp safe_word(e),
    do: if(Regex.match?(~r/\A[a-z_]{1,40}\z/, e), do: e, else: "?")

  # only the database being unable to answer is caught; any other error (a
  # bug) still crashes visibly
  defp exchange(conn, p, code, verifier, only) do
    exchange_code(conn, p, code, verifier, only)
  rescue
    e -> if Hoodride.Repo.down?(e), do: :db_failed, else: reraise(e, __STACKTRACE__)
  end

  # A refresh: the Google ID it must come back as — the account signed in
  # NOW (another tab may have changed it since the refresh left), :nobody
  # when signed out meanwhile or no longer a Google account, :unavailable
  # when the database can't say. nil: an ordinary sign-in, any account.
  defp refresh_only(_conn, false), do: nil

  defp refresh_only(conn, true) do
    with %{id: id} <- conn.assigns[:current_user],
         %Accounts.User{provider: "google", provider_id: sub} <- Accounts.profile(id) do
      sub
    else
      {:error, :unavailable} -> :unavailable
      _ -> :nobody
    end
  end

  # checked BEFORE anything is written: a refresh never makes or changes
  # another account
  defp same_account(nil, _sub), do: :ok
  defp same_account(sub, sub), do: :ok
  defp same_account(:unavailable, _sub), do: :db_failed
  defp same_account(_only, _sub), do: :other_account

  defp exchange_code(conn, "google", code, verifier, only) do
    with {:token, token} <-
           token(
             "google",
             Req.post(
               @google_token,
               [
                 form: [
                   code: code,
                   client_id: client_id("google"),
                   client_secret: client_secret("google"),
                   redirect_uri: redirect_uri(conn, "google"),
                   grant_type: "authorization_code",
                   code_verifier: verifier
                 ]
               ] ++ req_options("google")
             )
           ),
         # an account ID that is TEXT, in a profile that is a map: anything
         # else used to crash (Ecto refuses a nil comparison)
         {:ok, %{status: 200, body: %{"sub" => sub} = info}} when is_binary(sub) <-
           profile(
             "google",
             Req.get(@google_userinfo, [auth: {:bearer, token}] ++ req_options("google"))
           ),
         :ok <- same_account(only, sub),
         nil <- switch_refusal(conn, {"google", sub}) do
      old = Accounts.photo_of("google", sub)
      # our own small copy, made now (Hoodride.Avatars) — viewers never
      # ask Google, and the link can't rot
      new = Avatars.from_google(info["picture"], old)

      Avatars.keep_if_saved(new, old, fn ->
        Accounts.upsert_oauth_user(%{
          provider: "google",
          provider_id: sub,
          # strangers see a first name only (Accounts.first_name/2) — never
          # the email
          name: Accounts.first_name(info["given_name"], info["name"]),
          photo: new
        })
      end)
    end
  end

  # (a refresh is Google only: a refresh's state brought HERE — a state isn't
  # tied to its provider — is never a match, nothing written: it crashed on
  # `only` before (review, 2026-11-11))
  defp exchange_code(conn, "facebook", code, verifier, only) do
    with {:token, token} <-
           token(
             "facebook",
             Req.post(
               @fb_token,
               [
                 form: [
                   code: code,
                   client_id: client_id("facebook"),
                   client_secret: client_secret("facebook"),
                   redirect_uri: redirect_uri(conn, "facebook"),
                   code_verifier: verifier
                 ]
               ] ++ req_options("facebook")
             )
           ),
         {:ok, %{status: 200, body: %{"id" => id} = info}} when is_binary(id) <-
           profile(
             "facebook",
             Req.get(
               @fb_me,
               [params: [fields: "id,first_name"], auth: {:bearer, token}] ++
                 req_options("facebook")
             )
           ),
         :ok <- if(only == nil, do: :ok, else: :other_account) do
      old = Accounts.photo_of("facebook", id)
      # our own small copy, made now with the user's own token
      # (Hoodride.Avatars): Facebook's tokenless picture address gives a
      # SILHOUETTE to apps in Development mode, and its photo URLs expire
      new =
        Avatars.from_facebook(token, old, "https://graph.facebook.com/#{@fb_graph}/me/picture")

      Avatars.keep_if_saved(new, old, fn ->
        Accounts.upsert_oauth_user(%{
          provider: "facebook",
          # app-scoped: unique to Hood Ride, useless to other apps
          provider_id: id,
          name: Accounts.first_name(info["first_name"], nil),
          photo: new
        })
      end)
    end
  end

  defp not_configured("google"),
    do:
      "Google OAuth isn't configured yet. Set GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET — see GOOGLE_SETUP.md in the project root."

  defp not_configured("facebook"),
    do:
      "Facebook sign-in isn't configured yet. Set FACEBOOK_APP_ID and FACEBOOK_APP_SECRET — see GOOGLE_SETUP.md in the project root."

  # GET /api/me — who am I (session-based)
  def me(conn, _params) do
    case conn.assigns.current_user do
      nil ->
        json(conn, %{user: nil})

      u ->
        json(conn, %{
          user: %{id: u.id, name: u.name, photo: u.photo, provider: u.provider}
        })
    end
  end

  # POST /api/dev_login — dev-only: mock buttons create real sessions,
  # so two browser windows can be two real users before OAuth is configured.
  # It signs in BY NAME, so only a genuinely local request may use it: a
  # tunnel (ngrok, Cloudflare) forwards from 127.0.0.1, so the address alone
  # isn't enough — the host must be local and no forwarding header present.
  def dev_login(conn, params) do
    if Application.get_env(:hoodride, :dev_login, false) and local_request?(conn) do
      name = params["name"] || "Test User"
      photo = params["photo"]

      # text only, and small: the name and photo go into the session cookie
      # (4 KB). Anything else used to crash halfway — after the account was
      # written (server review, 2026-11-08)
      cond do
        not (dev_name?(name) and dev_photo?(photo)) ->
          conn |> put_status(400) |> json(%{error: "invalid"})

        # the admin's confirming sign-in, as the journeys can do it (no
        # Google here): the account signed in NOW, as /auth/google?admin=1
        # would come back (HoodrideWeb.AdminAuth)
        params["admin"] == true ->
          dev_admin(conn)

        true ->
          dev_sign_in(conn, name, photo, params["agree_terms"] == true)
      end
    else
      send_resp(conn, 404, "not found")
    end
  end

  defp dev_admin(conn) do
    with %{id: id} <- conn.assigns[:current_user],
         %Accounts.User{} = user <- Accounts.profile(id) do
      {conn, result} = HoodrideWeb.AdminAuth.open(conn, user)
      json(conn, %{admin: result == :ok, why: if(result == :ok, do: nil, else: result)})
    else
      _ -> conn |> put_status(401) |> json(%{error: "signed_out"})
    end
  end

  # (a blank name is refused by the account's own changeset: name required)
  defp dev_name?(name), do: is_binary(name) and String.length(name) <= 60

  defp dev_photo?(photo), do: is_nil(photo) or (is_binary(photo) and byte_size(photo) <= 2_000)

  # the load and test scripts (test_load/*.mjs) skip the Terms screen: they
  # say {"agree_terms": true}. The browser journeys tap the real button.
  defp dev_sign_in(conn, name, photo, agree?) do
    attrs = %{provider: "dev", provider_id: name, name: name, photo: photo}

    with {:ok, user} <- Accounts.upsert_oauth_user(attrs),
         :ok <- if(agree?, do: Accounts.agree_to_terms(user.id), else: :ok),
         %Accounts.User{} = user <- Accounts.profile(user.id),
         {:ok, conn} <- Auth.sign_in(conn, user) do
      json(conn, %{ok: true})
    else
      {:error, %Ecto.Changeset{}} -> conn |> put_status(400) |> json(%{error: "invalid"})
      _ -> conn |> put_status(503) |> json(%{error: "unavailable"})
    end
  rescue
    e ->
      if Hoodride.Repo.down?(e),
        do: conn |> put_status(503) |> json(%{error: "unavailable"}),
        else: reraise(e, __STACKTRACE__)
  end

  @loopback [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}]
  @local_hosts ["localhost", "127.0.0.1", "[::1]", "::1"]
  @forwarding ["x-forwarded-for", "forwarded", "x-real-ip", "x-forwarded-host"]

  defp local_request?(conn) do
    conn.remote_ip in @loopback and conn.host in @local_hosts and
      Enum.all?(@forwarding, &(get_req_header(conn, &1) == []))
  end

  # (There is deliberately NO profile lookup by id. GET /api/users/:id used
  # to answer any id for any logged-in user — loop the ids, collect every
  # name and photo. A hand's owner is now named only by the WorldChannel's
  # `reveal`, for a driver who can see that hand.)

  # any other /api/ path: a JSON 404, never the app page the catch-all
  # route would serve
  def not_found(conn, _params), do: conn |> put_status(404) |> json(%{error: "not_found"})

  # GET /api/state — full rehydration: reopen the app, get your life back.
  # Server memory is the truth; the client is a mirror. Everyone it mentions
  # (ride partner, chat partners, requests) is looked up in ONE query — it
  # used to be one per person, on every app open and every reconnect. If
  # the database can't answer: 503, which the app retries (HoodBoot), never
  # a state with people missing.
  #
  # Light reload (owner, 2026-11-08): `chats=list` (exactly) — the chat
  # list in pages. Each chat with what WAITS for me there (store and forward,
  # 4b: the history is on the phones — what waits is at most a chat's box,
  # and comes at once, to be confirmed: "got") and `since`, where it begins
  # (Hoodride.Chat.since/2). `open_peer=<id>`: that chat on the first page
  # whatever its age. Without `chats=list`: every chat, no pages (older app
  # copies).
  def state(conn, params) do
    # the app is in use: a week-old sign-in is replaced, the cookie renewed.
    # Never stored by a browser or a proxy (chats, a ride, who you are).
    conn = conn |> Auth.keep_signed_in() |> put_resp_header("cache-control", "no-store")

    with {:ok, conn} <- banned_state(conn),
         {:ok, conn, extra} <- approval_state(conn) do
      full_state(conn, params, extra)
    else
      {:banned, conn, body} -> json(conn, body)
      {:waiting, conn, body} -> json(conn, body)
    end
  end

  # Approvals (Hoodride.Approvals — admin batch 2). Off: nothing. Drivers
  # only: the app as usual, plus where driving stands (`drive`). Everyone:
  # not approved — opening the app asks, and its waiting screen only
  # (`approval`; the session told, HoodrideWeb.BannedGate); approved — the
  # app. The account read only when approvals are on.
  defp approval_state(conn) do
    case {Hoodride.Approvals.mode(), conn.assigns.current_user} do
      {"off", _} ->
        {:ok, delete_session(conn, :approval_pending), %{}}

      {_, nil} ->
        {:ok, conn, %{}}

      {mode, %{id: id} = u} ->
        case account_now(id) do
          :unavailable -> {:waiting, busy(conn), %{error: "busy"}}
          nil -> {:ok, conn, %{}}
          acct -> busy_if_down(conn, fn -> approval_answer(conn, mode, u, acct) end)
        end
    end
  end

  defp approval_answer(conn, "everyone", u, acct) do
    cond do
      Hoodride.Approvals.approved?(acct) ->
        {:ok, approved_here(conn, acct), %{}}

      # in a ride: the app until it ends — never cut (no "approved" note:
      # checked again after; review round 1)
      Hoodride.Rides.ride_id_of_user(acct.id) != nil ->
        {:ok, delete_session(conn, :approval_pending), %{}}

      true ->
        waiting_answer(conn, u, acct)
    end
  end

  defp approval_answer(conn, "drivers", _u, acct) do
    {status, reason} = Hoodride.Approvals.status(acct)

    {:ok, delete_session(conn, :approval_pending),
     %{drive: %{status: Atom.to_string(status), reason: reason}}}
  end

  defp waiting_answer(conn, u, acct) do
    Hoodride.RaceHooks.run(:opening)

    case Hoodride.Approvals.apply_opening(acct.id) do
      :ok -> waiting_screen(conn, u, acct)
      # (Everyone turned off just now: answered as the setting is)
      :off -> approval_state(conn)
    end
  end

  defp waiting_screen(conn, u, acct) do
    # (a ride request still open — Everyone turned on while away: withdrawn,
    # the driver told; it held sign-out and delete back: round 12)
    _ = Hoodride.Requests.cancel(acct.id)
    {status, reason} = Hoodride.Approvals.status(Accounts.get_user(acct.id) || acct)

    {:waiting, put_session(conn, :approval_pending, true),
     %{
       user: %{id: u.id, name: u.name, photo: u.photo, provider: u.provider},
       approval: %{status: Atom.to_string(status), reason: reason},
       now: System.system_time(:millisecond)
     }}
  end

  # the database refusing a step after the account's read (asking, the
  # admins list): "busy" — never a crash page (round 12)
  defp busy_if_down(conn, fun) do
    fun.()
  rescue
    e ->
      if Hoodride.Repo.down?(e),
        do: {:waiting, busy(conn), %{error: "busy"}},
        else: reraise(e, __STACKTRACE__)
  end

  # this session's account checked approved, for this generation of checks
  # (Hoodride.Approvals.epoch/0)
  # (an admin only as an admin: never noted — a removed admin is checked
  # again at the next request: round 3)
  defp approved_here(conn, acct) do
    conn = delete_session(conn, :approval_pending)

    if Hoodride.Approvals.approved_on_account?(acct),
      do: put_session(conn, :approval_ok, Hoodride.Approvals.epoch()),
      else: conn
  end

  # The connection pass with approvals "Everyone" on: an account not
  # approved gets none. A session checked approved for this generation
  # (approved_here/1) isn't read again — no database read per connect;
  # after a change (a new setting, someone turned down) once more. Not
  # approved but in a ride: `{:ride, conn}` — a pass that connects only
  # while the ride lasts (HoodrideWeb.Auth.token_user/1).
  # → {:ok, conn} | {:admin, conn} | {:ride, conn} | {:no, conn} | :unavailable
  defp approved_to_connect(conn, user) do
    cond do
      Hoodride.Approvals.mode() != "everyone" ->
        {:ok, conn}

      get_session(conn, :approval_ok) == Hoodride.Approvals.epoch() ->
        {:ok, conn}

      # (the gate's own reading this request — never asked again: a busy
      # moment between the two reads was a crash page, rounds 48, 49)
      conn.assigns[:gate_standing] == :admin ->
        {:admin, conn}

      conn.assigns[:gate_standing] == :ride ->
        {:ride, conn}

      true ->
        case account_now(user.id) do
          :unavailable ->
            :unavailable

          nil ->
            {:no, conn}

          acct ->
            cond do
              Hoodride.Approvals.approved_on_account?(acct) -> {:ok, approved_here(conn, acct)}
              # an admin (approved as one): a pass checked again at connect
              Hoodride.Approvals.approved?(acct) -> {:admin, approved_here(conn, acct)}
              Hoodride.Rides.ride_id_of_user(acct.id) != nil -> {:ride, conn}
              true -> {:no, conn}
            end
        end
    end
  end

  # POST /api/apply — "Apply to be a driver" (or asking, with Everyone on):
  # → {"status": "waiting" | "approved" | "rejected"}
  # Off: "approved" at once, nobody queued (a sheet left open while the
  # admin turned approvals off — review round 1)
  def apply(conn, params),
    do: busy_if_down(conn, fn -> do_apply(conn, params) end) |> applied(conn)

  # (busy_if_down's answer for a refusal: the conn it gives)
  defp applied({:waiting, conn, body}, _), do: json(conn, body)
  defp applied(conn, _), do: conn

  defp do_apply(conn, _params) do
    with %{id: id} <- conn.assigns.current_user,
         :ok <- if(Hoodride.Approvals.mode() == "off", do: :off, else: :ok),
         :ok <- Hoodride.Approvals.apply(id),
         %Accounts.User{} = acct <- Accounts.get_user(id) do
      # (with the admin's reason when turned down — round 2)
      {status, reason} = Hoodride.Approvals.status(acct)
      json(conn, %{status: Atom.to_string(status), reason: reason})
    else
      nil -> conn |> put_status(401) |> json(%{error: "signed_out"})
      :off -> json(conn, %{status: "approved", reason: nil})
    end
  end

  # A session marked banned (HoodrideWeb.BannedGate): the account read — still
  # banned: its banned screen only (the reason, its appeal); lifted since:
  # the mark off, the app as usual. The database busy: "try again".
  defp banned_state(conn) do
    with %{id: id} = u <- conn.assigns.current_user,
         true <- get_session(conn, :banned) == true do
      case account_now(id) do
        :unavailable ->
          {:banned, busy(conn), %{error: "busy"}}

        %Accounts.User{banned_at: at} = acct when is_integer(at) ->
          appeal = Hoodride.Moderation.appeal_of(acct)

          {:banned, conn,
           %{
             user: %{id: u.id, name: u.name, photo: u.photo, provider: u.provider},
             banned: %{reason: acct.ban_reason, appeal: appeal && appeal.status},
             now: System.system_time(:millisecond)
           }}

        _ ->
          {:ok, delete_session(conn, :banned)}
      end
    else
      _ -> {:ok, conn}
    end
  end

  # (Accounts.profile/1: the database not answering said, never a crash —
  # and its `:user_lookup` seam lets the tests make it so: round 40)
  defp account_now(id) do
    case Accounts.profile(id) do
      {:error, :unavailable} -> :unavailable
      acct -> acct
    end
  end

  # POST /api/appeal {"message": …} — a banned account's one appeal
  # (Hoodride.Moderation): 200 ok; 409 exists / not_banned; 422 message
  def appeal(conn, params) do
    with %{id: id} <- conn.assigns.current_user do
      case Hoodride.Moderation.appeal(id, params["message"]) do
        :ok -> json(conn, %{ok: true})
        {:error, :message} -> conn |> put_status(422) |> json(%{error: "message"})
        {:error, why} -> conn |> put_status(409) |> json(%{error: Atom.to_string(why)})
      end
    else
      _ -> conn |> put_status(401) |> json(%{error: "signed_out"})
    end
  end

  defp full_state(conn, params, extra) do
    with %{} = u <- conn.assigns.current_user,
         # a ride too busy to answer: retried like a busy database, never
         # "no ride" (the app would close it: Hoodride.RideBusyTest)
         ride when ride != :busy <- ride_of(u.id) do
      wanted = chats_wanted(params)
      page = chat_page(u.id, wanted)
      convos = page.conversations
      open = Hoodride.Requests.open_request_of(u.id)
      pending = Hoodride.Requests.pending_for_driver(u.id)

      ids =
        Enum.map(convos, & &1.peer_id) ++
          Enum.map(pending, & &1.rider_id) ++
          Enum.reject([ride && elem(ride, 1), open && open.driver_id], &is_nil/1)

      {conn, terms_agreed} = terms_agreed(conn, u)

      case Accounts.profiles(ids) do
        {:ok, people} ->
          json(
            conn,
            Map.merge(extra, %{
              user: %{id: u.id, name: u.name, photo: u.photo, provider: u.provider},
              # not yet agreed to the current Terms of Use: the app asks first
              # (and gets no connection token until then)
              terms_agreed: terms_agreed,
              ride: ride_state(ride, u.id, people),
              conversations: conversation_state(convos, people),
              # the chat list in pages (owner, 2026-11-14): where the next
              # starts (GET /api/chats?before=), and the unread in the rest
              more: cursor_text(page.more),
              unread_more: page.unread_rest |> Map.values() |> Enum.sum(),
              unread_rest: page.unread_rest,
              rest: page.rest,
              open_request: open_request_state(open, people),
              pending_requests: pending_request_state(pending, people, u.id),
              # live map presence, so a reload RESUMES a raised hand or an
              # on-duty shift instead of orphaning the row as a ghost
              hand: Hoodride.Geo.hand_of(u.id),
              on_map: Hoodride.Geo.driver_on_map?(u.id),
              # an admin turned their reporting off: the app says so when
              # Report is tapped — a temporary limit explained where it's
              # tried (owner, 2026-12-12; the server still refuses on Send)
              reports_off: Hoodride.Reports.reports_off_now?(u.id),
              # the server's clock (ms): message times are on it, and a phone's
              # clock can be off — the chat list's "2m ago" corrects for it
              now: System.system_time(:millisecond)
            })
          )

        {:error, :unavailable} ->
          conn |> put_status(503) |> json(%{error: "busy"})
      end
    else
      :busy -> conn |> put_status(503) |> json(%{error: "busy"})
      _ -> json(conn, %{user: nil})
    end
  end

  # the session says whether this device has agreed; if it says no, the
  # account may have agreed on another device since — then this session
  # learns it (one read, only while not agreed), and isn't asked again
  defp terms_agreed(conn, u) do
    cond do
      Hoodride.Terms.agreed?(u) ->
        {conn, true}

      Hoodride.Terms.agreed?(account_terms(u.id)) ->
        {put_session(conn, :terms_version, Hoodride.Terms.version()), true}

      true ->
        {conn, false}
    end
  end

  # (the database busy: "not agreed" for now — agreeing again is harmless)
  defp account_terms(user_id) do
    Accounts.get_user(user_id) || %{}
  rescue
    e -> if Hoodride.Repo.down?(e), do: %{}, else: reraise(e, __STACKTRACE__)
  end

  defp person(%{id: id, name: name, photo: photo}), do: %{id: id, name: name, photo: photo}

  # a driver, as their rider sees them: with their car (ARCHITECTURE.md
  # "Your car"; nil when none is set)
  defp driver_person(d),
    do:
      person(d)
      |> Map.put(:car, Accounts.car_label(d))
      |> Map.put(:car_parts, Accounts.car_parts(d))
      |> Map.put(:payments, Accounts.payments(d))

  # {ride state, partner id}, nil, or :busy (alive but slow to answer)
  defp ride_of(user_id) do
    with ride_id when not is_nil(ride_id) <- Hoodride.Rides.ride_id_of_user(user_id),
         {:ok, st} <- Hoodride.Rides.get(ride_id) do
      {st, if(st.rider == user_id, do: st.driver, else: st.rider)}
    else
      {:error, :busy} -> :busy
      _ -> nil
    end
  end

  defp ride_state(nil, _user_id, _people), do: nil

  defp ride_state({st, peer_id}, user_id, people) do
    with %{} = peer <- people[peer_id] do
      %{
        id: st.id,
        role: if(st.rider == user_id, do: "rider", else: "driver"),
        pin: st.pin,
        arrived: st.arrived,
        # the accepted request's details, as sent (Hoodride.RequestDetails)
        trip: Map.get(st, :trip),
        # a rider's partner is the driver: with their car
        peer: if(st.rider == user_id, do: driver_person(peer), else: person(peer))
      }
    end
  end

  # :full (as before), or {:list, the open chat's partner id as text | nil}.
  # Only the exact text: a list or a map (chats[]=…) is the full answer.
  defp chats_wanted(%{"chats" => "list"} = params) do
    {:list, if(is_binary(params["open_peer"]), do: params["open_peer"])}
  end

  defp chats_wanted(_params), do: :full

  # the light reload: the first page (and the chat on screen); in full (an
  # older app copy): every chat, as before
  defp chat_page(user_id, :full),
    do: %{
      conversations: Hoodride.Chat.conversations_for(user_id),
      more: nil,
      unread_rest: %{},
      rest: []
    }

  defp chat_page(user_id, {:list, open}),
    do: Hoodride.Chat.page(user_id, nil, Hoodride.Limits.chat_page(), id_of(open))

  defp id_of(text) when is_binary(text) do
    case Integer.parse(text) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp id_of(_), do: nil

  # a page's cursor as text: "<last activity>.<partner id>" (ids are random
  # 64-bit numbers: up to 19 digits)
  defp cursor_text(nil), do: nil
  defp cursor_text({last, peer}), do: "#{last}.#{peer}"

  defp cursor_of(text) when is_binary(text) do
    with [_, last, peer] <- Regex.run(~r/\A(\d{1,19})\.(\d{1,19})\z/, text),
         do: {String.to_integer(last), String.to_integer(peer)},
         else: (_ -> nil)
  end

  defp cursor_of(_), do: nil

  defp conversation_state(convos, people) do
    for c <- convos, peer = people[c.peer_id], peer != nil do
      # the partner's latest block, if they shared one (not driving) — with
      # its age on the server's clock (ARCHITECTURE.md "Distances")
      %{
        peer: person(peer),
        last_activity: c.last_activity,
        since: c.since,
        peer_spot: c.peer_spot,
        # (what waits for me: the rest is on my phone — 4b)
        messages: c.messages
      }
    end
  end

  # GET /api/chat?peer=<id> — one chat's messages, when it's opened (light
  # reload). Signed out: 401; the Terms not yet agreed: 403, read from the
  # session as socket_token (no database read here at all). Anything that
  # isn't the caller's chat now: the same 404 "none" (nothing told about
  # anyone else's). Not kept signed in from here (a reload or a reconnect
  # does that). Its own budget (the :chat_api pipeline).
  def chat(conn, params) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    case conn.assigns.current_user do
      nil ->
        conn |> put_status(401) |> json(%{error: "unauthenticated"})

      user ->
        cond do
          not Hoodride.Terms.agreed?(user) ->
            conn |> put_status(403) |> json(%{error: "terms"})

          true ->
            case Hoodride.Chat.conversation_messages(user.id, params["peer"]) do
              # (what waits for me there: the rest is on my phone — 4b)
              {:ok, messages} ->
                json(conn, %{
                  messages: messages,
                  since: Hoodride.Chat.since(user.id, String.to_integer(params["peer"]))
                })

              :none ->
                conn |> put_status(404) |> json(%{error: "none"})
            end
        end
    end
  end

  # GET /api/chats?before=<cursor> — the chat list's next page (owner,
  # 2026-11-14): older chats as the list is scrolled — each with what waits
  # there, as the first page's. The same budget and checks as /api/chat.
  def chats(conn, params) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:user, %{} = user} <- {:user, conn.assigns.current_user},
         {:terms, true} <- {:terms, Hoodride.Terms.agreed?(user)},
         {:cursor, {_, _} = cursor} <- {:cursor, cursor_of(params["before"])} do
      page = Hoodride.Chat.page(user.id, cursor, Hoodride.Limits.chat_page())

      case Accounts.profiles(Enum.map(page.conversations, & &1.peer_id)) do
        {:ok, people} ->
          json(conn, %{
            conversations: conversation_state(page.conversations, people),
            more: cursor_text(page.more),
            unread_more: page.unread_rest |> Map.values() |> Enum.sum(),
            unread_rest: page.unread_rest,
            rest: page.rest,
            now: System.system_time(:millisecond)
          })

        {:error, :unavailable} ->
          conn |> put_status(503) |> json(%{error: "busy"})
      end
    else
      {:user, _} -> conn |> put_status(401) |> json(%{error: "unauthenticated"})
      {:terms, _} -> conn |> put_status(403) |> json(%{error: "terms"})
      {:cursor, _} -> conn |> put_status(400) |> json(%{error: "bad_cursor"})
    end
  end

  # GET /api/blocks[?before=<cursor>] — the people you blocked, newest
  # first, in pages as the chat list (the profile drawer's "Blocked people";
  # owner, 2026-11-15). Name and photo only (and `was`, below). An account that's gone simply
  # isn't listed. `more`: where the next page starts, or nil. (No count:
  # the link is always there, owner 2026-11-18 — the list says "nobody".)
  # GET /api/blocks?peer=<id> — do I block them? `{blocking: true|false}`
  # (by any id of theirs — the account they use now; `gone: true`, deleted
  # and not back; `was`, their accounts from before — round 17):
  # the app settles a Block/Unblock whose answers were lost (its sheet's
  # "Checking…" — cross-feature review round 11, 2026-11-25). Only your
  # own blocks, as the list.
  def blocks(conn, %{"peer" => peer}) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    # (a plain id only: not a map or a list joined into another id, never
    # past 64 bits — round 12)
    with {:user, %{} = user} <- {:user, conn.assigns.current_user},
         {:peer, {id, ""}} when id > 0 and id < 9_223_372_036_854_775_807 <-
           {:peer, if(is_binary(peer), do: Integer.parse(peer), else: :error)},
         {:ok, answer} <- Hoodride.Blocks.blocking_person(user.id, id) do
      json(conn, answer)
    else
      {:user, _} -> conn |> put_status(401) |> json(%{error: "unauthenticated"})
      {:peer, _} -> conn |> put_status(400) |> json(%{error: "bad_peer"})
      {:error, :failed} -> conn |> put_status(503) |> json(%{error: "busy"})
    end
  end

  def blocks(conn, params) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:user, %{} = user} <- {:user, conn.assigns.current_user},
         {:cursor, {:ok, before}} <- {:cursor, blocks_cursor(params)},
         page = Hoodride.Blocks.page(user.id, before, Hoodride.Limits.blocks_page()),
         {:people, {:ok, people}} <- {:people, Accounts.profiles(page.ids)} do
      json(conn, %{
        # (`was`: their accounts from before — deleted, made again with the
        # same sign-in; you block them: the app's old rows of them lose "You
        # blocked" with an Unblock — round 18)
        blocked:
          for(
            id <- page.ids,
            p = people[id],
            p != nil,
            do: Map.put(person(p), :was, Hoodride.Blocks.old_ids(id))
          ),
        more: cursor_text(page.more)
      })
    else
      {:user, _} -> conn |> put_status(401) |> json(%{error: "unauthenticated"})
      {:cursor, _} -> conn |> put_status(400) |> json(%{error: "bad_cursor"})
      {:people, _} -> conn |> put_status(503) |> json(%{error: "busy"})
    end
  rescue
    e ->
      if Hoodride.Repo.down?(e),
        do: conn |> put_status(503) |> json(%{error: "busy"}),
        else: reraise(e, __STACKTRACE__)
  end

  # no `before`: the first page; one that isn't a cursor: refused
  defp blocks_cursor(%{"before" => text}) do
    case cursor_of(text) do
      {_, _} = c -> {:ok, c}
      nil -> :error
    end
  end

  defp blocks_cursor(_params), do: {:ok, nil}

  defp open_request_state(nil, _people), do: nil

  defp open_request_state(r, people) do
    with %{} = d <- people[r.driver_id],
         do: %{driver: driver_person(d), ts: Hoodride.Requests.wall_ts(r.ts)}
  end

  defp pending_request_state(pending, people, driver_id) do
    for r <- pending, rd = people[r.rider_id], rd != nil do
      # req: which request — a Decline names it (Requests.decline/3)
      # after: the newest message id between them when it was made — the
      # driver's note goes right after it (review, 2026-11-24)
      # answered: the driver has written to them since (any phone of his)
      %{
        rider: person(rd),
        ts: Hoodride.Requests.wall_ts(r.ts),
        req: Hoodride.Requests.req_of(r.ts),
        spot: r.spot,
        # the typed addresses, areas, a rough length, the note, the amount —
        # never an exact point (nil: none sent)
        details: r.details,
        after_id: r.after_id,
        answered: Hoodride.Chat.sent_after?(driver_id, r.rider_id, r.after_id)
      }
    end
  end

  # GET /api/socket_token — signed token for websocket auth (session required)
  def socket_token(conn, _params) do
    # an app kept open for days reconnects through here, not /api/state:
    # it stays signed in too (the pass then names the new sign-in)
    conn = Auth.keep_signed_in(conn)

    case conn.assigns.current_user do
      nil ->
        conn |> put_status(401) |> json(%{error: "unauthenticated"})

      # the Terms of Use first (Hoodride.Terms): no map, rides or chats
      # before. (Read from the session: no database read here.)
      user ->
        if Hoodride.Terms.agreed?(user) do
          # approvals "Everyone": not approved, no connection
          # (approved_to_connect/2 — Hoodride.Approvals)
          case approved_to_connect(conn, user) do
            # the build too: a tab whose socket can't connect (it fetches a
            # fresh token after a failed connect) still learns a new version
            {:ok, conn} ->
              json(conn, %{token: Auth.socket_token(user), build: HoodrideWeb.Build.current()})

            {kind, conn} when kind in [:ride, :admin] ->
              json(conn, %{
                token: Auth.socket_token(user, kind),
                build: HoodrideWeb.Build.current()
              })

            {:no, conn} ->
              conn
              |> put_session(:approval_pending, true)
              |> put_status(403)
              |> json(%{error: "approval"})

            :unavailable ->
              conn
              |> put_resp_header("retry-after", HoodrideWeb.CurrentUser.retry_after())
              |> put_status(503)
              |> json(%{error: "busy"})
          end
        else
          conn |> put_status(403) |> json(%{error: "terms"})
        end
    end
  end

  # POST /api/terms/accept — the one-time "I agree" (clickwrap):
  # when and which version saved on the account (the proof), and in this
  # session (the token check above). If the database can't: 503, nothing
  # saved, the app says "try again".
  def accept_terms(conn, _params) do
    with %{} = u <- conn.assigns.current_user,
         :ok <- Accounts.agree_to_terms(u.id) do
      conn |> put_session(:terms_version, Hoodride.Terms.version()) |> json(%{ok: true})
    else
      nil -> conn |> put_status(401) |> json(%{error: "unauthenticated"})
      {:error, :unavailable} -> conn |> put_status(503) |> json(%{error: "failed"})
    end
  end

  # POST /api/logout — signs the account out EVERYWHERE: every older session
  # and socket token is refused from now on (HoodrideWeb.Auth), the account
  # goes off the map at once (car and ✋ — not left up for the sweeper's
  # ~5 min grace), and every open socket of the account is closed now (not
  # just this tab's). 409 during a ride or while your own request waits,
  # the same rule as deleting the account: the app's button is only the
  # first guard (another tab, an old app, a tap racing an accept).
  def logout(conn, _params) do
    user = conn.assigns.current_user

    case user && logout_refusal(user.id) do
      nil -> do_logout(conn, user)
      reason -> conn |> put_status(409) |> json(%{error: reason})
    end
  end

  defp logout_refusal(user_id) do
    cond do
      Hoodride.Rides.ride_id_of_user(user_id) != nil -> :in_ride
      Hoodride.Requests.open_request_of(user_id) != nil -> :request_waiting
      true -> nil
    end
  end

  defp do_logout(conn, user) do
    case user && Accounts.mark_logged_out(user.id) do
      # the database couldn't: NOTHING changed (still signed in everywhere,
      # still on the map), and the app says "couldn't sign out — try again"
      {:error, :failed} ->
        conn |> put_status(503) |> json(%{error: "failed"})

      result ->
        if result == :ok do
          signed_out_everywhere(user.id)
        end

        conn |> configure_session(drop: true) |> json(%{ok: true})
    end
  end

  # signed out — THEN a ride or request that slipped past the check
  # meanwhile is ended/withdrawn (A1: the partner never waits on someone
  # signed out; the other side looks too)
  defp signed_out_everywhere(user_id) do
    Hoodride.Rides.after_sign_out(user_id)
    # off the map; going offline also declines every incoming request, each
    # rider told (as AccountDeletion does). A live connection can't put
    # anything back meanwhile: its sign-in is already gone, and every action
    # checks it (HoodrideWeb.UserChannel)
    Hoodride.Geo.driver_offline(user_id)
    Hoodride.Geo.hand_down(user_id)
    HoodrideWeb.UserSocket.cut_off(user_id)
  end

  # POST /api/account/delete — {confirm: "DELETE"}: the word the person
  # typed (any case; owner, 2026-11-04), not just `true` — an old or broken
  # copy of the app can't skip typing it. Deletes the account and all it
  # left behind (Hoodride.AccountDeletion), then ends this session. 409
  # during a ride or while your own request waits (end/cancel it first).
  def delete_account(conn, _params) do
    cond do
      conn.assigns.current_user == nil ->
        conn |> put_status(401) |> json(%{error: "unauthenticated"})

      # JSON only, and the word only from it — never the address
      # (`?confirm=DELETE` used to count, whatever the body)
      not HoodrideWeb.JsonBody.json?(conn) ->
        HoodrideWeb.JsonBody.refuse(conn)

      not typed_delete?(HoodrideWeb.JsonBody.object(conn)["confirm"]) ->
        conn |> put_status(400) |> json(%{error: "confirm"})

      true ->
        case Hoodride.AccountDeletion.delete(conn.assigns.current_user.id) do
          :ok ->
            conn |> configure_session(drop: true) |> json(%{ok: true})

          # the database couldn't sign them out: NOTHING changed — try again
          {:error, :failed} ->
            conn |> put_status(503) |> json(%{error: "failed"})

          # signed out (and off the map), then the database couldn't erase:
          # the account intact — this session ends with the sign-out; the
          # app says to sign in again to retry (twentieth review, 2026-11-19)
          {:error, :failed_signed_out} ->
            conn
            |> configure_session(drop: true)
            |> put_status(503)
            |> json(%{error: "failed_signed_out"})

          {:error, reason} ->
            conn |> put_status(409) |> json(%{error: Atom.to_string(reason)})
        end
    end
  end

  # DELETE, or the word in any language the app knows (the screen asks for
  # the reader's: "ELIMINAR") — whatever language the page was in
  defp typed_delete?(word) when is_binary(word),
    do: Hoodride.I18n.typed_word(word) in Hoodride.I18n.delete_words()

  defp typed_delete?(_), do: false

  defp client_id("google"), do: key(:google_client_id, "GOOGLE_CLIENT_ID")
  defp client_id("facebook"), do: key(:facebook_app_id, "FACEBOOK_APP_ID")
  defp client_secret("google"), do: key(:google_client_secret, "GOOGLE_CLIENT_SECRET")
  defp client_secret("facebook"), do: key(:facebook_app_secret, "FACEBOOK_APP_SECRET")

  # a blank value is no key: /etc/hoodride/env keeps `FACEBOOK_APP_ID=` until
  # the keys come, and "" counted as set — a live button to a broken sign-in
  # (deploy day, 2026-10-28)
  defp key(config, env) do
    Enum.find_value([Application.get_env(:hoodride, config), System.get_env(env)], fn
      v when is_binary(v) -> if String.trim(v) != "", do: v
      _ -> nil
    end)
  end

  # extra Req options (tests stub each provider with Req.Test)
  # (never the HTTP client's own retries: on a provider's "slow down" it
  # waited exactly the provider's time, every sign-in at that moment asking
  # again together, and our own throttling — SignInFailures — not told until
  # they ran out: review, 2026-11-20)
  defp req_options("google"),
    do: [retry: false] ++ Application.get_env(:hoodride, :google_req, [])

  defp req_options("facebook"),
    do: [retry: false] ++ Application.get_env(:hoodride, :facebook_req, [])

  # prod: the configured public URL (behind an HTTPS proxy the request says
  # http://…:4000); dev/test: the request's own host, so phone-on-LAN works
  defp redirect_uri(conn, p) do
    if Application.get_env(:hoodride, :oauth_redirect_from_request, false),
      do: "#{conn.scheme}://#{conn.host}:#{conn.port}/auth/#{p}/callback",
      else: HoodrideWeb.Endpoint.url() <> "/auth/#{p}/callback"
  end

  # a "busy" (503) for the approval and ban reads (admin batch 2): when to
  # try again, 2 or 3 s — as every "busy", never everyone on one beat
  # (owner, 2026-11-20; round 43)
  defp busy(conn) do
    conn
    |> put_resp_header("retry-after", HoodrideWeb.CurrentUser.retry_after())
    |> put_status(503)
  end
end
