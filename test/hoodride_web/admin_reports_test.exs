defmodule HoodrideWeb.AdminReportsTest do
  # The admin's Reports page (admin batch 2, part 4 — Hoodride.Reports):
  # each reported person once — how many different people reported them,
  # each report (who, why, the details, when) — Ban (a reason, as on
  # People) or Dismiss; the menu's badge.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Moderation, Reports, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    Repo.insert_all("admins", [%{identity: "google:g-ann", inserted_at: System.os_time(:second)}])
    {:ok, bo} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-bo", name: "Bo"})
    {:ok, cy} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-cy", name: "Cy"})
    :ok = Reports.report(cy.id, bo.id, "harassment", "Said <b>awful</b> things")
    %{ann: Accounts.get_user(ann.id), bo: bo, cy: cy}
  end

  defp admin_conn(u) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:" <> u.provider_id, now, now))

    init_test_session(build_conn(), session)
  end

  defp token_from(html),
    do: Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html) |> List.last()

  defp page_then_post(conn, page, path, fields) do
    conn = get(conn, page)
    html = html_response(conn, 200)

    conn
    |> recycle()
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post(path, URI.encode_query(Map.put(fields, "_csrf_token", token_from(html))))
  end

  test "each reported person: how many reported them, each report — escaped; Ban and Dismiss", %{
    ann: ann
  } do
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    assert body =~ "Bo"
    assert body =~ "Reported by 1 person"
    assert body =~ "Harassment"
    assert body =~ "Cy"
    assert body =~ "Said &lt;b&gt;awful&lt;/b&gt; things"
    assert body =~ ~s(action="/admin/people/ban")
    assert body =~ ~s(action="/admin/reports/dismiss")
    assert body =~ ~r{<a href="/admin/reports" aria-current="page"}
  end

  # (round 6) reported while banned already: no Ban form — banning again
  # replaced the reason and closed a waiting appeal unseen
  test "someone banned already: marked Banned, no Ban form", %{ann: ann, bo: bo} do
    :ok = Hoodride.Moderation.ban(bo.id, "Spam", "google:a")
    Hoodride.Repo.query!("UPDATE reports SET decided_at = NULL, decision = NULL")
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    assert body =~ "Banned"
    refute body =~ ~s(action="/admin/people/ban")
  end

  test "Dismiss: out of the list, told", %{ann: ann, bo: bo} do
    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/reports", "/admin/reports/dismiss", %{"user_id" => "#{bo.id}"})

    assert redirected_to(conn) == "/admin/reports?done=dismissed"
    assert Reports.open() == []
  end

  test "Ban from here: banned, back to Reports, the reports dealt with", %{ann: ann, bo: bo} do
    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/reports", "/admin/people/ban", %{
        "user_id" => "#{bo.id}",
        "reason" => "Harassment",
        "from" => "reports"
      })

    assert redirected_to(conn) == "/admin/reports?done=banned"
    assert Moderation.banned?(Accounts.get_user(bo.id))
    assert Reports.open() == []
  end

  test "the menu's badge counts people reported and appeals waiting", %{ann: ann} do
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)
    [nav] = Regex.run(~r{<nav class="admin-nav".*?</nav>}s, body)
    assert nav =~ ~r{href="/admin/reports"[^>]*>[^<]*<span class="admin-badge"[^>]*>1</span>}
  end

  test "none: said so", %{ann: ann, bo: bo} do
    :ok = Reports.dismiss(bo.id, "google:g-ann")
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    assert body =~ "No reports waiting."
  end

  # (round 40: the branches no test reached)
  test "the three other reasons, named; Dismiss: nothing open, a made-up id, the database refusing",
       %{ann: ann, bo: bo} do
    for {reason, i} <- Enum.with_index(["scam", "fake_profile", "other"]) do
      {:ok, r} =
        Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-r#{i}", name: "R#{i}"})

      :ok = Reports.report(r.id, bo.id, reason, "")
    end

    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    for label <- ["Scam or spam", "Fake profile", "Something else"], do: assert(body =~ label)

    # a made-up id: back to Reports, nothing said done
    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/reports", "/admin/reports/dismiss", %{"user_id" => "x"})

    assert redirected_to(conn) == "/admin/reports"

    # the database refusing: told, the reports still open
    Repo.query!(
      "CREATE TRIGGER refuse_r BEFORE UPDATE ON reports BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/reports", "/admin/reports/dismiss", %{"user_id" => "#{bo.id}"})

    assert redirected_to(conn) == "/admin/reports?error=failed"
    Repo.query!("DROP TRIGGER refuse_r")
    body = ann |> admin_conn() |> get("/admin/reports?error=failed") |> html_response(200)
    assert body =~ "Couldn&#39;t save right now — try again in a moment."
    assert body =~ "Bo"

    # dismissed; then again (nothing open): back to Reports, no "Dismissed."
    :ok = Reports.dismiss(bo.id, "google:g-ann")

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/reports", "/admin/reports/dismiss", %{"user_id" => "#{bo.id}"})

    assert redirected_to(conn) == "/admin/reports"
  end

  # (owner, 2026-12-12: "admins should be able to do anything") an admin
  # who is reported sees those reports like any other — who reported them
  # included (the privacy page says admins see every report) — and may
  # dismiss them; the badge counts them
  test "reports about the admin reading the page: shown, counted, theirs to dismiss", %{
    ann: ann,
    cy: cy
  } do
    :ok = Reports.report(cy.id, ann.id, "unsafe_driving", "Ran a red light")

    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    assert body =~ "Ran a red light"
    assert body =~ ~s(name="user_id" value="#{ann.id}")

    home = ann |> admin_conn() |> get("/admin") |> html_response(200)

    [_, badge] =
      Regex.run(~r{href="/admin/reports"[^>]*>[^<]*<span class="admin-badge"[^>]*>(\d+)}, home)

    assert badge == "2"

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/reports", "/admin/reports/dismiss", %{"user_id" => "#{ann.id}"})

    assert redirected_to(conn) == "/admin/reports?done=dismissed"
    assert Enum.filter(Reports.open(), &(&1.target_id == ann.id)) == []
  end

  # (owner, 2026-12-12) each report says whether each side was riding or
  # driving when it was sent: "Cy (rider) reported Bo (driver)"; an older
  # report, with none noted: the reporter's name alone, as before
  test "each report: who reported whom, as rider or driver", %{ann: ann, bo: bo} do
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    assert body =~ "<bdi>Cy</bdi> (rider) reported <bdi>Bo</bdi> (rider)"

    Repo.update_all("reports", set: [reporter_role: nil, target_role: nil])
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    refute body =~ "(rider)"
    # (the name alone, isolated as with roles — round 64)
    assert body =~ "<bdi>Cy</bdi>"
    _ = bo
  end

  # (round 65) the page's Dismiss carries the newest report it showed; a
  # report sent after the page was drawn stays open
  test "Dismiss from a page drawn before a newer report: that one stays", %{ann: ann, bo: bo} do
    conn = ann |> admin_conn() |> get("/admin/reports")
    html = html_response(conn, 200)
    [_, upto] = Regex.run(~r/name="upto" value="(\d+)"/, html)

    {:ok, dee} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dee2", name: "Dee"})

    :ok = Reports.report(dee.id, bo.id, "unsafe_driving", "sent after the page")

    conn =
      conn
      |> recycle()
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post(
        "/admin/reports/dismiss",
        URI.encode_query(%{
          "user_id" => "#{bo.id}",
          "upto" => upto,
          "_csrf_token" => token_from(html)
        })
      )

    assert redirected_to(conn) == "/admin/reports?done=dismissed"
    assert [%{reports: [r]}] = Reports.open()
    assert r.details == "sent after the page"
  end
end
