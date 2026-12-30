defmodule HoodrideWeb.AdminAuth do
  @moduledoc """
  The admin's sign-in (owner, 2026-12-10; Hoodride.Admin for who it is).

  Someone signed into the app opens /admin and confirms with a fresh
  Google round trip (`/auth/google?admin=1` — AuthController's refresh
  path: Google must come back as the SAME account). Then, if their
  account's permanent id is an admin's (or they brought a one-time admin
  link), an ADMIN SESSION opens.

  **Kept on the server** (review round 1, 2026-12-10): the cookie holds
  only a random token; its SHA-256, whose account it is, when it opened
  and when it was last used are kept in the database (`admin_sessions`,
  owner 2026-12-29 — the pattern of Phoenix's own sign-in tokens,
  phx.gen.auth: an update's restart no longer signs the admins out),
  read there on every request as phx.gen.auth reads its tokens — no copy
  in memory (test-gap review, 2026-12-29: a cache let a sign-out racing
  another request put the session back, and judged idle by a stale
  minute). So "Sign out of admin" deletes it, and a copy of the cookie
  taken before opens nothing after (OWASP: logout must invalidate the
  session on the server; a cookie session alone can't be). When it was
  last used: written at each admin page (never by a page's own background
  asks).

  How long it lasts: an hour without an admin page, 8 hours at most; then
  Google again (Hoodride.Limits). The hour (owner, 2026-12-30: from 15
  minutes) is NIST SP 800-63B-4's (AAL2: at most an hour unused) and Google's
  own Admin console's session; Google signs a browser it knows back in
  without asking anything, so a shorter time only got in the way — what it
  bounds is a stolen copy of the cookie. The 8 hours: OWASP's Session
  Management Cheat Sheet ("All sessions should implement an idle … timeout"
  and "an absolute timeout", 4-8 hours for a working day; its idle examples
  for low-risk apps, 15-30 minutes, are "examples, not limits").

  Every admin request checks it all again — the account still signed in,
  still the admin, the session still open and fresh — and LiveDashboard's
  live connection at its start (`on_mount/4`: its socket can be reached
  without the page — the official README: "put authentication in front of
  it") and every minute after: an open dashboard closes once the session
  is signed out elsewhere, idle or over.
  """

  import Plug.Conn
  import Phoenix.Controller, only: [redirect: 2]

  import Ecto.Query, only: [from: 2]
  alias Hoodride.{Accounts, Admin, Repo}

  @doc false
  # (the dashboard's re-check: Limits.admin_check_ms; tests shorten it)
  def check_ms,
    do: Application.get_env(:hoodride, :admin_check_ms, Hoodride.Limits.admin_check_ms())

  @doc "Idle limit, seconds (Hoodride.Limits)."
  def idle_s, do: div(Hoodride.Limits.admin_idle_ms(), 1000)
  @doc "Absolute limit, seconds (Hoodride.Limits)."
  def max_s, do: div(Hoodride.Limits.admin_max_ms(), 1000)

  @doc """
  After a confirmed sign-in from /admin (AuthController): the admin step
  (`open/2`), then where to go.
  """
  def after_sign_in(conn, user) do
    # (only as recent as a confirmation's time — one abandoned at Google
    # said "Confirmed — tap Remove again." at a sign-in hours later: round 22)
    back =
      if recent_return?(get_session(conn, :admin_return_at)),
        do: return_to(get_session(conn, :admin_return)),
        else: "/admin"

    conn = conn |> delete_session(:admin_return) |> delete_session(:admin_return_at)

    case open_or_busy(conn, user) do
      {conn, :ok} -> redirect(conn, to: back)
      {conn, why} -> redirect(conn, to: "/admin?signin=" <> why)
    end
  end

  # (the database refusing the admin step — a claim's write, "admin?":
  # "busy" on /admin, never a crash page; signed in to the app all the
  # same, as the Google round trip was — round 43)
  defp open_or_busy(conn, user) do
    open(conn, user)
  rescue
    e -> if Hoodride.Repo.down?(e), do: {conn, "busy"}, else: reraise(e, __STACKTRACE__)
  end

  @doc """
  Where to go after confirming with Google: the panel page that asked
  (`:admin_return` — Phoenix's `return_to`), only one of the panel's own
  pages ("/admin/…", no "..", no other site); anything else: /admin.
  """
  def return_to("/admin/" <> rest = path) do
    if Regex.match?(~r{\A[a-z]+(\?[a-z]+=[a-z0-9]+)?\z}, rest), do: path, else: "/admin"
  end

  def return_to(_), do: "/admin"

  defp recent_return?(at) when is_integer(at),
    do: System.os_time(:second) - at <= div(Hoodride.Limits.admin_sudo_ms(), 1000)

  defp recent_return?(_), do: false

  @doc """
  Phoenix's "sudo mode" (phx.gen.auth: `require_sudo_mode`, 10 minutes):
  sensitive actions (removing an admin) need this admin session's Google
  confirmation to be that recent (Hoodride.Limits admin_sudo_ms).
  """
  def sudo?(conn, now \\ System.os_time(:second)) do
    case lookup(get_session(conn)) do
      {_hash, _identity, at, _seen} -> now - at < div(Hoodride.Limits.admin_sudo_ms(), 1000)
      nil -> false
    end
  end

  @doc "The admin identity of this open admin session (the plug has checked it), or nil."
  def admin_identity(conn) do
    case lookup(get_session(conn)) do
      {_hash, identity, _at, _seen} -> identity
      nil -> nil
    end
  end

  @doc """
  The admin step of a confirmed sign-in: the admin link brought earlier
  (`:admin_claim` in the session) used, then an admin session opened if
  this account is an admin. → `{conn, :ok | "link" | "not_admin"}` (also
  the journeys' dev sign-in, AuthController.dev_login).
  """
  def open(conn, user) do
    identity = Admin.identity(user.provider, user.provider_id)
    code = get_session(conn, :admin_claim)

    # the database first — a claim, "admin?" — and only then the old admin
    # time ended: refused (busy, open_or_busy/2), it's kept, as everywhere
    # the database is busy (round 45: it was ended before asking)
    claimed =
      if is_binary(code) and identity, do: Admin.claim(code, identity), else: :none

    admin? = !!identity and Admin.admin?(identity)
    # (a new server's admin is in: its setup is over — Hoodride.Setup; never
    # for a link that didn't work: that locked the setup page for good)
    if admin?, do: Hoodride.Setup.finish()
    conn = delete_session(conn, :admin_claim)

    cond do
      # (test-gap review, 2026-12-29 — OWASP: a new session at sign-in, the
      # old invalidated) the new one written FIRST: refused (busy), the old
      # one kept; then the old one ended
      admin? ->
        now = System.os_time(:second)
        token = new_session(identity, now, now)
        {conn |> sign_out() |> put_session(:admin_token, token), :ok}

      claimed == :invalid ->
        {sign_out(conn), "link"}

      true ->
        {sign_out(conn), "not_admin"}
    end
  end

  @doc """
  A new admin session for `identity`, opened at `at`, last used at `seen`
  (seconds) → the token for the cookie. Old sessions past the 8 hours are
  swept now.
  """
  def new_session(identity, at, seen) do
    sweep(System.os_time(:second))
    token = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    h = hash(token)

    # (refused: nothing opened — open_or_busy/2 says busy)
    Repo.insert_all("admin_sessions", [
      %{token_hash: hex(h), identity: identity, opened_at: at, seen_at: seen}
    ])

    token
  end

  @doc """
  Ends the admin session (the app sign-in stays): its row deleted. The
  database refusing raises (the caller says busy) — never a sign-out said
  that didn't happen.
  """
  def sign_out(conn) do
    delete_row(conn)
    delete_session(conn, :admin_token)
  end

  defp delete_row(conn) do
    case get_session(conn, :admin_token) do
      token when is_binary(token) ->
        Repo.delete_all(from(s in "admin_sessions", where: s.token_hash == ^hex(hash(token))))

      _ ->
        :ok
    end
  end

  @doc """
  An admin session already closed (idle, over, not this account's, no
  longer an admin) let go: its row deleted — the database refusing, left:
  `status/3` checks it all each time (it opens only for its own account,
  still an admin, within its time) and the sweep takes it. The cookie is left as it is — its token opens nothing: a page
  that goes to /admin by itself (LiveDashboard's minute check), sent before
  a new Google confirmation and answered after it, put the old cookie back
  over the new one (reviews of 2026.12.7; adminsigninrace.mjs).
  """
  def let_go(conn) do
    delete_row(conn)
    conn
  rescue
    e -> if Hoodride.Repo.down?(e), do: conn, else: reraise(e, __STACKTRACE__)
  end

  @doc """
  Is this session's admin session open — for this signed-in user, now?
  On the session map (string or atom keys) and the user.
  """
  def fresh?(session, user, now \\ System.os_time(:second)),
    do: status(session, user, now) == :open

  @doc """
  The admin time's state: `:open`, `:closed` — or `:busy`: the database
  couldn't answer the check (SQLite busy, the pool refusing), which says
  nothing about the admin time: kept, never signed out for it (round 41 —
  the Today card's numbers ask every minute; one busy moment cost a Google
  sign-in). A user that isn't one: `:closed`.
  """
  def status(session, user, now \\ System.os_time(:second))

  # (their sign-ins not in memory and the database couldn't answer —
  # Auth.session_user: busy too, never closed for it: round 42)
  def status(_session, :unavailable, _now), do: :busy

  def status(session, user, now) when is_map(user) do
    case lookup(session) do
      {_hash, identity, at, seen} ->
        if now - at < max_s() and now - seen < idle_s() and now >= at do
          case user_identity(user) do
            :busy -> :busy
            ^identity -> if Admin.admin?(identity), do: :open, else: :closed
            _ -> :closed
          end
        else
          :closed
        end

      nil ->
        :closed
    end
  rescue
    e -> if Hoodride.Repo.down?(e), do: :busy, else: reraise(e, __STACKTRACE__)
  end

  def status(_session, _user, _now), do: :closed

  defp user_identity(%{id: id}) when is_integer(id) do
    case Accounts.profile(id) do
      %Accounts.User{provider: p, provider_id: sub} -> Admin.identity(p, sub)
      {:error, :unavailable} -> :busy
      _ -> nil
    end
  end

  defp user_identity(_), do: nil

  # its row: {hash, identity, at, seen} or nil — the database's, read on
  # every request (phx.gen.auth). The database refusing raises (status/3:
  # busy)
  defp lookup(session) do
    with token when is_binary(token) <- get(session, "admin_token") do
      h = hash(token)

      case Repo.one(
             from(s in "admin_sessions",
               where: s.token_hash == ^hex(h),
               select: {s.identity, s.opened_at, s.seen_at}
             )
           ) do
        {identity, at, seen} -> {h, identity, at, seen}
        nil -> nil
      end
    else
      _ -> nil
    end
  end

  @doc """
  The admin session used at `now` (an admin page — never a page's own
  background asks): written. The database refusing: the page shown all the
  same, the idle clock as it was.
  """
  def touch(session, now) do
    case lookup(session) do
      {h, _identity, _at, _seen} ->
        Repo.update_all(from(s in "admin_sessions", where: s.token_hash == ^hex(h)),
          set: [seen_at: now]
        )

        true

      nil ->
        false
    end
  rescue
    e -> if Hoodride.Repo.down?(e), do: false, else: reraise(e, __STACKTRACE__)
  end

  # ended ones (past their 8 hours, or idle past their limit) deleted
  defp sweep(now), do: Admin.prune_sessions(now)

  defp hash(token), do: :crypto.hash(:sha256, token)
  defp hex(h), do: Base.encode16(h, case: :lower)

  # ===== The plug (admin pages) =====

  @doc false
  def init(opts), do: opts

  @doc """
  Admin pages only for an open admin session; it's touched (the idle clock
  starts again) — unless `touch: false`: a page refreshing itself (the
  Today card's numbers) is being watched, not used (as LiveDashboard's
  check; round 37 — polling kept an unattended panel open for 8 hours).
  Anyone else: to /admin, which says what to do.
  """
  def call(conn, opts) do
    user = conn.assigns[:current_user]
    session = get_session(conn)
    now = System.os_time(:second)

    case status(session, user, now) do
      :open ->
        if Keyword.get(opts, :touch, true), do: touch(session, now)
        conn

      # (busy: said so, try again — the admin time kept, not touched)
      :busy ->
        busy(conn)

      :closed ->
        # (reviews of 2026.12.6/7 — GitLab #607459: a request that only
        # reads never sends the session's cookie) a page's own background
        # ask, sent before a new Google confirmation and answered after it,
        # put the old cookie back over the new one: signed out. It gets a
        # plain 401, as Google's IAP answers a script's ask — never a
        # redirect: the browser follows it by itself, to /admin, which
        # writes the session. Only a page the admin asked for does: a
        # script's ask of any page (the search as you type, Show more, a
        # save in place) gets the 401 too, and admin.js then has the
        # browser go to the page itself
        if Keyword.get(opts, :touch, true) and not script_ask?(conn),
          do: conn |> let_go() |> remember_page(opts, now) |> redirect(to: "/admin") |> halt(),
          else: conn |> put_resp_content_type("text/plain") |> send_resp(401, "") |> halt()
    end
  end

  # a script's fetch, never the browser going to a page (W3C Fetch
  # Metadata: the browser says so itself — `document` for a page, `empty`
  # for what a script asks). Not said (a browser from before 2023): as a page
  defp script_ask?(conn), do: get_req_header(conn, "sec-fetch-dest") == ["empty"]

  # (round P3 — phx.gen.auth's maybe_store_return_to) a panel page asked
  # for by its address (a GET — never a page's own background asks, which
  # don't touch: :admin_watch) gone back to after signing in again — the
  # Updates page, signed out during a long update (idle or over its time)
  defp remember_page(conn, opts, now) do
    path = conn.request_path

    # (round P4) a page of the menu only — never the error log's download
    # (a file, not a page: the browser stays where it was) or another GET
    if conn.method == "GET" and Keyword.get(opts, :touch, true) and
         path in HoodrideWeb.AdminPage.menu_pages(),
       do: conn |> put_session(:admin_return, path) |> put_session(:admin_return_at, now),
       else: conn
  end

  @doc "The busy answer (503, try again) for an admin page (`status/3` `:busy`)."
  def busy(conn),
    do:
      HoodrideWeb.AdminPage.busy_page(
        conn,
        fn lang -> Hoodride.I18n.t(lang, "Sign-in is busy right now — try again in a moment.") end
      )

  @doc "Touch the session for a page shown to its admin (AdminController.index)."
  def touch(conn), do: touch(get_session(conn), System.os_time(:second))

  # ===== LiveDashboard's live connection =====

  @doc """
  LiveDashboard's `on_mount`: its live connection only for an open admin
  session — and checked again every minute (signed out elsewhere, idle,
  over: closed). The page being watched isn't "using" it: the idle clock
  only restarts with an admin page.
  """
  def on_mount(:default, _params, session, socket) do
    user = HoodrideWeb.Auth.session_user(session)

    if is_map(user) and fresh?(session, user) do
      if Phoenix.LiveView.connected?(socket),
        do: Process.send_after(self(), :admin_check, check_ms())

      {:cont,
       Phoenix.LiveView.attach_hook(socket, :admin_check, :handle_info, fn
         :admin_check, s ->
           # (busy: checked again — never closed for it: round 41)
           if status(session, HoodrideWeb.Auth.session_user(session)) in [:open, :busy] do
             Process.send_after(self(), :admin_check, check_ms())
             {:halt, s}
           else
             {:halt, Phoenix.LiveView.redirect(s, to: "/admin")}
           end

         _msg, s ->
           {:cont, s}
       end)}
    else
      {:halt, Phoenix.LiveView.redirect(socket, to: "/admin")}
    end
  end

  defp get(session, key) when is_map(session),
    do: Map.get(session, key) || Map.get(session, String.to_existing_atom(key))

  defp get(_, _), do: nil
end
