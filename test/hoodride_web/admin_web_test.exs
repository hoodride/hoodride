defmodule HoodrideWeb.AdminWebTest do
  # the admin panel's pages (AdminController, AdminAuth, LiveDashboard
  # behind them): who gets in, for how long, and what they can do
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Admin, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)
    :ok
  end

  defp google_user(sub) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: "Ann"})
    :ok = Accounts.agree_to_terms(u.id)
    Accounts.get_user(u.id)
  end

  defp make_admin(identity),
    do: Repo.insert_all("admins", [%{identity: identity, inserted_at: System.os_time(:second)}])

  defp session(u, extra \\ %{}) do
    Hoodride.TestHelpers.session_for(u.id)
    |> Map.put("terms_version", Hoodride.Terms.version())
    |> Map.merge(extra)
  end

  # signed in; `admin_ago`: the admin time opened (and last used) that long ago
  defp conn_for(u, admin_ago \\ nil, seen_ago \\ nil) do
    now = System.os_time(:second)

    # (an admin session on the server, as the sign-in opens it — its times set)
    extra =
      if admin_ago,
        do: %{
          "admin_token" =>
            AdminAuth.new_session(
              "google:" <> u.provider_id,
              now - admin_ago,
              now - (seen_ago || admin_ago)
            )
        },
        else: %{}

    init_test_session(build_conn(), session(u, extra))
  end

  defp token_from(html),
    do: Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html) |> List.last()

  # a form as a browser sends it — an encoded body, read by the server
  # (ConnTest's params map skips the reading: it hid a 403, 2026-12-10)
  defp post_form(conn, path, fields) do
    conn
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post(path, URI.encode_query(fields))
  end

  describe "who gets in" do
    # (owner, 2026-12-11: on a computer the app is phone-only — "sign into
    # the app first" was a dead end) the admin page signs in by itself
    test "signed out (a computer): Sign in with Google right here, with the bot check's place — never sent to the app" do
      body = build_conn() |> get("/admin") |> html_response(200)
      assert body =~ ~s(href="/auth/google?admin=1")
      assert body =~ ~s(id="turnstile-box")
      assert body =~ ~s(src="/turnstile.js)
      refute body =~ "Sign in to Hood Ride first"
      refute body =~ "Server dashboard"
    end

    test "signed in, not the admin: only the Google confirmation — nothing of the panel" do
      body = google_user("g-ann") |> conn_for() |> get("/admin") |> html_response(200)
      assert body =~ ~s(href="/auth/google?admin=1")
      refute body =~ "Server dashboard"
    end

    # (round 41) the account couldn't be read for the check (SQLite busy):
    # the admin was SIGNED OUT — the Today card's numbers asked every
    # minute, so one busy moment cost a Google sign-in. Said busy (503,
    # try again), the admin time kept — as everywhere the database is busy
    test "the database busy for the check: busy, and still signed in to admin after" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = conn_for(u, 60)

      Application.put_env(:hoodride, :user_lookup, fn _ ->
        raise DBConnection.ConnectionError, "connection not available"
      end)

      on_exit(fn -> Application.delete_env(:hoodride, :user_lookup) end)

      stats = get(conn, "/admin/stats")
      assert stats.status == 503
      # (round 43: 2 or 3 s, as every "busy" — never everyone on one beat)
      assert get_resp_header(stats, "retry-after") in [["2"], ["3"]]
      assert get_resp_header(stats, "cache-control") == ["no-store"]

      for path <- ["/admin/people", "/admin"] do
        page = get(conn, path)
        assert page.status == 503, path
        assert page.resp_body =~ "Sign-in is busy right now — try again in a moment.", path
        assert get_resp_header(page, "retry-after") in [["2"], ["3"]], path
      end

      # (round 42) and its idle clock not restarted by those busy answers
      token = conn.private.plug_session["admin_token"]
      {_, _, seen} = Hoodride.TestHelpers.admin_session(token)
      assert (System.os_time(:second) - seen) in 60..62

      Application.delete_env(:hoodride, :user_lookup)
      assert conn |> get("/admin/people") |> html_response(200) =~ "People"
    end

    # (round 42) the same busy moment for an admin whose sign-ins aren't in
    # memory (a computer, not "around": the Sweeper dropped them): it was
    # the app's raw JSON as the page — and the dashboard's minute check,
    # reading her sign-in, closed it. The busy page; the dashboard kept;
    # its first mount sent to /admin (which says busy) — never signed out
    test "busy with the sign-ins not in memory: the busy page, the dashboard kept, still signed in after" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = conn_for(u, 60)
      sess = session(u, get_session(conn |> get("/admin")))

      down = fn ->
        Application.put_env(:hoodride, :session_tokens_hook, fn
          :read -> raise DBConnection.ConnectionError, "down"
          _ -> :ok
        end)
      end

      on_exit(fn -> Application.delete_env(:hoodride, :session_tokens_hook) end)

      :ok = Hoodride.SessionTokens.reset_memory()
      down.()

      for path <- ["/admin/people", "/admin", "/admin/stats"] do
        page = get(conn, path)
        assert page.status == 503, path
        assert page.resp_body =~ "Sign-in is busy right now — try again in a moment.", path
      end

      # the dashboard: mounted while it answered; then its minute check, busy
      Application.delete_env(:hoodride, :session_tokens_hook)
      socket = %Phoenix.LiveView.Socket{private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}}}
      {:cont, socket} = AdminAuth.on_mount(:default, %{}, sess, socket)
      [hook] = socket.private.lifecycle.handle_info
      Application.put_env(:hoodride, :admin_check_ms, 10)
      on_exit(fn -> Application.delete_env(:hoodride, :admin_check_ms) end)
      :ok = Hoodride.SessionTokens.reset_memory()
      down.()
      assert {:halt, %{redirected: nil}} = hook.function.(:admin_check, socket)
      assert_receive :admin_check, 1000

      # a first mount while busy: to /admin (busy there) — not signed out
      assert {:halt, %{redirected: {:redirect, %{to: "/admin"}}}} =
               AdminAuth.on_mount(:default, %{}, sess, %Phoenix.LiveView.Socket{})

      Application.delete_env(:hoodride, :session_tokens_hook)
      assert conn |> get("/admin/people") |> html_response(200) =~ "People"
    end

    # (round 42) the check passed, then the page's own reads refused (the
    # Today card's numbers): a 500 with the app's JSON error as the page.
    # Every panel page the database can't build: said so, try again
    test "a panel page the database can't build just now: said so (503), never a crash page" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = conn_for(u, 60)
      Repo.query!("ALTER TABLE ride_counts RENAME TO ride_counts_away")

      for path <- ["/admin", "/admin/stats"] do
        page = get(conn, path)
        assert page.status == 503, path
        assert get_resp_header(page, "retry-after") in [["2"], ["3"]], path

        assert page.resp_body =~ "Couldn&#39;t load this page right now — try again in a moment.",
               path
      end

      Repo.query!("ALTER TABLE ride_counts_away RENAME TO ride_counts")
      assert conn |> get("/admin") |> html_response(200) =~ "today-card"

      # (People's pages too: the reports they list)
      Repo.query!("ALTER TABLE reports RENAME TO reports_away")
      page = get(conn, "/admin/reports")
      assert page.status == 503
      assert page.resp_body =~ "Couldn&#39;t load this page right now — try again in a moment."
    end

    test "not an open admin time: every admin page and action sends to /admin" do
      u = google_user("g-ann")
      make_admin("google:g-ann")

      for {method, path} <- [
            {:get, "/admin/log"},
            {:get, "/admin/dashboard"},
            {:post, "/admin/currency"}
          ] do
        conn = conn_for(u) |> Phoenix.ConnTest.dispatch(@endpoint, method, path, %{})
        assert redirected_to(conn) == "/admin", "#{method} #{path}: #{conn.status}"
      end

      assert Admin.currency() == "USD"
    end

    test "an open admin time: the panel" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      body = u |> conn_for(60) |> get("/admin") |> html_response(200)
      assert body =~ "Server dashboard"
      assert body =~ ~s(href="/admin/log")
    end

    # (owner, 2026-12-11: one narrow column, the desktop's width unused) —
    # Google's "feed" canonical layout (cards in a grid that adapts from one
    # column to several) and PatternFly's dashboard cards; the top bar holds
    # the title and Sign out of admin
    test "the panel: a top bar (title, Sign out of admin), then its sections as cards in one grid — most used first" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      body = u |> conn_for(60) |> get("/admin") |> html_response(200)
      [bar] = Regex.run(~r{<header class="admin-bar">.*?</header>}s, body)
      assert bar =~ "<h1>"
      assert bar =~ ~s(action="/admin/sign-out")
      [grid] = Regex.run(~r{<div class="admin-grid">.*</div>}s, body)

      cards =
        Regex.scan(~r{<section class="admin-card"[^>]*>.*?<h2>(.*?)</h2>}s, grid,
          capture: :all_but_first
        )

      assert List.flatten(cards) ==
               [
                 "Today (\u2068UTC\u2069)",
                 "Server dashboard",
                 "Currency",
                 "Approvals",
                 "Look",
                 "Community links",
                 "Legal pages",
                 "Error log"
               ]

      # sign out once — in the bar, not under the cards any more
      assert length(String.split(body, ~s(action="/admin/sign-out"))) == 2
    end

    test "signed out: the sign-in card alone, the title in the bar — no Sign out of admin" do
      body = build_conn() |> get("/admin") |> html_response(200)
      assert body =~ ~s(<header class="admin-bar">)
      refute body =~ ~s(action="/admin/sign-out")
    end

    test "the admin time ends: an hour unused, 8 hours at most" do
      u = google_user("g-ann")
      make_admin("google:g-ann")

      assert u |> conn_for(60) |> get("/admin/log") |> response(200)
      assert u |> conn_for(59 * 60) |> get("/admin/log") |> response(200)
      assert u |> conn_for(61 * 60) |> get("/admin/log") |> redirected_to() == "/admin"
      # used a minute ago, opened 8 hours ago: over
      assert u |> conn_for(8 * 3600 + 1, 60) |> get("/admin/log") |> redirected_to() == "/admin"
      assert u |> conn_for(8 * 3600 - 120, 60) |> get("/admin/log") |> response(200)
    end

    test "each admin page starts the hour again" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = u |> conn_for(4000, 59 * 60) |> get("/admin/log")
      assert response(conn, 200)

      {_, _, seen} = Hoodride.TestHelpers.admin_session(get_session(conn, :admin_token))

      assert System.os_time(:second) - seen < 5
    end

    test "no longer an admin, or another account in the session: out at once" do
      u = google_user("g-ann")
      other = google_user("g-bob")
      make_admin("google:g-ann")

      # the session names Ann's admin time, but Bob is signed in
      now = System.os_time(:second)

      conn =
        init_test_session(
          build_conn(),
          session(other, %{"admin_token" => AdminAuth.new_session("google:g-ann", now, now)})
        )

      assert conn |> get("/admin/log") |> redirected_to() == "/admin"

      Repo.query!("DELETE FROM admins")
      assert u |> conn_for(60) |> get("/admin/log") |> redirected_to() == "/admin"
    end
  end

  describe "signing out of admin is on the server (review round 1)" do
    test "a copy of the cookie taken before signing out opens nothing after" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      {conn, :ok} = AdminAuth.open(init_test_session(build_conn(), %{}), u)
      copy = conn |> recycle() |> init_test_session(session(u, get_session(conn)))
      assert copy |> get("/admin/log") |> response(200)

      out =
        conn
        |> recycle()
        |> init_test_session(session(u, get_session(conn)))
        |> post("/admin/sign-out")

      assert redirected_to(out) == "/admin"

      # the copy, replayed: refused
      copy = build_conn() |> init_test_session(session(u, get_session(conn)))
      assert copy |> get("/admin/log") |> redirected_to() == "/admin"
    end

    # (round 44) unset, the minute is the limit's own (Limits.admin_check_ms)
    test "the dashboard's re-check: Limits.admin_check_ms unless a test shortens it" do
      Application.delete_env(:hoodride, :admin_check_ms)
      assert AdminAuth.check_ms() == Hoodride.Limits.admin_check_ms()
    end

    test "the dashboard's live connection checks again every minute: signed out elsewhere, it closes" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      {conn, :ok} = AdminAuth.open(init_test_session(build_conn(), %{}), u)
      sess = session(u, get_session(conn))
      socket = %Phoenix.LiveView.Socket{private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}}}
      {:cont, socket} = AdminAuth.on_mount(:default, %{}, sess, socket)
      [hook] = socket.private.lifecycle.handle_info

      # (its own message, handled — the page stays — and the next check
      # asked for: the minute, short here)
      Application.put_env(:hoodride, :admin_check_ms, 10)
      on_exit(fn -> Application.delete_env(:hoodride, :admin_check_ms) end)
      assert {:halt, %{redirected: nil}} = hook.function.(:admin_check, socket)
      assert_receive :admin_check, 1000
      # (round 41) the database busy for a check: the page stays, checked
      # again — never closed for it
      Application.put_env(:hoodride, :user_lookup, fn _ ->
        raise DBConnection.ConnectionError, "connection not available"
      end)

      on_exit(fn -> Application.delete_env(:hoodride, :user_lookup) end)
      assert {:halt, %{redirected: nil}} = hook.function.(:admin_check, socket)
      assert_receive :admin_check, 1000
      Application.delete_env(:hoodride, :user_lookup)

      AdminAuth.sign_out(conn)
      assert {:halt, s} = hook.function.(:admin_check, socket)
      assert {:redirect, %{to: "/admin"}} = s.redirected
    end
  end

  describe "becoming the admin with a one-time link" do
    test "the link's code goes into the session (not the address); the sign-in uses it" do
      u = google_user("g-ann")
      code = Admin.new_claim_code()

      conn = u |> conn_for() |> get("/admin/claim?code=" <> code)
      assert redirected_to(conn) == "/admin"
      assert get_session(conn, :admin_claim) == code

      body = conn |> recycle() |> get("/admin") |> html_response(200)
      assert body =~ "become this install"

      # the confirmed sign-in's admin step (what /auth/google?admin=1 runs)
      {conn, result} =
        AdminAuth.open(init_test_session(build_conn(), %{"admin_claim" => code}), u)

      assert result == :ok
      assert Admin.admin?("google:g-ann")
      assert is_binary(get_session(conn, :admin_token))
      assert get_session(conn, :admin_claim) == nil
    end

    test "another site sending junk to /admin/claim doesn't replace a real pending link" do
      u = google_user("g-ann")
      code = Admin.new_claim_code()
      conn = u |> conn_for() |> get("/admin/claim?code=" <> code)
      conn = conn |> recycle() |> get("/admin/claim?code=" <> String.duplicate("A", 43))
      assert get_session(conn, :admin_claim) == code
    end

    test "a used or made-up link: said, nobody made admin" do
      u = google_user("g-ann")

      {_conn, result} =
        AdminAuth.open(init_test_session(build_conn(), %{"admin_claim" => "nope"}), u)

      assert result == "link"
      refute Admin.admin?("google:g-ann")

      body = u |> conn_for() |> get("/admin?signin=link") |> html_response(200)
      assert body =~ "This admin link didn"
    end

    # (round 46) already an admin, with a used link in the session: in —
    # "admin?" decides before the link's "invalid"
    test "an admin with a used link: let in, the link not held against them" do
      u = google_user("g-ann")
      make_admin("google:g-ann")

      {conn, result} =
        AdminAuth.open(init_test_session(build_conn(), %{"admin_claim" => "nope"}), u)

      assert result == :ok
      assert is_binary(get_session(conn, :admin_token))
    end

    test "no link, not an admin: not let in" do
      u = google_user("g-ann")
      {_conn, result} = AdminAuth.open(init_test_session(build_conn(), %{}), u)
      assert result == "not_admin"
    end

    test "the confirming sign-in goes to Google as the account signed in (its id as the hint)" do
      Application.put_env(:hoodride, :google_client_id, "test-client")
      on_exit(fn -> Application.delete_env(:hoodride, :google_client_id) end)
      u = google_user("g-ann")
      conn = u |> conn_for() |> get("/auth/google?admin=1")
      to = redirected_to(conn)
      assert to =~ "accounts.google.com"
      assert to =~ "login_hint=g-ann"
      assert get_session(conn, :oauth_refresh) == "admin"
    end

    test "signed out: a full sign-in (any account, no hint), marked as the admin's — not a refresh" do
      Application.put_env(:hoodride, :google_client_id, "test-client")
      on_exit(fn -> Application.delete_env(:hoodride, :google_client_id) end)
      conn = build_conn() |> init_test_session(%{}) |> get("/auth/google?admin=1")
      assert redirected_to(conn, 302) =~ "accounts.google.com"
      refute redirected_to(conn, 302) =~ "login_hint"
      assert get_session(conn, :oauth_refresh) == nil
      assert get_session(conn, :oauth_admin) == true
    end

    test "signed out with the bot check on and not passed: back to /admin, told — never the app" do
      for {k, v} <- [
            turnstile_site_key: "sk",
            turnstile_secret: "secret",
            google_client_id: "test-client"
          ] do
        Application.put_env(:hoodride, k, v)
        on_exit(fn -> Application.delete_env(:hoodride, k) end)
      end

      conn = build_conn() |> init_test_session(%{}) |> get("/auth/google?admin=1")
      assert redirected_to(conn, 302) == "/admin?signin=failed"

      # (round 40/41) the page carries how long admin.js waits for the
      # pass's POST — the limit's own number (the journey shortens it)
      body = build_conn() |> get("/admin") |> html_response(200)
      assert body =~ ~s(data-wait-ms="#{Hoodride.Limits.admin_start_wait_ms()}")
    end
  end

  describe "the confirming Google round trip (AuthController, admin mode)" do
    setup do
      saved =
        for k <- [:google_client_id, :google_client_secret, :google_req],
            do: {k, Application.get_env(:hoodride, k)}

      Application.put_env(:hoodride, :google_client_id, "test-id")
      Application.put_env(:hoodride, :google_client_secret, "test-secret")
      Application.put_env(:hoodride, :google_req, plug: {Req.Test, HoodrideWeb.Google})

      on_exit(fn ->
        for {k, v} <- saved,
            do:
              if(v == nil,
                do: Application.delete_env(:hoodride, k),
                else: Application.put_env(:hoodride, k, v)
              )
      end)

      :ok
    end

    # Google answers as `sub`
    defp google_says(sub) do
      Req.Test.stub(HoodrideWeb.Google, fn c ->
        case c.request_path do
          "/token" -> Req.Test.json(c, %{"access_token" => "at"})
          "/oauth2/v3/userinfo" -> Req.Test.json(c, %{"sub" => sub, "given_name" => "Ann"})
        end
      end)
    end

    defp round_trip(u, sub) do
      conn = u |> conn_for() |> get("/auth/google?admin=1")
      q = URI.decode_query(URI.parse(redirected_to(conn, 302)).query)
      google_says(sub)
      get(recycle(conn), "/auth/google/callback", %{"code" => "c", "state" => q["state"]})
    end

    # (owner, 2026-12-11) from a computer: signed out, the whole sign-in
    # from /admin — back to the panel, signed in
    defp round_trip_signed_out(sub, extra \\ %{}) do
      conn = build_conn() |> init_test_session(extra) |> get("/auth/google?admin=1")
      q = URI.decode_query(URI.parse(redirected_to(conn, 302)).query)
      google_says(sub)
      get(recycle(conn), "/auth/google/callback", %{"code" => "c", "state" => q["state"]})
    end

    test "signed out, an admin's Google account: signed in AND the panel open — on /admin" do
      _ = google_user("g-ann")
      make_admin("google:g-ann")
      conn = round_trip_signed_out("g-ann")
      assert redirected_to(conn, 302) == "/admin"
      assert is_binary(get_session(conn, :admin_token))
      assert is_integer(get_session(conn, :user_id))
      assert conn |> recycle() |> get("/admin") |> html_response(200) =~ "Server dashboard"
    end

    test "signed out, with a one-time link: that account becomes the admin, on /admin" do
      code = Admin.new_claim_code()
      conn = round_trip_signed_out("g-new", %{"admin_claim" => code})
      assert redirected_to(conn, 302) == "/admin"
      assert Admin.admin?("google:g-new")
    end

    test "signed out, not an admin: signed in, told on /admin — never the app" do
      conn = round_trip_signed_out("g-nobody")
      assert redirected_to(conn, 302) == "/admin?signin=not_admin"
    end

    test "signed out, Google refuses the code: back to /admin, told" do
      conn = build_conn() |> init_test_session(%{}) |> get("/auth/google?admin=1")
      q = URI.decode_query(URI.parse(redirected_to(conn, 302)).query)

      Req.Test.stub(HoodrideWeb.Google, fn c ->
        c |> Plug.Conn.put_status(400) |> Req.Test.json(%{"error" => "invalid_grant"})
      end)

      conn = get(recycle(conn), "/auth/google/callback", %{"code" => "c", "state" => q["state"]})
      assert redirected_to(conn, 302) == "/admin?signin=failed"
    end

    test "signed out, cancelled at Google: back to /admin" do
      conn = build_conn() |> init_test_session(%{}) |> get("/auth/google?admin=1")
      conn = get(recycle(conn), "/auth/google/callback", %{"error" => "access_denied"})
      assert redirected_to(conn, 302) == "/admin?signin=failed"
    end

    test "back as the same account, an admin: to the panel, its session open" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = round_trip(u, "g-ann")
      assert redirected_to(conn, 302) == "/admin"
      assert is_binary(get_session(conn, :admin_token))
      assert conn |> recycle() |> get("/admin") |> html_response(200) =~ "Server dashboard"
    end

    test "back as ANOTHER Google account: refused, said — no session, no account changed" do
      u = google_user("g-ann")
      make_admin("google:g-mallory")
      conn = round_trip(u, "g-mallory")
      assert redirected_to(conn, 302) == "/admin?signin=other"
      refute get_session(conn, :admin_token)
      # nothing written: Ann still Ann, no account for the other
      assert %{provider: "google", provider_id: "g-ann"} = Accounts.profile(u.id)

      assert Hoodride.Repo.query!("SELECT count(*) FROM users WHERE provider_id = 'g-mallory'").rows ==
               [[0]]
    end

    # (round 43) the database refusing the admin step itself (signed in to
    # the app, then "admin?" can't be read): a 500 crash page. Told it's
    # busy, on /admin — as every busy moment in the panel
    test "back as the same account, the database refusing the admin step: told busy on /admin" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = u |> conn_for() |> get("/auth/google?admin=1")
      q = URI.decode_query(URI.parse(redirected_to(conn, 302)).query)
      google_says("g-ann")
      Hoodride.Repo.query!("ALTER TABLE admins RENAME TO admins_away")
      conn = get(recycle(conn), "/auth/google/callback", %{"code" => "c", "state" => q["state"]})
      assert redirected_to(conn, 302) == "/admin?signin=busy"
      refute get_session(conn, :admin_token)
      Hoodride.Repo.query!("ALTER TABLE admins_away RENAME TO admins")

      body = conn |> recycle() |> get("/admin?signin=busy") |> html_response(200)
      assert body =~ "Sign-in is busy right now — try again in a moment."
    end

    # (round 46) the database refusing the link's claim itself: busy — the
    # link kept in the session for the next try, nobody made admin
    test "the database refusing a link's claim: busy, the link kept, nobody made admin" do
      u = google_user("g-ann")
      code = Admin.new_claim_code()
      conn = u |> conn_for() |> get("/admin/claim?code=" <> code)
      conn = conn |> recycle() |> get("/auth/google?admin=1")
      q = URI.decode_query(URI.parse(redirected_to(conn, 302)).query)
      google_says("g-ann")
      Repo.query!("ALTER TABLE admin_claims RENAME TO admin_claims_away")
      conn = get(recycle(conn), "/auth/google/callback", %{"code" => "c", "state" => q["state"]})
      assert redirected_to(conn, 302) == "/admin?signin=busy"
      # (round 47: the link kept in the session — the next try uses it)
      assert get_session(conn, :admin_claim) == code
      Repo.query!("ALTER TABLE admin_claims_away RENAME TO admin_claims")
      refute Admin.admin?("google:g-ann")
    end

    # (round 45) with the panel OPEN (a Remove's confirmation): the busy
    # step ended it — its time gone before the database was asked. Busy:
    # the admin time kept, as everywhere
    test "the panel open, the confirmation's admin step refused by the database: still open after" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = u |> conn_for(60) |> get("/auth/google?admin=1")
      q = URI.decode_query(URI.parse(redirected_to(conn, 302)).query)
      google_says("g-ann")
      Hoodride.Repo.query!("ALTER TABLE admins RENAME TO admins_away")
      conn = get(recycle(conn), "/auth/google/callback", %{"code" => "c", "state" => q["state"]})
      assert redirected_to(conn, 302) == "/admin?signin=busy"
      Hoodride.Repo.query!("ALTER TABLE admins_away RENAME TO admins")

      assert conn |> recycle() |> get("/admin/people") |> html_response(200) =~ "People"
    end

    # (test-gap review, 2026-12-29 — admin sessions in the database) the
    # same, the database refusing the NEW admin session's write: the old one
    # kept — written first, the old removed only after (OWASP: a new session
    # at sign-in, the old invalidated)
    test "the panel open, the new admin session's write refused: the old one still open after" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = u |> conn_for(60) |> get("/auth/google?admin=1")
      q = URI.decode_query(URI.parse(redirected_to(conn, 302)).query)
      google_says("g-ann")

      Repo.query!(
        "CREATE TRIGGER no_new_admin_session BEFORE INSERT ON admin_sessions BEGIN SELECT RAISE(ABORT, 'database is locked'); END"
      )

      conn = get(recycle(conn), "/auth/google/callback", %{"code" => "c", "state" => q["state"]})
      assert redirected_to(conn, 302) == "/admin?signin=busy"
      Repo.query!("DROP TRIGGER no_new_admin_session")

      assert conn |> recycle() |> get("/admin/people") |> html_response(200) =~ "People"
    end

    test "back as the same account, not an admin: told" do
      u = google_user("g-ann")
      conn = round_trip(u, "g-ann")
      assert redirected_to(conn, 302) == "/admin?signin=not_admin"
    end

    test "the same return twice (a double tap, a retry): the second back to /admin, not the app" do
      # (not an admin: the first says so — the second can't be a second
      # sign-in that worked)
      u = google_user("g-ann")
      conn = u |> conn_for() |> get("/auth/google?admin=1")
      q = URI.decode_query(URI.parse(redirected_to(conn, 302)).query)
      google_says("g-ann")
      again = recycle(conn)

      _first =
        get(recycle(conn), "/auth/google/callback", %{"code" => "c", "state" => q["state"]})

      second = get(again, "/auth/google/callback", %{"code" => "c", "state" => q["state"]})
      assert redirected_to(second, 302) == "/admin"
    end

    test "cancelled at Google: back to /admin, told" do
      u = google_user("g-ann")
      conn = u |> conn_for() |> get("/auth/google?admin=1")
      conn = get(recycle(conn), "/auth/google/callback", %{"error" => "access_denied"})
      assert redirected_to(conn, 302) == "/admin?signin=failed"
    end

    test "each outcome in words on /admin" do
      u = google_user("g-ann")

      for {why, words} <- [
            {"other", "different account"},
            {"limit", "Too many tries"},
            {"failed", "Sign-in didn&#39;t work"},
            {"not_admin", "This account isn&#39;t the admin"}
          ] do
        assert u |> conn_for() |> get("/admin?signin=" <> why) |> html_response(200) =~ words, why
      end
    end
  end

  describe "what the admin can do" do
    test "the currency: saved with the form's token; the app's page carries it" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = u |> conn_for(60) |> get("/admin")
      token = token_from(html_response(conn, 200))

      conn =
        conn
        |> recycle()
        |> put_private(:plug_skip_csrf_protection, false)
        |> post_form("/admin/currency", %{"_csrf_token" => token, "currency" => "eur"})

      assert redirected_to(conn) == "/admin?saved=currency"
      assert Admin.currency() == "EUR"
      # (recorded, as every setting — round 9)
      assert [%{action: "setting", note: "currency"} | _] = Admin.actions()

      assert build_conn() |> get("/") |> html_response(200) =~
               ~s(<meta name="hoodride-currency" content="EUR">)
    end

    # (review round 2) prod builds the page ONCE, at start-up — before the
    # database: a currency baked in then was always USD, and a save never
    # reached the page
    test "the page built at start-up (prod) still carries the admin's currency, each request" do
      HoodrideWeb.PageController.prepare()
      on_exit(&HoodrideWeb.PageController.forget/0)

      meta = fn ->
        build_conn()
        |> get("/")
        |> html_response(200)
        |> then(&Regex.run(~r/hoodride-currency" content="([A-Z]{3})"/, &1))
        |> List.last()
      end

      assert meta.() == "USD"
      :ok = Admin.put_setting("currency", "EUR")
      assert meta.() == "EUR"
    end

    test "not a currency code: refused, nothing changed" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = u |> conn_for(60) |> get("/admin")
      token = token_from(html_response(conn, 200))

      conn =
        conn
        |> recycle()
        |> put_private(:plug_skip_csrf_protection, false)
        |> post_form("/admin/currency", %{"_csrf_token" => token, "currency" => "<b>"})

      assert redirected_to(conn) == "/admin?error=currency"
      assert Admin.currency() == "USD"
    end

    test "a crafted form (currency as a map, not text): refused like any bad code, never a crash" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = u |> conn_for(60) |> get("/admin")
      token = token_from(html_response(conn, 200))

      conn =
        conn
        |> recycle()
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post(
          "/admin/currency",
          "_csrf_token=" <> URI.encode_www_form(token) <> "&currency[x]=1"
        )

      assert redirected_to(conn) == "/admin?error=currency"
      assert Admin.currency() == "USD"
    end

    test "a form sent without its token (another site's): refused" do
      u = google_user("g-ann")
      make_admin("google:g-ann")

      # (Phoenix's test conn skips the check by default — on here, as live)
      assert_error_sent 403, fn ->
        u
        |> conn_for(60)
        |> put_private(:plug_skip_csrf_protection, false)
        |> post("/admin/currency", %{"currency" => "EUR"})
      end

      assert Admin.currency() == "USD"
    end

    test "the error log: a text file to download, never kept by a browser" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = u |> conn_for(60) |> get("/admin/log")
      assert response(conn, 200) =~ "Hood Ride error log"
      assert get_resp_header(conn, "content-type") |> hd() =~ "text/plain"
      assert get_resp_header(conn, "content-disposition") |> hd() =~ "attachment"
      assert get_resp_header(conn, "cache-control") == ["no-store"]
    end

    test "the server dashboard: LiveDashboard, its scripts and styles allowed by this page's nonce only" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      conn = u |> conn_for(60) |> get("/admin/dashboard/home")
      body = html_response(conn, 200)
      [csp] = get_resp_header(conn, "content-security-policy")
      [_, nonce] = Regex.run(~r/'nonce-([^']+)'/, csp)
      assert body =~ ~s(nonce="#{nonce}")
      assert csp =~ "frame-ancestors 'none'"

      # a way back to the panel in its menu (its official additional pages:
      # HoodrideWeb.DashboardBackPage) — and that page goes straight there
      assert body =~ "← Admin"
      back = conn |> recycle() |> get("/admin/dashboard/admin")
      assert redirected_to(back) == "/admin"

      # never kept by a browser or proxy (its page carries the session —
      # review round 5)
      assert get_resp_header(conn, "cache-control") == ["no-store"]

      # its icon font inline (data:) — the journey saw it refused
      assert csp =~ "font-src 'self' data:"

      # …and only there: the app's own page has neither
      [app_csp] = build_conn() |> get("/") |> get_resp_header("content-security-policy")
      refute app_csp =~ "nonce-"
      refute app_csp =~ "font-src 'self' data:"
    end
  end

  describe "the dashboard's pages" do
    test "the request logger is off (it needs a plug the app doesn't run)" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      {conn, :ok} = AdminAuth.open(init_test_session(build_conn(), %{}), u)

      body =
        conn
        |> recycle()
        |> init_test_session(session(u, get_session(conn)))
        |> get("/admin/dashboard/home")
        |> html_response(200)

      refute body =~ "request_logger"
    end
  end

  describe "the /live socket itself: only for an open admin session (review round 3)" do
    # (LiveView's own socket accepts any connect; on_mount runs only when a
    # page joins — strangers could hold thousands of idle connections)
    test "the endpoint's /live is the admin socket, which refuses anyone without an admin session" do
      {_path, mod, _opts} =
        Enum.find(HoodrideWeb.Endpoint.__sockets__(), fn {path, _, _} -> path == "/live" end)

      assert mod == HoodrideWeb.AdminLiveSocket

      u = google_user("g-ann")
      make_admin("google:g-ann")
      socket = %Phoenix.Socket{}
      assert :error = mod.connect(%{}, socket, %{session: %{}})
      assert :error = mod.connect(%{}, socket, %{session: session(u)})
      assert :error = mod.connect(%{}, socket, %{session: nil})

      {conn, :ok} = AdminAuth.open(init_test_session(build_conn(), %{}), u)
      assert {:ok, _} = mod.connect(%{}, socket, %{session: session(u, get_session(conn))})

      # an admin session over its 8 hours: refused
      now = System.os_time(:second)
      old = AdminAuth.new_session("google:g-ann", now - 8 * 3600 - 1, now - 60)
      assert :error = mod.connect(%{}, socket, %{session: session(u, %{"admin_token" => old})})

      # ANOTHER admin's open session, with Ann signed in: refused
      bob = google_user("g-bob")
      make_admin("google:g-bob")
      bobs = AdminAuth.new_session("google:g-bob", now, now)
      assert :error = mod.connect(%{}, socket, %{session: session(u, %{"admin_token" => bobs})})

      assert {:ok, _} =
               mod.connect(%{}, socket, %{session: session(bob, %{"admin_token" => bobs})})
    end
  end

  describe "the dashboard's live connection is wired to the admin check (the router)" do
    # (LiveViewTest would need another test library — the router's own
    # account of the route says the same: its live session runs
    # AdminAuth.on_mount at every mount, behind the admin pipeline)
    test "every dashboard page: the admin pipeline in front, AdminAuth.on_mount in its live session" do
      for page <- ["home", "os_mon", "processes", "ets"] do
        info =
          Phoenix.Router.route_info(
            HoodrideWeb.Router,
            "GET",
            "/admin/dashboard/" <> page,
            "localhost"
          )

        assert info.pipe_through == [:admin_page, :admin_only], page
        {_view, _action, _opts, live_session} = info.phoenix_live_view
        hooks = live_session.extra.on_mount
        ours = &HoodrideWeb.AdminAuth.on_mount/4
        assert Enum.any?(hooks, fn h -> h.function == ours end), page
      end
    end
  end

  describe "the dashboard's live connection (on_mount)" do
    test "an open admin time: let through; anyone else: sent to /admin" do
      u = google_user("g-ann")
      make_admin("google:g-ann")
      now = System.os_time(:second)

      with_token = fn identity, at, seen ->
        session(u, %{"admin_token" => AdminAuth.new_session(identity, at, seen)})
      end

      good = with_token.("google:g-ann", now - 60, now - 60)
      socket = %Phoenix.LiveView.Socket{private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}}}
      assert {:cont, _} = AdminAuth.on_mount(:default, %{}, good, socket)

      # (8 hours: alone — making another session sweeps one that old)
      over = with_token.("google:g-ann", now - 8 * 3600 - 1, now - 60)

      assert {:halt, %{redirected: {:redirect, %{to: "/admin"}}}} =
               AdminAuth.on_mount(:default, %{}, over, socket)

      for bad <- [
            session(u),
            with_token.("google:g-ann", now - 4000, now - 61 * 60),
            with_token.("google:someone-else", now - 60, now - 60),
            # another ADMIN's open session, Ann signed in
            (fn ->
               make_admin("google:g-carl")
               with_token.("google:g-carl", now - 60, now - 60)
             end).(),
            Map.put(good, "admin_token", "made-up"),
            %{}
          ] do
        assert {:halt, s} = AdminAuth.on_mount(:default, %{}, bad, socket)
        assert {:redirect, %{to: "/admin"}} = s.redirected
      end
    end
  end
end
