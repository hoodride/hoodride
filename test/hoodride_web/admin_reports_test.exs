defmodule HoodrideWeb.AdminReportsTest do
  # The admin's Reports page (admin batch 2, part 4 — Hoodride.Reports):
  # each reported person once — how many different people reported them,
  # each report (who, why, the details, when) — Ban (a reason, as on
  # People) or Dismiss; the menu's badge.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Moderation, Reports, Repo}
  import Ecto.Query, only: [from: 2]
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

  # (each tab its own: the menu's number is both together)
  test "the tabs: Reports its count, Appeals its own", %{ann: ann} do
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    [tabs] = Regex.run(~r{<nav class="admin-tabs".*?</nav>}s, body)
    assert tabs =~ ~r{href="/admin/reports"[^>]*>[^<]*<span class="admin-badge"[^>]*>1</span>}
    refute tabs =~ ~r{href="/admin/appeals"[^>]*>[^<]*<span class="admin-badge"}
  end

  # (the owner's example, 2026-12-31) one of each: the menu 2, each tab 1;
  # each handled: its own tab's gone, the menu one less, then none
  test "one report and one appeal: the menu 2, each tab 1 — then each handled", %{
    ann: ann,
    bo: bo,
    cy: cy
  } do
    :ok = Moderation.ban(cy.id, "Spam", "google:g-ann")
    :ok = Moderation.appeal(cy.id, "sorry")

    count = fn html, nav, href ->
      [within] = Regex.run(~r{<nav class="#{nav}".*?</nav>}s, html)

      case Regex.run(
             ~r{href="#{href}"[^>]*>[^<]*<span class="admin-badge"[^>]*>(\d+)</span>},
             within
           ) do
        [_, n] -> String.to_integer(n)
        nil -> nil
      end
    end

    counts = fn page ->
      html = ann |> admin_conn() |> get(page) |> html_response(200)

      {count.(html, "admin-nav", "/admin/reports"), count.(html, "admin-tabs", "/admin/reports"),
       count.(html, "admin-tabs", "/admin/appeals")}
    end

    for page <- ["/admin/reports", "/admin/appeals"], do: assert(counts.(page) == {2, 1, 1}, page)

    [a] = Moderation.waiting_appeals()
    :ok = Moderation.decide(a.id, :keep, "google:g-ann")

    for page <- ["/admin/reports", "/admin/appeals"],
        do: assert(counts.(page) == {1, 1, nil}, page)

    :ok = Reports.dismiss(bo.id, "google:g-ann")
    assert counts.("/admin/reports") == {nil, nil, nil}
  end

  test "two people reporting the same person: counted once, on the tab too", %{ann: ann, bo: bo} do
    {:ok, di} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-di", name: "Di"})
    :ok = Reports.report(di.id, bo.id, "other", "again")
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    [tabs] = Regex.run(~r{<nav class="admin-tabs".*?</nav>}s, body)
    assert tabs =~ ~r{href="/admin/reports"[^>]*>[^<]*<span class="admin-badge"[^>]*>1</span>}
  end

  test "none: said so", %{ann: ann, bo: bo} do
    :ok = Reports.dismiss(bo.id, "google:g-ann")
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    assert body =~ "No reports waiting"
  end

  # (round 40: the branches no test reached)
  test "the five other reasons, named; Dismiss: nothing open, a made-up id, the database refusing",
       %{ann: ann, bo: bo} do
    for {reason, i} <- Enum.with_index(["payment", "scam", "fake_profile", "offensive", "other"]) do
      {:ok, r} =
        Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-r#{i}", name: "R#{i}"})

      :ok = Reports.report(r.id, bo.id, reason, "")
    end

    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)

    for label <- [
          "Payment problem",
          "Scam or spam",
          "Fake profile",
          "Offensive name or photo",
          "Something else"
        ],
        do: assert(body =~ label)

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

  # (owner, 2026-12-17) an earlier chat with them (ended, kept to report),
  # then a new one: the earlier messages first, then where the new chat
  # began — said, unnumbered — then the new chat's
  # (owner, 2026-12-18) a small avatar beside every name around a report:
  # each line of the chat (both people's) and the reporter in each report
  # line — the photo, or the name's first letter
  test "avatars beside the names: the chat's lines, both sides; the reporter's line", %{
    ann: ann,
    bo: bo
  } do
    {:ok, dee} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dee4", name: "Dee"})

    {:ok, a} = Hoodride.Chat.send_message(bo, dee.id, "from Bo")
    {:ok, b} = Hoodride.Chat.send_message(dee, bo.id, "from Dee")

    msg = fn r, text, mine ->
      %{"id" => r.id, "ts" => r.ts, "mine" => mine, "text" => text, "tag" => r.tag}
    end

    :ok =
      Reports.report(dee.id, bo.id, "harassment", nil, [
        msg.(a, "from Bo", false),
        msg.(b, "from Dee", true)
      ])

    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)

    [chat_html] =
      Regex.run(
        ~r{<details class="admin-report-chat" id="report-chat-\d+" data-report="\d+">.*?</details>}s,
        body
      )

    minis =
      Regex.scan(
        ~r{<li><strong><span class="admin-avatar admin-avatar-mini" aria-hidden="true">(.)</span>},
        chat_html,
        capture: :all_but_first
      )

    assert minis == [["B"], ["D"]]
    # (the report's line: the reporter's avatar before their name)
    assert body =~
             ~s(<span class="admin-avatar admin-avatar-mini" aria-hidden="true">D</span><bdi>Dee</bdi>)
  end

  # (owner, 2026-12-17) a deleted account's reports: its first name, a
  # "Deleted account" tag, the letter (its photo isn't kept); a report sent
  # before a deletion, now under the account made again: said so
  test "a deleted account: its first name, tagged; reports linked to a new account: said so", %{
    ann: ann,
    bo: bo
  } do
    {:ok, dee} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dee5", name: "Dee"})

    :ok = Reports.report(dee.id, bo.id, "harassment", nil)
    :ok = Hoodride.AccountDeletion.delete(bo.id)
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    assert body =~ ~s(<span class="admin-tag">Deleted account</span>)
    assert body =~ "<bdi>Bo</bdi>"
    assert body =~ ~s(<input type="hidden" name="user_id" value="#{bo.id}">)

    {:ok, _again} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-bo", name: "Bo"})

    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)
    refute body =~ ~s(<span class="admin-tag">Deleted account</span>)
    assert body =~ "About an account they deleted"
  end

  # (owner, 2026-12-18) every ended chat sent with it: a line where each next
  # chat began — the numbers going on past each line
  test "several ended chats and the current one: a line where each next chat began", %{
    ann: ann,
    bo: bo
  } do
    {:ok, dee} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dee6", name: "Dee"})

    say = fn text, e ->
      {:ok, r} = Hoodride.Chat.send_message(bo, dee.id, text)
      Hoodride.Chat.delivered(dee.id, bo.id, [r.id])
      m = %{"id" => r.id, "ts" => r.ts, "mine" => false, "text" => text, "tag" => r.tag}
      if e, do: Map.put(m, "e", e), else: m
    end

    chat = [say.("a1", 1), say.("a2", 1), say.("b1", 2), say.("c1", 3), say.("now", nil)]
    :ok = Reports.report(dee.id, bo.id, "harassment", nil, chat)
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)

    [chat_html] =
      Regex.run(
        ~r{<details class="admin-report-chat" id="report-chat-\d+" data-report="\d+">.*?</details>}s,
        body
      )

    texts =
      Regex.scan(
        ~r{<p dir="auto">([^<]*)</p>|<li class="admin-chat-break">([^<]*)</li>},
        chat_html
      )
      |> Enum.map(fn
        [_, t] -> t
        [_, "", _] -> "—"
      end)

    assert texts == ["a1", "a2", "—", "b1", "—", "c1", "—", "now"]
    # (each first message after a line goes on counting)
    assert Regex.scan(~r{<li value="(\d+)">}, chat_html, capture: :all_but_first) == [
             ["3"],
             ["4"],
             ["5"]
           ]
  end

  test "an earlier chat and the new one: the line where the new one began", %{ann: ann, bo: bo} do
    {:ok, dee} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dee2", name: "Dee"})

    {:ok, a} = Hoodride.Chat.send_message(bo, dee.id, "first chat")
    :ok = Hoodride.Chat.end_chat(bo.id, dee.id)
    {:ok, b} = Hoodride.Chat.send_message(bo, dee.id, "second chat")

    msg = fn r, text ->
      %{"id" => r.id, "ts" => r.ts, "mine" => false, "text" => text, "tag" => r.tag}
    end

    # (the earlier chat's marked "e" by the phone — its own row there: B)
    earlier = Map.put(msg.(a, "first chat"), "e", true)
    :ok = Reports.report(dee.id, bo.id, "harassment", nil, [earlier, msg.(b, "second chat")])

    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)

    [chat_html] =
      Regex.run(
        ~r{<details class="admin-report-chat" id="report-chat-\d+" data-report="\d+">.*?</details>}s,
        body
      )

    assert chat_html =~ "Messages sent with it: 2"

    texts =
      Regex.scan(
        ~r{<p dir="auto">([^<]*)</p>|<li class="admin-chat-break">([^<]*)</li>},
        chat_html
      )
      |> Enum.map(fn
        [_, t] -> t
        [_, "", t] -> t
      end)

    assert texts == ["first chat", "A new chat started here", "second chat"]
    # (the break a list item too: the new chat's numbers go on — round 12)
    assert chat_html =~ ~s(<li value="2"><strong>)
  end

  # (owner, 2026-12-16) the chat the reporter's phone sent with it: folded
  # under the report — how many, then each message: whose, when, the text
  test "the chat sent with a report: folded, each message whose and when — escaped", %{
    ann: ann,
    bo: bo
  } do
    {:ok, dee} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dee", name: "Dee"})

    {:ok, a} = Hoodride.Chat.send_message(bo, dee.id, "send <b>cash</b> first")
    {:ok, b} = Hoodride.Chat.send_message(dee, bo.id, "no way")

    chat = [
      %{
        "id" => a.id,
        "ts" => a.ts,
        "mine" => false,
        "text" => "send <b>cash</b> first",
        "tag" => a.tag
      },
      %{"id" => b.id, "ts" => b.ts, "mine" => true, "text" => "no way", "tag" => b.tag}
    ]

    :ok = Reports.report(dee.id, bo.id, "payment", nil, chat)
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)

    [chat_html] =
      Regex.run(
        ~r{<details class="admin-report-chat" id="report-chat-\d+" data-report="\d+">.*?</details>}s,
        body
      )

    assert chat_html =~ "Messages sent with it: 2"
    # (its report's id: the fold opened kept open after a save is that one —
    # admin.js keepOpen; round 10)
    dees = Repo.one!(from(r in "reports", where: r.reporter_id == ^dee.id, select: r.id))
    assert chat_html =~ ~s(data-report="#{dees}")
    assert chat_html =~ "send &lt;b&gt;cash&lt;/b&gt; first"
    refute chat_html =~ "<b>cash"
    # whose: Bo's first, then Dee's (the reporter) — oldest first
    assert ["Bo", "Dee (reporter)"] =
             Regex.scan(~r{<li><strong>(.*?)</strong>}s, chat_html, capture: :all_but_first)
             |> List.flatten()
             # (the avatar beside each name — its letter — left out: owner, 2026-12-18)
             |> Enum.map(
               &(&1
                 |> String.replace(~r{<span class="admin-avatar[^>]*>[^<]*</span>}, "")
                 |> String.replace(~r/<[^>]+>/, ""))
             )

    # when: the day and the minute, UTC
    assert chat_html =~ Calendar.strftime(DateTime.from_unix!(a.ts), "%Y-%m-%d %H:%M") <> " UTC"

    # (Cy's report, sent with no chat: no fold — only Dee's has one)
    assert length(Regex.scan(~r/admin-report-chat/, body)) == 1
    # (one chat: no break, no numbering of its own)
    refute chat_html =~ "admin-chat-break"
    refute chat_html =~ "<li value="
  end

  # (round 14) an ended chat reported alone — every message marked earlier
  # (the phone always marks an ended row's): one chat — no break, no
  # "A new chat started here" with nothing after it
  test "every message an earlier chat's: one chat, no break", %{ann: ann, bo: bo} do
    {:ok, dee} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dee3", name: "Dee"})

    {:ok, a} = Hoodride.Chat.send_message(bo, dee.id, "only one")
    Hoodride.Chat.delivered(dee.id, bo.id, [a.id])
    :ok = Hoodride.Chat.end_chat(bo.id, dee.id)

    m = %{
      "id" => a.id,
      "ts" => a.ts,
      "mine" => false,
      "text" => "only one",
      "tag" => a.tag,
      "e" => true
    }

    :ok = Reports.report(dee.id, bo.id, "harassment", nil, [m])
    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)

    [chat_html] =
      Regex.run(
        ~r{<details class="admin-report-chat" id="report-chat-\d+" data-report="\d+">.*?</details>}s,
        body
      )

    assert chat_html =~ "only one"
    refute chat_html =~ "admin-chat-break"
    refute chat_html =~ "<li value="
  end

  # (round 6) two people with the same first name — or a name changed to
  # the other's after the report: whose each message is, still clear — the
  # reporter's lines say so
  test "the chat: the reporter's lines marked — two Sams told apart", %{ann: ann} do
    {:ok, sam1} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-sam1", name: "Sam"})

    {:ok, sam2} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-sam2", name: "Sam"})

    {:ok, a} = Hoodride.Chat.send_message(sam2, sam1.id, "pay me first")
    {:ok, b} = Hoodride.Chat.send_message(sam1, sam2.id, "no")
    Repo.delete_all("reports")

    :ok =
      Reports.report(sam1.id, sam2.id, "payment", nil, [
        %{"id" => a.id, "ts" => a.ts, "mine" => false, "text" => "pay me first", "tag" => a.tag},
        %{"id" => b.id, "ts" => b.ts, "mine" => true, "text" => "no", "tag" => b.tag}
      ])

    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)

    [chat_html] =
      Regex.run(
        ~r{<details class="admin-report-chat" id="report-chat-\d+" data-report="\d+">.*?</details>}s,
        body
      )

    whose =
      Regex.scan(~r{<li><strong>(.*?)</strong>}s, chat_html, capture: :all_but_first)
      |> List.flatten()
      |> Enum.map(
        &(&1
          |> String.replace(~r{<span class="admin-avatar[^>]*>[^<]*</span>}, "")
          |> String.replace(~r/<[^>]+>/, "")
          |> String.trim())
      )

    assert whose == ["Sam", "Sam (reporter)"]
  end

  # (round 7) a name in another script: set apart (<bdi>, as every name on
  # the panel) — the line's direction the page's, never the name's: an
  # Arabic reporter's "(reporter)" sat on the wrong side
  test "the chat: names set apart from the line's direction", %{ann: ann, bo: bo} do
    {:ok, rami} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-rami", name: "رامي"})

    {:ok, a} = Hoodride.Chat.send_message(bo, rami.id, "hi")
    {:ok, b} = Hoodride.Chat.send_message(rami, bo.id, "no")
    Repo.delete_all("reports")

    :ok =
      Reports.report(rami.id, bo.id, "harassment", nil, [
        %{"id" => a.id, "ts" => a.ts, "mine" => false, "text" => "hi", "tag" => a.tag},
        %{"id" => b.id, "ts" => b.ts, "mine" => true, "text" => "no", "tag" => b.tag}
      ])

    body = ann |> admin_conn() |> get("/admin/reports") |> html_response(200)

    [chat_html] =
      Regex.run(
        ~r{<details class="admin-report-chat" id="report-chat-\d+" data-report="\d+">.*?</details>}s,
        body
      )

    assert chat_html =~
             ~s(<strong><span class="admin-avatar admin-avatar-mini" aria-hidden="true">B</span><bdi>Bo</bdi></strong>)

    assert chat_html =~
             ~s{<strong><span class="admin-avatar admin-avatar-mini" aria-hidden="true">ر</span><bdi>رامي</bdi> (reporter)</strong>}
  end

  test "the chat's count, in another language", %{ann: ann, bo: bo, cy: cy} do
    {:ok, a} = Hoodride.Chat.send_message(bo, cy.id, "hola")
    Repo.delete_all("reports")

    :ok =
      Reports.report(cy.id, bo.id, "harassment", nil, [
        %{"id" => a.id, "ts" => a.ts, "mine" => false, "text" => "hola", "tag" => a.tag}
      ])

    body =
      ann
      |> admin_conn()
      |> put_req_header("accept-language", "es")
      |> get("/admin/reports")
      |> html_response(200)

    assert body =~ "Mensajes enviados con la denuncia: 1"
  end
end
