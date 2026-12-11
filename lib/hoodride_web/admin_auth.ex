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
  # the live dashboard's re-check (a minute; a test sets it short)
  defp check_ms, do: Application.get_env(:hoodride, :admin_check_ms, 60_000)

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
  The admin identity of a signed-in user (`%{id: …}`), or nil — read from
  the database: the account's sign-in and its permanent id.
  """
  def identity_of(%{id: id}) when is_integer(id) do
    case Accounts.profile(id) do
      %Accounts.User{provider: p, provider_id: sub} -> Admin.identity(p, sub)
      _ -> nil
    end
  end

  def identity_of(_), do: nil

  @doc """
  After a confirmed sign-in from /admin (AuthController): the admin step
  (`open/2`), then where to go.
  """
  def after_sign_in(conn, user) do
    case open(conn, user) do
      {conn, :ok} -> redirect(conn, to: "/admin")
      {conn, why} -> redirect(conn, to: "/admin?signin=" <> why)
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
    conn = conn |> delete_session(:admin_claim) |> sign_out()

    claimed =
      if is_binary(code) and identity, do: Admin.claim(code, identity), else: :none

    cond do
      identity && Admin.admin?(identity) ->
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
  def fresh?(session, user, now \\ System.os_time(:second)) do
    case lookup(session) do
      {_hash, identity, at, seen} ->
        now - at < max_s() and now - seen < idle_s() and now >= at and
          identity_of(user) == identity and Admin.admin?(identity)

      nil ->
        false
    end
  end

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
  starts again). Anyone else: to /admin, which says what to do.
  """
  def call(conn, _opts) do
    user = conn.assigns[:current_user]
    session = get_session(conn)

    if is_map(user) and fresh?(session, user) do
      touch(session, System.os_time(:second))
      conn
    else
      conn |> sign_out() |> redirect(to: "/admin") |> halt()
    end
  end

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
      if Phoenix.LiveView.connected?(socket), do: Process.send_after(self(), :admin_check, check_ms())

      {:cont,
       Phoenix.LiveView.attach_hook(socket, :admin_check, :handle_info, fn
         :admin_check, s ->
           if fresh?(session, HoodrideWeb.Auth.session_user(session)) do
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
