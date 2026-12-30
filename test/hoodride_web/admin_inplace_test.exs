defmodule HoodrideWeb.AdminInplaceTest do
  # A save in place (owner, 2026-12-15): admin.js sends every admin form
  # from the page and puts the server's answer in place — what it needs from
  # the server: the menu's limit and words, and what came of the last action
  # marked (`data-result`) so it's said in its corner, never a standing
  # warning ("In a ride now").
  use HoodrideWeb.ConnCase, async: false

  alias Hoodride.{Accounts, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Hoodride.Admin.forget_settings()
    on_exit(&Hoodride.Admin.forget_settings/0)

    {:ok, adm} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "ip-adm", name: "Adm"})

    :ok = Accounts.agree_to_terms(adm.id)

    Repo.insert_all("admins", [%{identity: "google:ip-adm", inserted_at: System.os_time(:second)}])

    %{adm: Accounts.get_user(adm.id)}
  end

  defp admin_conn(u, lang) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:" <> u.provider_id, now, now))

    conn = init_test_session(build_conn(), session)
    if lang, do: put_req_header(conn, "accept-language", lang), else: conn
  end

  defp page(adm, path, lang \\ nil),
    do: adm |> admin_conn(lang) |> get(path) |> html_response(200)

  defp results(html),
    do:
      Regex.scan(~r{<p class="admin-note" role="alert" data-result>([^<]*)</p>}, html,
        capture: :all_but_first
      )

  test "the menu: the save's limit, how long Saved. shows, and its two failures in the page's language",
       %{adm: adm} do
    [nav] = Regex.run(~r{<nav class="admin-nav"[^>]*>}, page(adm, "/admin"))
    assert nav =~ ~s(data-save-ms="#{Hoodride.Limits.admin_save_ms()}")
    assert nav =~ ~s(data-toast-ms="#{Hoodride.Limits.admin_toast_ms()}")
    # (a tap this soon after a page is put in place is no send — round 6:
    # admin.js fell back to its own 500 without a word)
    assert nav =~ ~s(data-settle-ms="#{Hoodride.Limits.admin_settle_ms()}")
    assert nav =~ ~s(data-reach="Couldn&#39;t reach Hood Ride — try again")
    assert nav =~ ~s(data-failed="Couldn&#39;t save that — try again")

    [de] = Regex.run(~r{<nav class="admin-nav"[^>]*>}, page(adm, "/admin", "de"))
    failed = Plug.HTML.html_escape(Hoodride.I18n.t("de", "Couldn't save that — try again"))
    assert de =~ ~s(data-failed="#{failed}")
    refute failed =~ "Couldn"
  end

  test "what didn't happen: marked as the last action's result, on every page", %{adm: adm} do
    # (someone to remove: "tap Remove again" only then)
    Hoodride.Repo.insert_all("admins", [
      %{identity: "google:ip-other", inserted_at: System.os_time(:second)}
    ])

    for {path, text} <- [
          {"/admin?error=failed", "Couldn't save right now — try again in a moment."},
          {"/admin?error=currency", "Not a currency code — pick one from the list."},
          {"/admin/people?error=failed", "Couldn't save right now — try again in a moment."},
          {"/admin/people?error=ride", "In a ride now — banning ends it."},
          {"/admin/reports?error=banned", "Already banned — their ban stays as it is."},
          {"/admin/admins?error=last", "The last admin can't be removed."},
          {"/admin/admins?confirm=1", "Confirm it's you with Google, then tap Remove again."}
        ] do
      assert [[Plug.HTML.html_escape(text) |> IO.iodata_to_binary()]] == results(page(adm, path)),
             path
    end
  end

  test "a page as it stands: nothing marked — a standing warning is never said as a result", %{
    adm: adm
  } do
    {:ok, bo} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "ip-bo", name: "Bo"})

    {:ok, ri} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "ip-ri", name: "Ri"})

    {:ok, _} = Hoodride.Rides.start_ride(ri.id, bo.id)
    html = page(adm, "/admin/people?q=Bo")
    assert html =~ "In a ride now — banning ends it."
    assert results(html) == []

    for path <- [
          "/admin",
          "/admin/reports",
          "/admin/appeals",
          "/admin/approvals",
          "/admin/admins",
          "/admin/activity"
        ] do
      assert results(page(adm, path)) == [], path
    end
  end

  test "what was done: the done line, as before", %{adm: adm} do
    assert page(adm, "/admin?saved=currency") =~ ~s(<p class="admin-ok" role="status">Saved.</p>)
    assert page(adm, "/admin/reports?done=dismissed") =~ ~s(<p class="admin-ok" role="status">)
  end

  # (a backstop, review round 1: every word a save's redirect puts in the
  # address is one admin.js takes out again — else a reload says it again.
  # Kept: the People search, and sign-in's own words from Google's return)
  test "every one-time word in the panel's redirects is one admin.js knows" do
    [list] =
      Regex.run(~r/once: \[([^\]]*)\]/, File.read!("priv/static/admin.js"),
        capture: :all_but_first
      )

    once = Regex.scan(~r/"(\w+)"/, list, capture: :all_but_first) |> List.flatten()

    words =
      for f <- Path.wildcard("lib/hoodride_web/controllers/admin_*.ex"),
          call <-
            Regex.scan(~r/redirect\(\s*(?:conn,\s*)?to:[^\n]*(?:\n[^\n]*)?/, File.read!(f))
            |> List.flatten(),
          [w] <- Regex.scan(~r/[?&"](\w+)(?:=|" =>)/, call, capture: :all_but_first),
          uniq: true,
          do: w

    assert "done" in words and "error" in words and "which" in words, inspect(words)
    assert words -- ["q", "signin" | once] == [], inspect(words -- once)
  end

  # (a backstop: every "error" note in the panel's controllers is marked —
  # a new one written with warn/1 would be said nowhere but the page top)
  # (review round 5) …and the notes read from params["error"] directly —
  # the currency card's `case params["error"]` and `if params["error"] ==`
  test "every note read from params[\"error\"] is a result, never a plain warning" do
    src = File.read!("lib/hoodride_web/controllers/admin_controller.ex")
    spots = Regex.scan(~r/params\["error"\][^\n]*\n(?:[^\n]*\n){0,3}/, src) |> List.flatten()
    assert length(spots) >= 2
    for spot <- spots, do: refute(spot =~ ~r/\bwarn\(/, spot)
  end

  test "every error note in the panel's code is a result" do
    for f <- Path.wildcard("lib/hoodride_web/controllers/admin_*.ex") do
      src = File.read!(f)

      for [clause, call] <-
            Regex.scan(~r/(%\{"error" => [^}]*\} ->)(?:\s*#[^\n]*)*\s*(\w+)\(/, src,
              capture: :all_but_first
            ) do
        # (round C2: failed_row — a result too, saying what became of its row)
        assert call in ["failed", "failed_row"], "#{f}: #{clause} #{call}("
      end
    end
  end

  # (round 7) admin.js knows a form by whom or what it's about (identity():
  # user_id, what, identity, id, from, q) — never by the stale-page guards
  # beside them (ride, upto, ban_at: they change while the page is open). A
  # new hidden field is one or the other: said here, and in admin.js
  test "every hidden field of the panel's forms: what it's about, or a stale-page guard" do
    # (round B3: an appeal's Lift and Keep forms told apart by `decision` —
    # admin.js's identity reads it too)
    about = ~w(user_id what identity id from q decision)
    # (dismiss_upto: the newest report someone sent, as the page showed it —
    # round 19)
    # (round B4: `undo` — the greyed row's Undo, held to the approval it made)
    # (round B6: `at` — the approval an Undo belongs to, Fowler's lock stamp)
    # (cleanup batch: `seen` — the decision count Approve's page saw,
    # decision_version — Fowler's lock stamp, Rails' lock_version)
    # (the 80-item check, C5: `version` — the version Update was tapped for;
    # a newer one out meanwhile is shown, nothing asked)
    guards = ~w(ride upto dismiss_upto ban_at undo at seen version _csrf_token)
    # (next batch: `view` — the list's view to go back to, People's
    # Approved / Rejected: the same on every form of a page, never which
    # form it is — kept out of admin.js's identity on purpose)
    context = ~w(view)

    js = File.read!("priv/static/admin.js")

    [list] =
      Regex.run(~r{/\^\(([a-z_|]+)\)\$/\.test\(i\.name\) \? i\.name \+ "=" \+ i\.value : ""}, js,
        capture: :all_but_first
      )

    assert String.split(list, "|") |> Enum.sort() == Enum.sort(about)

    names =
      for f <- [
            "lib/hoodride_web/admin_page.ex"
            | Path.wildcard("lib/hoodride_web/controllers/admin*.ex")
          ],
          [_, n] <- Regex.scan(~r/type="hidden" name="([a-z_]+)"/, File.read!(f)),
          uniq: true,
          do: n

    assert names != []

    assert Enum.sort(names -- (about ++ guards ++ context)) == [],
           "a hidden field admin.js doesn't know"
  end

  # (round 6/7) an empty list's note is marked, so the row just acted on
  # stays above it (admin.js keepRows) — Reports and Appeals here; Approvals'
  # in the adminapprove journey (its last row)
  test "an empty list says so with a mark: Reports, Appeals", %{adm: adm} do
    for {path, words} <- [
          {"/admin/reports", "No reports waiting."},
          {"/admin/appeals", "No appeals waiting."}
        ] do
      assert page(adm, path) =~ ~s(<p class="admin-muted" data-empty>#{words}</p>), path
    end
  end
end
