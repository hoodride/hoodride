defmodule HoodrideWeb.FetchSession do
  @moduledoc """
  `fetch_session`, and the session's cookie sent only when the session
  really changed.

  The whole session is in the cookie (Endpoint's `store: :cookie`), and Plug
  marks it for sending at every put_session/delete_session — a key that
  wasn't there deleted, the same value put again. So a request sent before a
  new sign-in and answered after it put the OLD cookie back over the new
  one: signed out, app and admin panel (reproduced in a real browser:
  test_browser/signinrace.mjs, adminsigninrace.mjs — `GET /api/state` sent
  it at every open and reconnect). Django ("only saves to the session
  database when the session has been modified") and express-session
  (`resave: false`) do the same; GitLab #607459 and Vanta's "How we fixed a
  session race condition" are this very bug.

  Nothing leans on the cookie being sent each time: its 30 days start again
  when the sign-in is renewed, weekly (HoodrideWeb.Auth.keep_signed_in/1) —
  a change. A new or a dropped session (`renew`, `drop`) is always sent.

  Every pipeline with a session uses this, never `:fetch_session`
  (FetchSessionTest).
  """
  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  # (already marked for sending before this: a session a test put in, which
  # no cookie holds yet — sent as Plug would)
  def call(%Plug.Conn{private: %{plug_session_info: _}} = conn, _opts), do: fetch_session(conn)

  def call(conn, _opts) do
    conn = fetch_session(conn)
    before = get_session(conn)

    # (registered right after the session's own: the callbacks run last
    # registered first, so this one sees every change — the form token's
    # too — just before the session's decides)
    register_before_send(conn, fn conn ->
      if conn.private[:plug_session_info] == :write and get_session(conn) == before,
        do: configure_session(conn, ignore: true),
        else: conn
    end)
  end
end
