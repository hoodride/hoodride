defmodule HoodrideWeb.AdminSessionsTest do
  # (owner, 2026-12-29 — phx.gen.auth keeps its session tokens in a table)
  # the admin sessions kept in the database ONLY, read there on every
  # request (test-gap review: a memory cache let a sign-out come undone):
  # an update or a restart of the app no longer signs the admins out;
  # "Sign out of admin" ends one everywhere; only the token's SHA-256 is
  # kept; when it was last used written at each admin page; ended ones
  # deleted.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  import Ecto.Query
  alias Hoodride.{Accounts, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("admin_sessions")

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    Repo.insert_all("admins", [%{identity: "google:g-ann", inserted_at: System.os_time(:second)}])
    %{ann: Accounts.get_user(ann.id)}
  end

  defp session(u, token),
    do:
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("terms_version", Hoodride.Terms.version())
      |> Map.put("admin_token", token)

  defp conn_for(u, token), do: init_test_session(build_conn(), session(u, token))

  defp row(token) do
    h = Base.encode16(:crypto.hash(:sha256, token), case: :lower)

    Repo.one(
      from(s in "admin_sessions",
        where: s.token_hash == ^h,
        select: %{identity: s.identity, opened_at: s.opened_at, seen_at: s.seen_at}
      )
    )
  end

  # the app restarted: what it had in memory gone — and the admin sessions
  # never in memory at all, only in the database (no table of them there)
  defp restart, do: assert(:ets.whereis(:admin_sessions) == :undefined)

  test "an update's restart keeps the admin signed in", %{ann: ann} do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now, now)
    restart()
    assert AdminAuth.status(session(ann, token), ann) == :open
    assert ann |> conn_for(token) |> get("/admin/admins") |> html_response(200) =~ "Ann"
  end

  test "kept by its hash only — never the token itself", %{ann: _ann} do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now - 5, now)
    assert %{identity: "google:g-ann", opened_at: opened} = row(token)
    assert opened == now - 5

    refute Repo.all(from(s in "admin_sessions", select: s.token_hash))
           |> Enum.any?(&(&1 =~ token))

    # (the SHA-256 in lowercase hex: 64 characters, nothing else)
    assert [h] = Repo.all(from(s in "admin_sessions", select: s.token_hash))
    assert h == Base.encode16(:crypto.hash(:sha256, token), case: :lower)
    assert h =~ ~r/\A[0-9a-f]{64}\z/
  end

  test "Sign out of admin ends it in the database too — a restart never brings it back",
       %{ann: ann} do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now, now)
    conn = conn_for(ann, token) |> get("/admin")
    html = html_response(conn, 200)
    [csrf] = Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html, capture: :all_but_first)

    conn
    |> recycle()
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post("/admin/sign-out", "_csrf_token=" <> csrf)

    assert row(token) == nil
    restart()
    assert AdminAuth.status(session(ann, token), ann) == :closed
  end

  # (as every busy moment in the panel) the database refusing the sign-out:
  # busy, try again — never "signed out" that a restart would undo
  test "Sign out of admin, the database refusing: busy — still signed in, nothing undone unsaid",
       %{ann: ann} do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now, now)
    conn = conn_for(ann, token) |> get("/admin")
    html = html_response(conn, 200)
    [csrf] = Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html, capture: :all_but_first)
    Repo.query!("ALTER TABLE admin_sessions RENAME TO admin_sessions_away")

    out =
      conn
      |> recycle()
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post("/admin/sign-out", "_csrf_token=" <> csrf)

    assert out.status == 503
    assert out.resp_body =~ "Sign-in is busy right now — try again in a moment."
    # (the cookie as it was: still this admin session)
    assert get_session(out, :admin_token) == token
    Repo.query!("ALTER TABLE admin_sessions_away RENAME TO admin_sessions")
    assert row(token)
    restart()
    assert AdminAuth.status(session(ann, token), ann) == :open
  end

  # (Phoenix's sudo mode) when it opened — the Google confirmation — kept
  # too: Remove within its 10 minutes after a restart, no confirming again
  test "after a restart: a recent Google confirmation still counts for Remove", %{ann: ann} do
    {:ok, bo} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-bo", name: "Bo"})
    Repo.insert_all("admins", [%{identity: "google:g-bo", inserted_at: System.os_time(:second)}])
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now - 60, now)
    restart()
    conn = conn_for(ann, token) |> get("/admin/admins")
    html = html_response(conn, 200)
    [csrf] = Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html, capture: :all_but_first)

    out =
      conn
      |> recycle()
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post(
        "/admin/admins/remove",
        URI.encode_query(%{"_csrf_token" => csrf, "identity" => "google:" <> bo.provider_id})
      )

    assert redirected_to(out) == "/admin/admins?removed=1"
  end

  # (LiveDashboard reads the session its own way — on_mount) after a
  # restart: still opens
  test "after a restart: the server dashboard still opens", %{ann: ann} do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now, now)
    restart()
    socket = %Phoenix.LiveView.Socket{private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}}}
    assert {:cont, _} = AdminAuth.on_mount(:default, %{}, session(ann, token), socket)
  end

  # (test-gap review, 2026-12-29 — a sign-out racing another request put
  # the row back in memory: open after sign-out) phx.gen.auth's rule: the
  # database's row decides, on every request — gone there, closed at once
  test "its row gone from the database (signed out elsewhere): closed at once", %{ann: ann} do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now, now)
    assert AdminAuth.status(session(ann, token), ann) == :open
    Repo.delete_all("admin_sessions")
    assert AdminAuth.status(session(ann, token), ann) == :closed
  end

  # (the same review — the cleanup judged idle by a "last used" up to a
  # minute old, deleting a session still in use) used at T0 and T0+59: at
  # T0+930 (idle 900 s) still open — in the database too, so a restart keeps it
  test "used a moment ago: never taken by the cleanup", %{ann: ann} do
    t0 = div(System.os_time(:second), 60) * 60
    token = AdminAuth.new_session("google:g-ann", t0 - 60, t0 - 60)
    s = session(ann, token)
    AdminAuth.touch(s, t0)
    AdminAuth.touch(s, t0 + 59)
    Hoodride.Admin.prune_sessions(t0 + AdminAuth.idle_s() + 30)
    assert row(token)
    assert AdminAuth.status(s, ann, t0 + AdminAuth.idle_s() + 30) == :open
  end

  # (test-gap review) the database refusing the check itself: busy (503,
  # try again) — never signed out for it; answering again: open
  test "the database refusing the check: busy, still signed in after", %{ann: ann} do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now, now)
    Repo.query!("ALTER TABLE admin_sessions RENAME TO admin_sessions_away")
    page = ann |> conn_for(token) |> get("/admin/people")
    assert page.status == 503
    assert page.resp_body =~ "Sign-in is busy right now — try again in a moment."
    assert AdminAuth.status(session(ann, token), ann) == :busy
    Repo.query!("ALTER TABLE admin_sessions_away RENAME TO admin_sessions")
    assert ann |> conn_for(token) |> get("/admin/people") |> html_response(200) =~ "People"
  end

  # (test-gap review — let_go/1) a session already over (idle), its row's
  # delete refused: never a crash page — the sign-in page; the row can't
  # open again (the sweep takes it)
  test "an idle session let go, its delete refused: the sign-in page, never a 500", %{ann: ann} do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now - 100, now - AdminAuth.idle_s() - 5)

    Repo.query!(
      "CREATE TRIGGER no_session_delete BEFORE DELETE ON admin_sessions BEGIN SELECT RAISE(ABORT, 'database is locked'); END"
    )

    home = ann |> conn_for(token) |> get("/admin")
    assert home.status == 200
    assert home.resp_body =~ "/auth/google?admin=1"
    other = ann |> conn_for(token) |> get("/admin/people")
    assert redirected_to(other) == "/admin"
    Repo.query!("DROP TRIGGER no_session_delete")
    assert AdminAuth.status(session(ann, token), ann) == :closed
  end

  # (test-gap review) last used, its write refused: the page shown all the
  # same — the idle clock as it was
  test "last used, its write refused: the page shown, the clock as it was", %{ann: ann} do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now - 100, now - 100)

    Repo.query!(
      "CREATE TRIGGER no_session_touch BEFORE UPDATE ON admin_sessions BEGIN SELECT RAISE(ABORT, 'database is locked'); END"
    )

    assert ann |> conn_for(token) |> get("/admin/people") |> html_response(200) =~ "People"
    Repo.query!("DROP TRIGGER no_session_touch")
    assert row(token).seen_at == now - 100
  end

  # (review of 2026.12.6 — GitLab #607459: a request that only reads never
  # sends the session's cookie) a page's background ask, sent with the cookie
  # from before a new Google confirmation, answered after it: its Set-Cookie
  # put the old session back — signed out of the panel and the app
  test "a background ask, its admin session over: sent to sign in, the cookie never written", %{
    ann: ann
  } do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now, now)
    page = ann |> conn_for(token) |> get("/admin/people")
    assert html_response(page, 200)
    Repo.delete_all("admin_sessions")

    for path <- ["/admin/waiting", "/admin/stats", "/admin/update/status", "/admin/update/card"] do
      asked = page |> recycle() |> get(path)
      # (a 401, as Google's IAP answers a script's ask — never a redirect:
      # the browser follows it by itself, and /admin's own page wrote the
      # cookie: the first fix, undone there)
      assert asked.status == 401, path
      assert get_resp_header(asked, "location") == [], path
      assert get_resp_header(asked, "set-cookie") == [], path
    end

    # (reviews of 2026.12.7) any page asked for by a script — the search as
    # you type, Show more, a tab of the menu, a save in place: the same 401
    script = fn conn ->
      conn
      |> put_req_header("sec-fetch-dest", "empty")
      |> put_req_header("sec-fetch-mode", "cors")
    end

    for path <- ["/admin/people?q=An", "/admin/reports", "/admin/admins"] do
      asked = page |> recycle() |> script.() |> get(path)
      assert asked.status == 401, path
      assert get_resp_header(asked, "location") == [], path
      assert get_resp_header(asked, "set-cookie") == [], path
    end

    # …a save too: a 401, nothing saved
    [csrf] =
      Regex.run(~r/name="_csrf_token" value="([^"]+)"/, page.resp_body, capture: :all_but_first)

    saved =
      page
      |> recycle()
      |> script.()
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post("/admin/currency", URI.encode_query(%{"_csrf_token" => csrf, "currency" => "EUR"}))

    assert saved.status == 401
    assert get_resp_header(saved, "location") == []
    assert get_resp_header(saved, "set-cookie") == []
    refute Hoodride.Admin.currency() == "EUR"

    # a page the admin goes to — the browser says so, or (an old one) says
    # nothing: to sign in, and back here after
    for headers <- [[{"sec-fetch-dest", "document"}, {"sec-fetch-mode", "navigate"}], []] do
      asked =
        Enum.reduce(headers, recycle(page), fn {k, v}, c -> put_req_header(c, k, v) end)
        |> get("/admin/people")

      assert redirected_to(asked) == "/admin"
      assert get_session(asked, :admin_return) == "/admin/people"
    end

    # /admin itself, where a page can go with no tap (the server dashboard,
    # signed out): the sign-in page, the cookie not written
    home = page |> recycle() |> get("/admin")
    assert html_response(home, 200) =~ "/auth/google?admin=1"
    assert get_resp_header(home, "set-cookie") == []
  end

  # (let_go/1) a session that's over: its row deleted at once, though its
  # cookie is left as it is
  test "a session over: its row deleted when the panel is opened", %{ann: ann} do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now - 100, now - AdminAuth.idle_s() - 5)
    assert ann |> conn_for(token) |> get("/admin") |> html_response(200)
    assert row(token) == nil

    # (any other page of the panel: the same, before /admin is reached)
    token = AdminAuth.new_session("google:g-ann", now - 100, now - AdminAuth.idle_s() - 5)
    assert ann |> conn_for(token) |> get("/admin/people") |> redirected_to() == "/admin"
    assert row(token) == nil
  end

  # (test-gap review of 2026.12.8) someone else signed in on this browser:
  # the other's admin session ended — its token, left in the cookie, opens
  # nothing for them when they're back
  test "another account on the same browser: the admin's session ended", %{ann: ann} do
    {:ok, bo} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-bo", name: "Bo"})
    :ok = Accounts.agree_to_terms(bo.id)
    now = System.os_time(:second)

    for path <- ["/admin", "/admin/people"] do
      token = AdminAuth.new_session("google:g-ann", now, now)
      get(conn_for(Accounts.get_user(bo.id), token), path)
      assert row(token) == nil, path
      assert ann |> conn_for(token) |> get("/admin/people") |> redirected_to() == "/admin"
    end
  end

  # (test-gap review) the table as built: its key the hash (no row id —
  # read by its key alone), nothing left empty
  test "the table: keyed by the hash, WITHOUT ROWID, nothing empty" do
    [[sql]] = Repo.query!("SELECT sql FROM sqlite_master WHERE name = 'admin_sessions'").rows
    assert sql =~ ~s("token_hash" TEXT NOT NULL PRIMARY KEY)
    assert sql =~ "WITHOUT ROWID"

    for col <- ~w(identity opened_at seen_at),
        do: assert(sql =~ ~r/"#{col}" \w+ NOT NULL/, col)
  end

  test "its limits kept across a restart: idle, or over 8 hours — closed", %{ann: ann} do
    now = System.os_time(:second)
    idle = AdminAuth.new_session("google:g-ann", now - 60, now - AdminAuth.idle_s() - 1)
    over = AdminAuth.new_session("google:g-ann", now - AdminAuth.max_s() - 1, now)
    restart()
    assert AdminAuth.status(session(ann, idle), ann) == :closed
    assert AdminAuth.status(session(ann, over), ann) == :closed
  end

  test "last used: written at each admin page", %{ann: ann} do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now - 300, now - 120)
    s = session(ann, token)
    AdminAuth.touch(s, now)
    assert row(token).seen_at == now
    AdminAuth.touch(s, now + 30)
    assert row(token).seen_at == now + 30
  end

  test "ended ones deleted by the daily pass", %{ann: _ann} do
    now = System.os_time(:second)
    fresh = AdminAuth.new_session("google:g-ann", now, now)

    # (left by sessions that ended with no one signing in since)
    put = fn name, at, seen ->
      h = Base.encode16(:crypto.hash(:sha256, name), case: :lower)

      Repo.insert_all("admin_sessions", [
        %{token_hash: h, identity: "google:g-ann", opened_at: at, seen_at: seen}
      ])

      name
    end

    old = put.("old", now - AdminAuth.max_s() - 10, now - 100)
    idle = put.("idle", now - 100, now - AdminAuth.idle_s() - 10)
    assert row(old) && row(idle)
    assert {:ok, n} = Hoodride.TokenPrune.daily()
    assert n >= 2
    assert row(old) == nil
    assert row(idle) == nil
    assert row(fresh)
  end

  test "ended ones swept from the database as a new one opens", %{ann: _ann} do
    now = System.os_time(:second)

    old =
      AdminAuth.new_session(
        "google:g-ann",
        now - AdminAuth.max_s() - 10,
        now - AdminAuth.max_s() - 10
      )

    idle = AdminAuth.new_session("google:g-ann", now - 100, now - AdminAuth.idle_s() - 10)
    fresh = AdminAuth.new_session("google:g-ann", now, now)
    assert row(old) == nil
    assert row(idle) == nil
    assert row(fresh)
  end
end
