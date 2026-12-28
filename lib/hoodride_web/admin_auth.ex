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
  and when it was last used live in memory here (`:admin_sessions`) — the
  pattern of Phoenix's own sign-in tokens (phx.gen.auth). So "Sign out of
  admin" deletes it, and a copy of the cookie taken before opens nothing
  after (OWASP: logout must invalidate the session on the server; a cookie
  session alone can't be). A restart of the app ends every admin session
  (Google again) — fine for the one or two people it is.

  How long it lasts — OWASP's Session Management Cheat Sheet ("All
  sessions should implement an idle … timeout" and "an absolute timeout";
  idle 15-30 minutes for low-risk apps, absolute 4-8 hours for a working
  day): 15 minutes without an admin page, 8 hours at most; then Google
  again (Hoodride.Limits). The admin changes settings and reads the
  server's state — no money, no one's account details — so the low-risk
  range.

  Every admin request checks it all again — the account still signed in,
  still the admin, the session still open and fresh — and LiveDashboard's
  live connection at its start (`on_mount/4`: its socket can be reached
  without the page — the official README: "put authentication in front of
  it") and every minute after: an open dashboard closes once the session
  is signed out elsewhere, idle or over.
  """

  import Plug.Conn
  import Phoenix.Controller, only: [redirect: 2]

  alias Hoodride.{Accounts, Admin}

  @table :admin_sessions
  @doc false
  # (the dashboard's re-check: Limits.admin_check_ms; tests shorten it)
  def check_ms,
    do: Application.get_env(:hoodride, :admin_check_ms, Hoodride.Limits.admin_check_ms())

  @doc "Idle limit, seconds (Hoodride.Limits)."
  def idle_s, do: div(Hoodride.Limits.admin_idle_ms(), 1000)
  @doc "Absolute limit, seconds (Hoodride.Limits)."
  def max_s, do: div(Hoodride.Limits.admin_max_ms(), 1000)

  @doc "The admin sessions' table (Application.start)."
  def init_table do
    Hoodride.ETS.new(@table, [:named_table, :public, :set, read_concurrency: true])
    :ok
  end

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
    conn = conn |> delete_session(:admin_claim) |> sign_out()

    cond do
      admin? ->
        now = System.os_time(:second)
        {put_session(conn, :admin_token, new_session(identity, now, now)), :ok}

      claimed == :invalid ->
        {conn, "link"}

      true ->
        {conn, "not_admin"}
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
    :ets.insert(@table, {hash(token), identity, at, seen})
    token
  end

  @doc "Ends the admin session (the app sign-in stays)."
  def sign_out(conn) do
    case get_session(conn, :admin_token) do
      token when is_binary(token) -> :ets.delete(@table, hash(token))
      _ -> :ok
    end

    delete_session(conn, :admin_token)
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

  # its row: {hash, identity, at, seen} or nil
  defp lookup(session) do
    with token when is_binary(token) <- get(session, "admin_token"),
         [row] <- :ets.lookup(@table, hash(token)) do
      row
    else
      _ -> nil
    end
  end

  defp touch(session, now) do
    case lookup(session) do
      {h, _identity, _at, _seen} -> :ets.update_element(@table, h, {4, now})
      nil -> false
    end
  end

  defp sweep(now) do
    :ets.select_delete(@table, [{{:_, :_, :"$1", :_}, [{:<, :"$1", now - max_s()}], [true]}])
  end

  defp hash(token), do: :crypto.hash(:sha256, token)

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
        conn
        |> sign_out()
        |> remember_page(opts, now)
        |> redirect(to: "/admin")
        |> halt()
    end
  end

  # (round P3 — phx.gen.auth's maybe_store_return_to) a panel page asked
  # for by its address (a GET — never a page's own background asks, which
  # don't touch: :admin_watch) gone back to after signing in again — the
  # Updates page, signed out by the update's own restart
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
