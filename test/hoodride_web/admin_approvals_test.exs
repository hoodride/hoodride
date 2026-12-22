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

  test "Home: the setting — its three choices, the one in force checked, how many it would stop",
       %{ann: ann} do
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)
    assert body =~ ~s(action="/admin/approval")
    for v <- ~w(off drivers everyone), do: assert(body =~ ~s(name="mode" value="#{v}"))
    assert body =~ ~r{value="off" checked}
    # Bo (Ann is an admin: never counted)
    # (no plural forms to translate: a count after a colon)
    assert body =~ "Accounts that would need approval now: 1"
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

  test "approve: out of the queue, told", %{ann: ann, bo: bo} do
    :ok = Approvals.apply(bo.id)

    conn =
      ann
      |> admin_conn()
      |> page_then_post("/admin/approvals", "/admin/approvals/approve", %{"user_id" => "#{bo.id}"})

    assert redirected_to(conn) == "/admin/approvals?done=approved&who=#{bo.id}"
    assert Approvals.status(Accounts.get_user(bo.id)) == {:approved, nil}
  end

  test "Reject with a reason: told; the reason kept; the page says Rejected.", %{ann: ann, bo: bo} do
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
    assert body =~ "Rejected."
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

  test "People: someone not approved, with approvals on — Approve there too", %{ann: ann, bo: bo} do
    :ok = Approvals.set_mode("drivers", "google:g-ann")
    :ok = Approvals.reject(bo.id, nil, "google:g-ann")
    body = ann |> admin_conn() |> get("/admin/people?q=Bo") |> html_response(200)
    assert body =~ ~s(action="/admin/approvals/approve")
  end
end
