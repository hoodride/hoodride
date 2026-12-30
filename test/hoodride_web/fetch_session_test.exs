defmodule HoodrideWeb.FetchSessionTest do
  # the session's cookie sent only when the session really changed
  # (HoodrideWeb.FetchSession — reviews of 2026.12.7): an answer to a
  # request from before a new sign-in put the old cookie back over the new
  # one. In a real browser: test_browser/signinrace.mjs, adminsigninrace.mjs
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias HoodrideWeb.FetchSession

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    :ok
  end

  defp account do
    {:ok, u} =
      Hoodride.Accounts.upsert_oauth_user(%{
        provider: "google",
        provider_id: "g-fs-#{System.unique_integer([:positive])}",
        name: "Fay"
      })

    :ok = Hoodride.Accounts.agree_to_terms(u.id)
    Hoodride.Accounts.get_user(u.id)
  end

  # a browser holding `session` in its cookie: the next request sends it
  defp browser(session) do
    set =
      build_conn(:get, "/")
      |> endpoint_session()
      |> Plug.Conn.fetch_session()
      |> then(&Enum.reduce(session, &1, fn {k, v}, c -> Plug.Conn.put_session(c, k, v) end))
      |> Plug.Conn.send_resp(200, "")

    recycle(set)
  end

  defp endpoint_session(conn) do
    secret = Application.fetch_env!(:hoodride, HoodrideWeb.Endpoint)[:secret_key_base]

    conn
    |> Map.put(:secret_key_base, secret)
    |> Plug.Session.call(Plug.Session.init(HoodrideWeb.Endpoint.session_options()))
  end

  defp answered(session, change) do
    browser(session)
    |> endpoint_session()
    |> FetchSession.call([])
    |> change.()
    |> Plug.Conn.send_resp(200, "")
    |> get_resp_header("set-cookie")
  end

  test "unchanged: not sent — nothing touched, a key that wasn't there deleted, the same value put again, a change taken back" do
    had = %{"user_id" => 7, "approval_ok" => 3}
    assert answered(had, & &1) == []
    assert answered(had, &Plug.Conn.delete_session(&1, :approval_pending)) == []
    assert answered(had, &Plug.Conn.put_session(&1, :approval_ok, 3)) == []

    assert answered(had, fn c ->
             c |> Plug.Conn.put_session(:x, 1) |> Plug.Conn.delete_session(:x)
           end) == []
  end

  test "changed: sent — a value put, another value, a key deleted, all cleared; a new session or a dropped one always" do
    had = %{"user_id" => 7}
    assert [_] = answered(had, &Plug.Conn.put_session(&1, :x, 1))
    assert [_] = answered(had, &Plug.Conn.put_session(&1, :user_id, 8))
    assert [_] = answered(had, &Plug.Conn.delete_session(&1, :user_id))
    assert [_] = answered(had, &Plug.Conn.clear_session/1)
    assert [_] = answered(had, &Plug.Conn.configure_session(&1, renew: true))
    assert [gone] = answered(had, &Plug.Conn.configure_session(&1, drop: true))
    assert gone =~ "max-age=0"
  end

  # (a change made as the answer is sent — the form token's, Plug.CSRFProtection)
  test "changed in a callback just before the answer: sent" do
    late = fn c ->
      Plug.Conn.register_before_send(c, &Plug.Conn.put_session(&1, :late, true))
    end

    assert [_] = answered(%{"user_id" => 7}, late)
  end

  test "the app's state asked again and again: no cookie sent, still signed in" do
    u = account()
    session = Hoodride.TestHelpers.session_for(u.id)

    for path <- ["/api/state", "/api/me", "/api/socket_token"] do
      conn = session |> browser() |> get(path)
      assert conn.status == 200, path
      assert get_resp_header(conn, "set-cookie") == [], path
    end

    assert %{"user" => %{"name" => "Fay"}} =
             session |> browser() |> get("/api/state") |> json_response(200)
  end

  # (the cookie's 30 days in the browser start again with this one, weekly —
  # the only thing that ever renewed them by design)
  test "the sign-in renewed (a week old): the cookie sent, 30 days again" do
    u = account()
    session = Hoodride.TestHelpers.session_for(u.id)
    ms = 8 * 86_400_000

    for {h, id, ins, auth} <- :ets.tab2list(:session_tokens),
        id == u.id,
        do: :ets.insert(:session_tokens, {h, id, ins - ms, auth - ms})

    Hoodride.Repo.query!(
      "UPDATE user_tokens SET inserted_at = inserted_at - ?, authenticated_at = authenticated_at - ? WHERE user_id = ?",
      [ms, ms, u.id]
    )

    conn = session |> browser() |> get("/api/state")
    assert [cookie] = get_resp_header(conn, "set-cookie")
    assert cookie =~ "max-age=#{30 * 86_400}"
  end

  test "every pipeline with a session goes through it" do
    source = File.read!("lib/hoodride_web/router.ex")
    refute source =~ "plug :fetch_session"
    assert source |> String.split("plug HoodrideWeb.FetchSession") |> length() == 6
  end
end
