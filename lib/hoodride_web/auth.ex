defmodule HoodrideWeb.Auth do
  @moduledoc """
  Who is signed in — decided on the SERVER, the same way for every path
  (HTTP, a socket token in the header or the URL, a socket session).

  Phoenix's own sign-in design (phx.gen.auth session tokens, 2026-11-08;
  Hoodride.SessionTokens): the session cookie holds a random token, valid
  while its row exists — 30 days, replaced weekly while the app is in use,
  a year at most from the real sign-in. Signing out deletes the account's
  tokens on every device. OWASP's session management guidance: timeouts and
  logout "must be enforced server-side".

  The session also carries the name, photo, provider and Terms version, so
  no request reads the database (they change only at sign-in, which always
  makes a new session).

  Socket tokens (Phoenix.Token, a day) name the session token they were
  made from (its SHA-256 — the cookie's own value never reaches page
  scripts) and are refused once it is gone.

  Cookies from before this design (a sign-in time, no token) are simply no
  longer a sign-in: everyone signed in once more at the switch (owner).
  """

  alias Hoodride.SessionTokens

  @token_salt "user socket"
  @token_max_s div(Hoodride.Limits.socket_pass_ms(), 1000)

  @doc """
  The signed-in user for a session map (string or atom keys) —
  `%{id, name, photo, provider, terms_version, token}` — nil, or
  `:unavailable` (their sign-ins not in memory and the database couldn't
  answer: "try again", never "signed out"). `token` is the session token's
  info (Hoodride.SessionTokens.lookup/1). A database read only for someone
  not in memory (their first request since they were last around).
  """
  def session_user(session) when is_map(session) do
    with id when is_integer(id) <- get(session, "user_id"),
         {:ok, token} <- SessionTokens.lookup_as(get(session, "user_token"), id),
         name when is_binary(name) <- get(session, "name") do
      # a renewal's new token used: its reply arrived (SessionTokens.rotate/1)
      SessionTokens.used(token.hash)

      %{
        id: id,
        name: name,
        photo: get(session, "photo"),
        provider: get(session, "provider"),
        terms_version: get(session, "terms_version"),
        token: token
      }
    else
      :unavailable -> :unavailable
      _ -> nil
    end
  end

  def session_user(_), do: nil

  defp get(session, key),
    do: Map.get(session, key) || Map.get(session, String.to_existing_atom(key))

  @doc """
  Sign `user` in on `conn`: a new token (the browser's previous one of the
  same account deleted — Hoodride.SessionTokens.create/2), a fresh session
  (OWASP: renew on sign-in) with the name, photo, provider and Terms version
  every request needs. `{:ok, conn}`, or `:error` when the database couldn't.
  """
  def sign_in(conn, user) do
    with {:ok, raw} <- SessionTokens.create(user.id, Plug.Conn.get_session(conn, :user_token)),
         # banned (Hoodride.Moderation — admin batch 2): this session reaches
         # only its banned screen (HoodrideWeb.BannedGate); read from the
         # account AFTER its token is made: a ban landing between the
         # sign-in's first read and the token (its sign-out found no token
         # yet) is seen here — a ban after this deletes the token (review
         # round 1). The database couldn't say: not signed in (round 2)
         {:ok, banned?} <- banned_now?(user) do
      {:ok,
       conn
       |> Plug.Conn.configure_session(renew: true)
       |> Plug.Conn.put_session(:user_id, user.id)
       |> Plug.Conn.put_session(:user_token, raw)
       |> Plug.Conn.put_session(:name, user.name)
       |> Plug.Conn.put_session(:photo, user.photo)
       |> Plug.Conn.put_session(:provider, user.provider)
       # the Terms version this account agreed to (Hoodride.Terms): the
       # token check reads it here, not from the database
       |> Plug.Conn.put_session(:terms_version, Map.get(user, :terms_version))
       |> banned_mark(banned?)
       # approvals (Hoodride.Approvals): a note from another account signed
       # in on this browser before never carries over — checked again for
       # this one (review round 2)
       |> Plug.Conn.delete_session(:approval_ok)
       |> Plug.Conn.delete_session(:approval_pending)
       |> Plug.Conn.delete_session(:signed_in_at)}
    else
      _ -> :error
    end
  end

  defp banned_now?(user) do
    case Hoodride.Accounts.get_user(user.id) do
      nil -> {:ok, Hoodride.Moderation.banned?(user)}
      now -> {:ok, Hoodride.Moderation.banned?(now)}
    end
  rescue
    e -> if Hoodride.Repo.down?(e), do: :error, else: reraise(e, __STACKTRACE__)
  end

  defp banned_mark(conn, true), do: Plug.Conn.put_session(conn, :banned, true)
  defp banned_mark(conn, false), do: Plug.Conn.delete_session(conn, :banned)

  @doc """
  The app is in use: a week-old token is replaced (Hoodride.SessionTokens.
  rotate/1) and the new one put in the cookie, which also renews the
  cookie's 30 days. If that can't be done now the old token simply stays in
  use. Returns the conn with `current_user` updated.
  """
  def keep_signed_in(%Plug.Conn{assigns: %{current_user: %{token: token} = user}} = conn) do
    with true <- SessionTokens.due?(token),
         {:ok, raw} <- SessionTokens.rotate(Plug.Conn.get_session(conn, :user_token)),
         {:ok, new} <- SessionTokens.lookup(raw) do
      conn
      |> Plug.Conn.put_session(:user_token, raw)
      |> Plug.Conn.assign(:current_user, %{user | token: new})
    else
      _ -> conn
    end
  end

  def keep_signed_in(conn), do: conn

  @doc """
  A socket token for a signed-in `user` (as `session_user/1` returns it):
  the account, the session token it comes from (its SHA-256), and the name
  and photo the socket needs, so a connect reads no database (signed, not
  encrypted: only what the holder already knows about themselves).
  """
  def socket_token(user, kind \\ :approved)

  def socket_token(%{id: id, name: name, photo: photo, token: %{hash: hash}}, kind),
    do:
      Phoenix.Token.sign(HoodrideWeb.Endpoint, @token_salt, %{
        u: id,
        t: hash,
        iat: System.system_time(:millisecond),
        n: name,
        p: photo,
        # the approvals check's generation it was given under
        # (Hoodride.Approvals.epoch/0), and `r`: given only for a ride in
        # progress (not approved, approvals "Everyone") — see token_user/1
        a: Hoodride.Approvals.epoch(),
        r: kind == :ride,
        # (an admin as an admin: checked again at connect — round 3)
        ad: kind == :admin
      })

  @doc """
  The user a socket token belongs to (`%{id, name, photo, token_hash}`), or
  nil: forged, older than a day, or its session token gone (signed out,
  account deleted, expired). Tokens from before (no session token named)
  are refused — the app fetches a new one, and a browser no longer signed in
  goes to the sign-in screen. `:stale`: approvals "Everyone" on and the
  pass given before the last change of the approvals check, or a ride's
  pass (not approved) after the ride — the app
  fetches a new one, where approval is checked (review round 1: someone
  not approved, told to reconnect when Everyone was turned on, came back
  on the day-long pass they held).
  """
  def token_user(token) when is_binary(token) do
    case Phoenix.Token.verify(HoodrideWeb.Endpoint, @token_salt, token, max_age: @token_max_s) do
      {:ok, %{u: id, t: hash, n: _, p: _} = pass} when is_integer(id) and is_binary(hash) ->
        if stale_pass?(pass), do: :stale, else: pass_user(pass)

      _ ->
        nil
    end
  end

  def token_user(_), do: nil

  defp stale_pass?(pass),
    do:
      Hoodride.Approvals.mode() == "everyone" and
        (Map.get(pass, :a) != Hoodride.Approvals.epoch() or
           (Map.get(pass, :r) == true and Hoodride.Rides.ride_id_of_user(pass.u) == nil) or
           (Map.get(pass, :ad) == true and not still_admin?(pass.u)))

  # (the database not answering: not now — the pass refused, never a
  # crash: round 4)
  defp still_admin?(user_id) do
    case Hoodride.Accounts.get_user(user_id) do
      %{provider: p, provider_id: id} -> Hoodride.Admin.admin?("#{p}:#{id}")
      _ -> false
    end
  rescue
    e -> if Hoodride.Repo.down?(e), do: false, else: reraise(e, __STACKTRACE__)
  end

  defp pass_user(%{u: id, t: hash, n: name, p: photo}) do
    # a connect naming a renewal's new token: its reply arrived — an app
    # kept open on its socket makes no other request (review, 2026-11-12)
    case SessionTokens.lookup_hash_as(hash, id) do
      {:ok, _} ->
        SessionTokens.used(hash)
        %{id: id, name: name, photo: photo, token_hash: hash}

      # (the database couldn't say: refused for now — the app tries
      # again, never shown the sign-in screen)
      :unavailable ->
        :unavailable

      _ ->
        nil
    end
  end

  @doc """
  Is the session token (`hash`) still a valid sign-in of `user_id`? `:in`,
  `:out`, or `:unavailable` — not in memory and the database couldn't
  answer: "try again", never "signed out" (every channel join and action
  asks; it said "signed_out" for both — sign-in review, 2026-12-05).
  """
  def sign_in_state(user_id, hash) do
    case SessionTokens.lookup_hash_as(hash, user_id) do
      {:ok, _} -> :in
      :unavailable -> :unavailable
      _ -> :out
    end
  end

  @doc """
  Signed in for sure? (`sign_in_state/2` is `:in`). Where "can't tell" must
  be a no — what UserChannel.still_signed_in hands on: a ride's start, a
  request, a ✋ or a car placed (nothing starts or shows on a guess).
  """
  def signed_in?(user_id, hash), do: sign_in_state(user_id, hash) == :in
end
