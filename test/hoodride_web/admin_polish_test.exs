defmodule HoodrideWeb.AdminPolishTest do
  # The admin panel's look after the owner's screenshots (2026-12-12):
  # "Reject" (was "Turn down" — Mastodon's Approve / Reject), "Reported by
  # 1 person / 2 people" (was "Reported by: 1"), the Today card saying its
  # day is UTC's and refreshing itself (Shopify's 60 s, only while seen —
  # MDN's Page Visibility example), from GET /admin/stats.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Admin, Approvals, Repo, Reports}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("admin_actions")
    Repo.delete_all("ride_counts")
    Repo.delete_all("reports")
    Repo.delete_all("settings")
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    Repo.insert_all("admins", [%{identity: "google:g-ann", inserted_at: System.os_time(:second)}])
    {:ok, bo} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-bo", name: "Bo"})
    {:ok, cy} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-cy", name: "Cy"})

    {:ok, dee} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dee", name: "Dee"})

    %{ann: Accounts.get_user(ann.id), bo: bo, cy: cy, dee: dee}
  end

  defp admin_conn(u) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:" <> u.provider_id, now, now))

    init_test_session(build_conn(), session)
  end

  # (cleanup batch — Apple's "Adjusting the Text Size", WebKit 178383:
  # iPhone Safari enlarges text on turning sideways unless told 100% — still
  # zoomable) the panel and the app both lock it at 100%
  test "text kept at its own size on a phone turned sideways (text-size-adjust 100%)" do
    for f <- ["priv/static/admin.css", "priv/static/styles.css"] do
      css = File.read!(f)

      assert css =~
               ~r/html\s*\{[^}]*-webkit-text-size-adjust:\s*100%;[^}]*text-size-adjust:\s*100%;/,
             f
    end
  end

  test "the Today card says its day is UTC's and how often it refreshes", %{ann: ann} do
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)
    assert body =~ "<h2>Today (\u2068UTC\u2069)</h2>"
    assert body =~ ~s(data-refresh-ms="#{Hoodride.Limits.admin_stats_refresh_ms()}")
    # (every number the refresh fills, by the key its answer has — one
    # mistyped, that number never refreshed: round 37)
    for k <- ~w(accounts drivers_online rides_today rides_week requests_waiting),
        do: assert(body =~ ~s(data-stat="#{k}"), k)

    assert body =~ ~s(data-wait-ms="#{Hoodride.Limits.admin_stats_wait_ms()}")
  end

  test "GET /admin/stats: the same counts as JSON, for an admin only", %{ann: ann, bo: bo} do
    Repo.insert_all("ride_counts", [%{day: Date.to_iso8601(Date.utc_today()), rides: 4}])
    # (asked as admin.js asks: for JSON — the panel's pages took HTML only,
    # every refresh refused, 406: round 37)
    stats =
      ann
      |> admin_conn()
      |> put_req_header("accept", "application/json")
      |> get("/admin/stats")
      |> json_response(200)

    assert stats["rides_today"] == 4
    assert stats["accounts"] >= 2

    for k <- ~w(accounts drivers_online rides_today rides_week requests_waiting),
        do: assert(is_integer(stats[k]), k)

    # (not an admin: the panel's sign-in, never the numbers)
    conn = bo |> admin_conn() |> get("/admin/stats")
    assert redirected_to(conn) == "/admin"

    # (signed out of the panel: sent to its page — nothing answered)
    conn =
      build_conn()
      |> init_test_session(Hoodride.TestHelpers.session_for(ann.id))
      |> put_req_header("accept", "application/json")
      |> get("/admin/stats")

    assert redirected_to(conn) == "/admin"
  end

  test "Approvals: Reject (never Turn down); the Activity says Rejected", %{ann: ann, bo: bo} do
    :ok = Approvals.set_mode("drivers", "google:g-ann")
    :ok = Approvals.apply(bo.id)
    body = ann |> admin_conn() |> get("/admin/approvals") |> html_response(200)
    assert body =~ ">Reject</summary>"
    # (owner, 2026-12-19: the button names whom it's about)
    assert body =~ ">Reject <bdi>Bo</bdi></button>"
    refute body =~ "Turn down"

    :ok = Approvals.reject(bo.id, nil, "google:g-ann")
    activity = ann |> admin_conn() |> get("/admin/activity") |> html_response(200)
    assert activity =~ "Rejected"
    refute activity =~ "Turned down"
  end

  test "Reports: 'Reported by 1 person', 'Reported by 2 people'", %{
    ann: ann,
    bo: bo,
    cy: cy,
    dee: dee
  } do
    :ok = Reports.report(cy.id, bo.id, "scam", nil)
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    assert body =~ "Reported by 1 person"
    refute body =~ "Reported by:"

    :ok = Reports.report(dee.id, bo.id, "scam", nil)
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    assert body =~ "Reported by 2 people"
  end

  # (owner, 2026-12-12; Shopify / WordPress Site Icon: the current picture
  # beside its picker) the Look card shows what's in use; "Roughly how a
  # shared link looks" — one generic card (X dropped its own preview as
  # inaccurate), picture · address · title · line, as the page sends them
  describe "the Look card's previews" do
    setup do
      on_exit(fn -> File.rm_rf!(Hoodride.BrandFiles.dir()) end)
      :ok
    end

    defp look(u), do: u |> admin_conn() |> get("/admin") |> html_response(200)

    defp png(w, h),
      do:
        <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, "IHDR", w::32, h::32, 8, 6, 0, 0, 0>> <>
          :binary.copy(<<0>>, 100)

    test "the app's own pictures shown when none is set", %{ann: ann} do
      body = look(ann)
      assert body =~ ~r{<img[^>]*id="logo-current"[^>]*src="/icon-192\.png}
      assert body =~ ~r{<img[^>]*id="preview-current"[^>]*src="/og\.png\?vsn=}
      assert body =~ ~r{<img[^>]*id="share-image"[^>]*src="/og\.png\?vsn=}
    end

    test "the admin's pictures shown once saved", %{ann: ann} do
      :ok =
        Hoodride.BrandFiles.save_logo(
          Map.new([512, 192, 180, 32], &{&1, png(&1, &1)}),
          "google:g-ann"
        )

      :ok = Hoodride.BrandFiles.save_preview(png(1200, 630), "google:g-ann")
      body = look(ann)
      assert body =~ ~s(id="logo-current" src="#{Hoodride.BrandFiles.icon(192)}")
      assert body =~ ~s(id="preview-current" src="#{Hoodride.BrandFiles.preview()}")
      assert body =~ ~s(id="share-image" src="#{Hoodride.BrandFiles.preview()}")
    end

    test "the share card: the site's address, the name, the line — as text", %{ann: ann} do
      :ok = Hoodride.Brand.save_name("Ride Now", "google:g-ann")
      :ok = Hoodride.Brand.save_preview_line("Rides <b>& more</b>", "google:g-ann")
      body = look(ann)
      assert body =~ ~s(<span class="admin-share-host">#{HoodrideWeb.Endpoint.host()}</span>)
      # (and the saved name kept for a blank box — round 39)
      assert body =~
               ~s(<strong id="share-title" data-saved="Ride Now"><bdi>Ride Now</bdi></strong>)

      assert body =~
               ~s(<span id="share-line" data-default="Rides from your neighborhood">Rides &lt;b&gt;&amp; more&lt;/b&gt;</span>)

      assert body =~ "Roughly how a shared link looks"
    end

    test "the note: apps keep old previews — and Facebook's debugger to re-read", %{ann: ann} do
      body = look(ann)
      assert body =~ "Apps keep old previews for a while"
      assert body =~ ~s(href="https://developers.facebook.com/tools/debug/")
    end
  end

  # (round 37, two reviewers) the Today card's own refresh is the page
  # being watched, not the admin using it: it never restarts the idle clock
  # (OWASP: idle = no user activity; as LiveDashboard's check) — a panel
  # left open in front on an unlocked computer still closes after 15 minutes
  test "GET /admin/stats: answered, but the idle clock not restarted", %{ann: ann} do
    now = System.os_time(:second)
    token = AdminAuth.new_session("google:g-ann", now - 120, now - (AdminAuth.idle_s() - 5))

    conn =
      init_test_session(
        build_conn(),
        Hoodride.TestHelpers.session_for(ann.id) |> Map.put("admin_token", token)
      )

    stats = conn |> put_req_header("accept", "application/json") |> get("/admin/stats")
    assert json_response(stats, 200)["accounts"] >= 1
    [{_, _, _, seen}] = :ets.lookup(:admin_sessions, :crypto.hash(:sha256, token))
    assert seen == now - (AdminAuth.idle_s() - 5)
    refute AdminAuth.fresh?(%{"admin_token" => token}, ann, now + 10)

    # (an admin page is using it: the clock restarts)
    _ = conn |> get("/admin/people")
    [{_, _, _, seen}] = :ets.lookup(:admin_sessions, :crypto.hash(:sha256, token))
    assert seen >= now
  end

  # (round 38) admin.js's numbers from the server, as the refresh and wait
  # times: the refresh's spread (±20%), the preview JPEG's quality, the
  # logo's sizes (BrandFiles' own list — two copies drifted apart otherwise)
  test "admin.js's numbers come from the page: the refresh's spread, the JPEG quality, the logo sizes",
       %{ann: ann} do
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)
    assert body =~ ~s(data-spread="#{Hoodride.Limits.admin_stats_spread()}")
    assert body =~ ~s(data-quality="#{Hoodride.Limits.preview_jpeg_quality()}")
    assert body =~ ~s(data-sizes="#{Enum.join(Hoodride.BrandFiles.sizes(), " ")}")
    # (round 40: the home-screen size, drawn on white — one of the sizes)
    assert body =~ ~s(data-opaque="#{Hoodride.BrandFiles.opaque_size()}")
    assert Hoodride.BrandFiles.opaque_size() in Hoodride.BrandFiles.sizes()

    js = File.read!("priv/static/admin.js")
    refute js =~ "0.88"
    refute js =~ "[512, 192, 180, 32]"
    refute js =~ "0.8 + Math.random() * 0.4"
  end

  # (round 39) a save the database refused — from any card (Legal, Links,
  # Look, Approvals, Currency): said at the top of the page, as a flash —
  # not inside the Currency card, far from the card that was used
  test "a refused save: 'Couldn't save' at the top, not in the Currency card", %{ann: ann} do
    body = ann |> admin_conn() |> get("/admin?error=failed") |> html_response(200)
    [top, grid] = String.split(body, ~s(<div class="admin-grid">), parts: 2)
    assert top =~ "Couldn&#39;t save right now"
    refute grid =~ "Couldn&#39;t save right now"
  end

  # (round 41; owner's plan 2026-12-11: the color "in app + admin") the
  # panel's pages read the app's color sheet, before their own — whose
  # rules use it (the buttons; links and tabs on dark)
  test "the panel's pages use the admin's color: the app's color sheet, before admin.css", %{
    ann: ann
  } do
    :ok = Hoodride.Brand.save_accent("#66bb6a", "google:g-ann")
    body = ann |> admin_conn() |> get("/admin/people") |> html_response(200)
    # (the tag, its attributes in any order: round 46)
    [brand_at] =
      Regex.run(~r{<link\b[^>]*\bhref="/brand\.css\?c=66bb6a"[^>]*>}, body, return: :index)
      |> Enum.map(&elem(&1, 0))

    {admin_at, _} = :binary.match(body, ~s(href="/admin.css))
    assert brand_at < admin_at

    css = File.read!("priv/static/admin.css")
    # (admin.css never sets --accent itself: the color sheet's would be lost)
    refute css =~ ~r/--accent:\s*#/
    # (the rule's words, any spacing — the colors themselves: adminlook's
    # journey reads them off the page: round 44)
    assert css =~ ~r/background:\s*var\(--accent,\s*#ffc107\)/
    assert css =~ ~r/color:\s*var\(--accent-text,\s*#111\)/
  end

  # (round 42) a browser's maxlength counts UTF-16 code units (HTML; MDN:
  # "often but not always" characters), the server counts what's seen
  # (String.length): an emoji is 2, a flag 4 — a 30-letter name the server
  # takes stopped at 15. The name leaves the count to the server, whose
  # message says the limit; the longer boxes keep theirs (round 43)
  test "the Look's name: no browser limit that counts differently; its message says the limit", %{
    ann: ann
  } do
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)
    [input] = Regex.run(~r/<input name="name"[^>]*>/, body)
    refute input =~ "maxlength"

    for {f, n} <- [
          {"line", Hoodride.Limits.preview_chars()},
          {"operator", Hoodride.Limits.operator_chars()}
        ] do
      [input] = Regex.run(~r/<input name="#{f}"[^>]*>/, body)
      assert input =~ ~s(maxlength="#{n}"), f
    end

    refused = ann |> admin_conn() |> get("/admin?error=name") |> html_response(200)
    assert refused =~ "at most #{Hoodride.Limits.brand_chars()}"
    # (round 47: the rule it states is the server's — markup characters
    # refused; "letters, numbers and spaces" refused "Joe's Rides" for a
    # rule it didn't have, and took "Ride-Share!")
    assert refused =~ "characters, without &lt; &gt; &amp; ` { }, quote marks or backslashes."
    refute refused =~ "letters, numbers and spaces"
    assert :ok = Hoodride.Brand.save_name("Ride-Share (North)!", "google:g-ann")
    assert {:error, :name} = Hoodride.Brand.save_name("Joe's Rides", "google:g-ann")
    # (round 48) each character the message names: refused
    for c <- ["<", ">", "&", "`", "{", "}", "\"", "'", "\\"],
        do: assert({:error, :name} = Hoodride.Brand.save_name("Ride#{c}Share", "google:g-ann"), c)

    # (the server: what's seen, 30 — each flag one)
    name = String.duplicate("🇧🇷", Hoodride.Limits.brand_chars())
    assert String.length(name) == Hoodride.Limits.brand_chars()
    assert :ok = Hoodride.Brand.save_name(name, "google:g-ann")
  end
end
