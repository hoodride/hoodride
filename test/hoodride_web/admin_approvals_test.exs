defmodule HoodrideWeb.AdminApprovalsTest do
  # The admin's side of approvals (admin batch 2, part 3 — owner,
  # 2026-12-11): the setting on Home (Off / Drivers only / Everyone — how
  # many it stops said before saving), the Approvals tab under People
  # (Approve / Reject, a reason optional), the menu's badge.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Admin, Approvals, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("settings")
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)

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

  test "Home: the setting — its three choices, the one in force checked", %{ann: ann} do
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)
    assert body =~ ~s(action="/admin/approval")
    for v <- ~w(off drivers everyone), do: assert(body =~ ~s(name="mode" value="#{v}"))
    assert body =~ ~r{value="off" checked}
  end

  test "saved: in force, told; anything else refused", %{ann: ann} do
    conn =
      ann |> admin_conn() |> page_then_post("/admin", "/admin/approval", %{"mode" => "drivers"})

    assert redirected_to(conn) == "/admin?saved=approval"
    assert Approvals.mode() == "drivers"

    conn =
      ann |> admin_conn() |> page_then_post("/admin", "/admin/approval", %{"mode" => "maybe"})

    assert redirected_to(conn) == "/admin"
    assert Approvals.mode() == "drivers"
  end

  # (round 9) the database refusing a setting's save: told on Home — never
  # a crash page
  test "the setting while the database refuses: told, not a crash page", %{ann: ann} do
    Hoodride.Repo.query!(
      "CREATE TRIGGER refuse_set BEFORE INSERT ON settings BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    conn =
      ann |> admin_conn() |> page_then_post("/admin", "/admin/approval", %{"mode" => "everyone"})

    assert redirected_to(conn) == "/admin?error=failed"
    assert Approvals.mode() == "off"
  end

  test "the Approvals tab: who asked — Approve, Reject (a reason optional)", %{
    ann: ann,
    bo: bo
  } do
    :ok = Approvals.apply(bo.id)
    body = ann |> admin_conn() |> get("/admin/approvals") |> html_response(200)
    assert body =~ "Bo"
    # (when they asked, as the privacy page says the admin sees — round 5)
    # (the exact moment, the UTC day labeled — admin dates: owner, 2026-12-12)
    assert body =~
             ~r/Asked <time datetime="\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z">\d{4}-\d{2}-\d{2} UTC<\/time>/

    assert body =~ ~s(action="/admin/approvals/approve")
    assert body =~ ~s(action="/admin/approvals/reject")

    assert body =~
             ~r{<textarea name="reason"[^>]*maxlength="#{Hoodride.Limits.reject_reason_chars()}"}

    # (round 25: named by whom it's about — Firefox's restored tab puts
    # typing back by id, never on another person's form)
    assert body =~ ~s(id="reject-reason-#{bo.id}")

    assert body =~ ~r{<a href="/admin/people" aria-current="page"}
  end

  # (round 8) the database refusing: told "try again", never a crash page
  test "approve while the database refuses: told, nothing changed", %{ann: ann, bo: bo} do
    :ok = Approvals.apply(bo.id)

    Hoodride.Repo.query!(
      "CREATE TRIGGER refuse_upd BEFORE UPDATE ON users BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/approvals", "/admin/approvals/approve", %{"user_id" => "#{bo.id}"})

    assert redirected_to(conn) == "/admin/approvals?error=failed"
    # (nothing changed: still waiting, nothing recorded — round 9)
    assert Approvals.status(Accounts.get_user(bo.id)) == {:waiting, nil}
    body = conn |> recycle() |> get("/admin/approvals?error=failed") |> html_response(200)
    assert body =~ "Couldn&#39;t save right now — try again in a moment."
  end

  # (review round N6 test gap — GDPR minimisation, through the real form)
  # approved from People: no Undo offered there, the earlier turn-down not
  # kept; from Approvals: kept for its Undo
  test "approved from People keeps no turn-down; from Approvals, kept for its Undo", %{
    ann: ann,
    bo: bo
  } do
    for {from, kept?} <- [{"people", false}, {nil, true}] do
      import Ecto.Query

      Repo.update_all(from(u in Accounts.User, where: u.id == ^bo.id),
        set: [approved_at: nil, approved_by: nil, undo_rejected_at: nil, undo_reject_reason: nil]
      )

      :ok = Approvals.reject(bo.id, "Blurry", "google:g-ann")
      fields = %{"user_id" => "#{bo.id}"}
      fields = if from, do: Map.put(fields, "from", from), else: fields
      page = if from, do: "/admin/people", else: "/admin/approvals"
      _ = ann |> admin_conn() |> page_then_post(page, "/admin/approvals/approve", fields)
      u = Repo.get!(Accounts.User, bo.id)
      assert is_integer(u.approved_at), inspect(from)

      assert u.undo_reject_reason == "Blurry" == kept?,
             "from #{inspect(from)}: #{inspect(u.undo_reject_reason)}"

      assert is_integer(u.undo_rejected_at) == kept?,
             "from #{inspect(from)}: #{inspect(u.undo_rejected_at)}"
    end
  end

  # (cleanup batch — Fowler's optimistic offline lock, Rails' lock_version,
  # HTTP's If-Match: a save made from an old view refused and said, never
  # applied over a newer decision) Approve carries the decision count its
  # page saw
  defp ver(id), do: Accounts.get_user(id).decision_version

  test "Approve from a page that saw them waiting, rejected meanwhile: refused, said; the turn-down stays",
       %{ann: ann, bo: bo} do
    :ok = Approvals.apply(bo.id)
    conn = ann |> admin_conn() |> get("/admin/approvals")
    html = html_response(conn, 200)
    v = ver(bo.id)
    assert html =~ ~s(<input type="hidden" name="seen" value="#{v}">)
    # another admin turns them down meanwhile
    :ok = Approvals.reject(bo.id, "Blurry", "google:g-other")

    conn =
      conn
      |> recycle()
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post(
        "/admin/approvals/approve",
        URI.encode_query(%{
          "user_id" => "#{bo.id}",
          "seen" => "#{v}",
          "_csrf_token" => token_from(html)
        })
      )

    assert redirected_to(conn) == "/admin/approvals?error=rejected"
    assert {:rejected, "Blurry"} = Approvals.status(Accounts.get_user(bo.id))

    # (round C3: said as what became of that row — data-row-said — on both
    # pages: admin.js keeps only such a refusal's row)
    for page <- ["/admin/approvals?error=rejected", "/admin/people?error=rejected"] do
      told = ann |> admin_conn() |> get(page) |> html_response(200)

      assert told =~
               ~s(<p class="admin-note" role="alert" data-result data-row-said>Not approved — they were rejected meanwhile.</p>),
             page
    end
  end

  test "People: Approve of a turned-down person carries that decision; a newer turn-down meanwhile refuses it",
       %{ann: ann, bo: bo} do
    :ok = Approvals.set_mode("drivers", "google:g-ann")
    :ok = Approvals.reject(bo.id, "Blurry", "google:g-ann")
    v = ver(bo.id)
    html = ann |> admin_conn() |> get("/admin/people") |> html_response(200)
    assert html =~ ~s(<input type="hidden" name="seen" value="#{v}">)

    fields = %{"user_id" => "#{bo.id}", "from" => "people", "q" => ""}
    # a newer turn-down (another admin's)
    :ok = Approvals.reject(bo.id, "Blurrier", "google:g-other")

    conn =
      ann
      |> admin_conn()
      |> page_then_post(
        "/admin/people",
        "/admin/approvals/approve",
        Map.put(fields, "seen", "#{v}")
      )

    assert redirected_to(conn) =~ "error=rejected"
    assert {:rejected, "Blurrier"} = Approvals.status(Accounts.get_user(bo.id))

    # the turn-down the page saw: approved, as asked
    conn =
      ann
      |> admin_conn()
      |> page_then_post(
        "/admin/people",
        "/admin/approvals/approve",
        Map.put(fields, "seen", "#{ver(bo.id)}")
      )

    assert redirected_to(conn) =~ "done=approved"
    assert {:approved, nil} = Approvals.status(Accounts.get_user(bo.id))
  end

  # (cleanup batch — times are whole seconds: two turn-downs in the same
  # second have the same time; their count tells them apart, Rails'
  # lock_version) the page saw the first; another admin's, the same
  # second: refused
  # (round D5 gap) every decision counts — approve, turn-down, take-back
  test "each decision adds one to the count: approve, reject, take back", %{bo: bo} do
    v0 = ver(bo.id)
    :ok = Approvals.reject(bo.id, nil, "google:g-ann")
    assert ver(bo.id) == v0 + 1
    :ok = Approvals.approve(bo.id, "google:g-ann", undo: false)
    assert ver(bo.id) == v0 + 2
    :ok = Approvals.take_back(bo.id, "google:g-ann")
    assert ver(bo.id) == v0 + 3
  end

  test "two turn-downs in the same second: an Approve seen with the first is refused", %{
    ann: ann,
    bo: bo
  } do
    import Ecto.Query
    :ok = Approvals.set_mode("drivers", "google:g-ann")
    :ok = Approvals.reject(bo.id, "Blurry", "google:g-ann")
    v = ver(bo.id)
    at = Accounts.get_user(bo.id).rejected_at
    :ok = Approvals.reject(bo.id, "Not you", "google:g-other")
    # (the same second, whatever the clock did)
    Repo.update_all(from(u in Accounts.User, where: u.id == ^bo.id), set: [rejected_at: at])

    fields = %{"user_id" => "#{bo.id}", "from" => "people", "q" => "", "seen" => "#{v}"}

    conn =
      ann |> admin_conn() |> page_then_post("/admin/people", "/admin/approvals/approve", fields)

    assert redirected_to(conn) =~ "error=rejected"
    assert {:rejected, "Not you"} = Approvals.status(Accounts.get_user(bo.id))
  end

  # (round C1 — a conflict only when the same thing changed: Hibernate's
  # dirty-field check, OpenEdge's field-level conflicts) the turn-down the
  # page saw TAKEN BACK meanwhile — they wait again: the Approve contradicts
  # no one's newer decision, it lands; and never "rejected meanwhile" when
  # they aren't (facts, not reasons)
  test "People: the turn-down the page saw taken back meanwhile — the Approve lands",
       %{ann: ann, bo: bo} do
    :ok = Approvals.set_mode("drivers", "google:g-ann")
    :ok = Approvals.reject(bo.id, "Blurry", "google:g-ann")
    v = ver(bo.id)
    # (another admin approved them, then took it back: waiting, no turn-down)
    :ok = Approvals.approve(bo.id, "google:g-other", undo: false)
    :ok = Approvals.take_back(bo.id, "google:g-other")
    refute match?({:rejected, _}, Approvals.status(Accounts.get_user(bo.id)))

    fields = %{"user_id" => "#{bo.id}", "from" => "people", "q" => "", "seen" => "#{v}"}

    conn =
      ann |> admin_conn() |> page_then_post("/admin/people", "/admin/approvals/approve", fields)

    refute redirected_to(conn) =~ "error=rejected"
    assert {:approved, nil} = Approvals.status(Accounts.get_user(bo.id))
  end

  # (round C1) what the page saw matching: the Approve lands — from
  # Approvals and from People; none sent (a page from before it): unchecked;
  # someone approved meanwhile: "Already approved." (cleanup batch)
  test "Approve with what the page saw still true: approved; none sent: unchecked; approved meanwhile: said",
       %{ann: ann, bo: bo} do
    import Ecto.Query
    :ok = Approvals.set_mode("drivers", "google:g-ann")

    unapprove = fn ->
      Repo.update_all(from(u in Accounts.User, where: u.id == ^bo.id),
        set: [approved_at: nil, approved_by: nil, rejected_at: nil, reject_reason: nil]
      )

      :ok = Approvals.apply(bo.id)
    end

    for {page, fields} <- [
          {"/admin/approvals", %{"seen" => :now}},
          {"/admin/people", %{"seen" => :now, "from" => "people", "q" => ""}},
          {"/admin/approvals", %{}}
        ] do
      unapprove.()
      fields = Map.new(fields, fn {k, x} -> {k, if(x == :now, do: "#{ver(bo.id)}", else: x)} end)

      conn =
        ann
        |> admin_conn()
        |> page_then_post(
          page,
          "/admin/approvals/approve",
          Map.put(fields, "user_id", "#{bo.id}")
        )

      assert redirected_to(conn) =~ "done=approved", inspect(fields)
      assert {:approved, nil} = Approvals.status(Accounts.get_user(bo.id)), inspect(fields)
    end

    # (People draws a waiting person's Approve with the count it saw)
    unapprove.()
    people = ann |> admin_conn() |> get("/admin/people") |> html_response(200)

    assert people =~
             ~r{<input type="hidden" name="user_id" value="#{bo.id}">\s*<input type="hidden" name="from" value="people">\s*<input type="hidden" name="seen" value="#{ver(bo.id)}">}

    :ok = Approvals.approve(bo.id, "google:g-ann")

    # (cleanup batch — another admin's done it: the state as it is now, a
    # calm note, never silence, never an error — "Already approved.")
    for {page, extra, back} <- [
          {"/admin/approvals", %{}, "/admin/approvals?done=already"},
          {"/admin/people", %{"from" => "people", "q" => ""}, "/admin/people?done=already"}
        ] do
      conn =
        ann
        |> admin_conn()
        |> page_then_post(
          page,
          "/admin/approvals/approve",
          Map.merge(extra, %{"user_id" => "#{bo.id}", "seen" => "#{ver(bo.id)}"})
        )

      assert redirected_to(conn) == back
      told = ann |> admin_conn() |> get(back) |> html_response(200)
      assert told =~ ~s(<p class="admin-ok" role="status">Already approved</p>), back
      refute told =~ "data-result", back
    end
  end

  # (round C1 — OWASP input validation: a range checked before use; cleanup
  # batch: a list or a map too) a value no page draws: refused, nothing
  # changed — never an error page
  test "Approve with a 'seen' no page draws: refused, nothing changed", %{ann: ann, bo: bo} do
    :ok = Approvals.apply(bo.id)

    # (round D8 — OWASP: an allow-list, digits only; the exact limit too)
    for q <- [
          "seen=99999999999999999999",
          "seen=9223372036854775808",
          "seen=-1",
          "seen=%2B0",
          "seen=0x",
          "seen=1abc",
          "seen=",
          "seen[]=1",
          "seen[a]=1"
        ] do
      conn = ann |> admin_conn() |> get("/admin/approvals")
      html = html_response(conn, 200)

      conn =
        conn
        |> recycle()
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post(
          "/admin/approvals/approve",
          "user_id=#{bo.id}&#{q}&_csrf_token=" <> URI.encode_www_form(token_from(html))
        )

      assert conn.status == 302, q
      # (round D9: the plain way back — never "Couldn't save right now", a
      # number past what the database holds reaching it)
      assert redirected_to(conn) == "/admin/approvals", q
      assert {:waiting, nil} = Approvals.status(Accounts.get_user(bo.id)), q
    end

    # (round D9: the exact limit itself — the largest count the database
    # holds — is a count like any other: approved)
    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/approvals", "/admin/approvals/approve", %{
        "user_id" => "#{bo.id}",
        "seen" => "9223372036854775807"
      })

    assert redirected_to(conn) =~ "done=approved"
    assert {:approved, nil} = Approvals.status(Accounts.get_user(bo.id))
    import Ecto.Query

    Repo.update_all(from(u in Accounts.User, where: u.id == ^bo.id),
      set: [approved_at: nil, approved_by: nil]
    )

    # (round C2 — facts, not reasons) such a value on someone turned down:
    # never "rejected meanwhile" — the page can't have seen anything
    :ok = Approvals.reject(bo.id, nil, "google:g-ann")

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/approvals", "/admin/approvals/approve", %{
        "user_id" => "#{bo.id}",
        "seen" => "-1"
      })

    refute redirected_to(conn) =~ "error=rejected"
    assert {:rejected, _} = Approvals.status(Accounts.get_user(bo.id))
  end

  test "approve: out of the queue, told", %{ann: ann, bo: bo} do
    :ok = Approvals.apply(bo.id)

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/approvals", "/admin/approvals/approve", %{"user_id" => "#{bo.id}"})

    assert redirected_to(conn) == "/admin/approvals?done=approved&who=#{bo.id}"
    assert Approvals.status(Accounts.get_user(bo.id)) == {:approved, nil}
  end

  test "Reject with a reason: told; the reason kept; the page says Rejected", %{ann: ann, bo: bo} do
    :ok = Approvals.apply(bo.id)

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/approvals", "/admin/approvals/reject", %{
        "user_id" => "#{bo.id}",
        "reason" => "Not from here"
      })

    assert redirected_to(conn) == "/admin/approvals?done=rejected"
    assert Approvals.status(Accounts.get_user(bo.id)) == {:rejected, "Not from here"}
    # (the page it comes back to says so — "Rejected.", owner 2026-12-12)
    body = ann |> admin_conn() |> get("/admin/approvals?done=rejected") |> html_response(200)
    assert body =~ "Rejected"
    refute body =~ "Turned down"
  end

  # (round 38) the longest reason the box allows, in a script of 4-byte
  # characters (each byte %XX in the form: 12 bytes a character) — reaches
  # the server, not refused as too big (Limits admin_form_bytes)
  test "Reject with the longest reason, 4-byte characters: rejected", %{ann: ann, bo: bo} do
    :ok = Approvals.apply(bo.id)
    reason = String.duplicate("𝌆", Hoodride.Limits.reject_reason_chars())

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/approvals", "/admin/approvals/reject", %{
        "user_id" => "#{bo.id}",
        "reason" => reason
      })

    assert redirected_to(conn) == "/admin/approvals?done=rejected"
    assert Approvals.status(Accounts.get_user(bo.id)) == {:rejected, reason}
  end

  # (round 38: the controller's other two ways, untested)
  test "Reject with a reason one past the longest: told, still waiting; a made-up person: back to Approvals",
       %{ann: ann, bo: bo} do
    :ok = Approvals.apply(bo.id)

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/approvals", "/admin/approvals/reject", %{
        "user_id" => "#{bo.id}",
        "reason" => String.duplicate("a", Hoodride.Limits.reject_reason_chars() + 1)
      })

    assert redirected_to(conn) == "/admin/approvals?error=reason"
    assert Approvals.status(Accounts.get_user(bo.id)) == {:waiting, nil}

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/approvals", "/admin/approvals/reject", %{
        "user_id" => "x",
        "reason" => "Not from here"
      })

    assert redirected_to(conn) == "/admin/approvals"
    assert Approvals.status(Accounts.get_user(bo.id)) == {:waiting, nil}
  end

  # (round 40) a control character (a pasted bell, a form feed): refused —
  # and told so neutrally, never "too long" for a short reason
  test "Reject with a control character in the reason: told to check it, not 'too long'; still waiting",
       %{ann: ann, bo: bo} do
    :ok = Approvals.apply(bo.id)
    assert Approvals.reject(bo.id, "bell " <> <<7>>, "google:a") == {:error, :text}

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/approvals", "/admin/approvals/reject", %{
        "user_id" => "#{bo.id}",
        "reason" => "Not from " <> <<12>> <> "here"
      })

    assert redirected_to(conn) == "/admin/approvals?error=text"
    assert Approvals.status(Accounts.get_user(bo.id)) == {:waiting, nil}

    body = ann |> admin_conn() |> get("/admin/approvals?error=text") |> html_response(200)
    assert body =~ "Couldn&#39;t use that text — check it and save again."
    refute body =~ "too long"
  end

  test "crafted fields: refused, nothing changed", %{ann: ann, bo: bo} do
    :ok = Approvals.apply(bo.id)

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/approvals", "/admin/approvals/approve", %{"user_id" => "x"})

    assert redirected_to(conn) == "/admin/approvals"
    assert Approvals.status(Accounts.get_user(bo.id)) == {:waiting, nil}
  end

  test "the menu's badge on People: how many asked — none while approvals are off", %{
    ann: ann,
    bo: bo
  } do
    :ok = Approvals.set_mode("drivers", "google:g-ann")
    :ok = Approvals.apply(bo.id)

    nav = fn ->
      body = ann |> admin_conn() |> get("/admin") |> html_response(200)
      [nav] = Regex.run(~r{<nav class="admin-nav".*?</nav>}s, body)
      nav
    end

    assert nav.() =~ ~r{href="/admin/people"[^>]*>[^<]*<span class="admin-badge"[^>]*>1</span>}
    # (round 17) approvals off: nothing waits on an admin — no badge
    :ok = Approvals.set_mode("off", "google:g-ann")
    refute nav.() =~ ~r{href="/admin/people"[^>]*>[^<]*<span class="admin-badge"}
  end

  # (owner, 2026-12-31) People said 1, and nothing said which tab
  test "the Approvals tab has the same count; none while approvals are off", %{ann: ann, bo: bo} do
    :ok = Approvals.set_mode("drivers", "google:g-ann")
    :ok = Approvals.apply(bo.id)

    tabs = fn ->
      body = ann |> admin_conn() |> get("/admin/people") |> html_response(200)
      [tabs] = Regex.run(~r{<nav class="admin-tabs".*?</nav>}s, body)
      tabs
    end

    assert tabs.() =~
             ~r{href="/admin/approvals"[^>]*>[^<]*<span class="admin-badge"[^>]*>1</span>}

    refute tabs.() =~ ~r{href="/admin/people"[^>]*>[^<]*<span class="admin-badge"}
    :ok = Approvals.set_mode("off", "google:g-ann")
    refute tabs.() =~ "admin-badge"
  end

  test "People: someone not approved, with approvals on — Approve there too", %{ann: ann, bo: bo} do
    :ok = Approvals.set_mode("drivers", "google:g-ann")
    :ok = Approvals.reject(bo.id, nil, "google:g-ann")
    body = ann |> admin_conn() |> get("/admin/people?q=Bo") |> html_response(200)
    assert body =~ ~s(action="/admin/approvals/approve")
  end
end
