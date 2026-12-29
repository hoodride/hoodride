defmodule HoodrideWeb.AdminPagingQueuesTest do
  # (owner, 2026-12-19) Approvals and Appeals — oldest first, the queue's
  # order — and Activity — newest first — a batch at a time
  # (Limits.admin_list_page), as People and Reports: the next after the
  # last shown (keyset: one arriving meanwhile never shifts a row twice or
  # skips one), "Show more" its address; a save draws the page again with
  # as many as were showing (`shown`), from the same place (`after`).
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  import Ecto.Query

  alias Hoodride.{Accounts, Admin, Approvals, Limits, Moderation, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    # (round B6: the approvals setting is kept in memory, past the sandbox's
    # rollback — forgotten after each test, as its sibling files do, so one
    # failing part-way never changes every test after it)
    on_exit(&Hoodride.Admin.forget_settings/0)
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("admin_actions")
    Repo.delete_all("appeals")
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

  defp batch_conn(u), do: admin_conn(u) |> put_req_header("x-hood-batch", "1")

  defp names(html),
    do:
      Regex.scan(~r{<div class="admin-person-text">\s*<strong>(?:<bdi>)?([^<]+)}, html)
      |> Enum.map(&List.last/1)

  defp more_href(html) do
    case Regex.run(~r{<a class="admin-link" href="([^"]+)" data-more>}, html) do
      [_, href] -> String.replace(href, "&amp;", "&")
      _ -> nil
    end
  end

  # n people waiting for approval, asked in that order: Q001 the oldest
  # (ids are random: two in one second are in id order — the tie test)
  defp waiting(n) do
    at = System.os_time(:second) - 10_000

    for i <- 1..n do
      u = user("Q" <> String.pad_leading("#{i}", 3, "0"))

      Repo.update_all(from(x in Accounts.User, where: x.id == ^u.id),
        set: [applied_at: at + i]
      )

      u
    end
  end

  # n banned people appealing, in that order: P001 the oldest
  defp appealing(n) do
    at = System.os_time(:second) - 10_000

    for i <- 1..n do
      u = user("P" <> String.pad_leading("#{i}", 3, "0"))
      :ok = Moderation.ban(u.id, "spam", "google:g-ann")
      :ok = Moderation.appeal(u.id, "sorry #{i}")
      Repo.query!("UPDATE appeals SET at = ?1 WHERE user_id = ?2", [at + i, u.id])
      u
    end
  end

  # n log entries: x-001 the oldest — some in one second
  defp logged(n) do
    at = System.os_time(:second) - 10_000

    Repo.insert_all(
      "admin_actions",
      for(
        i <- 1..n,
        do: %{
          at: at + div(i, 3),
          by: "google:g-ann",
          action: "ban",
          target: "google:x",
          note: "r-" <> String.pad_leading("#{i}", 3, "0")
        }
      )
    )
  end

  defp activity_targets(html),
    do: Regex.scan(~r{<li>.*?</li>}s, list_of(html)) |> length()

  defp list_of(html) do
    case Regex.run(~r{<ul class="admin-activity" data-paged>.*?</ul>}s, html) do
      [l] -> l
      _ -> ""
    end
  end

  describe "the server" do
    test "Approvals: oldest first, a batch at a time — none twice, none skipped; ties by id" do
      people = waiting(7)
      {p1, last} = Approvals.waiting_page(nil, 3)
      {p2, last2} = Approvals.waiting_page(last, 3)
      {p3, nil} = Approvals.waiting_page(last2, 3)
      assert Enum.map(p1 ++ p2 ++ p3, & &1.id) == Enum.map(people, & &1.id)
      assert length(p3) == 1
      # (one asking meanwhile: after the rest, never shifting a batch)
      late = user("Zed")
      :ok = Approvals.apply(late.id)
      assert {^p2, _} = Approvals.waiting_page(last, 3)
      # (round B1: one approved meanwhile from the batch before — the next
      # batch the same, none skipped: keyset, never an offset)
      :ok = Approvals.approve(hd(p1).id, "google:g-ann")
      assert {^p2, _} = Approvals.waiting_page(last, 3)
    end

    test "Appeals: oldest first, a batch at a time — none twice, none skipped" do
      people = appealing(5)
      {p1, last} = Moderation.waiting_appeals_page(nil, 2)
      {p2, last2} = Moderation.waiting_appeals_page(last, 2)
      {p3, nil} = Moderation.waiting_appeals_page(last2, 2)
      assert Enum.map(p1 ++ p2 ++ p3, & &1.user_id) == Enum.map(people, & &1.id)
      # (round B1: one decided meanwhile from the batch before — the next
      # batch the same, none skipped)
      :ok = Moderation.decide(hd(p1).id, :keep, "google:g-ann")
      assert {^p2, _} = Moderation.waiting_appeals_page(last, 2)
    end

    test "Activity: newest first, a batch at a time — one written meanwhile never shifts a batch" do
      logged(7)
      {a1, last} = Admin.actions_page(nil, 3)
      :ok = Admin.record!("google:g-ann", "ban", "google:new", "spam")
      {a2, last2} = Admin.actions_page(last, 3)
      {a3, nil} = Admin.actions_page(last2, 3)

      assert Enum.map(a1 ++ a2 ++ a3, & &1.note) ==
               for(i <- 7..1//-1, do: "r-" <> String.pad_leading("#{i}", 3, "0"))
    end

    test "many asked in one second: in id order, a batch at a time — none twice, none skipped" do
      people = waiting(7)
      ids = Enum.map(people, & &1.id)
      Repo.update_all(from(x in Accounts.User, where: x.id in ^ids), set: [applied_at: 1000])
      {p1, last} = Approvals.waiting_page(nil, 3)
      {p2, last2} = Approvals.waiting_page(last, 3)
      {p3, nil} = Approvals.waiting_page(last2, 3)
      assert Enum.map(p1 ++ p2 ++ p3, & &1.id) == Enum.sort(ids)

      appealed = appealing(4) |> Enum.map(& &1.id)
      Repo.query!("UPDATE appeals SET at = 1000")
      {a1, last} = Moderation.waiting_appeals_page(nil, 3)
      {a2, nil} = Moderation.waiting_appeals_page(last, 3)
      by_appeal_id = Moderation.waiting_appeals() |> Enum.map(& &1.user_id)
      assert Enum.map(a1 ++ a2, & &1.user_id) == by_appeal_id
      assert Enum.sort(by_appeal_id) == Enum.sort(appealed)
    end

    test "an exact batch: no place to go on from" do
      waiting(3)
      assert {[_, _, _], nil} = Approvals.waiting_page(nil, 3)
      logged(3)
      assert {[_, _, _], nil} = Admin.actions_page(nil, 3)
    end
  end

  describe "the pages" do
    test "Approvals: a batch, Show more the next — oldest first", %{ann: ann} do
      n = Limits.admin_list_page()
      waiting(n + 5)
      body = ann |> admin_conn() |> get("/admin/approvals") |> html_response(200)
      assert body =~ ~s(<ul class="admin-people" data-paged>)
      shown = names(body)
      assert length(shown) == n
      assert hd(shown) == "Q001"
      href = more_href(body)
      assert href =~ "/admin/approvals?after="
      rest = ann |> batch_conn() |> get(href) |> html_response(200) |> names()
      assert length(rest) == 5
      assert shown ++ rest == for(i <- 1..(n + 5), do: "Q" <> String.pad_leading("#{i}", 3, "0"))
      refute ann |> admin_conn() |> get(href) |> html_response(200) |> more_href()
    end

    test "Approvals: a page drawn again with as many as were showing", %{ann: ann} do
      n = Limits.admin_list_page()
      waiting(n + 5)
      body = ann |> admin_conn() |> get("/admin/approvals?shown=#{n + 5}") |> html_response(200)
      assert length(names(body)) == n + 5
      refute more_href(body)
    end

    test "Approve and Reject: back with as many showing, from the same place", %{ann: ann} do
      n = Limits.admin_list_page()
      [a, b | _] = waiting(n + 5)

      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/approve", %{"user_id" => "#{a.id}", "shown" => "#{n + 3}"})

      assert redirected_to(conn) == "/admin/approvals?shown=#{n + 3}&done=approved&who=#{a.id}"

      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/reject", %{
          "user_id" => "#{b.id}",
          "reason" => "",
          "shown" => "#{n + 2}",
          "after" => "abc_-1"
        })

      assert redirected_to(conn) == "/admin/approvals?after=abc_-1&shown=#{n + 2}&done=rejected"

      # (nothing to do: back to the same place, no note)
      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/reject", %{"user_id" => "x", "shown" => "60"})

      assert redirected_to(conn) == "/admin/approvals?shown=60"

      # (a reason too long: said, the place kept)
      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/reject", %{
          "user_id" => "#{b.id}",
          "reason" => String.duplicate("x", Limits.reject_reason_chars() + 1),
          "shown" => "60"
        })

      assert redirected_to(conn) == "/admin/approvals?shown=60&error=reason"
    end

    test "Appeals: a batch, Show more the next — oldest first; Lift and Keep keep the place", %{
      ann: ann
    } do
      n = Limits.admin_list_page()
      [first | _] = appealing(n + 2)
      body = ann |> admin_conn() |> get("/admin/appeals") |> html_response(200)
      assert body =~ ~s(<ul class="admin-people" data-paged>)
      shown = names(body)
      assert length(shown) == n
      assert hd(shown) == "P001"
      href = more_href(body)
      assert href =~ "/admin/appeals?after="
      assert ann |> batch_conn() |> get(href) |> html_response(200) |> names() == ~w(P051 P052)

      [%{id: id} | _] = Moderation.waiting_appeals()
      assert Moderation.waiting_appeals() |> hd() |> Map.get(:user_id) == first.id

      conn =
        ann
        |> admin_conn()
        |> post("/admin/appeals/decide", %{
          "id" => "#{id}",
          "decision" => "keep",
          "shown" => "#{n + 2}"
        })

      assert redirected_to(conn) == "/admin/appeals?shown=#{n + 2}&done=kept"

      conn =
        ann
        |> admin_conn()
        |> post("/admin/appeals/decide", %{"id" => "#{id}", "decision" => "lift", "shown" => "52"})

      # (decided already: back to the same place, nothing said done)
      assert redirected_to(conn) == "/admin/appeals?shown=52"
    end

    test "Activity: the newest batch, Show more the rest — every entry of the year reachable", %{
      ann: ann
    } do
      n = Limits.admin_list_page()
      logged(2 * n + 4)
      body = ann |> admin_conn() |> get("/admin/activity") |> html_response(200)
      assert activity_targets(body) == n
      # (newest first: the last written at the top)
      assert list_of(body) =~ "r-#{2 * n + 4}"
      refute list_of(body) =~ "r-001"
      href = more_href(body)
      assert href =~ "/admin/activity?after="
      second = ann |> batch_conn() |> get(href) |> html_response(200)
      assert activity_targets(second) == n
      third = ann |> batch_conn() |> get(more_href(second)) |> html_response(200)
      assert activity_targets(third) == 4
      assert list_of(third) =~ "r-001"
      refute more_href(third)
    end

    test "Activity: drawn again with as many as were showing; a made-up place: the start", %{
      ann: ann
    } do
      n = Limits.admin_list_page()
      logged(n + 10)
      body = ann |> admin_conn() |> get("/admin/activity?shown=#{n + 10}") |> html_response(200)
      assert activity_targets(body) == n + 10
      refute more_href(body)
      body = ann |> admin_conn() |> get("/admin/activity?after=bm9wZQ") |> html_response(200)
      assert activity_targets(body) == n
    end

    test "nothing after the place: a batch ask gets an empty list; the page itself, the start", %{
      ann: ann
    } do
      logged(3)
      waiting(3)
      appealing(3)
      {_, _} = Admin.actions_page(nil, 1)
      past = Base.url_encode64(Jason.encode!([0, 0]), padding: false)
      old = Base.url_encode64(Jason.encode!([9_999_999_999, 0]), padding: false)

      for {path, place} <- [
            {"/admin/activity", past},
            {"/admin/approvals", old},
            {"/admin/appeals", old}
          ] do
        body = ann |> batch_conn() |> get("#{path}?after=#{place}") |> html_response(200)
        assert body =~ ~r{<ul class="admin-(activity|people)" data-paged></ul>}, path
        refute more_href(body), path
        conn = ann |> admin_conn() |> get("#{path}?after=#{place}&done=approved")
        assert redirected_to(conn) == "#{path}?done=approved", path
      end

      # (round B7 — Material 3: a message with an action stays until acted
      # on) whom an Approve was for goes along to the start — its Undo
      # offered there too; a made-up one never
      [w | _] = Approvals.waiting()
      :ok = Approvals.approve(w.id, "google:g-ann")
      conn = ann |> admin_conn() |> get("/admin/approvals?after=#{old}&done=approved&who=#{w.id}")
      assert redirected_to(conn) == "/admin/approvals?done=approved&who=#{w.id}"
      body = ann |> admin_conn() |> get(redirected_to(conn)) |> html_response(200)
      assert body =~ ~s(<template class="admin-undo" data-user="#{w.id}">)
      conn = ann |> admin_conn() |> get("/admin/approvals?after=#{old}&done=approved&who=x1")
      assert redirected_to(conn) == "/admin/approvals?done=approved"
    end

    test "empty: said so, no list, no Show more", %{ann: ann} do
      assert ann |> admin_conn() |> get("/admin/activity") |> html_response(200) =~ "Nothing yet."

      assert ann |> admin_conn() |> get("/admin/approvals") |> html_response(200) =~
               "No one is waiting."

      assert ann |> admin_conn() |> get("/admin/appeals") |> html_response(200) =~
               "No appeals waiting."
    end

    # (round B1) every way back from Approvals and Appeals keeps the place —
    # `after` too, nothing to do, the database refusing
    test "Approve, Reject, Decide: after kept; nothing to do and the database refusing too", %{
      ann: ann
    } do
      [a, b | _] = waiting(3)
      [c | _] = appealing(1)
      [%{id: appeal}] = Moderation.waiting_appeals()
      place = %{"shown" => "60", "after" => "abc_-1"}

      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/approve", Map.put(place, "user_id", "#{a.id}"))

      assert redirected_to(conn) ==
               "/admin/approvals?after=abc_-1&shown=60&done=approved&who=#{a.id}"

      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/approve", Map.put(place, "user_id", "999999999"))

      assert redirected_to(conn) == "/admin/approvals?after=abc_-1&shown=60"

      conn =
        ann
        |> admin_conn()
        |> post(
          "/admin/appeals/decide",
          Map.merge(place, %{"id" => "#{appeal}", "decision" => "lift"})
        )

      assert redirected_to(conn) == "/admin/appeals?after=abc_-1&shown=60&done=lifted"
      _ = c

      Repo.query!(
        "CREATE TRIGGER refuse_u BEFORE UPDATE ON users BEGIN SELECT RAISE(ABORT, 'busy'); END"
      )

      try do
        conn =
          ann
          |> admin_conn()
          |> post("/admin/approvals/approve", Map.put(place, "user_id", "#{b.id}"))

        assert redirected_to(conn) == "/admin/approvals?after=abc_-1&shown=60&error=failed"

        conn =
          ann
          |> admin_conn()
          |> post(
            "/admin/approvals/reject",
            Map.merge(place, %{"user_id" => "#{b.id}", "reason" => ""})
          )

        assert redirected_to(conn) == "/admin/approvals?after=abc_-1&shown=60&error=failed"
      after
        Repo.query!("DROP TRIGGER refuse_u")
      end

      d = user("Pz")
      :ok = Moderation.ban(d.id, "spam", "google:g-ann")
      :ok = Moderation.appeal(d.id, "sorry")
      [%{id: appeal2}] = Moderation.waiting_appeals() |> Enum.filter(&(&1.user_id == d.id))

      Repo.query!(
        "CREATE TRIGGER refuse_a BEFORE UPDATE ON appeals BEGIN SELECT RAISE(ABORT, 'busy'); END"
      )

      try do
        conn =
          ann
          |> admin_conn()
          |> post(
            "/admin/appeals/decide",
            Map.merge(place, %{"id" => "#{appeal2}", "decision" => "keep"})
          )

        assert redirected_to(conn) == "/admin/appeals?after=abc_-1&shown=60&error=failed"

        # (round B2: Lift too)
        conn =
          ann
          |> admin_conn()
          |> post(
            "/admin/appeals/decide",
            Map.merge(place, %{"id" => "#{appeal2}", "decision" => "lift"})
          )

        assert redirected_to(conn) == "/admin/appeals?after=abc_-1&shown=60&error=failed"
      after
        Repo.query!("DROP TRIGGER refuse_a")
      end
    end

    # (round B1) a hand-made place with a number SQLite can't hold: the list
    # from its start — never a crash page
    test "a place with a number too big: the start", %{ann: ann} do
      logged(3)
      waiting(2)
      appealing(2)
      huge = Base.url_encode64(Jason.encode!([99_999_999_999_999_999_999, 1]), padding: false)

      # (round B2: People's and Reports' places too — and SQLite's own ends,
      # read as places, never refused)
      for path <- ["/admin/people", "/admin/reports"] do
        assert ann |> admin_conn() |> get("#{path}?after=#{huge}") |> html_response(200)
      end

      edge = Base.url_encode64(Jason.encode!([9_223_372_036_854_775_807, 1]), padding: false)
      assert ann |> admin_conn() |> get("/admin/activity?after=#{edge}") |> html_response(200)

      low = Base.url_encode64(Jason.encode!([-9_223_372_036_854_775_808, 1]), padding: false)
      assert ann |> admin_conn() |> get("/admin/approvals?after=#{low}") |> html_response(200)
      below = Base.url_encode64(Jason.encode!([-9_223_372_036_854_775_809, 1]), padding: false)
      assert ann |> admin_conn() |> get("/admin/approvals?after=#{below}") |> html_response(200)

      for path <- ["/admin/activity", "/admin/approvals", "/admin/appeals"] do
        body = ann |> admin_conn() |> get("#{path}?after=#{huge}") |> html_response(200)
        assert body =~ ~r{<ul class="admin-(activity|people)" data-paged>}, path
      end

      # (round B2) a place that isn't a list at all — a number, text, null:
      # the start too, on every paged list
      for json <- ["5", ~s("x"), "null", "true", "{}"],
          path <- [
            "/admin/activity",
            "/admin/approvals",
            "/admin/appeals",
            "/admin/people",
            "/admin/reports"
          ] do
        place = Base.url_encode64(json, padding: false)
        conn = ann |> admin_conn() |> get("#{path}?after=#{place}")
        assert conn.status == 200, "#{path} #{json}: #{conn.status}"
      end
    end

    # (owner, 2026-12-19 — NN/g: confirm what can't be undone) Dismiss,
    # Lift ban and Keep ban open first, their button naming whom it's about;
    # Ban and Reject name them too; Approve stays one tap
    test "the confirm steps: behind a fold, the person named", %{ann: ann} do
      [w] = waiting(1)
      [p] = appealing(1)
      [%{id: appeal}] = Moderation.waiting_appeals()
      r = user("Rita")
      :ok = Hoodride.Reports.report(r.id, w.id, "other", nil)
      # (the button INSIDE its fold — nothing between the summary and it
      # closes the fold: round B3, a regex reaching past </details> proved
      # nothing)
      inside = fn summary, button ->
        Regex.compile!(
          "<summary class=\"admin-link\">" <>
            summary <> "</summary>(?:(?!</details>).)*?" <> button,
          "s"
        )
      end

      appeals = ann |> admin_conn() |> get("/admin/appeals") |> html_response(200)

      assert appeals =~
               ~s(<details class="admin-confirm" id="lift-fold-#{appeal}" name="appeal-#{appeal}">)

      assert appeals =~
               ~s(<details class="admin-confirm" id="keep-fold-#{appeal}" name="appeal-#{appeal}">)

      assert appeals =~
               inside.(
                 "Lift ban",
                 ~S{<input type="hidden" name="decision" value="lift">\s*<button type="submit" class="admin-button">Lift the ban on <bdi>P001</bdi></button>}
               )

      assert appeals =~
               inside.(
                 "Keep ban",
                 ~S{<input type="hidden" name="decision" value="keep">\s*<button type="submit" class="admin-button admin-danger">Keep the ban on <bdi>P001</bdi></button>}
               )

      reports = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
      assert reports =~ inside.("Dismiss", ">Dismiss reports: <bdi>Q001</bdi></button>")
      assert reports =~ inside.("Ban", ">Ban <bdi>Q001</bdi></button>")

      people = ann |> admin_conn() |> get("/admin/people?q=P001") |> html_response(200)
      assert people =~ ~s(<details class="admin-confirm" id="unban-fold-#{p.id}">)
      assert people =~ inside.("Lift ban", ">Lift the ban on <bdi>P001</bdi></button>")

      approvals = ann |> admin_conn() |> get("/admin/approvals") |> html_response(200)
      assert approvals =~ inside.("Reject", ">Reject <bdi>Q001</bdi></button>")
    end

    # (owner, 2026-12-29 — Material's confirmation: the action named, and a
    # Cancel beside it — a tap on the opener again closing it was no visible
    # way out) every confirm fold: Cancel, after its button, never a submit
    test "every confirm fold: a Cancel beside its button", %{ann: ann} do
      [w, a] = waiting(2)
      [p] = appealing(1)
      r = user("Rita")
      :ok = Hoodride.Reports.report(r.id, w.id, "other", nil)
      :ok = Approvals.approve(a.id, "google:g-ann")
      :ok = Approvals.set_mode("drivers", "google:g-ann")
      # (a second admin: Remove is never on your own row)
      Repo.insert_all("admins", [%{identity: "google:g-bo", inserted_at: System.os_time(:second)}])

      folds = fn path ->
        html = ann |> admin_conn() |> get(path) |> html_response(200)

        Regex.scan(~r{<details class="admin-confirm[^"]*"[^>]*>.*?</details>}s, html)
        |> List.flatten()
      end

      cancel =
        ~s(<button type="button" class="admin-link admin-cancel" data-fold-cancel>Cancel</button>)

      for {path, ids} <- [
            {"/admin/appeals", ["lift-fold-", "keep-fold-"]},
            {"/admin/reports", ["ban-fold-r", "dismiss-fold-r"]},
            {"/admin/people?q=#{p.name}", ["unban-fold-"]},
            {"/admin/people?q=#{w.name}", ["ban-fold-"]},
            {"/admin/people?q=#{a.name}", ["takeback-fold-"]},
            {"/admin/approvals", ["reject-fold-"]},
            {"/admin/admins", []}
          ] do
        found = folds.(path)
        assert found != [], path

        for id <- ids,
            do: assert(Enum.any?(found, &(&1 =~ ~s(id="#{id}))), "#{path}: #{id}")

        for f <- found do
          assert f =~
                   ~r{<button type="submit"[^>]*>(?:(?!</button>).)*</button>\s*#{Regex.escape(cancel)}}s,
                 "#{path}: #{f}"
        end
      end

      # (test-gap review) every page of the menu, never a list kept by hand:
      # a confirm fold added anywhere without a Cancel fails here. The time
      # zone's fold is a setting, not a confirm: its own Save, no Cancel
      {zone, confirms} =
        HoodrideWeb.AdminPage.menu_pages()
        |> Enum.flat_map(folds)
        |> Enum.split_with(&(&1 =~ ~s(action="/admin/zone")))

      assert [z] = zone
      refute z =~ "data-fold-cancel"
      assert length(confirms) >= 6
      for f <- confirms, do: assert(f =~ cancel, f)

      # (GOV.UK: shown by the script that makes it work — never without it)
      css = File.read!("priv/static/admin.css")
      assert css =~ ".admin-cancel { display: none; }"
      assert css =~ ".admin-js .admin-cancel { display: inline-block; }"
    end

    # (owner, 2026-12-19 — NN/g/Gmail: Approve stays one tap, with an undo)
    test "Approve's undo: the approval taken back — waiting again, recorded; from Approvals or People",
         %{ann: ann} do
      [a, b] = waiting(2)
      asked = Accounts.get_user(a.id).applied_at
      :ok = Approvals.approve(a.id, "google:g-ann")
      assert Approvals.status(Accounts.get_user(a.id)) == {:approved, nil}

      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/take-back", %{"user_id" => "#{a.id}", "shown" => "60"})

      assert redirected_to(conn) == "/admin/approvals?shown=60&done=taken_back"
      assert Approvals.status(Accounts.get_user(a.id)) == {:waiting, nil}
      # (round B3: back where they were in the queue — when they asked kept
      # through approving and its undo, never the queue's end)
      assert Accounts.get_user(a.id).applied_at == asked
      assert Enum.map(Approvals.waiting(), & &1.id) == [a.id, b.id]
      assert [%{action: "take_back"} | _] = Admin.actions()

      # (not approved: nothing to take back — nothing said done)
      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/take-back", %{"user_id" => "#{b.id}", "shown" => "60"})

      # (round B4: nothing to take back — said so)
      assert redirected_to(conn) == "/admin/approvals?shown=60&error=changed"
      conn = ann |> admin_conn() |> post("/admin/approvals/take-back", %{"user_id" => "x"})
      assert redirected_to(conn) == "/admin/approvals"

      # (the note, and the Activity's words)
      assert ann |> admin_conn() |> get("/admin/approvals?done=taken_back") |> html_response(200) =~
               "Approval taken back."

      assert ann |> admin_conn() |> get("/admin/activity") |> html_response(200) =~
               "Approval taken back"

      # (People: an approved account, approvals on — one tap; off — none)
      :ok = Approvals.approve(a.id, "google:g-ann")
      :ok = Approvals.set_mode("drivers", "google:g-ann")
      people = ann |> admin_conn() |> get("/admin/people?q=Q001") |> html_response(200)

      assert people =~
               ~r{<details class="admin-confirm" id="takeback-fold-\d+">\s*<summary class="admin-link">Take back approval</summary>(?:(?!</details>).)*?name="from" value="people"(?:(?!</details>).)*?>Take back approval: <bdi>Q001</bdi></button>}s

      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/take-back", %{
          "user_id" => "#{a.id}",
          "from" => "people",
          "q" => "Q001"
        })

      assert redirected_to(conn) == "/admin/people?q=Q001&done=taken_back"
      :ok = Approvals.set_mode("off", "google:g-ann")
      :ok = Approvals.approve(a.id, "google:g-ann")

      refute ann |> admin_conn() |> get("/admin/people?q=Q001") |> html_response(200) =~
               "Take back approval"
    end

    # (round B6 — Fowler's optimistic offline lock; Flutter/Material 3: an
    # action's message stays until acted on) Approve changes nothing for
    # someone approved already; the greyed row's Undo carries the approval
    # it belongs to — taken back only while that very approval, this
    # admin's, stands: however late, never another's or a newer one
    test "Approve and its Undo held to their own approval — however late", %{ann: ann} do
      [a] = waiting(1)
      :ok = Approvals.approve(a.id, "google:g-ann")
      assert Approvals.approve(a.id, "google:g-bob") == :already
      assert Accounts.get_user(a.id).approved_by == "google:g-ann"

      # (the page Approve lands on carries the Undo for that approval)
      Repo.query!("UPDATE users SET approved_at = NULL, approved_by = NULL WHERE id = ?1", [a.id])

      conn0 =
        ann
        |> admin_conn()
        |> post("/admin/approvals/approve", %{"user_id" => "#{a.id}", "shown" => "60"})

      assert redirected_to(conn0) == "/admin/approvals?shown=60&done=approved&who=#{a.id}"
      at = Accounts.get_user(a.id).approved_at
      body = ann |> admin_conn() |> get(redirected_to(conn0)) |> html_response(200)

      assert [form] =
               Regex.run(
                 ~r{<template class="admin-undo" data-user="#{a.id}">.*?</template>}s,
                 body
               )

      assert form =~ ~s(<input type="hidden" name="undo" value="1">)
      assert form =~ ~s(<input type="hidden" name="at" value="#{at}">)
      # (no Undo on a waiting row any more — it comes with Approve's answer)
      refute ann |> admin_conn() |> get("/admin/approvals") |> html_response(200) =~
               ~s(class="admin-undo")

      # (another admin's approval: never taken back by this one's Undo)
      assert Approvals.take_back(a.id, "google:g-bob", undo: true, at: at) == :none
      # (no stamp, or another: nothing)
      assert Approvals.take_back(a.id, "google:g-ann", undo: true) == :none
      assert Approvals.take_back(a.id, "google:g-ann", undo: true, at: at - 1) == :none

      # (two hours later, still that approval: taken back — no clock)
      later = at - 7200
      Repo.query!("UPDATE users SET approved_at = ?1 WHERE id = ?2", [later, a.id])

      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/take-back", %{
          "user_id" => "#{a.id}",
          "undo" => "1",
          "at" => "#{later}",
          "shown" => "60"
        })

      assert redirected_to(conn) == "/admin/approvals?shown=60&done=taken_back"

      # (approved again since — a newer approval: the old Undo does nothing,
      # said so)
      :ok = Approvals.approve(a.id, "google:g-ann")
      Repo.query!("UPDATE users SET approved_at = ?1 WHERE id = ?2", [later + 5, a.id])

      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/take-back", %{
          "user_id" => "#{a.id}",
          "undo" => "1",
          "at" => "#{later}",
          "shown" => "60"
        })

      assert redirected_to(conn) == "/admin/approvals?shown=60&error=changed"
      body = ann |> admin_conn() |> get("/admin/approvals?error=changed") |> html_response(200)
      assert body =~ "Nothing was taken back."

      # (People's Take back approval: any approval, whenever)
      assert Approvals.take_back(a.id, "google:g-bob") == :ok

      # (Approve's answer for someone another admin approved meanwhile: no
      # Undo offered)
      [b] = Enum.reject(waiting(2), &(&1.id == a.id))
      :ok = Approvals.approve(b.id, "google:g-bob")

      refute ann
             |> admin_conn()
             |> get("/admin/approvals?done=approved&who=#{b.id}")
             |> html_response(200) =~
               ~s(class="admin-undo")
    end

    # (round B5 gaps) People's Take back approval: any admin's approval, any
    # age — never held to the Undo's moment; its fold never carries undo
    test "People's take back: another admin's older approval too; nothing to take back said there",
         %{ann: ann} do
      [a] = waiting(1)
      :ok = Approvals.set_mode("drivers", "google:g-ann")
      :ok = Approvals.approve(a.id, "google:g-bob")
      old = System.os_time(:second) - 120
      Repo.query!("UPDATE users SET approved_at = ?1 WHERE id = ?2", [old, a.id])

      people = ann |> admin_conn() |> get("/admin/people?q=Q001") |> html_response(200)

      [fold] =
        Regex.run(~r{<details class="admin-confirm" id="takeback-fold-.*?</details>}s, people)

      refute fold =~ ~s(name="undo")

      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/take-back", %{
          "user_id" => "#{a.id}",
          "from" => "people",
          "q" => "Q001"
        })

      assert redirected_to(conn) == "/admin/people?q=Q001&done=taken_back"
      assert Approvals.status(Accounts.get_user(a.id)) == {:waiting, nil}

      # (again: nothing to take back — the note on People's page)
      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/take-back", %{
          "user_id" => "#{a.id}",
          "from" => "people",
          "q" => "Q001"
        })

      assert redirected_to(conn) == "/admin/people?q=Q001&error=changed"

      assert ann
             |> admin_conn()
             |> get("/admin/people?q=Q001&error=changed")
             |> html_response(200) =~
               "Nothing was taken back."

      :ok = Approvals.set_mode("off", "google:g-ann")
    end

    # (round B5) approved from People without ever asking: approving never
    # makes up when they asked — taken back, still never asked (Gmail's
    # undo: as it was)
    test "approved without asking, then taken back: still never asked", %{ann: ann} do
      p = user("P001")
      assert Accounts.get_user(p.id).applied_at == nil
      :ok = Approvals.approve(p.id, "google:g-ann")
      assert Accounts.get_user(p.id).applied_at == nil

      :ok =
        Approvals.take_back(p.id, "google:g-ann",
          undo: true,
          at: Accounts.get_user(p.id).approved_at
        )

      assert Accounts.get_user(p.id).applied_at == nil
      refute p.id in Enum.map(Approvals.waiting(), & &1.id)
      _ = ann
    end

    # (round B5 gaps) a stale Approve — approved already, by another: no
    # "Approved." said, nothing to undo. (Cleanup batch: the state as it
    # is said — "Already approved." — never silence)
    test "a second Approve: 'Already approved.' — never 'Approved.', no Undo", %{ann: ann} do
      [a] = waiting(1)
      :ok = Approvals.approve(a.id, "google:g-bob")

      conn =
        ann
        |> admin_conn()
        |> post("/admin/approvals/approve", %{"user_id" => "#{a.id}", "shown" => "60"})

      assert redirected_to(conn) == "/admin/approvals?shown=60&done=already"
      assert Accounts.get_user(a.id).approved_by == "google:g-bob"
      page = ann |> admin_conn() |> get(redirected_to(conn)) |> html_response(200)
      assert page =~ ">Already approved.</p>"
      refute page =~ ">Approved.</p>"
      refute page =~ "admin-undo"
    end

    # (round B5 gaps) no Take back approval for an admin, or a banned account
    test "People: no take back for an admin or a banned account", %{ann: ann} do
      :ok = Approvals.set_mode("drivers", "google:g-ann")
      now = System.os_time(:second)
      Repo.query!("UPDATE users SET approved_at = ?1 WHERE id = ?2", [now, ann.id])
      [b] = waiting(1)
      :ok = Approvals.approve(b.id, "google:g-ann")
      :ok = Hoodride.Moderation.ban(b.id, "First", "google:g-ann")

      for q <- ["Ann", "Q001"] do
        body = ann |> admin_conn() |> get("/admin/people?q=#{q}") |> html_response(200)
        # (the row itself there — else a page without it proves nothing)
        assert body =~ ">#{if q == "Ann", do: "Ann", else: "Q001"}<", q
        refute body =~ "Take back approval", q
      end

      :ok = Approvals.set_mode("off", "google:g-ann")
    end

    # (round B4) taken back where approvals are on: told to reconnect — as
    # Reject; an admin, never (OWASP: checked on the server)
    test "taken back where approvals are on: told to reconnect — never an admin", %{ann: ann} do
      :ok = Approvals.set_mode("everyone", "google:g-ann")
      [a] = waiting(1)
      :ok = Approvals.approve(a.id, "google:g-ann")
      HoodrideWeb.Endpoint.subscribe("user_socket:#{a.id}")
      :ok = Approvals.take_back(a.id, "google:g-ann")
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}

      Repo.query!("UPDATE users SET approved_at = ?1 WHERE id = ?2", [
        System.os_time(:second),
        ann.id
      ])

      HoodrideWeb.Endpoint.subscribe("user_socket:#{ann.id}")
      :ok = Approvals.take_back(ann.id, "google:g-ann")
      topic = "user_socket:#{ann.id}"
      refute_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^topic}, 200
      # (round B5: turned down, too — never an admin)
      :ok = Approvals.reject(ann.id, nil, "google:g-ann")
      refute_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^topic}, 200
      # (a control: someone else turned down IS told)
      c = user("Cy")
      :ok = Approvals.approve(c.id, "google:g-ann")
      HoodrideWeb.Endpoint.subscribe("user_socket:#{c.id}")
      :ok = Approvals.reject(c.id, nil, "google:g-ann")
      ctopic = "user_socket:#{c.id}"
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^ctopic}
      :ok = Approvals.set_mode("off", "google:g-ann")
    end
  end
end
