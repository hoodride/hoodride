defmodule HoodrideWeb.AdminActivityTest do
  # The admin's numbers and activity (admin batch 2, parts 5–6 — owner,
  # 2026-12-11): the "Today" card first on Home (counts only); the Activity
  # tab under Admins — what admins did, newest first, with names (OWASP:
  # administrative actions are logged — and an admin can read them).
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Admin, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("admin_actions")
    Repo.delete_all("ride_counts")

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    Repo.insert_all("admins", [%{identity: "google:g-ann", inserted_at: System.os_time(:second)}])
    {:ok, bo} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-bo", name: "Bo"})
    %{ann: Accounts.get_user(ann.id), bo: bo}
  end

  defp admin_conn(u) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:" <> u.provider_id, now, now))

    init_test_session(build_conn(), session)
  end

  test "Home: the Today card first — the counts", %{ann: ann} do
    Repo.insert_all("ride_counts", [%{day: Date.to_iso8601(Date.utc_today()), rides: 4}])
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)

    [first | _] =
      Regex.scan(~r{<section class="admin-card"[^>]*>\s*<h2>(.*?)</h2>}s, body,
        capture: :all_but_first
      )

    assert first == ["Today (\u2068UTC\u2069)"]
    assert body =~ ~r{<span class="admin-stat-n"[^>]*>2</span>\s*<span[^>]*>Accounts</span>}
    assert body =~ ~r{<span class="admin-stat-n"[^>]*>4</span>\s*<span[^>]*>Rides today</span>}
  end

  # (round 47; OWASP Logging cheat sheet: "addition or deletion of users,
  # changes to privileges") someone made an admin with a one-time link —
  # the removals were in Activity, the addition never
  test "Activity: an admin added with a one-time link — recorded, with who", %{ann: ann, bo: bo} do
    code = Admin.new_claim_code()
    assert Admin.claim(code, "google:" <> bo.provider_id) == :ok
    body = ann |> admin_conn() |> get("/admin/activity") |> html_response(200)
    [rows] = Regex.run(~r{<ul class="admin-activity" data-paged>.*?</ul>}s, body)
    # (round 48: by the server — its one-time link, the owner's grant;
    # "Bo · Made admin · Bo" read as Bo making himself admin)
    assert rows =~ ~r/Server.*Made admin.*Bo/s
    refute rows =~ ~r/Bo.*Made admin.*Bo/s

    # (a used link, a made-up one: nothing more recorded)
    assert Admin.claim(code, "google:g-ann") == :invalid
    assert Admin.claim("not-a-code", "google:g-ann") == :invalid
    assert Repo.aggregate("admin_actions", :count) == 1

    # (one already an admin, with a good link: the link used, nothing
    # recorded — nothing was added)
    code2 = Admin.new_claim_code()
    assert Admin.claim(code2, "google:g-ann") == :ok
    assert Repo.aggregate("admin_actions", :count) == 1
  end

  # (round 48) the record refused (the database): the addition with it —
  # never an admin added without its line in Activity
  test "the record of an addition refused: nobody added, the link still good", %{bo: bo} do
    code = Admin.new_claim_code()

    Repo.query!(
      "CREATE TRIGGER refuse_log BEFORE INSERT ON admin_actions BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    assert_raise Exqlite.Error, fn -> Admin.claim(code, "google:" <> bo.provider_id) end
    refute Admin.admin?("google:" <> bo.provider_id)
    Repo.query!("DROP TRIGGER refuse_log")
    assert Admin.claim(code, "google:" <> bo.provider_id) == :ok
  end

  test "Activity: who did what to whom, newest first — names, the note escaped", %{ann: ann} do
    Admin.record!("google:g-ann", "ban", "google:g-bo", "Spam <b>x</b>")
    Admin.record!("server", "remove_admin", "google:g-gone")
    body = ann |> admin_conn() |> get("/admin/activity") |> html_response(200)
    assert body =~ ~r{<a href="/admin/admins" aria-current="page"}
    [rows] = Regex.run(~r{<ul class="admin-activity" data-paged>.*?</ul>}s, body)
    # newest first: the server's removal, then Ann's ban
    assert rows =~ ~r/Server.*Removed as admin.*Ann.*Banned.*Bo/s
    assert rows =~ "Spam &lt;b&gt;x&lt;/b&gt;"
  end

  describe "Community links on Home (Hoodride.Links)" do
    setup do
      Repo.delete_all("settings")
      Hoodride.Admin.forget_settings()
      on_exit(&Hoodride.Admin.forget_settings/0)
      :ok
    end

    defp token_from(html),
      do: Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html) |> List.last()

    defp save_links(ann, fields) do
      conn = ann |> admin_conn() |> get("/admin")
      token = token_from(html_response(conn, 200))

      conn
      |> recycle()
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post("/admin/links", URI.encode_query(Map.put(fields, "_csrf_token", token)))
    end

    test "the card: a box per network, today's filled in", %{ann: ann} do
      body = ann |> admin_conn() |> get("/admin") |> html_response(200)
      assert body =~ ~s(action="/admin/links")

      for k <- ~w(discord whatsapp telegram facebook instagram x tiktok youtube reddit website),
          do: assert(body =~ ~s(name="#{k}"))

      assert body =~ ~s(value="https://discord.gg/ehce7eGQFt")
    end

    test "saved: the app's page shows them; told", %{ann: ann} do
      conn = save_links(ann, %{"discord" => "", "telegram" => "https://t.me/ourhood"})
      assert redirected_to(conn) == "/admin?saved=links"
      page = build_conn() |> get("/") |> html_response(200)
      assert page =~ ~s(href="https://t.me/ourhood")
      refute page =~ "discord.gg"
    end

    test "one refused: nothing saved, told which", %{ann: ann} do
      conn =
        save_links(ann, %{"telegram" => "https://t.me/a", "instagram" => "https://evil.example"})

      assert redirected_to(conn) == "/admin?error=links&which=instagram"
      assert Hoodride.Links.current() == [{"discord", "https://discord.gg/ehce7eGQFt"}]
      body = conn |> recycle() |> get("/admin?error=links&which=instagram") |> html_response(200)
      assert body =~ "Instagram"
    end

    # (round 40) the Website box's name in the note: in the admin's
    # language, as its box's label is (round 38) — never the English word
    test "one refused, the Website box: its name in the admin's language", %{ann: ann} do
      conn = save_links(ann, %{"website" => "http://example.com"})
      assert redirected_to(conn) == "/admin?error=links&which=website"

      body =
        conn
        |> recycle()
        |> put_req_header("accept-language", "fr")
        |> get("/admin?error=links&which=website")
        |> html_response(200)

      assert body =~ "Site web"
      refute body =~ ~r/Website[ :]/
    end
  end

  # (round 8) a setting's key or an approvals mode: said in the admin's
  # language, never the code's English word
  test "Activity: settings and approval modes named in the admin's language", %{ann: ann} do
    Admin.record!("google:g-ann", "approval_mode", nil, "everyone")
    Admin.record!("google:g-ann", "setting", nil, "preview_image")

    body =
      ann
      |> admin_conn()
      |> put_req_header("accept-language", "de")
      |> get("/admin/activity")
      |> html_response(200)

    refute body =~ "&quot;everyone&quot;"
    refute body =~ "preview_image"
    # (the setting's row there, named — round 24: the refute alone passed
    # with no row at all)
    assert body =~ "<q><bdi>#{Hoodride.I18n.t("de", "Look")}</bdi></q>"
    # (and said in German — round 9)
    assert body =~ "<q><bdi>#{Hoodride.I18n.t("de", "Everyone")}</bdi></q>"
    refute Hoodride.I18n.t("de", "Everyone") == "Everyone"
    body = ann |> admin_conn() |> get("/admin/activity") |> html_response(200)
    assert body =~ "<q><bdi>Everyone</bdi></q>"
  end

  # (round 38: its length a number in Limits, not written in the page — and
  # Admin.actions/1's own default the same one; owner, 2026-12-19: a batch,
  # the rest by Show more — HoodrideWeb.AdminPagingQueuesTest)
  test "Activity: the newest admin_list_page, newest first", %{ann: ann} do
    n = Hoodride.Limits.admin_list_page()
    at = System.os_time(:second) - 1000

    Repo.insert_all(
      "admin_actions",
      for(
        i <- 0..n,
        do: %{at: at + i, by: "google:g-ann", action: "unban", target: "google:x-#{i}", note: nil}
      )
    )

    body = ann |> admin_conn() |> get("/admin/activity") |> html_response(200)
    [list] = Regex.run(~r{<ul class="admin-activity" data-paged>.*?</ul>}s, body)
    assert length(Regex.scan(~r/<li>/, list)) == n
    assert length(Admin.actions()) == n
    assert hd(Admin.actions()).target == "google:x-#{n}"
    refute list =~ "google:x-0"
  end

  test "Activity: nothing yet — said so", %{ann: ann} do
    body = ann |> admin_conn() |> get("/admin/activity") |> html_response(200)
    assert body =~ "Nothing yet."
  end

  # (privacy: the log names accounts — "google:…" — so it isn't kept for
  # ever; GDPR's storage limitation: a set time, then the daily pass)
  test "the log is kept a year, then the daily pass deletes it" do
    :ok = Admin.record!("google:g-ann", "ban", "google:g-bo", "spam")
    :ok = Admin.record!("google:g-ann", "unban", "google:g-bo")
    keep_s = div(Hoodride.Limits.admin_log_keep_ms(), 1000)
    old = System.os_time(:second) - keep_s - 60
    Repo.query!("UPDATE admin_actions SET at = ?1 WHERE action = 'ban'", [old])
    assert {:ok, _} = Hoodride.TokenPrune.daily()
    assert [%{action: "unban"}] = Admin.actions()
  end

  # (owner, 2026-12-12) the exact moment for the browser to show in the
  # admin's own zone (admin.js); without script, the day labeled UTC — it
  # was the UTC day, unlabeled: an evening in California read as tomorrow
  test "dates: the exact moment for the reader's zone; the UTC day, labeled, without script" do
    at = DateTime.to_unix(~U[2026-12-12 02:30:00Z])

    assert HoodrideWeb.AdminPage.date(at) ==
             ~s(<time datetime="2026-12-12T02:30:00Z">2026-12-12 UTC</time>)

    assert HoodrideWeb.AdminPage.date(~N[2026-12-12 02:30:00]) ==
             ~s(<time datetime="2026-12-12T02:30:00Z">2026-12-12 UTC</time>)
  end
end
