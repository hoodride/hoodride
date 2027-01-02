defmodule HoodrideWeb.AdminPeopleTest do
  # Admin batch 2, part 2 (owner, 2026-12-11): the People page — find
  # someone by name, ban (a reason required; warned when it ends a ride),
  # unban — and the Appeals page: lift or keep. The menu's four places
  # (Home · People · Reports · Admins), each with its tabs.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Moderation, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    # (the in-memory reporting-off set: never left to a later test file —
    # account ids repeat after a rollback: round 65)
    on_exit(&Hoodride.Reports.forget_off/0)
    Repo.delete_all("admins")
    Repo.delete_all("bans")
    # (the settings' copy in memory: a test turns approvals on — forgotten
    # after, never outliving it into later tests: round 43)
    Hoodride.Admin.forget_settings()
    on_exit(&Hoodride.Admin.forget_settings/0)

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    Repo.insert_all("admins", [%{identity: "google:g-ann", inserted_at: System.os_time(:second)}])

    {:ok, bo} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-bo", name: "Bo Smith"})

    %{ann: Accounts.get_user(ann.id), bo: bo}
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

  # the page, then a form posted with its token (the page's conn: its cookie)
  defp page_then_post(conn, page, path, fields) do
    conn = get(conn, page)
    html = html_response(conn, 200)

    conn
    |> recycle()
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post(path, URI.encode_query(Map.put(fields, "_csrf_token", token_from(html))))
  end

  test "the menu: Home, People, Reports, Admins — People marked; its tabs People and Approvals",
       %{ann: ann} do
    body = ann |> admin_conn() |> get("/admin/people") |> html_response(200)
    [nav] = Regex.run(~r{<nav class="admin-nav".*?</nav>}s, body)
    hrefs = Regex.scan(~r{<a href="([^"]+)"}, nav, capture: :all_but_first) |> List.flatten()
    assert hrefs == ["/admin", "/admin/people", "/admin/reports", "/admin/admins"]
    assert nav =~ ~r{<a href="/admin/people" aria-current="page"}
    [tabs] = Regex.run(~r{<nav class="admin-tabs".*?</nav>}s, body)
    assert tabs =~ ~s(href="/admin/people")
  end

  test "search by name: avatar, name, joined; the ban form with its reason box and its hint", %{
    ann: ann
  } do
    body = ann |> admin_conn() |> get("/admin/people?q=smi") |> html_response(200)
    assert body =~ "Bo Smith"
    assert body =~ ~s(action="/admin/people/ban")

    # (the tag found, then each attribute — in any order: round 44)
    [tag] = Regex.run(~r{<textarea\b[^>]*\bname="reason"[^>]*>}, body)
    assert tag =~ "required"
    assert tag =~ ~s(maxlength="#{Hoodride.Limits.ban_reason_chars()}")

    assert body =~ "Don&#39;t name who reported them"
  end

  test "someone in a ride: the warning before the ban — it ends the ride", %{ann: ann, bo: bo} do
    {:ok, rider} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-r", name: "Ri"})

    {:ok, _} = Hoodride.Rides.start_ride(rider.id, bo.id)
    body = ann |> admin_conn() |> get("/admin/people?q=Bo") |> html_response(200)
    assert body =~ "In a ride now — banning ends it."
  end

  # (round 66) the warning is drawn with the page: someone who started a
  # ride since isn't banned from a form that never warned — the admin is
  # sent back to the page, now warning (the stale-page guard, as Unban's
  # ban_at and Dismiss's upto)
  test "a ride started after the page was drawn: not banned from a form without the warning", %{
    ann: ann,
    bo: bo
  } do
    {:ok, rider} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-r2", name: "Ri"})

    conn = ann |> admin_conn() |> get("/admin/people?q=Bo")
    page = html_response(conn, 200)
    assert page =~ ~s(name="ride" value="0")
    {:ok, _} = Hoodride.Rides.start_ride(rider.id, bo.id)

    conn =
      conn
      |> recycle()
      |> post("/admin/people/ban", %{
        "_csrf_token" => token_from(page),
        "user_id" => "#{bo.id}",
        "reason" => "Spam",
        "q" => "Bo",
        "ride" => "0"
      })

    assert redirected_to(conn) == "/admin/people?q=Bo&error=ride"
    refute Accounts.get_user(bo.id).banned_at
    conn = conn |> recycle() |> get("/admin/people?q=Bo&error=ride")
    body = html_response(conn, 200)
    assert body =~ "In a ride now — banning ends it."
    assert body =~ ~s(name="ride" value="1")

    # (from Reports too: back to Reports, now warning)
    :ok = Hoodride.Reports.report(rider.id, bo.id, "other", nil)
    conn = conn |> recycle() |> get("/admin/reports")
    rep = html_response(conn, 200)
    assert rep =~ ~s(name="ride" value="1")

    conn =
      conn
      |> recycle()
      |> post("/admin/people/ban", %{
        "_csrf_token" => token_from(rep),
        "user_id" => "#{bo.id}",
        "reason" => "Spam",
        "from" => "reports",
        "ride" => "0"
      })

    assert redirected_to(conn) == "/admin/reports?error=ride"
    refute Accounts.get_user(bo.id).banned_at
    conn = conn |> recycle() |> get("/admin/reports?error=ride")
    assert html_response(conn, 200) =~ "In a ride now — banning ends it."
    body = html_response(conn, 200)

    # (the form that warned: banned)
    conn =
      conn
      |> recycle()
      |> post("/admin/people/ban", %{
        "_csrf_token" => token_from(body),
        "user_id" => "#{bo.id}",
        "reason" => "Spam",
        "q" => "Bo",
        "ride" => "1"
      })

    assert redirected_to(conn) == "/admin/people?q=Bo&done=banned"
    assert Accounts.get_user(bo.id).banned_at
  end

  # (round 16) a Reports page drawn while Bo's account was gone (no ride
  # warning there); he made it again and started a ride: the Ban reaches
  # that account — sent back, now warning, never ended unwarned
  test "a deleted account's Ban, the person back and in a ride: sent back to warn", %{
    ann: ann,
    bo: bo
  } do
    {:ok, rider} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-r3", name: "Ri"})

    :ok = Hoodride.Reports.report(rider.id, bo.id, "other", nil)
    :ok = Hoodride.AccountDeletion.delete(bo.id)
    conn = ann |> admin_conn() |> get("/admin/reports")
    page = html_response(conn, 200)
    assert page =~ ~s(name="ride" value="0")

    {:ok, again} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-bo", name: "Bo"})

    {:ok, _} = Hoodride.Rides.start_ride(rider.id, again.id)

    conn =
      conn
      |> recycle()
      |> post("/admin/people/ban", %{
        "_csrf_token" => token_from(page),
        "user_id" => "#{bo.id}",
        "reason" => "Spam",
        "from" => "reports",
        "ride" => "0"
      })

    assert redirected_to(conn) == "/admin/reports?error=ride"
    refute Accounts.get_user(again.id).banned_at
  end

  test "ban with a reason: banned, told; the reason kept", %{ann: ann, bo: bo} do
    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/people?q=Bo", "/admin/people/ban", %{
        "user_id" => "#{bo.id}",
        "reason" => "Spam",
        "q" => "Bo"
      })

    assert redirected_to(conn) == "/admin/people?q=Bo&done=banned"
    assert Accounts.get_user(bo.id).ban_reason == "Spam"
    body = conn |> recycle() |> get("/admin/people?q=Bo&done=banned") |> html_response(200)
    assert body =~ ~r{<p class="admin-ok"[^>]*>Banned</p>}
    assert body =~ ~s(action="/admin/people/unban")
  end

  # (round 38) the longest reason the box allows, in a script of 4-byte
  # characters (each byte %XX in the form: 12 bytes a character) — reaches
  # the server, not refused as too big (Limits admin_form_bytes)
  test "ban with the longest reason, 4-byte characters: banned", %{ann: ann, bo: bo} do
    reason = String.duplicate("𝌆", Hoodride.Limits.ban_reason_chars())

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/people?q=Bo", "/admin/people/ban", %{
        "user_id" => "#{bo.id}",
        "reason" => reason,
        "q" => String.duplicate("𝌆", Hoodride.Limits.people_search_chars())
      })

    assert redirected_to(conn) =~ "done=banned"
    assert Accounts.get_user(bo.id).ban_reason == reason
  end

  # (round 39) the limit is really the admin forms' parser's (router
  # :admin_page — without its `length:`, Plug's own 8 MB): one byte over
  # admin_form_bytes refused before anything reads it; at it, read
  test "an admin form one byte over admin_form_bytes: refused unread (413); at it: read", %{
    ann: ann
  } do
    n = Hoodride.Limits.admin_form_bytes()
    form = fn size -> "pad=" <> String.duplicate("x", size - 4) end

    assert_raise Plug.Parsers.RequestTooLargeError, fn ->
      build_conn()
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post("/admin/links", form.(n + 1))
    end

    # (read and answered — Phoenix's test conn skips the forgery check)
    conn =
      ann
      |> admin_conn()
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post("/admin/links", form.(n))

    assert redirected_to(conn) =~ "/admin"
  end

  # (review round 1: the database refusing used to say "Banned.")
  test "ban the database refused: not banned, told so", %{ann: ann, bo: bo} do
    {:ok, _} = Hoodride.SessionTokens.create(bo.id, nil)

    Hoodride.Repo.query!(
      "CREATE TRIGGER refuse_out BEFORE DELETE ON user_tokens BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/people?q=Bo", "/admin/people/ban", %{
        "user_id" => "#{bo.id}",
        "reason" => "Spam",
        "q" => "Bo"
      })

    assert redirected_to(conn) == "/admin/people?q=Bo&error=failed"
    refute Moderation.banned?(Accounts.get_user(bo.id))
    body = conn |> recycle() |> get("/admin/people?q=Bo&error=failed") |> html_response(200)
    assert body =~ "Couldn&#39;t save right now — try again in a moment."
    refute body =~ "Banned"
  end

  # (round 7) banned meanwhile by another admin: told — the click did nothing
  test "banned meanwhile: told, their ban as it was", %{ann: ann, bo: bo} do
    :ok = Moderation.ban(bo.id, "First", "google:g-ann")

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/people?q=Bo", "/admin/people/ban", %{
        "user_id" => "#{bo.id}",
        "reason" => "Second",
        "q" => "Bo"
      })

    assert redirected_to(conn) == "/admin/people?q=Bo&error=banned"
    body = conn |> recycle() |> get("/admin/people?q=Bo&error=banned") |> html_response(200)
    assert body =~ "Already banned"
    body = conn |> recycle() |> get("/admin/reports?error=banned") |> html_response(200)
    assert body =~ "Already banned"
    body = conn |> recycle() |> get("/admin/reports?error=not_found") |> html_response(200)
    assert body =~ "That account is gone."
  end

  test "ban without a reason: refused, told", %{ann: ann, bo: bo} do
    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/people?q=Bo", "/admin/people/ban", %{
        "user_id" => "#{bo.id}",
        "reason" => "  ",
        "q" => "Bo"
      })

    assert redirected_to(conn) == "/admin/people?q=Bo&error=reason"
    refute Moderation.banned?(Accounts.get_user(bo.id))
  end

  # (round 41) a reason written, with a control character in it (pasted —
  # U+0085): "Write the reason" told her to do what she'd done. Said as
  # what it is, on People and on Reports (as the reject reason: round 40)
  test "a reason with a control character: refused, told it's the text — not 'write one'",
       %{ann: ann, bo: bo} do
    for {page, from} <- [
          {"/admin/people?q=Bo", %{"q" => "Bo"}},
          {"/admin/reports", %{"from" => "reports"}}
        ] do
      conn =
        ann
        |> admin_conn()
        |> page_then_post(
          page,
          "/admin/people/ban",
          Map.merge(from, %{"user_id" => "#{bo.id}", "reason" => "Sp\u0085am"})
        )

      back = redirected_to(conn)
      assert back =~ "error=text", page
      body = conn |> recycle() |> get(back) |> html_response(200)
      assert body =~ "Couldn&#39;t use that text — check it and save again.", page
      refute body =~ "Write the reason"
    end

    refute Moderation.banned?(Accounts.get_user(bo.id))
  end

  # (round 47) a reason over the limit (a crafted form: the box's own limit
  # stops a typed one): "too long" — never "write the reason", written
  test "a reason too long: refused, told it's too long — on People and on Reports", %{
    ann: ann,
    bo: bo
  } do
    long = String.duplicate("x", Hoodride.Limits.ban_reason_chars() + 1)
    assert Moderation.ban(bo.id, long, "google:g-ann") == {:error, :long}

    for {page, from} <- [
          {"/admin/people?q=Bo", %{"q" => "Bo"}},
          {"/admin/reports", %{"from" => "reports"}}
        ] do
      conn =
        ann
        |> admin_conn()
        |> page_then_post(
          page,
          "/admin/people/ban",
          Map.merge(from, %{"user_id" => "#{bo.id}", "reason" => long})
        )

      back = redirected_to(conn)
      assert back =~ "error=long", page
      body = conn |> recycle() |> get(back) |> html_response(200)
      assert body =~ "That reason is too long.", page
      refute body =~ "Write the reason"
    end
  end

  # (round 48) a crafted id past 64 bits: the database's driver refused it
  # as an error read as "busy" — "Couldn't save right now". Refused as no
  # one, nothing saved
  test "a person id past 64 bits: refused as no one — never 'couldn't save'", %{ann: ann, bo: bo} do
    for {path, fields} <- [
          {"/admin/people/ban", %{"reason" => "Spam", "q" => "Bo"}},
          {"/admin/approvals/approve", %{}},
          {"/admin/approvals/reject", %{"reason" => ""}}
        ] do
      conn =
        ann
        |> admin_conn()
        |> page_then_post(
          "/admin/people?q=Bo",
          path,
          Map.put(fields, "user_id", "99999999999999999999")
        )

      refute redirected_to(conn) =~ "error=failed", path
    end

    refute Moderation.banned?(Accounts.get_user(bo.id))
  end

  test "an admin can't be banned from here: told", %{ann: ann} do
    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/people?q=Ann", "/admin/people/ban", %{
        "user_id" => "#{ann.id}",
        "reason" => "x",
        "q" => "Ann"
      })

    assert redirected_to(conn) == "/admin/people?q=Ann&error=admin"
  end

  # (the spare-server test, 2026-12-31: your own row offered "Ban A", which
  # is then refused — as Remove on the Admins page, owner 2026-12-29)
  test "your own row: no Ban, no Stop their reports; others' rows have both", %{ann: ann, bo: bo} do
    body = ann |> admin_conn() |> get("/admin/people") |> html_response(200)
    assert body =~ "Ann"
    refute body =~ ~s(id="ban-fold-#{ann.id}")
    refute body =~ ~r/name="user_id" value="#{ann.id}"/
    assert body =~ ~s(id="ban-fold-#{bo.id}")
    assert body =~ "Stop their reports"

    # …but reporting already off (by another admin): your own way back
    {:ok, _} = Hoodride.Repo.query("UPDATE users SET reports_off_at = 1 WHERE id = ?", [ann.id])
    body = ann |> admin_conn() |> get("/admin/people?q=Ann") |> html_response(200)
    assert body =~ "Allow reports again"
  end

  test "crafted fields (not text, not a number): refused, nothing changed", %{ann: ann, bo: bo} do
    conn = admin_conn(ann) |> get("/admin/people")
    token = token_from(html_response(conn, 200))

    for body <- ["user_id[x]=1&reason=x", "user_id=abc&reason=x", "user_id=#{bo.id}&reason[x]=1"] do
      c =
        conn
        |> recycle()
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post("/admin/people/ban", "_csrf_token=#{token}&" <> body)

      assert redirected_to(c) =~ "/admin/people"
    end

    refute Moderation.banned?(Accounts.get_user(bo.id))
  end

  test "the search box's text goes back into the page as text, never markup", %{ann: ann} do
    body = ann |> admin_conn() |> get("/admin/people?q=%3Cb%3Ex") |> html_response(200)
    refute body =~ "<b>x"
    assert body =~ "&lt;b&gt;x"
  end

  test "unban: free again, told", %{ann: ann, bo: bo} do
    :ok = Moderation.ban(bo.id, "Spam", "google:g-ann")

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/people?q=Bo", "/admin/people/unban", %{
        "user_id" => "#{bo.id}",
        "q" => "Bo"
      })

    assert redirected_to(conn) == "/admin/people?q=Bo&done=unbanned"
    refute Moderation.banned?(Accounts.get_user(bo.id))
  end

  describe "the Appeals page (under Reports)" do
    test "each waiting appeal: who, the reason, their message — Lift ban / Keep ban", %{
      ann: ann,
      bo: bo
    } do
      :ok = Moderation.ban(bo.id, "Spam", "google:g-ann")
      :ok = Moderation.appeal(bo.id, "I only <i>asked</i> once")
      body = ann |> admin_conn() |> get("/admin/appeals") |> html_response(200)
      assert body =~ "Bo Smith"
      assert body =~ "Spam"
      assert body =~ "I only &lt;i&gt;asked&lt;/i&gt; once"
      assert body =~ ~s(<input type="hidden" name="decision" value="lift">)
      assert body =~ ~s(<input type="hidden" name="decision" value="keep">)
      # under Reports in the menu
      assert body =~ ~r{<a href="/admin/reports" aria-current="page"}
    end

    test "lift: unbanned; keep: still banned — told", %{ann: ann, bo: bo} do
      :ok = Moderation.ban(bo.id, "Spam", "google:g-ann")
      :ok = Moderation.appeal(bo.id, "sorry")
      [a] = Moderation.waiting_appeals()

      conn =
        ann
        |> admin_conn()
        |> page_then_post("/admin/appeals", "/admin/appeals/decide", %{
          "id" => "#{a.id}",
          "decision" => "lift"
        })

      assert redirected_to(conn) == "/admin/appeals?done=lifted"
      refute Moderation.banned?(Accounts.get_user(bo.id))

      # (review round 2) decided already (another admin, an old page):
      # nothing said done
      conn =
        ann
        |> admin_conn()
        |> page_then_post("/admin/appeals", "/admin/appeals/decide", %{
          "id" => "#{a.id}",
          "decision" => "keep"
        })

      assert redirected_to(conn) == "/admin/appeals"
    end

    test "a decision that isn't one: refused", %{ann: ann, bo: bo} do
      :ok = Moderation.ban(bo.id, "Spam", "google:g-ann")
      :ok = Moderation.appeal(bo.id, "sorry")
      [a] = Moderation.waiting_appeals()

      conn =
        ann
        |> admin_conn()
        |> page_then_post("/admin/appeals", "/admin/appeals/decide", %{
          "id" => "#{a.id}",
          "decision" => "delete"
        })

      assert redirected_to(conn) == "/admin/appeals"
      assert Moderation.banned?(Accounts.get_user(bo.id))
    end

    test "the menu's badge: appeals waiting", %{ann: ann, bo: bo} do
      :ok = Moderation.ban(bo.id, "Spam", "google:g-ann")
      :ok = Moderation.appeal(bo.id, "sorry")
      body = ann |> admin_conn() |> get("/admin") |> html_response(200)
      [nav] = Regex.run(~r{<nav class="admin-nav".*?</nav>}s, body)
      assert nav =~ ~r{href="/admin/reports"[^>]*>[^<]*<span class="admin-badge"[^>]*>1</span>}
    end

    # (round 41) the counts refused by the database: the page all the same,
    # no badges this once (any other error is a bug, and still raises)
    test "the menu's badges while the database refuses the counts: the page, no badges", %{
      ann: ann,
      bo: bo
    } do
      # (round 42: one waiting first — "no badge" then means the rescue)
      :ok = Moderation.ban(bo.id, "Spam", "google:g-ann")
      :ok = Moderation.appeal(bo.id, "sorry")
      Hoodride.Repo.query!("ALTER TABLE appeals RENAME TO appeals_away")
      body = ann |> admin_conn() |> get("/admin/activity") |> html_response(200)
      [nav] = Regex.run(~r{<nav class="admin-nav".*?</nav>}s, body)
      refute nav =~ "admin-badge"
      # (the tabs' own too)
      tabs = ann |> admin_conn() |> get("/admin/people") |> html_response(200)
      refute tabs =~ "admin-badge"
    end
  end

  # (round 40: the branches no test reached)
  describe "the other answers" do
    test "a ban's reason with a control character: refused as its text (:text) — not banned",
         %{ann: ann, bo: bo} do
      assert Moderation.ban(bo.id, "bell " <> <<7>>, "google:g-ann") == {:error, :text}
      refute Moderation.banned?(Accounts.get_user(bo.id))
      :ok = Moderation.ban(bo.id, "Spam", "google:g-ann")
      assert Moderation.appeal(bo.id, "bell " <> <<7>>) == {:error, :message}
      _ = ann
    end

    test "Lift ban: a made-up id, not banned, the database refusing", %{ann: ann, bo: bo} do
      conn =
        ann
        |> admin_conn()
        |> page_then_post("/admin/people?q=Bo", "/admin/people/unban", %{
          "user_id" => "x",
          "q" => "Bo"
        })

      assert redirected_to(conn) == "/admin/people"

      # not banned (lifted elsewhere): the page as it is, no "lifted"
      conn =
        ann
        |> admin_conn()
        |> page_then_post("/admin/people?q=Bo", "/admin/people/unban", %{
          "user_id" => "#{bo.id}",
          "q" => "Bo"
        })

      assert redirected_to(conn) == "/admin/people?q=Bo"

      :ok = Moderation.ban(bo.id, "Spam", "google:g-ann")

      Repo.query!(
        "CREATE TRIGGER refuse_u BEFORE UPDATE ON users BEGIN SELECT RAISE(ABORT, 'busy'); END"
      )

      conn =
        ann
        |> admin_conn()
        |> page_then_post("/admin/people?q=Bo", "/admin/people/unban", %{
          "user_id" => "#{bo.id}",
          "ban_at" => "#{Accounts.get_user(bo.id).banned_at}",
          "q" => "Bo"
        })

      Repo.query!("DROP TRIGGER refuse_u")
      assert redirected_to(conn) == "/admin/people?q=Bo&error=failed"
      assert Moderation.banned?(Accounts.get_user(bo.id))
    end

    test "an appeal decided while the database refuses: told, still waiting", %{ann: ann, bo: bo} do
      :ok = Moderation.ban(bo.id, "Spam", "google:g-ann")
      :ok = Moderation.appeal(bo.id, "Please")
      [%{id: id}] = Moderation.waiting_appeals()

      Repo.query!(
        "CREATE TRIGGER refuse_a BEFORE UPDATE ON appeals BEGIN SELECT RAISE(ABORT, 'busy'); END"
      )

      conn =
        ann
        |> admin_conn()
        |> page_then_post("/admin/appeals", "/admin/appeals/decide", %{
          "id" => "#{id}",
          "decision" => "lift"
        })

      Repo.query!("DROP TRIGGER refuse_a")
      assert redirected_to(conn) == "/admin/appeals?error=failed"
      assert [%{id: ^id}] = Moderation.waiting_appeals()
      assert Moderation.banned?(Accounts.get_user(bo.id))
    end

    test "Approve someone who isn't there: back to Approvals, nothing said done", %{ann: ann} do
      conn =
        ann
        |> admin_conn()
        |> page_then_post("/admin/approvals", "/admin/approvals/approve", %{"user_id" => "987654"})

      assert redirected_to(conn) == "/admin/approvals"
    end

    test "the empty pages say so: a search with no one, Approvals off, no one waiting, no appeals",
         %{ann: ann} do
      body = ann |> admin_conn() |> get("/admin/people?q=Zzzz") |> html_response(200)
      assert body =~ "No one by that name"
      body = ann |> admin_conn() |> get("/admin/approvals") |> html_response(200)
      assert body =~ "Approvals are off — turn them on at Home."
      :ok = Hoodride.Approvals.set_mode("drivers", "google:g-ann")
      body = ann |> admin_conn() |> get("/admin/approvals") |> html_response(200)
      assert body =~ "No one is waiting"
      body = ann |> admin_conn() |> get("/admin/appeals") |> html_response(200)
      assert body =~ "No appeals waiting"
    end
  end

  # (owner, 2026-12-12: "this person can't report anymore… can report again
  # when allowed") — from their row on People; recorded in Activity
  test "People: stop someone's reports, then allow them again", %{ann: ann, bo: bo} do
    page = "/admin/people?q=Bo"
    body = ann |> admin_conn() |> get(page) |> html_response(200)
    assert body =~ ~s(action="/admin/people/reports")
    assert body =~ "Stop their reports"

    conn =
      ann
      |> admin_conn()
      |> page_then_post(page, "/admin/people/reports", %{
        "user_id" => "#{bo.id}",
        "what" => "off",
        "q" => "Bo"
      })

    assert redirected_to(conn) == "/admin/people?q=Bo&done=reports_off"
    assert Hoodride.Reports.reports_off?(bo.id)

    body = ann |> admin_conn() |> get("/admin/people?q=Bo&done=reports_off") |> html_response(200)
    assert body =~ "Reporting turned off"
    assert body =~ ~s(<span class="admin-tag">Can&#39;t report</span>)
    assert body =~ "Allow reports again"

    conn =
      ann
      |> admin_conn()
      |> page_then_post(page, "/admin/people/reports", %{
        "user_id" => "#{bo.id}",
        "what" => "on",
        "q" => "Bo"
      })

    assert redirected_to(conn) == "/admin/people?q=Bo&done=reports_on"
    refute Hoodride.Reports.reports_off?(bo.id)

    assert ann |> admin_conn() |> get("/admin/people?q=Bo&done=reports_on") |> html_response(200) =~
             "Reporting turned back on"

    log = ann |> admin_conn() |> get("/admin/activity") |> html_response(200)
    assert log =~ "Reporting turned off"
    assert log =~ "Reporting turned back on"

    # (a crafted value: nothing done)
    conn =
      ann
      |> admin_conn()
      |> page_then_post(page, "/admin/people/reports", %{"user_id" => "#{bo.id}", "what" => "x"})

    assert redirected_to(conn) =~ "/admin/people"
    refute Hoodride.Reports.reports_off?(bo.id)
  end
end
