defmodule HoodrideWeb.AdminHistoryTest do
  # (next batch, owner OK 2026-12-20 — Mastodon's resolved filter on
  # reports, Discourse's review status filter) the history views: Reports
  # "Resolved", Appeals "Decided" — read-only, newest decision first, a
  # batch at a time; the open lists unchanged; each view's switch says
  # which is shown (aria-current)
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Moderation, Reports, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    on_exit(&Hoodride.Admin.forget_settings/0)
    on_exit(&Hoodride.Reports.forget_off/0)
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("admin_actions")
    Repo.delete_all("appeals")
    Repo.delete_all("reports")
    Repo.delete_all(Hoodride.Accounts.User)

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    Repo.insert_all("admins", [%{identity: "google:g-ann", inserted_at: System.os_time(:second)}])
    %{ann: Accounts.get_user(ann.id)}
  end

  defp user(name) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})
    u
  end

  defp admin_conn(u) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:" <> u.provider_id, now, now))

    init_test_session(build_conn(), session)
  end

  defp names(html),
    do:
      Regex.scan(~r{<div class="admin-person-text">\s*<strong>(?:<bdi>)?([^<]+)}, html)
      |> Enum.map(&List.last/1)

  # the view switch's shown view (its nav, never the section menu's)
  defp current(html) do
    [_, nav] = Regex.run(~r{<nav class="admin-tabs admin-views"[^>]*>(.*?)</nav>}s, html)
    [_, label] = Regex.run(~r{aria-current="page">([^<]+)</a>}, nav)
    label
  end

  test "Reports: Open by default; Resolved lists what was decided — who, when, what — read-only",
       %{ann: ann} do
    [rae, bo, cy] = Enum.map(~w(Rae Bo Cy), &user/1)
    :ok = Reports.report(rae.id, bo.id, "harassment", "Rude")
    :ok = Reports.dismiss(bo.id, "google:g-ann")
    :ok = Reports.report(rae.id, cy.id, "scam", nil)

    open = admin_conn(ann) |> get("/admin/reports") |> html_response(200)
    assert current(open) == "Open"
    assert names(open) == ["Cy"]

    resolved = admin_conn(ann) |> get("/admin/reports?view=resolved") |> html_response(200)
    assert current(resolved) == "Resolved"
    assert names(resolved) == ["Bo"]
    assert resolved =~ "Dismissed"
    # who decided: the admin's name, never their sign-in id
    assert resolved =~ "Ann"
    refute resolved =~ "g-ann"
    assert resolved =~ "Harassment" and resolved =~ "Rude"
    # read-only: no Ban, no Dismiss, no list-changed bar
    refute resolved =~ ~s(action="/admin/people/ban")
    refute resolved =~ ~s(action="/admin/reports/dismiss")
    refute resolved =~ "admin-changed"
  end

  # (review round N2 — gettext's plural forms) the tag counts the card's
  # reports: Russian says one report dismissed, or several — never the
  # plural on a card that holds one
  test "Reports Resolved: the Dismissed tag by the card's count, in its language", %{ann: ann} do
    [rae, sam, bo, cy] = Enum.map(~w(Rae Sam Bo Cy), &user/1)
    :ok = Reports.report(rae.id, bo.id, "other", nil)
    :ok = Reports.dismiss(bo.id, "google:g-ann")
    :ok = Reports.report(rae.id, cy.id, "other", nil)
    :ok = Reports.report(sam.id, cy.id, "scam", nil)
    :ok = Reports.dismiss(cy.id, "google:g-ann")

    html =
      admin_conn(ann)
      |> put_req_header("accept-language", "ru")
      |> get("/admin/reports?view=resolved")
      |> html_response(200)

    # (each card its own: Bo's one report, Cy's two — round N3)
    cards = Regex.split(~r{<li class="admin-person}, html)
    bo_card = Enum.find(cards, &(&1 =~ ">Bo<"))
    cy_card = Enum.find(cards, &(&1 =~ ">Cy<"))
    assert bo_card =~ "Жалоба отклонена" and not (bo_card =~ "Жалобы отклонены")
    assert cy_card =~ "Жалобы отклонены" and not (cy_card =~ "Жалоба отклонена")
  end

  # (review round N5 — plural forms go with a number shown: with none, one
  # is said only for ONE) 21 reports on a card: never the singular, though
  # 21 is Russian's "one" category
  test "Reports Resolved: 21 reports on a card — said as several, in Russian", %{ann: ann} do
    bo = user("Bo21")

    for i <- 1..21 do
      r = user("R21-#{i}")
      :ok = Reports.report(r.id, bo.id, "other", nil)
    end

    :ok = Reports.dismiss(bo.id, "google:g-ann")

    html =
      admin_conn(ann)
      |> put_req_header("accept-language", "ru")
      |> get("/admin/reports?view=resolved")
      |> html_response(200)

    assert html =~ "Жалобы отклонены"
    refute html =~ "Жалоба отклонена"
  end

  test "Reports Resolved: a batch at a time — Show more keeps the view", %{ann: ann} do
    # (a reporter each — one person's reports a day are limited)
    for i <- 1..(Hoodride.Limits.admin_list_page() + 1) do
      t = user("T#{String.pad_leading("#{i}", 3, "0")}")
      r = user("R#{String.pad_leading("#{i}", 3, "0")}")
      :ok = Reports.report(r.id, t.id, "other", nil)
      :ok = Reports.dismiss(t.id, "google:g-ann")
    end

    html = admin_conn(ann) |> get("/admin/reports?view=resolved") |> html_response(200)
    assert length(names(html)) == Hoodride.Limits.admin_list_page()
    [_, href] = Regex.run(~r{<a class="admin-link" href="([^"]+)" data-more>}, html)
    href = String.replace(href, "&amp;", "&")
    assert href =~ "view=resolved"
    rest = admin_conn(ann) |> get(href) |> html_response(200)
    assert length(names(rest)) == 1
    refute hd(names(rest)) in names(html)
  end

  test "Appeals: Waiting by default; Decided lists lifted and kept — who, when, the appeal", %{
    ann: ann
  } do
    [ada, ben] = Enum.map(~w(Ada Ben), &user/1)

    for u <- [ada, ben] do
      :ok = Moderation.ban(u.id, "spam", "google:g-ann")
      :ok = Moderation.appeal(u.id, "sorry " <> u.name)
    end

    import Ecto.Query
    appeal = Repo.one(from(a in "appeals", where: a.user_id == ^ada.id, select: a.id))
    _ = Moderation.decide(appeal, :keep, "google:g-ann")

    waiting = admin_conn(ann) |> get("/admin/appeals") |> html_response(200)
    assert current(waiting) == "Waiting"
    assert names(waiting) == ["Ben"]

    decided = admin_conn(ann) |> get("/admin/appeals?view=decided") |> html_response(200)
    assert current(decided) == "Decided"
    assert names(decided) == ["Ada"]
    assert decided =~ "Ban kept" and decided =~ "sorry Ada" and decided =~ "Ann"
    refute decided =~ ~s(action="/admin/appeals/decide")
  end

  # (approvals history as People filters — the decision lives on the
  # account: owner, 2026-12-20)
  # (review round N6 — gettext's msgctxt) the filter's words its own: in
  # Spanish and Russian, words for groups of people — never the Activity
  # entry's ("Aprobado", one thing done) beside "Todas"
  test "People's filter: its own words, as groups of people", %{ann: ann} do
    for {lang, words} <- [
          {"es", ["Todos", "Aprobados", "Rechazados"]},
          {"ru", ["Все", "Одобренные", "Отклонённые"]}
        ] do
      html =
        admin_conn(ann)
        |> put_req_header("accept-language", lang)
        |> get("/admin/people")
        |> html_response(200)

      [_, nav] = Regex.run(~r{<nav class="admin-tabs admin-views"[^>]*>(.*?)</nav>}s, html)
      labels = Regex.scan(~r{<a [^>]*>([^<]+)</a>}, nav) |> Enum.map(&List.last/1)
      assert labels == words, "#{lang}: #{inspect(labels)}"
    end
  end

  # (review round N7 — facts, not reasons) a filter with no one in it and
  # nothing searched: said as that — never "No one by that name.", for a
  # name never typed; a search with no match: as before
  test "People's filter with no one in it: said as that, not as a search", %{ann: ann} do
    for view <- ~w(approved rejected) do
      html = admin_conn(ann) |> get("/admin/people?view=#{view}") |> html_response(200)
      refute html =~ "No one by that name.", view
      assert html =~ "Nothing yet.", view
    end

    html = admin_conn(ann) |> get("/admin/people?view=rejected&q=Zzz") |> html_response(200)
    assert html =~ "No one by that name."
  end

  test "People: All, Approved, Rejected — A→Z; a search keeps the filter", %{ann: ann} do
    [amy, abe, ted, nia] = Enum.map(~w(Amy Abe Ted Nia), &user/1)
    import Ecto.Query
    now = System.os_time(:second)

    Repo.update_all(from(u in Accounts.User, where: u.id in ^[amy.id, abe.id]),
      set: [approved_at: now]
    )

    Repo.update_all(from(u in Accounts.User, where: u.id == ^ted.id),
      set: [rejected_at: now, reject_reason: "no"]
    )

    _ = nia

    all = admin_conn(ann) |> get("/admin/people") |> html_response(200)
    assert current(all) == "All"
    # (review round N1 test gap) All: everyone — approved, turned down,
    # waiting, the admin — A→Z
    assert names(all) == ["Abe", "Amy", "Ann", "Nia", "Ted"]

    approved = admin_conn(ann) |> get("/admin/people?view=approved") |> html_response(200)
    assert current(approved) == "Approved"
    assert names(approved) == ["Abe", "Amy"]

    down = admin_conn(ann) |> get("/admin/people?view=rejected") |> html_response(200)
    assert current(down) == "Rejected"
    assert names(down) == ["Ted"]
    # (the decision and its reason, as a ban's — what the history is for)
    assert down =~ ~s(<span class="admin-tag">Rejected</span>)
    assert down =~ ~r{Reason: <bdi>no</bdi>}

    # a search within the filter: only its people; the filter kept by the
    # search form (and so by the live search) and by each save's way back
    found = admin_conn(ann) |> get("/admin/people?view=approved&q=amy") |> html_response(200)
    assert names(found) == ["Amy"]

    assert found =~
             ~r{<form method="get" action="/admin/people" class="admin-search"[^>]*>.*?<input type="hidden" name="view" value="approved">}s

    # (anything else: All)
    odd = admin_conn(ann) |> get("/admin/people?view=nonsense") |> html_response(200)
    assert current(odd) == "All"
  end
end
