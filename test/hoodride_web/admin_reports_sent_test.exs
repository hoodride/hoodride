defmodule HoodrideWeb.AdminReportsSentTest do
  # (owner, 2026-12-18) someone banned, or their reporting stopped, with
  # reports of their own still open about others: the Ban and Stop forms
  # offer to dismiss those too (Stop: ticked; Ban: not — a banned person
  # can still be a real victim). Only theirs; only the ones the page
  # showed; one log entry. The queue marks a report whose sender is banned
  # or can't report — their state now, never a saved note.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Moderation, Reports, Repo}
  import Ecto.Query, only: [from: 2]
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("admin_actions")

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    Repo.insert_all("admins", [%{identity: "google:g-ann", inserted_at: System.os_time(:second)}])
    {:ok, bo} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-bo", name: "Bo"})
    {:ok, cy} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-cy", name: "Cy"})

    {:ok, dee} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dee", name: "Dee"})

    {:ok, ed} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ed", name: "Ed"})
    # Dan's part: Cy sent two (about Bo, about Dee); Ed sent one about Bo
    :ok = Reports.report(cy.id, bo.id, "harassment", nil)
    :ok = Reports.report(cy.id, dee.id, "scam", nil)
    :ok = Reports.report(ed.id, bo.id, "payment", nil)
    # (one of Cy's already decided: never counted, never dismissed again —
    # round 19)
    :ok = Reports.report(cy.id, ed.id, "other", nil)
    :ok = Reports.dismiss(ed.id, "google:x")
    on_exit(fn -> Hoodride.RaceHooks.clear() end)
    %{ann: Accounts.get_user(ann.id), bo: bo, cy: cy, dee: dee, ed: ed}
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

  defp open_by(reporter),
    do:
      Repo.one(
        from(r in "reports",
          where: r.reporter_id == ^reporter and is_nil(r.decided_at),
          select: count()
        )
      )

  defp newest_by(reporter),
    do:
      Repo.one(
        from(r in "reports",
          where: r.reporter_id == ^reporter and is_nil(r.decided_at),
          select: max(r.id)
        )
      )

  defp logged(action),
    do: Repo.all(from(a in "admin_actions", where: a.action == ^action, select: a.target))

  describe "the server" do
    test "Ban with their reports: only theirs dismissed, up to the page's newest; one entry",
         %{cy: cy, ed: ed} do
      upto = newest_by(cy.id)
      # (sent after the page was drawn: stays)
      {:ok, fi} =
        Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-fi", name: "Fi"})

      :ok = Reports.report(cy.id, fi.id, "other", nil)

      assert Moderation.ban(cy.id, "Spam", "google:a", dismiss_sent: upto) == :ok
      assert open_by(cy.id) == 1
      assert open_by(ed.id) == 1
      assert logged("dismiss_reports_sent") == ["google:g-cy"]

      decided =
        Repo.all(
          from(r in "reports",
            where: r.reporter_id == ^cy.id and r.decided_by == "google:a",
            select: {r.decision, r.decided_by}
          )
        )

      assert decided == [{"dismissed", "google:a"}, {"dismissed", "google:a"}]
    end

    test "Ban without it: theirs stay open, nothing logged", %{cy: cy} do
      assert Moderation.ban(cy.id, "Spam", "google:a") == :ok
      assert open_by(cy.id) == 2
      assert logged("dismiss_reports_sent") == []
    end

    test "a Ban refused (banned already, an admin): nothing dismissed", %{ann: ann, cy: cy} do
      :ok = Moderation.ban(cy.id, "Spam", "google:a")

      assert Moderation.ban(cy.id, "Again", "google:a", dismiss_sent: newest_by(cy.id)) ==
               {:error, :banned}

      assert open_by(cy.id) == 2

      :ok = Reports.report(ann.id, cy.id, "other", nil)

      assert Moderation.ban(ann.id, "No", "google:a", dismiss_sent: newest_by(ann.id)) ==
               {:error, :admin}

      assert open_by(ann.id) == 1
      assert logged("dismiss_reports_sent") == []
    end

    test "Stop with their reports: dismissed; without: kept; off already: nothing", %{
      cy: cy,
      ed: ed
    } do
      assert Reports.stop_reports(ed.id, "google:a") == :ok
      assert open_by(ed.id) == 1

      assert Reports.stop_reports(cy.id, "google:a", newest_by(cy.id)) == :ok
      assert open_by(cy.id) == 0
      assert logged("dismiss_reports_sent") == ["google:g-cy"]

      assert Reports.stop_reports(ed.id, "google:a", newest_by(ed.id)) == :none
      assert open_by(ed.id) == 1
    end

    test "nothing of theirs open: no entry", %{dee: dee} do
      assert Moderation.ban(dee.id, "Spam", "google:a", dismiss_sent: 999_999) == :ok
      assert logged("dismiss_reports_sent") == []
    end

    test "their open reports: how many, and the newest", %{cy: cy, dee: dee} do
      sent = Reports.sent_open()
      assert sent[cy.id] == {2, newest_by(cy.id)}
      assert sent[dee.id] == nil
    end

    test "the queue: each report's sender banned, or can't report — now", %{cy: cy, ed: ed} do
      :ok = Moderation.ban(cy.id, "Spam", "google:a")
      :ok = Reports.stop_reports(ed.id, "google:a")
      reports = Reports.open() |> Enum.flat_map(& &1.reports)
      by = Map.new(reports, &{&1.reporter, {&1.reporter_banned, &1.reporter_off}})
      assert by["Cy"] == {true, false}
      assert by["Ed"] == {false, true}

      :ok = Moderation.unban(cy.id, "google:a")
      :ok = Reports.allow_reports(ed.id, "google:a")
      reports = Reports.open() |> Enum.flat_map(& &1.reports)
      assert Enum.all?(reports, &(not &1.reporter_banned and not &1.reporter_off))
    end
  end

  describe "round 19" do
    # (the Ban's look-up of who the id is now reads the database: refused,
    # "try again" — never a crash page)
    test "Ban with the database refusing the look-up: told to try again", %{ann: ann, cy: cy} do
      Hoodride.RaceHooks.set(:now_of, fn -> raise Exqlite.Error, message: "database is locked" end)

      conn =
        ann
        |> admin_conn()
        |> page_then_post("/admin/people?q=Cy", "/admin/people/ban", %{
          "user_id" => "#{cy.id}",
          "reason" => "Spam",
          "q" => "Cy",
          "ride" => "0"
        })

      assert redirected_to(conn) =~ "error=failed"
      refute Moderation.banned?(Accounts.get_user(cy.id))
    end

    # (dismissed in the Ban's own step: the step failing after — the
    # reports still open, no entry)
    test "the Ban failing after the dismissal: nothing dismissed", %{cy: cy} do
      Hoodride.RaceHooks.set(:dismissed_sent, fn ->
        raise Exqlite.Error, message: "database is locked"
      end)

      assert Moderation.ban(cy.id, "Spam", "google:a", dismiss_sent: newest_by(cy.id)) ==
               {:error, :failed}

      assert open_by(cy.id) == 2
      assert logged("dismiss_reports_sent") == []
      refute Moderation.banned?(Accounts.get_user(cy.id))
    end

    test "the Stop failing after the dismissal: nothing dismissed, still on", %{cy: cy} do
      Hoodride.RaceHooks.set(:dismissed_sent, fn ->
        raise Exqlite.Error, message: "database is locked"
      end)

      assert_raise Exqlite.Error, fn ->
        Reports.stop_reports(cy.id, "google:a", newest_by(cy.id))
      end

      assert open_by(cy.id) == 2
      refute Reports.reports_off?(cy.id)
    end

    # (a dismissed report about a deleted account: its code and first name
    # cleared, as any decided one — the privacy page)
    test "dismissed: a deleted account's code and name not kept", %{cy: cy, dee: dee} do
      :ok = Hoodride.AccountDeletion.delete(dee.id)
      :ok = Moderation.ban(cy.id, "Spam", "google:a", dismiss_sent: newest_by(cy.id))

      assert Repo.all(
               from(r in "reports",
                 where: r.reporter_id == ^cy.id,
                 select: {r.target_hash, r.target_name}
               )
             )
             |> Enum.all?(&(&1 == {nil, nil}))
    end
  end

  describe "the pages" do
    test "People: Ban offers it unticked, Stop ticked — with the count; none open: neither", %{
      ann: ann,
      cy: cy
    } do
      body = ann |> admin_conn() |> get("/admin/people?q=Cy") |> html_response(200)
      upto = newest_by(cy.id)

      assert body =~ "Also dismiss their open reports about others (2)"

      [ban_form] = Regex.run(~r{action="/admin/people/ban".*?</form>}s, body)
      assert ban_form =~ ~s(name="dismiss_upto" value="#{upto}")
      assert ban_form =~ ~s(name="dismiss_sent" id="dismiss-ban-#{cy.id}" value="1")
      refute ban_form =~ "checked"

      [stop_form] = Regex.run(~r{action="/admin/people/reports".*?</form>}s, body)
      assert stop_form =~ ~s(name="dismiss_upto" value="#{upto}")
      assert stop_form =~ ~s(name="dismiss_sent" id="dismiss-stop-#{cy.id}" value="1" checked)
      # (round 20: no autocomplete="off" — Safari's back/forward cache reset
      # such a box to its default on return: an untick came back ticked)
      refute stop_form =~ "autocomplete"

      body = ann |> admin_conn() |> get("/admin/people?q=Dee") |> html_response(200)
      refute body =~ "dismiss_sent"
    end

    # (round 24) each row's fields named by whom they're about — Firefox's
    # reopened tab / restored session puts typing back by id, else by place:
    # never on another person's form
    test "each row's fields carry an id with the person in it", %{ann: ann, cy: cy, dee: dee} do
      body = ann |> admin_conn() |> get("/admin/people?q=Cy") |> html_response(200)
      assert body =~ ~s(id="dismiss-stop-#{cy.id}")
      assert body =~ ~s(id="dismiss-ban-#{cy.id}")
      assert body =~ ~s(id="ban-reason-#{cy.id}")
      :ok = Reports.report(dee.id, cy.id, "other", nil)
      body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
      assert body =~ ~s(id="dismiss-ban-#{cy.id}")
      assert body =~ ~s(id="ban-reason-#{cy.id}")
      ids = Regex.scan(~r/ id="([^"]+)"/, body) |> Enum.map(&List.last/1)
      assert ids == Enum.uniq(ids)
    end

    test "Reports: Ban of someone who also reported offers it", %{
      ann: ann,
      bo: bo,
      cy: cy,
      dee: dee
    } do
      :ok = Reports.report(dee.id, cy.id, "other", nil)
      body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
      [_, cy_row] = Regex.run(~r{name="user_id" value="#{cy.id}"(.*?)</form>}s, body)
      assert cy_row =~ ~s(name="dismiss_upto" value="#{newest_by(cy.id)}")
      refute cy_row =~ "checked"
      # (Bo sent none)
      [_, bo_row] = Regex.run(~r{name="user_id" value="#{bo.id}"(.*?)</form>}s, body)
      refute bo_row =~ "dismiss_sent"
    end

    test "the queue's marks", %{ann: ann, cy: cy, ed: ed} do
      body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
      refute body =~ "Reporter is banned"
      refute body =~ "Reporter can't report"

      :ok = Moderation.ban(cy.id, "Spam", "google:a")
      :ok = Reports.stop_reports(ed.id, "google:a")
      body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
      assert body =~ "Reporter is banned"
      assert body =~ "Reporter can&#39;t report"
    end

    test "POST Ban ticked: theirs dismissed; a made-up value: as unticked", %{
      ann: ann,
      cy: cy,
      ed: ed
    } do
      conn =
        ann
        |> admin_conn()
        |> page_then_post("/admin/people?q=Ed", "/admin/people/ban", %{
          "user_id" => "#{ed.id}",
          "reason" => "Spam",
          "q" => "Ed",
          "dismiss_sent" => "1",
          "dismiss_upto" => "abc"
        })

      assert redirected_to(conn) =~ "done=banned"
      assert open_by(ed.id) == 1

      conn =
        ann
        |> admin_conn()
        |> page_then_post("/admin/people?q=Cy", "/admin/people/ban", %{
          "user_id" => "#{cy.id}",
          "reason" => "Spam",
          "q" => "Cy",
          "dismiss_sent" => "1",
          "dismiss_upto" => "#{newest_by(cy.id)}"
        })

      assert redirected_to(conn) =~ "done=banned"
      assert open_by(cy.id) == 0
    end

    test "Activity: the entry named, in the admin's language", %{ann: ann, cy: cy} do
      :ok = Moderation.ban(cy.id, "Spam", "google:g-ann", dismiss_sent: newest_by(cy.id))
      body = ann |> admin_conn() |> get("/admin/activity") |> html_response(200)
      assert body =~ "Reports they sent dismissed"
      refute body =~ "dismiss_reports_sent"

      body =
        ann
        |> admin_conn()
        |> put_req_header("accept-language", "de")
        |> get("/admin/activity")
        |> html_response(200)

      assert body =~ "Von der Person gesendete Meldungen verworfen"
    end

    test "POST Stop ticked: theirs dismissed; unticked: kept", %{ann: ann, cy: cy, ed: ed} do
      conn =
        ann
        |> admin_conn()
        |> page_then_post("/admin/people?q=Cy", "/admin/people/reports", %{
          "user_id" => "#{cy.id}",
          "what" => "off",
          "q" => "Cy",
          "dismiss_sent" => "1",
          "dismiss_upto" => "#{newest_by(cy.id)}"
        })

      assert redirected_to(conn) =~ "done=reports_off"
      assert open_by(cy.id) == 0

      ann
      |> admin_conn()
      |> page_then_post("/admin/people?q=Ed", "/admin/people/reports", %{
        "user_id" => "#{ed.id}",
        "what" => "off",
        "q" => "Ed",
        # (the page always sends the newest id; the box unticked: no "1")
        "dismiss_upto" => "#{newest_by(ed.id)}"
      })

      assert open_by(ed.id) == 1
    end
  end
end
