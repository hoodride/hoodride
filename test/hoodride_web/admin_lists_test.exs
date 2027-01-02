defmodule HoodrideWeb.AdminListsTest do
  @moduledoc """
  The admin's lists kept honest while a page is open (owner, 2026-12-13:
  "build it now" — as the app's own update bar): every admin page asks
  /admin/waiting now and then; the menu's badges follow; on Reports,
  Appeals and Approvals a "This list has changed." bar with Refresh when
  the list isn't what the page shows — never a reload under the admin's
  hands (a reason half typed, a tap landing elsewhere).
  """
  use HoodrideWeb.ConnCase, async: false

  alias Hoodride.{Accounts, Approvals, Moderation, Reports, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Hoodride.Admin.forget_settings()
    on_exit(&Hoodride.Admin.forget_settings/0)

    {:ok, adm} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "al-adm", name: "Adm"})

    :ok = Accounts.agree_to_terms(adm.id)

    Repo.insert_all("admins", [%{identity: "google:al-adm", inserted_at: System.os_time(:second)}])

    {:ok, bo} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "al-bo", name: "Bo"})

    {:ok, cy} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "al-cy", name: "Cy"})

    %{adm: Accounts.get_user(adm.id), bo: bo, cy: cy}
  end

  defp admin_conn(u) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:" <> u.provider_id, now, now))

    init_test_session(build_conn(), session)
  end

  defp waiting(adm), do: adm |> admin_conn() |> get("/admin/waiting") |> json_response(200)

  defp page_marker(adm, path) do
    html = adm |> admin_conn() |> get(path) |> html_response(200)
    [_, list, marker] = Regex.run(~r/data-list="(\w+)" data-marker="([^"]*)"/, html)
    {list, marker, html}
  end

  test "the answer: the menu's badges and each list's marker", %{adm: adm, bo: bo, cy: cy} do
    :ok = Reports.report(cy.id, bo.id, "other", nil)
    w = waiting(adm)
    assert w["badges"]["/admin/reports"] == 1
    # (the tabs' own, owner 2026-12-31)
    assert w["tabs"] == %{"/admin/reports" => 1, "/admin/appeals" => 0, "/admin/approvals" => 0}
    assert Map.keys(w["markers"]) |> Enum.sort() == ~w(activity appeals approvals reports)
  end

  # (owner, 2026-12-31) a page left open across an update: its own version in
  # it, the server's in the poll's answer
  test "the version: on the page and in the answer — another build, another one", %{adm: adm} do
    on_exit(fn -> Application.delete_env(:hoodride, :admin_build) end)
    page = fn -> adm |> admin_conn() |> get("/admin/people") |> html_response(200) end

    on_page = fn html ->
      Regex.run(~r/<nav class="admin-nav"[^>]* data-version="([^"]+)"/, html) |> List.last()
    end

    html = page.()
    v = on_page.(html)
    assert v != "" and waiting(adm)["version"] == v

    assert html =~
             ~r{<button type="button" id="admin-new" class="admin-new" hidden>Update available — tap to reload</button>}

    Application.put_env(:hoodride, :admin_build, "another")
    assert waiting(adm)["version"] == "another"
    assert on_page.(page.()) == "another"
  end

  test "a list's marker changes when the list does — and only then", %{adm: adm, bo: bo, cy: cy} do
    m0 = waiting(adm)["markers"]
    assert waiting(adm)["markers"] == m0

    :ok = Reports.report(cy.id, bo.id, "other", nil)
    m1 = waiting(adm)["markers"]
    refute m1["reports"] == m0["reports"]
    assert m1["appeals"] == m0["appeals"]

    # (a report dismissed by another admin changes it too: "changed", not
    # "new" — the bar says only what's so)
    :ok = Reports.dismiss(bo.id, "google:al-adm")
    m2 = waiting(adm)["markers"]
    refute m2["reports"] == m1["reports"]

    :ok = Moderation.ban(bo.id, "Spam", "google:al-adm")
    :ok = Moderation.appeal(bo.id, "Please")
    refute waiting(adm)["markers"]["appeals"] == m2["appeals"]

    :ok = Approvals.set_mode("everyone", "google:al-adm")
    a0 = waiting(adm)["markers"]["approvals"]
    :ok = Approvals.apply(cy.id)
    refute waiting(adm)["markers"]["approvals"] == a0
  end

  # (next batch, owner OK 2026-12-20: Activity's bar too — an entry another
  # admin's action added; the marker: the newest entry)
  test "Activity's marker changes when an admin action is logged — and only then", %{
    adm: adm,
    bo: bo
  } do
    m0 = waiting(adm)["markers"]["activity"]
    assert waiting(adm)["markers"]["activity"] == m0
    :ok = Moderation.ban(bo.id, "Spam", "google:al-adm")
    m1 = waiting(adm)["markers"]["activity"]
    refute m1 == m0
    assert waiting(adm)["markers"]["activity"] == m1
  end

  test "each list's page carries its marker — the same the poll gives; Home has no bar", %{
    adm: adm,
    bo: bo,
    cy: cy
  } do
    :ok = Reports.report(cy.id, bo.id, "other", nil)
    w = waiting(adm)

    for {path, list} <- [
          {"/admin/reports", "reports"},
          {"/admin/appeals", "appeals"},
          {"/admin/approvals", "approvals"},
          {"/admin/activity", "activity"}
        ] do
      {^list, marker, html} = page_marker(adm, path)
      assert marker == to_string(w["markers"][list]), path
      # (hidden until the list changes; says only that it did)
      assert html =~ ~r/class="admin-note admin-changed"[^>]*hidden/
      assert html =~ "This list has changed."
    end

    home = adm |> admin_conn() |> get("/admin") |> html_response(200)
    refute home =~ "data-list="
    # (every page with the menu polls: its settings on the menu)
    assert home =~ ~r/<nav class="admin-nav"[^>]*data-refresh-ms="\d+"/
  end

  # (round 66) Drivers only <-> Everyone: the page's list is the same —
  # no "This list has changed." for an unchanged list; off <-> on changes it
  test "approvals: only off <-> on changes its marker, not which people need it", %{adm: adm} do
    :ok = Approvals.set_mode("drivers", "google:al-adm")
    a0 = waiting(adm)["markers"]["approvals"]
    :ok = Approvals.set_mode("everyone", "google:al-adm")
    assert waiting(adm)["markers"]["approvals"] == a0
    :ok = Approvals.set_mode("off", "google:al-adm")
    refute waiting(adm)["markers"]["approvals"] == a0
  end

  # (round 66) an item arriving while the page is drawn: the page's marker
  # never already counts an item its list lacks — else every poll matches
  # and the bar never comes. The marker is read first (a report sent just
  # after it: the bar on the next poll, the list then showing it)
  # (the change made just before the marker is read: were the list read
  # first, the page lacks it while its marker counts it)
  test "a report sent while the page is drawn: shown, or the bar comes", %{
    adm: adm,
    bo: bo,
    cy: cy
  } do
    Application.put_env(:hoodride, :admin_lists_marker_hook, fn "reports" ->
      Application.delete_env(:hoodride, :admin_lists_marker_hook)
      :ok = Reports.report(cy.id, bo.id, "other", "sent while drawn")
    end)

    on_exit(fn -> Application.delete_env(:hoodride, :admin_lists_marker_hook) end)
    {"reports", marker, html} = page_marker(adm, "/admin/reports")
    assert html =~ "sent while drawn" or marker != to_string(waiting(adm)["markers"]["reports"])
  end

  # (the same for Activity: an entry logged while the page is drawn)
  test "an admin action logged while Activity is drawn: shown, or the bar comes", %{
    adm: adm,
    bo: bo
  } do
    Application.put_env(:hoodride, :admin_lists_marker_hook, fn "activity" ->
      Application.delete_env(:hoodride, :admin_lists_marker_hook)
      :ok = Moderation.ban(bo.id, "logged while drawn", "google:al-adm")
    end)

    on_exit(fn -> Application.delete_env(:hoodride, :admin_lists_marker_hook) end)
    {"activity", marker, html} = page_marker(adm, "/admin/activity")

    assert html =~ "logged while drawn" or
             marker != to_string(waiting(adm)["markers"]["activity"])
  end

  # (the same for Approvals' "off" note: approvals switched on while the
  # page is drawn — never "Approvals are off" with a marker already "on")
  test "approvals switched on while the page is drawn: not said off, or the bar comes", %{
    adm: adm
  } do
    :ok = Approvals.set_mode("off", "google:al-adm")

    Application.put_env(:hoodride, :admin_lists_marker_hook, fn "approvals" ->
      Application.delete_env(:hoodride, :admin_lists_marker_hook)
      :ok = Approvals.set_mode("drivers", "google:al-adm")
    end)

    on_exit(fn -> Application.delete_env(:hoodride, :admin_lists_marker_hook) end)
    {"approvals", marker, html} = page_marker(adm, "/admin/approvals")

    assert not (html =~ "Approvals are off") or
             marker != to_string(waiting(adm)["markers"]["approvals"])
  end

  test "admins only", %{bo: bo} do
    conn =
      build_conn()
      |> init_test_session(Hoodride.TestHelpers.session_for(bo.id))
      |> get("/admin/waiting")

    refute conn.status == 200
  end
end
