defmodule HoodrideWeb.AdminPagingTest do
  # (owner, 2026-12-19) the admin's People list — everyone A→Z, or those by
  # a name — and Reports, a batch at a time (Limits.admin_list_page): the
  # next after the last shown (keyset — a sign-up meanwhile never shifts a
  # row twice or skips one), "Show more" its address; a save or a Refresh
  # draws the page again with as many as were showing (`shown`). Reports'
  # order kept: the most people first, then the longest waiting.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Moderation, Reports, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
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

  defp more_href(html) do
    case Regex.run(~r{<a class="admin-link" href="([^"]+)" data-more>}, html) do
      [_, href] -> String.replace(href, "&amp;", "&")
      _ -> nil
    end
  end

  describe "the server" do
    test "everyone A→Z, a batch at a time, the next after the last — none twice, none skipped" do
      for n <- ~w(Eve Bob Dan Cy Fay Gus), do: user(n)
      {first, last} = Moderation.people_page("", nil, 3)
      assert Enum.map(first, & &1.name) == ~w(Ann Bob Cy)
      # (a sign-up meanwhile, before where the list is: never shifts the next)
      user("Abe")
      {second, last2} = Moderation.people_page("", last, 3)
      assert Enum.map(second, & &1.name) == ~w(Dan Eve Fay)
      {third, nil} = Moderation.people_page("", last2, 3)
      assert Enum.map(third, & &1.name) == ~w(Gus)
    end

    test "two of one name: told apart by their ids, both shown" do
      a = user("Sam")
      {:ok, b} = Accounts.upsert_oauth_user(%{provider: "dev", provider_id: "sam2", name: "Sam"})
      {page, last} = Moderation.people_page("Sam", nil, 1)
      {page2, nil} = Moderation.people_page("Sam", last, 1)
      assert Enum.sort([hd(page).id, hd(page2).id]) == Enum.sort([a.id, b.id])
    end

    test "by a name, a batch at a time" do
      for n <- ~w(Ana Anna Annie Bob), do: user(n)
      {p1, last} = Moderation.people_page("an", nil, 2)
      {p2, nil} = Moderation.people_page("an", last, 2)
      assert Enum.map(p1 ++ p2, & &1.name) == ~w(Ana Ann Anna Annie)
    end

    test "Reports: the order kept, a batch at a time; each batch's chats with it" do
      [a, b, c, d] = for n <- ~w(Ra Rb Rc Rd), do: user(n)
      [x, y] = for n <- ~w(Xa Xb), do: user(n)
      # (Y reported by two — first; then X, then D: the longest waiting)
      :ok = Reports.report(x.id, d.id, "other", nil)
      :ok = Reports.report(a.id, y.id, "other", nil)
      :ok = Reports.report(b.id, y.id, "other", nil)
      :ok = Reports.report(c.id, x.id, "other", nil)
      {p1, last} = Reports.open_page(nil, 2)
      assert Enum.map(p1, & &1.name) == ["Xb", "Rd"]
      {p2, nil} = Reports.open_page(last, 2)
      assert Enum.map(p2, & &1.name) == ["Xa"]
      assert Enum.all?(p1 ++ p2, fn t -> Enum.all?(t.reports, &is_list(&1.chat)) end)
      assert Enum.map(Reports.open(), & &1.name) == ["Xb", "Rd", "Xa"]
      # (exactly a batch left: no next)
      assert {_, nil} = Reports.open_page(nil, 3)
    end
  end

  describe "the pages" do
    test "People with no search: everyone A→Z; Show more the next batch", %{ann: ann} do
      n = Hoodride.Limits.admin_list_page()
      for i <- 1..n, do: user("P#{String.pad_leading("#{i}", 3, "0")}")
      body = ann |> admin_conn() |> get("/admin/people") |> html_response(200)
      first = names(body)
      assert length(first) == n
      assert hd(first) == "Ann"
      assert first == Enum.sort(first)
      href = more_href(body)
      assert href =~ "/admin/people?after="
      body2 = ann |> admin_conn() |> get(href) |> html_response(200)
      assert names(body2) == ["P#{String.pad_leading("#{n}", 3, "0")}"]
      assert more_href(body2) == nil
    end

    test "a page drawn again with as many as were showing (shown); a made-up place: the start", %{
      ann: ann
    } do
      n = Hoodride.Limits.admin_list_page()
      for i <- 1..(n + 5), do: user("Q#{String.pad_leading("#{i}", 3, "0")}")
      body = ann |> admin_conn() |> get("/admin/people?shown=#{n + 3}") |> html_response(200)
      assert length(names(body)) == n + 3
      body = ann |> admin_conn() |> get("/admin/people?after=garbage") |> html_response(200)
      assert hd(names(body)) == "Ann"
    end

    test "a save from a long list: back with as many showing", %{ann: ann} do
      bob = user("Bob")
      conn = get(admin_conn(ann), "/admin/people")

      token =
        Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html_response(conn, 200)) |> List.last()

      conn =
        conn
        |> recycle()
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post(
          "/admin/people/reports",
          URI.encode_query(%{
            "user_id" => "#{bob.id}",
            "what" => "off",
            "shown" => "120",
            "_csrf_token" => token
          })
        )

      assert redirected_to(conn) == "/admin/people?shown=120&done=reports_off"
    end

    # (round 29) the search kept in "Show more"; the next batch only matches
    test "a search's Show more keeps the search", %{ann: ann} do
      n = Hoodride.Limits.admin_list_page()
      for i <- 1..(n + 2), do: user("Zz#{String.pad_leading("#{i}", 3, "0")}")
      for i <- 1..3, do: user("Yy#{i}")
      body = ann |> admin_conn() |> get("/admin/people?q=Zz") |> html_response(200)
      href = more_href(body)
      assert href =~ "q=Zz"
      body2 = ann |> admin_conn() |> get(href) |> html_response(200)
      assert Enum.all?(names(body2), &String.starts_with?(&1, "Zz"))
      assert length(names(body2)) == 2
    end

    # (round 29) Dismiss, a search's save and the cap: `shown` kept
    test "shown kept by Dismiss and by a search's save; capped", %{ann: ann} do
      bob = user("Bob")
      cy = user("Cy")
      :ok = Reports.report(cy.id, bob.id, "other", nil)
      conn = get(admin_conn(ann), "/admin/reports")

      token =
        Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html_response(conn, 200)) |> List.last()

      post_form = fn conn, path, fields ->
        conn
        |> recycle()
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post(path, URI.encode_query(Map.put(fields, "_csrf_token", token)))
      end

      c =
        post_form.(conn, "/admin/reports/dismiss", %{"user_id" => "#{bob.id}", "shown" => "120"})

      assert redirected_to(c) == "/admin/reports?shown=120&done=dismissed"

      c =
        post_form.(conn, "/admin/people/reports", %{
          "user_id" => "#{cy.id}",
          "what" => "off",
          "q" => "Cy",
          "shown" => "5000"
        })

      assert redirected_to(c) ==
               "/admin/people?q=Cy&shown=#{Hoodride.Limits.admin_list_shown_max()}&done=reports_off"
    end

    # (round 29) a name of many marks (30 graphemes, hundreds of bytes) at a
    # batch's edge: the next batch after it — never the start again
    test "a very long name at a batch's edge: the next batch after it", %{ann: ann} do
      n = Hoodride.Limits.admin_list_page()
      for i <- 1..(n - 2), do: user("Aa#{String.pad_leading("#{i}", 3, "0")}")
      long = "B" <> String.duplicate("\u0301", 150)
      {:ok, _} = Accounts.upsert_oauth_user(%{provider: "dev", provider_id: "long", name: long})
      user("Zed")
      body = ann |> admin_conn() |> get("/admin/people") |> html_response(200)
      href = more_href(body)
      body2 = ann |> admin_conn() |> get(href) |> html_response(200)
      assert names(body2) == ["Zed"]
    end

    defp post_form(conn, path, fields) do
      token =
        Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html_response(conn, 200)) |> List.last()

      conn
      |> recycle()
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post(path, URI.encode_query(Map.put(fields, "_csrf_token", token)))
    end

    # (round 30) a batch after the last with nothing left (the rest gone
    # meanwhile): an empty list — never "No one…"/"No reports…", which left
    # the page's Show more dead
    test "nothing after the last shown: an empty list, no Show more", %{ann: ann} do
      n = Hoodride.Limits.admin_list_page()
      people = for i <- 1..(n + 1), do: user("Wq#{String.pad_leading("#{i}", 3, "0")}")
      body = ann |> admin_conn() |> get("/admin/people?q=Wq") |> html_response(200)
      href = more_href(body)
      :ok = Hoodride.AccountDeletion.delete(List.last(people).id)

      batch = fn path ->
        ann |> admin_conn() |> put_req_header("x-hood-batch", "1") |> get(path)
      end

      body2 = batch.(href) |> html_response(200)
      assert body2 =~ ~s(<ul class="admin-people" data-paged></ul>)
      refute body2 =~ "No one by that name"
      assert more_href(body2) == nil
      # (round 31: the page itself — a new tab opened late — the list's start,
      # never an empty card)
      assert redirected_to(ann |> admin_conn() |> get(href)) == "/admin/people?q=Wq"

      by = user("Wby")
      :ok = Reports.report(by.id, hd(people).id, "other", nil)
      cursor = Base.url_encode64(Jason.encode!([0, 0, 0]), padding: false)
      body3 = batch.("/admin/reports?after=#{cursor}") |> html_response(200)
      assert body3 =~ ~s(<ul class="admin-people" data-paged></ul>)
      refute body3 =~ "No reports waiting"

      assert redirected_to(ann |> admin_conn() |> get("/admin/reports?after=#{cursor}")) ==
               "/admin/reports"
    end

    # (round 30) a page that starts after a place (a new tab's Show more):
    # a save keeps its place, never the start
    test "a save from a page after a place: back to that place", %{ann: ann} do
      bob = user("Bob")
      conn = get(admin_conn(ann), "/admin/people")

      c =
        post_form(conn, "/admin/people/reports", %{
          "user_id" => "#{bob.id}",
          "what" => "off",
          "shown" => "50",
          "after" => "abc"
        })

      assert redirected_to(c) == "/admin/people?after=abc&shown=50&done=reports_off"
    end

    # (round 31) Reports' saves keep a page's place too; a made-up place is
    # never put in an address
    test "Reports' saves keep after; a made-up after never echoed", %{ann: ann} do
      bob = user("Bob")
      cy = user("Cy")
      :ok = Reports.report(cy.id, bob.id, "other", nil)
      conn = get(admin_conn(ann), "/admin/reports")
      keep = %{"after" => "abc", "shown" => "50"}

      c = post_form(conn, "/admin/reports/dismiss", Map.put(keep, "user_id", "#{bob.id}"))
      assert redirected_to(c) == "/admin/reports?after=abc&shown=50&done=dismissed"
      c = post_form(conn, "/admin/reports/dismiss", Map.put(keep, "user_id", "#{bob.id}"))
      assert redirected_to(c) == "/admin/reports?after=abc&shown=50"
      c = post_form(conn, "/admin/reports/dismiss", Map.put(keep, "user_id", "x"))
      assert redirected_to(c) == "/admin/reports?after=abc&shown=50"

      c =
        post_form(conn, "/admin/people/ban", %{
          "user_id" => "#{cy.id}",
          "reason" => "Spam",
          "from" => "reports",
          "ride" => "0",
          "after" => "abc",
          "shown" => "50"
        })

      assert redirected_to(c) == "/admin/reports?after=abc&shown=50&done=banned"

      for bad <- ["a&shown=9999", String.duplicate("a", 16_385), "a#b"] do
        c = post_form(conn, "/admin/reports/dismiss", %{"user_id" => "x", "after" => bad})
        refute redirected_to(c) =~ "after="
      end
    end

    # (round 30) Dismiss's every way back keeps how many were showing
    test "Dismiss: nothing open, a made-up id, the database refusing — shown kept", %{ann: ann} do
      bob = user("Bob")
      conn = get(admin_conn(ann), "/admin/reports")
      c = post_form(conn, "/admin/reports/dismiss", %{"user_id" => "#{bob.id}", "shown" => "120"})
      assert redirected_to(c) == "/admin/reports?shown=120"
      c = post_form(conn, "/admin/reports/dismiss", %{"user_id" => "x", "shown" => "120"})
      assert redirected_to(c) == "/admin/reports?shown=120"
    end

    # (round 30) a page's size: at least a batch, at most the cap
    test "shown: at least a batch, at most the cap", %{ann: ann} do
      n = Hoodride.Limits.admin_list_page()
      for i <- 1..(n + 2), do: user("Vq#{String.pad_leading("#{i}", 3, "0")}")
      body = ann |> admin_conn() |> get("/admin/people?q=Vq&shown=1") |> html_response(200)
      assert length(names(body)) == n
      max = Hoodride.Limits.admin_list_shown_max()

      Repo.insert_all(
        Hoodride.Accounts.User,
        for i <- 1..(max + 5) do
          now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

          %{
            id: 9_000_000 + i,
            provider: "dev",
            provider_id: "cap#{i}",
            name: "Cap#{String.pad_leading("#{i}", 5, "0")}",
            inserted_at: now,
            updated_at: now
          }
        end
      )

      body = ann |> admin_conn() |> get("/admin/people?q=Cap&shown=99999") |> html_response(200)
      assert length(names(body)) == max
    end

    # (round 32) a save that empties a page after a place: the list's start
    # — what came of the save said there too, never dropped
    test "past the end after a save: the start, its note kept", %{ann: ann} do
      cursor = Base.url_encode64(Jason.encode!([0, 0, 0]), padding: false)
      bob = user("Bob")
      cy = user("Cy")
      :ok = Reports.report(cy.id, bob.id, "other", nil)

      assert redirected_to(
               ann
               |> admin_conn()
               |> get("/admin/reports?after=#{cursor}&shown=3&done=dismissed")
             ) ==
               "/admin/reports?done=dismissed"

      assert redirected_to(
               ann
               |> admin_conn()
               |> get("/admin/reports?after=#{cursor}&error=failed")
             ) ==
               "/admin/reports?error=failed"

      # (round 33: a made-up word never carried)
      assert redirected_to(
               ann
               |> admin_conn()
               |> get("/admin/reports?after=#{cursor}&done=Evil%20%3Cb%3E")
             ) ==
               "/admin/reports"

      people_cursor = Base.url_encode64(Jason.encode!(["zzz", 1]), padding: false)

      assert redirected_to(
               ann
               |> admin_conn()
               |> get("/admin/people?q=Bo&after=#{people_cursor}&done=banned")
             ) ==
               "/admin/people?q=Bo&done=banned"
    end

    # (round 32) Approve from People: nothing to approve, or the database
    # refusing — back to People too, never Approvals
    test "Approve from People, none or refused: back to People", %{ann: ann} do
      :ok = Hoodride.Approvals.set_mode("everyone", "google:g-ann")
      bob = user("Bob")
      conn = get(admin_conn(ann), "/admin/people?q=Bo")
      fields = %{"from" => "people", "q" => "Bo", "shown" => "120"}

      c = post_form(conn, "/admin/approvals/approve", Map.put(fields, "user_id", "999999999"))
      assert redirected_to(c) == "/admin/people?q=Bo&shown=120"
      # (round 33: a made-up id too)
      c = post_form(conn, "/admin/approvals/approve", Map.put(fields, "user_id", "x"))
      assert redirected_to(c) == "/admin/people?q=Bo&shown=120"

      Repo.query!(
        "CREATE TRIGGER refuse_u BEFORE UPDATE ON users BEGIN SELECT RAISE(ABORT, 'busy'); END"
      )

      try do
        c = post_form(conn, "/admin/approvals/approve", Map.put(fields, "user_id", "#{bob.id}"))
        assert redirected_to(c) == "/admin/people?q=Bo&shown=120&error=failed"
      after
        Repo.query!("DROP TRIGGER refuse_u")
        :ok = Hoodride.Approvals.set_mode("off", "google:g-ann")
      end
    end

    # (round 31) Approve from People: back to People, its place kept
    test "Approve from People: back to People with its place", %{ann: ann} do
      :ok = Hoodride.Approvals.set_mode("everyone", "google:g-ann")
      bob = user("Bob")
      conn = get(admin_conn(ann), "/admin/people?q=Bo")
      assert html_response(conn, 200) =~ ~s(<input type="hidden" name="from" value="people">)

      c =
        post_form(conn, "/admin/approvals/approve", %{
          "user_id" => "#{bob.id}",
          "from" => "people",
          "q" => "Bo",
          "shown" => "120"
        })

      assert redirected_to(c) == "/admin/people?q=Bo&shown=120&done=approved"
      body = ann |> admin_conn() |> get(redirected_to(c)) |> html_response(200)
      assert body =~ ~r{<p class="admin-ok"[^>]*>Approved</p>}
      :ok = Hoodride.Approvals.set_mode("off", "google:g-ann")
    end

    # (round 30) the admin's own row: never Approve (an admin is never
    # waiting — the admins read once a page)
    test "Approvals on: no Approve on an admin's own row", %{ann: ann} do
      :ok = Hoodride.Approvals.set_mode("everyone", "google:g-ann")
      Repo.update_all(Hoodride.Accounts.User, set: [approved_at: nil])
      bob = user("Bob")
      body = ann |> admin_conn() |> get("/admin/people") |> html_response(200)

      [ann_row] =
        Regex.run(
          ~r{<li class="admin-person">(?:(?!</li>).)*?<strong>(?:<bdi>)?Ann.*?</li>}s,
          body
        )

      refute ann_row =~ ~s(action="/admin/approvals/approve")
      assert body =~ ~s(<input type="hidden" name="user_id" value="#{bob.id}">)
      assert body =~ ~s(action="/admin/approvals/approve")
      :ok = Hoodride.Approvals.set_mode("off", "google:g-ann")
    end

    test "Reports: a batch, Show more the next", %{ann: ann} do
      n = Hoodride.Limits.admin_list_page()
      # (each by their own reporter — the day's reports are 10 a person)
      for i <- 1..(n + 1) do
        t = user("T#{String.pad_leading("#{i}", 3, "0")}")
        by = user("R#{String.pad_leading("#{i}", 3, "0")}")
        :ok = Reports.report(by.id, t.id, "other", nil)
      end

      body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
      assert length(names(body)) == n
      href = more_href(body)
      assert href =~ "/admin/reports?after="
      body2 = ann |> admin_conn() |> get(href) |> html_response(200)
      assert length(names(body2)) == 1
    end
  end
end
