defmodule HoodrideWeb.AdminAdminsTest do
  # Admin batch 2, part 1 (owner, 2026-12-11): the Admins page — who the
  # admins are, and removing one (Phoenix's "sudo mode": a fresh Google
  # confirmation within 10 minutes; never the last admin), every removal
  # recorded (OWASP: log administrative actions); the panel's page menu;
  # and the server's emergency command (Hoodride.Release).
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Admin, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("admin_actions")
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)
    :ok
  end

  defp google_user(sub, name) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: name})
    :ok = Accounts.agree_to_terms(u.id)
    Accounts.get_user(u.id)
  end

  defp make_admin(identity, ago \\ 0),
    do:
      Repo.insert_all("admins", [
        %{identity: identity, inserted_at: System.os_time(:second) - ago}
      ])

  # signed in, the admin time opened `opened_ago` seconds ago (Google's
  # confirmation then), used just now
  defp conn_for(u, opened_ago) do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:" <> u.provider_id, now - opened_ago, now)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("terms_version", Hoodride.Terms.version())
      |> Map.put("admin_token", token)

    init_test_session(build_conn(), session)
  end

  defp token_from(html),
    do: Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html) |> List.last()

  defp post_form(conn, path, fields) do
    conn
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post(path, URI.encode_query(fields))
  end

  # the Admins page, then its Remove form for `identity` posted
  defp remove(conn, identity) do
    # (the page's response conn: it carries the session cookie on)
    conn = get(conn, "/admin/admins")
    html = html_response(conn, 200)

    post_form(recycle(conn), "/admin/admins/remove", %{
      "_csrf_token" => token_from(html),
      "identity" => identity
    })
  end

  describe "who the admins are (Hoodride.Admin)" do
    test "each admin with the account's name and photo, and since when — oldest first" do
      _ = google_user("g-ann", "Ann")
      _ = google_user("g-bo", "Bo")
      make_admin("google:g-bo", 100)
      make_admin("google:g-ann", 500)

      assert [
               %{identity: "google:g-ann", name: "Ann", since: s1},
               %{identity: "google:g-bo", name: "Bo", since: s2}
             ] =
               Admin.admins()

      assert s1 < s2
    end

    test "an admin whose account is gone: still listed (so it can be removed), no name" do
      make_admin("google:g-gone")
      assert [%{identity: "google:g-gone", name: nil}] = Admin.admins()
    end
  end

  describe "removing an admin (Hoodride.Admin.remove_admin)" do
    test "removed — and recorded: who, whom, when" do
      make_admin("google:a")
      make_admin("google:b")
      assert Admin.remove_admin("google:b", "google:a") == :ok
      refute Admin.admin?("google:b")

      assert [%{action: "remove_admin", by: "google:a", target: "google:b", at: at}] =
               Admin.actions()

      assert_in_delta at, System.os_time(:second), 5
    end

    test "never the last admin — nobody locks the site out by accident" do
      make_admin("google:a")
      # (an admin removed meanwhile, from a page opened before)
      assert Admin.remove_admin("google:a", "google:gone") == :last
      assert Admin.admin?("google:a")
      assert Admin.actions() == []
    end

    # (owner, 2026-12-29) never yourself — another admin removes you: a tap
    # can't lock you out of your own panel
    test "never yourself: nothing removed, nothing recorded" do
      make_admin("google:a")
      make_admin("google:b")
      assert Admin.remove_admin("google:a", "google:a") == :self
      assert Admin.admin?("google:a")
      assert Admin.actions() == []
    end

    test "two admins removing each other at the same moment: one stays" do
      make_admin("google:a")
      make_admin("google:b")

      results =
        [{"google:a", "google:b"}, {"google:b", "google:a"}]
        |> Enum.map(fn {who, by} -> Task.async(fn -> Admin.remove_admin(who, by) end) end)
        |> Task.await_many()

      assert Enum.sort(results) == [:last, :ok]
      assert length(Admin.admins()) == 1
    end

    test "not an admin: nothing removed, nothing recorded" do
      make_admin("google:a")
      make_admin("google:b")
      assert Admin.remove_admin("google:nobody", "google:a") == :none
      assert length(Admin.admins()) == 2
      assert Admin.actions() == []
    end
  end

  describe "the Admins page" do
    test "lists the admins — name, since when — each with Remove but your own; the page menu marks Admins" do
      ann = google_user("g-ann", "Ann")
      _ = google_user("g-bo", "Bo")
      make_admin("google:g-ann", 500)
      make_admin("google:g-bo", 100)

      body = ann |> conn_for(60) |> get("/admin/admins") |> html_response(200)
      assert body =~ "Ann"
      assert body =~ "Bo"
      # (owner, 2026-12-29) Remove on Bo's row only — never your own; its
      # button red, naming whom (as Ban, Reject, Take back approval)
      assert [_] = Regex.scan(~r{action="/admin/admins/remove"}, body)
      assert body =~ ~s(<input type="hidden" name="identity" value="google:g-bo">)
      refute body =~ ~s(name="identity" value="google:g-ann")

      assert body =~
               ~s(<button type="submit" class="admin-button admin-danger">Remove as admin: <bdi>Bo</bdi></button>)

      # (the only admin: no Remove at all — it could only be refused)
      Repo.delete_all("admins")
      make_admin("google:g-ann", 500)
      body = ann |> conn_for(60) |> get("/admin/admins") |> html_response(200)
      refute body =~ ~s(action="/admin/admins/remove")
      # the menu: Home and Admins, this page marked
      [nav] = Regex.run(~r{<nav class="admin-nav".*?</nav>}s, body)
      assert nav =~ ~s(href="/admin")
      assert nav =~ ~r{<a href="/admin/admins" aria-current="page"}
    end

    test "the home page's menu marks Home" do
      ann = google_user("g-ann", "Ann")
      make_admin("google:g-ann")
      body = ann |> conn_for(60) |> get("/admin") |> html_response(200)
      [nav] = Regex.run(~r{<nav class="admin-nav".*?</nav>}s, body)
      assert nav =~ ~r{<a href="/admin" aria-current="page"}
    end

    test "not an open admin time: no Admins page" do
      ann = google_user("g-ann", "Ann")
      make_admin("google:g-ann")

      conn =
        build_conn()
        |> init_test_session(Hoodride.TestHelpers.session_for(ann.id))
        |> get("/admin/admins")

      assert redirected_to(conn) == "/admin"
    end

    test "Remove sent for yourself: refused, nothing removed" do
      ann = google_user("g-ann", "Ann")
      _ = google_user("g-bo", "Bo")
      make_admin("google:g-ann")
      make_admin("google:g-bo")
      conn = ann |> conn_for(5 * 60) |> get("/admin/admins")
      html = html_response(conn, 200)

      conn =
        post_form(recycle(conn), "/admin/admins/remove", %{
          "_csrf_token" => token_from(html),
          "identity" => "google:g-ann"
        })

      assert redirected_to(conn) == "/admin/admins"
      assert Admin.admin?("google:g-ann")
      assert Admin.actions() == []
    end

    # (test-gap review, 2026-12-29) yourself, the Google confirmation old:
    # refused at once — never sent to confirm with Google for an action
    # that can only be refused
    test "Remove sent for yourself, no recent confirmation: refused — never asked to confirm" do
      ann = google_user("g-ann", "Ann")
      _ = google_user("g-bo", "Bo")
      make_admin("google:g-ann")
      make_admin("google:g-bo")
      conn = ann |> conn_for(11 * 60) |> get("/admin/admins")
      html = html_response(conn, 200)

      conn =
        post_form(recycle(conn), "/admin/admins/remove", %{
          "_csrf_token" => token_from(html),
          "identity" => "google:g-ann"
        })

      assert redirected_to(conn) == "/admin/admins"
      refute get_session(conn, :admin_return)
      assert Admin.admin?("google:g-ann")
    end

    test "Remove within 10 minutes of confirming with Google: removed, told" do
      ann = google_user("g-ann", "Ann")
      _ = google_user("g-bo", "Bo")
      make_admin("google:g-ann")
      make_admin("google:g-bo")

      conn = ann |> conn_for(5 * 60) |> remove("google:g-bo")
      assert redirected_to(conn) == "/admin/admins?removed=1"
      refute Admin.admin?("google:g-bo")
    end

    # (round 39) "Continue with Google" from an open panel (Remove, after
    # 10 minutes) — Google refused, another account, too many tries: back
    # on the panel, told so (it used to land on Home saying nothing)
    test "back from a confirmation that didn't work, the panel still open: told why, as the sign-in page would" do
      ann = google_user("g-ann", "Ann")
      make_admin("google:g-ann")

      for {why, says} <- [
            {"other", "Google came back with a different account"},
            {"limit", "Too many tries"},
            {"failed", "Sign-in didn&#39;t work"}
          ] do
        page = ann |> conn_for(11 * 60) |> get("/admin?signin=" <> why) |> html_response(200)
        assert page =~ "Today (\u2068UTC\u2069)", why
        assert page =~ says, why
      end

      plain = ann |> conn_for(11 * 60) |> get("/admin") |> html_response(200)

      for says <- ["Google came back", "Too many tries", "Sign-in didn&#39;t work"],
          do: refute(plain =~ says)
    end

    # (round 39: the controller's last way, untested) someone no longer an
    # admin — another admin removed them meanwhile, or a made-up one: back
    # to the list, no note, nobody removed
    test "Remove of someone not an admin (any more): back to the list, nothing removed" do
      ann = google_user("g-ann", "Ann")
      _ = google_user("g-bo", "Bo")
      make_admin("google:g-ann")
      make_admin("google:g-bo")

      conn = ann |> conn_for(5 * 60) |> remove("google:nobody")
      assert redirected_to(conn) == "/admin/admins"
      assert Admin.admin?("google:g-ann") and Admin.admin?("google:g-bo")
      refute Enum.any?(Admin.actions(), &(&1.action == "remove_admin"))
    end

    # (review round 3) approvals on: an admin counted as approved only as an
    # admin — removed, their connections told to reconnect, checked again
    test "removed, with approvals for everyone: their connections told to reconnect" do
      ann = google_user("g-ann", "Ann")
      bo = google_user("g-bo", "Bo")
      make_admin("google:g-ann")
      make_admin("google:g-bo")
      :ok = Hoodride.Approvals.set_mode("everyone", "google:g-ann")
      on_exit(fn -> Hoodride.Repo.delete_all("settings") && Admin.forget_settings() end)
      HoodrideWeb.Endpoint.subscribe("user_socket:#{bo.id}")
      conn = ann |> conn_for(5 * 60) |> remove("google:g-bo")
      assert redirected_to(conn) == "/admin/admins?removed=1"
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 1_000
    end

    # Phoenix's sudo mode (phx.gen.auth: require_sudo_mode, 10 minutes)
    test "Remove later than 10 minutes after confirming: asked to confirm with Google (a link), then back here — nothing removed yet" do
      ann = google_user("g-ann", "Ann")
      _ = google_user("g-bo", "Bo")
      make_admin("google:g-ann")
      make_admin("google:g-bo")

      conn = ann |> conn_for(11 * 60) |> remove("google:g-bo")
      # (our own page, not on to Google: CSP form-action covers a form's
      # redirects — Chrome refused it; adminadmins.mjs, round 38)
      assert redirected_to(conn) == "/admin/admins?confirm=1"
      assert get_session(conn, :admin_return) == "/admin/admins?confirmed=1"
      assert Admin.admin?("google:g-bo")

      page = ann |> conn_for(11 * 60) |> get("/admin/admins?confirm=1") |> html_response(200)
      assert page =~ "Confirm it&#39;s you with Google, then tap Remove again."

      assert page =~
               ~s(<p data-asks><a class="admin-button" href="/auth/google?admin=1">Continue with Google</a>)

      refute ann |> conn_for(11 * 60) |> get("/admin/admins") |> html_response(200) =~
               "Continue with Google"

      # (round 23) its time noted too — and back from Google with THIS
      # session: the page it asked for (no time: always /admin)
      at = get_session(conn, :admin_return_at)
      assert is_integer(at) and abs(System.os_time(:second) - at) <= 5

      back =
        build_conn()
        |> init_test_session(%{
          admin_return: get_session(conn, :admin_return),
          admin_return_at: at
        })
        |> AdminAuth.after_sign_in(ann)

      assert redirected_to(back) == "/admin/admins?confirmed=1"
    end

    # (owner, 2026-12-29: "can this be tested?") two admins removing each
    # other at the same instant, through the page: Ann past her admin check,
    # Bo's removal of her lands first — hers refused, Bo stays; she's no
    # longer an admin, so her next page is /admin's sign-in, no panel
    test "two admins removing each other at once, on the page: one stays, the other is out" do
      ann = google_user("g-ann", "Ann")
      _ = google_user("g-bo", "Bo")
      make_admin("google:g-ann")
      make_admin("google:g-bo")
      on_exit(&Hoodride.RaceHooks.clear/0)

      Hoodride.RaceHooks.set(:removing_admin, fn ->
        Hoodride.RaceHooks.clear()
        assert Admin.remove_admin("google:g-ann", "google:g-bo") == :ok
      end)

      conn = ann |> conn_for(60) |> remove("google:g-bo")
      assert redirected_to(conn) == "/admin/admins?error=last"
      assert [%{identity: "google:g-bo"}] = Admin.admins()

      assert [%{action: "remove_admin", by: "google:g-bo", target: "google:g-ann"}] =
               Admin.actions()

      next = conn |> recycle() |> get("/admin/admins?error=last")
      assert redirected_to(next) == "/admin"
      home = next |> recycle() |> get("/admin") |> html_response(200)
      refute home =~ "Server dashboard"
      # her admin session ended for good (its row deleted — the cookie's
      # token, left there, opens nothing: AdminAuth.let_go/1), an admin
      # again or not
      make_admin("google:g-ann")
      assert next |> recycle() |> get("/admin/people") |> redirected_to() == "/admin"
    end

    test "the only admin, Remove sent for yourself: refused — still an admin" do
      ann = google_user("g-ann", "Ann")
      make_admin("google:g-ann")
      conn = ann |> conn_for(60) |> remove("google:g-ann")
      assert redirected_to(conn) == "/admin/admins"
      assert Admin.admin?("google:g-ann")
    end

    # (test-gap review) an admin whose account is gone: named so on the
    # confirm button — never an empty one
    # (review of 2026.12.6 — the Updates page's, found here too: the other
    # admin removed while this one was at Google) "tap Remove again" only
    # with a Remove to tap
    test "'tap Remove again' only with someone to remove" do
      ann = google_user("g-ann", "Ann")
      _ = google_user("g-bo", "Bo")
      make_admin("google:g-ann")
      make_admin("google:g-bo")

      says = fn query ->
        html = ann |> conn_for(60) |> get("/admin/admins?" <> query) |> html_response(200)
        {html =~ "tap Remove again", html =~ ~s(action="/admin/admins/remove")}
      end

      for q <- ["confirmed=1", "confirm=1"], do: assert(says.(q) == {true, true}, q)
      assert Admin.remove_admin("google:g-bo", "google:g-ann") == :ok
      for q <- ["confirmed=1", "confirm=1"], do: assert(says.(q) == {false, false}, q)
    end

    test "an admin with no account: the confirm button says so" do
      ann = google_user("g-ann", "Ann")
      make_admin("google:g-ann", 500)
      make_admin("google:g-gone")
      body = ann |> conn_for(60) |> get("/admin/admins") |> html_response(200)
      assert body =~ ">Remove as admin: <bdi>No account</bdi></button>"
    end

    test "a removed admin's open admin time ends at their next page" do
      ann = google_user("g-ann", "Ann")
      bo = google_user("g-bo", "Bo")
      make_admin("google:g-ann")
      make_admin("google:g-bo")
      bo_conn = conn_for(bo, 60)

      assert ann |> conn_for(60) |> remove("google:g-bo") |> redirected_to() ==
               "/admin/admins?removed=1"

      assert bo_conn |> get("/admin/admins") |> redirected_to() == "/admin"
    end

    test "a crafted identity (not text): refused, nothing removed" do
      ann = google_user("g-ann", "Ann")
      make_admin("google:g-ann")
      make_admin("google:g-bo")
      conn = ann |> conn_for(60) |> get("/admin/admins")
      html = html_response(conn, 200)

      conn =
        conn
        |> recycle()
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post("/admin/admins/remove", "_csrf_token=#{token_from(html)}&identity[x]=1")

      assert redirected_to(conn) == "/admin/admins"
      assert length(Admin.admins()) == 2
    end
  end

  describe "after confirming with Google, back where the admin was (AdminAuth.after_sign_in)" do
    test "the page it asked for — only the panel's own pages" do
      assert AdminAuth.return_to("/admin/admins?confirmed=1") == "/admin/admins?confirmed=1"
      assert AdminAuth.return_to(nil) == "/admin"
      assert AdminAuth.return_to("https://evil.example/admin") == "/admin"
      assert AdminAuth.return_to("//evil.example") == "/admin"
      assert AdminAuth.return_to("/admin/../x") == "/admin"
      assert AdminAuth.return_to("/elsewhere") == "/admin"
    end

    # (review round 22) a confirmation started, then abandoned at Google: the
    # page it asked for is kept only that long (the sudo window) — hours
    # later, a normal sign-in said "Confirmed — tap Remove again."
    test "the page it asked for, only within the confirmation's time" do
      ann = google_user("g-ann", "Ann")
      make_admin("google:g-ann")
      now = System.os_time(:second)

      back = fn at ->
        build_conn()
        |> init_test_session(%{admin_return: "/admin/admins?confirmed=1", admin_return_at: at})
        |> AdminAuth.after_sign_in(ann)
        |> redirected_to()
      end

      assert back.(now - 60) == "/admin/admins?confirmed=1"
      assert back.(now - div(Hoodride.Limits.admin_sudo_ms(), 1000) - 60) == "/admin"
      assert back.(nil) == "/admin"
    end
  end

  describe "the server's emergency command (deploy/admin_remove.sh → Hoodride.Release)" do
    # each admin by a short code made from who they are — never a place in
    # the list: the list can change between reading it and removing (a
    # hacked admin removing another in the panel meanwhile made "number 2"
    # someone else: review round 1)
    test "with no code: the admins, each with their name and code" do
      _ = google_user("g-ann", "Ann")
      make_admin("google:g-ann", 100)
      make_admin("google:g-gone", 50)
      out = Hoodride.Release.admin_list()
      ann = Hoodride.Release.admin_code("google:g-ann")
      assert ann =~ ~r/\A[0-9a-f]{8}\z/
      assert out =~ ~r/^Ann — admin since \S+ — code #{ann}$/m

      assert out =~
               ~r/^\(no account\) — admin since \S+ — code #{Hoodride.Release.admin_code("google:g-gone")}$/m
    end

    test "a code: that admin removed — even the last (an emergency: then a new admin link)" do
      make_admin("google:g-ann")
      out = Hoodride.Release.admin_remove(Hoodride.Release.admin_code("google:g-ann"))
      assert out =~ "Removed"
      assert out =~ "hoodride-admin-link"
      assert Admin.admins() == []
      assert [%{action: "remove_admin", by: "server", target: "google:g-ann"}] = Admin.actions()
    end

    test "the list changed meanwhile: the code still names the same admin, never another" do
      make_admin("google:g-ann", 100)
      make_admin("google:g-bo", 50)
      bo = Hoodride.Release.admin_code("google:g-bo")
      # Ann removed elsewhere (the panel) between the list and the command
      :ok = Admin.remove_admin_from_server("google:g-ann")
      assert Hoodride.Release.admin_remove(bo) =~ "Removed"
      assert Admin.admins() == []
      make_admin("google:g-ann")
      assert Hoodride.Release.admin_remove(bo) =~ "No admin"
      assert length(Admin.admins()) == 1
    end

    # (round 40: the two other answers)
    test "no admins: says so, and how to make one" do
      assert Hoodride.Release.admin_list() =~
               "No admins. Make one: sudo /usr/local/sbin/hoodride-admin-link"
    end

    test "a code with admins left: removed — no 'make one'" do
      make_admin("google:g-ann", 100)
      make_admin("google:g-bo", 50)
      out = Hoodride.Release.admin_remove(Hoodride.Release.admin_code("google:g-bo"))
      assert out =~ "Removed"
      refute out =~ "No admins left"
      assert [%{identity: "google:g-ann"}] = Admin.admins()
    end

    test "a code that isn't one: nothing removed" do
      make_admin("google:g-ann")

      for bad <- ["1", "0", "x", "", "1; rm", "ZZZZZZZZ", "00000000"] do
        assert Hoodride.Release.admin_remove(bad) =~ "No admin"
      end

      assert length(Admin.admins()) == 1
    end

    test "the helper: an eval VM of its own (never rpc), the code passed as data, never as Elixir" do
      sh = File.read!("deploy/admin_remove.sh")
      refute sh =~ " rpc "
      assert sh =~ ~s|RELEASE_COOKIE="$(openssl rand -hex 32)"|
      # the code reaches Elixir through the environment, checked there
      assert sh =~ "HOODRIDE_ADMIN_CODE"

      assert sh =~
               "Hoodride.Release.admin_remove(System.get_env(\"HOODRIDE_ADMIN_CODE\", \"\"))"
    end
  end
end
