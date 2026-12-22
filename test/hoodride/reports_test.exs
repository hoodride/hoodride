defmodule Hoodride.ReportsTest do
  @moduledoc """
  Reports (admin batch 2, part 4 — owner, 2026-12-11; Hoodride.Reports):
  a reason from a short list, details optional; one open report per
  reporter per person; Limits.reports_per_day a day; "Also block them";
  the admins see each reported person with how many DIFFERENT people
  reported them, and ban or dismiss; decided reports deleted after
  Limits.report_keep_ms. The reported person is never told.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{Accounts, Admin, Reports, Repo}

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    # (the in-memory reporting-off set: never left to a later test file —
    # account ids repeat after a rollback: round 65)
    on_exit(&Hoodride.Reports.forget_off/0)
    Repo.delete_all("admin_actions")
    :ok
  end

  defp user(sub, name) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: name})
    u
  end

  setup do
    %{ann: user("g-ann", "Ann"), bo: user("g-bo", "Bo"), cy: user("g-cy", "Cy")}
  end

  test "the reasons: a short fixed list" do
    assert Reports.reasons() ==
             ~w(harassment unsafe_driving payment scam fake_profile offensive other)
  end

  test "the report sheet offers exactly these reasons, in this order" do
    html = File.read!(Path.join(:code.priv_dir(:hoodride), "static/index.html"))

    offered =
      Regex.scan(~r/name="report-reason" value="([a-z_]+)"/, html, capture: :all_but_first)
      |> List.flatten()

    assert offered == Reports.reasons()
  end

  # (round 10) the sheet's "Your recent messages with {name} go with the
  # report…": the app's words, in the page's direction — `dir="auto"` took
  # it from the name's first letter (14 languages put {name} first: an
  # Urdu sentence laid out left to right for "Dan"); the name isolated
  test "the chat note: the page's direction, the name isolated" do
    static = Path.join(:code.priv_dir(:hoodride), "static")
    html = File.read!(Path.join(static, "index.html"))
    [note] = Regex.run(~r/<p id="report-chat-note"[^>]*>/, html)
    refute note =~ "dir="

    app = File.read!(Path.join(static, "app.js"))

    assert app =~
             ~s|t("Your recent messages with {name} go with the report, so the admins can read them.", { name: "\\u2068" + name + "\\u2069" })|
  end

  test "sent: kept with its reason and details", %{ann: ann, bo: bo} do
    assert Reports.report(ann.id, bo.id, "harassment", "  Rude in chat  ") == :ok
    assert [%{target_id: tid, name: "Bo", reporters: 1, reports: [r]}] = Reports.open()
    assert tid == bo.id
    assert r.reason == "harassment" and r.details == "Rude in chat" and r.reporter == "Ann"
  end

  test "one open report per person: a second waits until an admin has dealt with the first", %{
    ann: ann,
    bo: bo
  } do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)
    assert Reports.report(ann.id, bo.id, "harassment", nil) == {:error, :exists}
    :ok = Reports.dismiss(bo.id, "google:a")
    assert Reports.report(ann.id, bo.id, "harassment", nil) == :ok
  end

  test "two at the same moment: one kept", %{ann: ann, bo: bo} do
    results =
      for r <- ["scam", "other"], do: Task.async(fn -> Reports.report(ann.id, bo.id, r, nil) end)

    assert results |> Task.await_many() |> Enum.sort() == [:ok, {:error, :exists}]
  end

  test "counted by DIFFERENT people", %{ann: ann, bo: bo, cy: cy} do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)
    :ok = Reports.report(cy.id, bo.id, "scam", nil)
    assert [%{reporters: 2}] = Reports.open()
    assert Reports.waiting_count() == 1
  end

  test "refused: yourself, a reason not on the list, details too long, someone gone", %{
    ann: ann,
    bo: bo
  } do
    assert Reports.report(ann.id, ann.id, "scam", nil) == {:error, :self}
    assert Reports.report(ann.id, bo.id, "because", nil) == {:error, :reason}
    long = String.duplicate("x", Hoodride.Limits.report_details_chars() + 1)
    assert Reports.report(ann.id, bo.id, "scam", long) == {:error, :details}
    assert Reports.report(ann.id, 123, "scam", nil) == {:error, :none}
    assert Reports.open() == []
  end

  test "at most Limits.reports_per_day a day; a refused one costs nothing", %{ann: ann} do
    n = Hoodride.Limits.reports_per_day()
    people = for i <- 1..(n + 1), do: user("g-t#{i}", "T#{i}")
    # (refused: not counted)
    assert Reports.report(ann.id, hd(people).id, "nope", nil) == {:error, :reason}

    for p <- Enum.take(people, n), do: assert(Reports.report(ann.id, p.id, "other", nil) == :ok)
    assert Reports.report(ann.id, List.last(people).id, "other", nil) == {:error, :rate_limited}
  end

  # (round 15) at the day's limit, someone already reported (a resend whose
  # first answer was lost): "already reported" — true — never "too many
  # today", which skipped the block asked for with it
  test "at the day's limit, someone already reported: :exists, not :rate_limited", %{ann: ann} do
    n = Hoodride.Limits.reports_per_day()
    people = for i <- 1..n, do: user("g-u#{i}", "U#{i}")
    for p <- people, do: assert(Reports.report(ann.id, p.id, "other", nil) == :ok)
    assert Reports.report(ann.id, List.last(people).id, "other", nil) == {:error, :exists}
  end

  # (review round 2) the database refusing a report: the day's count given
  # back — it was spent with nothing kept
  test "the database refusing a report costs nothing", %{ann: ann, bo: bo} do
    Repo.query!(
      "CREATE TRIGGER refuse_rep BEFORE INSERT ON reports BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    for _ <- 1..Hoodride.Limits.reports_per_day(),
        do: assert_raise(Exqlite.Error, fn -> Reports.report(ann.id, bo.id, "scam", nil) end)

    Repo.query!("DROP TRIGGER refuse_rep")
    assert Reports.report(ann.id, bo.id, "scam", nil) == :ok
  end

  # (round 6) a pasted tab in the details: kept as a space
  test "details with a tab: kept", %{ann: ann, bo: bo} do
    assert Reports.report(ann.id, bo.id, "other", "one\ttwo") == :ok
  end

  test "dismissed: out of the list, recorded", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)
    assert Reports.dismiss(bo.id, "google:a") == :ok
    assert Reports.open() == []
    assert [%{action: "dismiss_reports", by: "google:a"} | _] = Admin.actions()
  end

  # (review round 2) the record failing: nothing dismissed — every
  # decision is recorded, never one without the other
  test "dismissed and recorded together: the record refused, nothing dismissed", %{
    ann: ann,
    bo: bo
  } do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)

    Repo.query!(
      "CREATE TRIGGER refuse_log BEFORE INSERT ON admin_actions BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    assert_raise Exqlite.Error, fn -> Reports.dismiss(bo.id, "google:a") end
    assert [%{target_id: id}] = Reports.open()
    assert id == bo.id
    assert Reports.dismiss(bo.id + 999_999, "google:a") == :none
  end

  test "banned (Moderation.ban): the person's open reports decided with it", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)
    :ok = Hoodride.Moderation.ban(bo.id, "Scamming riders", "google:a")
    assert Reports.open() == []
  end

  test "decided reports deleted after the keeping time; open ones never", %{
    ann: ann,
    bo: bo,
    cy: cy
  } do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)
    :ok = Reports.dismiss(bo.id, "google:a")
    :ok = Reports.report(cy.id, ann.id, "other", nil)
    keep_s = div(Hoodride.Limits.report_keep_ms(), 1000)
    now = System.os_time(:second)
    assert Reports.prune(now + keep_s - 60) == 0
    assert Reports.prune(now + keep_s + 60) == 1
    assert Reports.prune(now + 10 * keep_s) == 0
    assert Repo.aggregate("reports", :count) == 1
  end

  test "the daily pass deletes them too (Hoodride.TokenPrune)", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)
    :ok = Reports.dismiss(bo.id, "google:a")
    old = System.os_time(:second) - div(Hoodride.Limits.report_keep_ms(), 1000) - 60
    Repo.query!("UPDATE reports SET decided_at = ?1", [old])
    assert {:ok, _} = Hoodride.TokenPrune.daily()
    assert Repo.aggregate("reports", :count) == 0
  end

  # (owner, 2026-12-12) each report notes whether each side was riding or
  # driving when it was sent: in a ride together, their ride's roles; else
  # a car on the map is driving, anyone else riding
  describe "roles" do
    test "in a ride: the ride's roles", %{ann: ann, bo: bo} do
      {:ok, _} = Hoodride.Rides.start_ride(ann.id, bo.id)
      :ok = Reports.report(ann.id, bo.id, "unsafe_driving", nil)
      assert [%{reports: [r]}] = Reports.open()
      assert {r.reporter_role, r.target_role} == {"rider", "driver"}
    end

    # (round 63) in a ride whose process can't answer (busy, or just
    # ending): unknown — never guessed from the map, where a driver in a
    # ride isn't (they were stored "rider")
    test "in a ride that can't say: unknown, never a guess", %{ann: ann} do
      :ets.insert(:rides_by_user, {ann.id, "no-such-ride"})
      on_exit(fn -> :ets.delete(:rides_by_user, ann.id) end)
      assert Reports.role(ann.id) == nil
    end

    test "not in a ride: a car on the map drives, anyone else rides", %{ann: ann, bo: bo} do
      Hoodride.Geo.user_connected(ann.id)
      Hoodride.Geo.driver_update(%{id: ann.id, name: "Ann", photo: nil}, "rpA", "rpA-s", [])

      _ =
        :sys.get_state(
          GenServer.whereis({:via, PartitionSupervisor, {Hoodride.GeoWriters, ann.id}})
        )

      :ok = Reports.report(ann.id, bo.id, "harassment", nil)
      assert [%{reports: [r]}] = Reports.open()
      assert {r.reporter_role, r.target_role} == {"driver", "rider"}
    end
  end

  # (owner, 2026-12-12: "this person can't report anymore, and can report
  # again when allowed" — the EU DSA's article 23: suspend the notices of
  # someone who often sends unfounded ones) — recorded; their reports
  # already sent stay for an admin to decide
  describe "reporting turned off for an account" do
    test "refused while off, recorded; on again: reports as before", %{ann: ann, bo: bo, cy: cy} do
      :ok = Reports.report(ann.id, cy.id, "other", nil)
      assert Reports.stop_reports(ann.id, "google:a") == :ok
      assert Reports.reports_off?(ann.id)
      assert Reports.report(ann.id, bo.id, "harassment", nil) == {:error, :reports_off}
      # (the one already sent stays)
      assert [%{target_id: tid}] = Reports.open()
      assert tid == cy.id
      assert Reports.stop_reports(ann.id, "google:a") == :none

      assert Reports.allow_reports(ann.id, "google:a") == :ok
      refute Reports.reports_off?(ann.id)
      assert Reports.report(ann.id, bo.id, "harassment", nil) == :ok
      assert Reports.allow_reports(ann.id, "google:a") == :none

      actions = Admin.actions(10) |> Enum.map(& &1.action)
      assert "reports_off" in actions and "reports_on" in actions
    end

    test "no such account", _ do
      assert Reports.stop_reports(123, "google:a") == :none
    end
  end

  # (round 65) Dismiss from a page shown before a newer report came: only
  # the ones it showed — a safety report sent meanwhile was dismissed with
  # them, unseen (as Unban's ban_at: an old page never decides newer)
  test "dismissed up to the newest the page showed: a newer one stays open", %{
    ann: ann,
    bo: bo,
    cy: cy
  } do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    [%{upto: upto}] = Reports.open()
    :ok = Reports.report(cy.id, bo.id, "unsafe_driving", "after the page")
    assert Reports.dismiss(bo.id, "google:a", upto) == :ok
    assert [%{reports: [r]}] = Reports.open()
    assert r.details == "after the page"
    # (nothing up to that left: nothing done)
    assert Reports.dismiss(bo.id, "google:a", upto) == :none
  end

  # The chat a report carries (owner, 2026-12-16): the reporter's phone
  # sends the newest messages it has, each with the server's mark
  # (Hoodride.ChatTag); only real ones between exactly these two are kept.
  describe "the chat with it" do
    alias Hoodride.{Chat, ChatTag}

    # a real message, sent through the chat — as `reporter`'s phone keeps it
    defp said(from, to, text, reporter) do
      {:ok, r} = Chat.send_message(from, to.id, text)

      %{
        "id" => r.id,
        "ts" => r.ts,
        "mine" => from.id == reporter.id,
        "text" => text,
        "tag" => r.tag
      }
    end

    defp chat_shown, do: (Reports.open() |> hd()).reports |> hd() |> Map.fetch!(:chat)

    test "both sides kept, oldest first, each once — whose each is, as sent", %{ann: ann, bo: bo} do
      a = said(bo, ann, "pay me first", ann)
      b = said(ann, bo, "no, after the ride", ann)
      c = said(bo, ann, "then forget it", ann)

      # (the phone's order and a copy twice: neither matters)
      assert Reports.report(ann.id, bo.id, "scam", nil, [c, a, b, a]) == :ok

      assert chat_shown() == [
               %{mine: false, ts: a["ts"], text: "pay me first", earlier: false, part: nil},
               %{mine: true, ts: b["ts"], text: "no, after the ride", earlier: false, part: nil},
               %{mine: false, ts: c["ts"], text: "then forget it", earlier: false, part: nil}
             ]
    end

    test "no chat sent, or an empty one: a report as before, no chat", %{ann: ann, bo: bo, cy: cy} do
      assert Reports.report(ann.id, bo.id, "scam", nil) == :ok
      assert Reports.report(cy.id, bo.id, "scam", nil, []) == :ok
      assert Repo.all(from(r in "reports", select: r.chat)) == [nil, nil]
      assert Enum.all?(hd(Reports.open()).reports, &(&1.chat == []))
    end

    test "a changed text, a flipped side, a moved time or id, a made-up mark: left out", %{
      ann: ann,
      bo: bo
    } do
      real = said(bo, ann, "real one", ann)
      edited = %{said(bo, ann, "you are fine", ann) | "text" => "you are dead"}
      # (Ann claims Bo's message as hers — or her own as Bo's)
      flipped = %{said(bo, ann, "whose?", ann) | "mine" => true}
      flipped2 = %{said(ann, bo, "mine really", ann) | "mine" => false}
      moved = %{said(bo, ann, "when?", ann) | "ts" => 1}
      renumbered = Map.update!(said(bo, ann, "which?", ann), "id", &(&1 + 1000))

      forged = %{
        "id" => 999_999,
        "ts" => real["ts"],
        "mine" => false,
        "text" => "made up",
        "tag" => String.duplicate("A", 43)
      }

      untagged = Map.delete(said(bo, ann, "no mark", ann), "tag")

      chat = [real, edited, flipped, flipped2, moved, renumbered, forged, untagged]
      # (on Ann's phone: none waits on the server — only what her phone
      # sends is checked here)
      Chat.delivered(ann.id, bo.id, Enum.map(Chat.waiting_for(ann.id, bo.id), & &1.id))
      assert Reports.report(ann.id, bo.id, "harassment", nil, chat) == :ok
      assert Enum.map(chat_shown(), & &1.text) == ["real one"]
    end

    test "a real message from another chat: left out (only these two's)", %{
      ann: ann,
      bo: bo,
      cy: cy
    } do
      mine = said(bo, ann, "between us", ann)
      # Cy's real message to Ann, sent as if Bo's
      cy_to_ann = said(cy, ann, "from Cy", ann)
      # Bo's real message to Cy, as Ann's phone could never have
      bo_to_cy = said(bo, cy, "to Cy", ann)

      assert Reports.report(ann.id, bo.id, "harassment", nil, [mine, cy_to_ann, bo_to_cy]) == :ok
      assert Enum.map(chat_shown(), & &1.text) == ["between us"]
    end

    # (owner, 2026-12-16) a chat the other person ended stays on the
    # reporter's phone, read-only, Limits.ended_chat_keep_ms — so it can be
    # reported: its real messages kept, an ended chat's or a new one's alike
    test "an ended chat's messages: kept — as the new chat's", %{ann: ann, bo: bo} do
      old = said(bo, ann, "from the ended chat", ann)
      :ok = Chat.end_chat(bo.id, ann.id)
      new = said(bo, ann, "from the new chat", ann)

      assert Reports.report(ann.id, bo.id, "harassment", nil, [old, new]) == :ok
      assert Enum.map(chat_shown(), & &1.text) == ["from the ended chat", "from the new chat"]
    end

    # (owner, 2026-12-17) no date check: a real message between these two —
    # Bo sent it to Ann, she has it — is kept however old; only the count is
    # the server's (chat_history a chat, report_chat_messages in all). The
    # phone keeps an ended chat ended_chat_keep_ms; a copy kept longer shows
    # nothing she couldn't show anyway
    test "a real message of any age: kept — no date check", %{ann: ann, bo: bo} do
      keep_s = div(Hoodride.Limits.ended_chat_keep_ms(), 1000)
      now = System.system_time(:second)
      first = said(bo, ann, "hi", ann)["id"]
      Chat.delivered(ann.id, bo.id, [first])
      :ok = Chat.end_chat(bo.id, ann.id)

      at = fn ts, id, text, e ->
        m = %{
          "id" => id,
          "ts" => ts,
          "mine" => false,
          "text" => text,
          "tag" => ChatTag.tag(id, bo.id, ann.id, ts, text)
        }

        if e, do: Map.put(m, "e", true), else: m
      end

      chat = [
        at.(now - 10 * keep_s, first - 4_000, "months old", true),
        at.(now - 2 * keep_s, first - 3_000, "weeks old", true),
        at.(now - keep_s - 30, first - 2_000, "just past", false),
        at.(now - 60, first - 1_000, "new", false)
      ]

      assert Reports.report(ann.id, bo.id, "harassment", nil, chat) == :ok

      assert Enum.map(chat_shown(), &{&1.text, &1.earlier}) ==
               [{"months old", true}, {"weeks old", true}, {"just past", false}, {"new", false}]
    end

    # (round 13) the earlier chat: the phone's marked messages at the START
    # only (oldest first) — a marked one after the current chat began is the
    # current chat's: the break is one place, never several
    test "the phone's marks: only a first unbroken run is the earlier chat", %{ann: ann, bo: bo} do
      got = fn text ->
        m = said(bo, ann, text, ann)
        Chat.delivered(ann.id, bo.id, [m["id"]])
        m
      end

      [a, b, c, d] = Enum.map(~w(a b c d), got)
      chat = [Map.put(a, "e", true), b, Map.put(c, "e", true), d]
      assert Reports.report(ann.id, bo.id, "harassment", nil, chat) == :ok

      assert Enum.map(chat_shown(), &{&1.text, &1.earlier}) ==
               [{"a", true}, {"b", false}, {"c", false}, {"d", false}]
    end

    # (owner, 2026-12-17 — B) a chat with them live now: the break is still
    # the phone's marks (its ended chat is its own row there) — never a date
    # or where the live chat began
    # (owner, 2026-12-18) a report carries EVERY ended chat the phone keeps
    # with them (Limits.ended_messages_per_person in all), each marked with
    # its own number, oldest first — kept apart: each its own newest
    # chat_history; the admin sees where each next chat began
    test "several ended chats: each kept apart by its number, each its newest chat_history — then the current one",
         %{
           ann: ann,
           bo: bo
         } do
      got = fn text ->
        m = said(bo, ann, text, ann)
        Chat.delivered(ann.id, bo.id, [m["id"]])
        m
      end

      c1 = for i <- 1..3, do: Map.put(got.("one #{i}"), "e", 1)
      c2 = for i <- 1..25, do: Map.put(got.("two #{i}"), "e", 2)
      c3 = [Map.put(got.("three"), "e", 3)]
      live = [got.("now")]

      assert Reports.report(
               ann.id,
               bo.id,
               "harassment",
               nil,
               c1 ++ Enum.take(c2, -20) ++ c3 ++ live
             ) == :ok

      shown = chat_shown()
      parts = shown |> Enum.chunk_by(& &1.part) |> Enum.map(&{hd(&1).part, length(&1)})
      assert parts == [{1, 3}, {2, 20}, {3, 1}, {nil, 1}]
      assert hd(shown).text == "one 1" and List.last(shown).text == "now"
      assert Enum.map(shown, & &1.earlier) == List.duplicate(true, 24) ++ [false]
    end

    test "ended chats: at most ended_messages_per_person of them in all — their newest", %{
      ann: ann,
      bo: bo
    } do
      n = Hoodride.Limits.chat_history()
      budget = Hoodride.Limits.ended_messages_per_person()

      got = fn text ->
        m = said(bo, ann, text, ann)
        Chat.delivered(ann.id, bo.id, [m["id"]])
        m
      end

      chats =
        for c <- 1..(div(budget, n) + 1),
            do: for(i <- 1..n, do: Map.put(got.("c#{c} #{i}"), "e", c))

      assert Reports.report(ann.id, bo.id, "harassment", nil, List.flatten(chats)) == :ok
      shown = chat_shown()
      assert length(shown) == budget
      assert hd(shown).part == 2
    end

    # (marks out of order — a made-up phone's: the first unbroken,
    # non-decreasing run only; the rest the current chat)
    test "the phone's numbers: only a run that never goes back is ended chats", %{
      ann: ann,
      bo: bo
    } do
      got = fn text ->
        m = said(bo, ann, text, ann)
        Chat.delivered(ann.id, bo.id, [m["id"]])
        m
      end

      [a, b, c] = Enum.map(~w(a b c), got)

      assert Reports.report(ann.id, bo.id, "harassment", nil, [
               Map.put(a, "e", 1),
               Map.put(b, "e", 2),
               Map.put(c, "e", 1)
             ]) == :ok

      assert Enum.map(chat_shown(), &{&1.text, &1.part}) == [{"a", 1}, {"b", 2}, {"c", nil}]
    end

    # (round 16) made-up numbers: 0, a string — never an ended chat
    test "the phone's numbers: 0 or a string — the current chat", %{ann: ann, bo: bo} do
      got = fn text ->
        m = said(bo, ann, text, ann)
        Chat.delivered(ann.id, bo.id, [m["id"]])
        m
      end

      [a, b] = Enum.map(~w(a b), got)

      assert Reports.report(ann.id, bo.id, "harassment", nil, [
               Map.put(a, "e", 0),
               Map.put(b, "e", "1")
             ]) == :ok

      assert Enum.map(chat_shown(), & &1.part) == [nil, nil]
    end

    # (a phone from before: `"e": true` — one ended chat, number 1)
    test "an older phone's mark (true): ended chat number 1", %{ann: ann, bo: bo} do
      a = said(bo, ann, "old", ann)
      Chat.delivered(ann.id, bo.id, [a["id"]])
      assert Reports.report(ann.id, bo.id, "harassment", nil, [Map.put(a, "e", true)]) == :ok
      assert [%{part: 1, earlier: true}] = chat_shown()
    end

    # (round 14) reported from an ended row while a NEW chat with him waits
    # for her on the server (a later page, a reconnect — not on her phone):
    # the ended one sent marked, his waiting ones the current chat — the
    # break between them, neither flushing the other
    test "an ended chat sent marked, a new one only waiting on the server: the break between them",
         %{
           ann: ann,
           bo: bo
         } do
      n = Hoodride.Limits.chat_history()

      old =
        for i <- 1..n do
          m = said(bo, ann, "rude #{i}", ann)
          Chat.delivered(ann.id, bo.id, [m["id"]])
          m
        end

      :ok = Chat.end_chat(bo.id, ann.id)
      for i <- 1..n, do: said(bo, ann, "new #{i}", ann)

      marked = Enum.map(old, &Map.put(&1, "e", true))
      assert Reports.report(ann.id, bo.id, "harassment", nil, marked) == :ok
      {earlier, current} = Enum.split_with(chat_shown(), & &1.earlier)
      assert Enum.map(earlier, & &1.text) == Enum.map(1..n, &"rude #{&1}")
      assert Enum.map(current, & &1.text) == Enum.map(1..n, &"new #{&1}")
    end

    test "a chat live now: the phone's marks place the break", %{ann: ann, bo: bo} do
      got = fn text ->
        m = said(bo, ann, text, ann)
        Chat.delivered(ann.id, bo.id, [m["id"]])
        m
      end

      old = got.("old")
      :ok = Chat.end_chat(bo.id, ann.id)
      new = got.("new")
      assert Chat.exists?(ann.id, bo.id)
      assert Reports.report(ann.id, bo.id, "harassment", nil, [old, new]) == :ok
      assert Enum.map(chat_shown(), &{&1.text, &1.earlier}) == [{"old", false}, {"new", false}]
    end

    # (round 12) no chat with them now — both may have ended: the phone's
    # `"e"` places the break (each message proven real); each its newest
    # chat_history
    test "no chat now: the phone's marks place the break — each part its newest chat_history", %{
      ann: ann,
      bo: bo
    } do
      n = Hoodride.Limits.chat_history()

      got = fn text ->
        m = said(bo, ann, text, ann)
        Chat.delivered(ann.id, bo.id, [m["id"]])
        m
      end

      old = for i <- 1..(n + 10), do: got.("old #{i}")
      :ok = Chat.end_chat(bo.id, ann.id)
      new = for i <- 1..10, do: got.("new #{i}")
      :ok = Chat.end_chat(bo.id, ann.id)

      # (30 of the earlier chat sent, marked — at most 40 in all)
      chat = Enum.map(Enum.take(old, -30), &Map.put(&1, "e", true)) ++ new
      assert Reports.report(ann.id, bo.id, "harassment", nil, chat) == :ok
      {earlier, current} = Enum.split_with(chat_shown(), & &1.earlier)
      assert length(earlier) == n and hd(earlier).text == "old 11"
      assert Enum.map(current, & &1.text) == Enum.map(1..10, &"new #{&1}")
    end

    # (owner, 2026-12-16 — "B") reported already, the first still waiting:
    # "already reported", and NOTHING of the second kept — not its reason,
    # not its chat. One report = one reason, its date, its own messages (a
    # chat added to an older report showed under that report's reason, and
    # changed it under an admin's open page — round 9). Blocking stops more;
    # once an admin has decided, a new report can be sent. As Discord asks
    # ("don't send repeat reports about the same issue")
    test "reported already: the second's chat never kept — the first as it was", %{
      ann: ann,
      bo: bo
    } do
      a = said(bo, ann, "pay me now", ann)
      :ok = Reports.report(ann.id, bo.id, "payment", nil, [a])
      b = said(bo, ann, "or else", ann)
      assert Reports.report(ann.id, bo.id, "harassment", "worse", [a, b]) == {:error, :exists}

      assert [%{reports: [r]}] = Reports.open()
      assert r.reason == "payment" and r.details == nil
      assert Enum.map(r.chat, & &1.text) == ["pay me now"]
      assert Repo.aggregate("reports", :count) == 1
    end

    # (round 10) what the reported person sent that still waits for the
    # reporter (her phone never loaded it — a chat past her first page):
    # the server has it, marked by itself — kept with what her phone sent,
    # each once, the newest chat_history
    test "their messages still waiting for the reporter: kept too", %{ann: ann, bo: bo, cy: cy} do
      mine = said(ann, bo, "hello", ann)
      Chat.delivered(bo.id, ann.id, [mine["id"]])
      _w1 = said(bo, ann, "unseen one", ann)
      w2 = said(bo, ann, "unseen two", ann)
      # (Cy's waiting for Ann: another chat — never)
      _ = said(cy, ann, "from Cy", ann)

      # (her phone sent her own and one copy of a waiting one: each once)
      assert Reports.report(ann.id, bo.id, "harassment", nil, [mine, w2]) == :ok

      assert Enum.map(chat_shown(), &{&1.mine, &1.text}) ==
               [{true, "hello"}, {false, "unseen one"}, {false, "unseen two"}]
    end

    test "their waiting messages: the newest chat_history in all", %{ann: ann, bo: bo} do
      sent = for i <- 1..5, do: said(ann, bo, "mine #{i}", ann)
      Chat.delivered(bo.id, ann.id, Enum.map(sent, & &1["id"]))
      for i <- 1..18, do: said(bo, ann, "waiting #{i}", ann)
      assert Reports.report(ann.id, bo.id, "harassment", nil, sent) == :ok
      texts = Enum.map(chat_shown(), & &1.text)
      assert length(texts) == Hoodride.Limits.chat_history()
      assert hd(texts) == "mine 4" and List.last(texts) == "waiting 18"
    end

    test "reported already with no chat: a chat sent second never added", %{ann: ann, bo: bo} do
      :ok = Reports.report(ann.id, bo.id, "unsafe_driving", nil)
      a = said(bo, ann, "pay me now", ann)
      assert Reports.report(ann.id, bo.id, "harassment", nil, [a]) == {:error, :exists}
      assert Repo.all(from(r in "reports", select: r.chat)) == [nil]
    end

    # (the day's limit reached: "already reported" too — round 15; nothing
    # kept that way either)
    test "at the day's limit, reported already: the chat never added", %{ann: ann, bo: bo} do
      :ok = Reports.report(ann.id, bo.id, "unsafe_driving", nil)
      n = Hoodride.Limits.reports_per_day()

      for i <- 2..n//1,
          do: assert(Reports.report(ann.id, user("g-d#{i}", "D#{i}").id, "other", nil) == :ok)

      a = said(bo, ann, "pay me now", ann)
      assert Reports.report(ann.id, bo.id, "harassment", nil, [a]) == {:error, :exists}
      assert Repo.all(from(r in "reports", where: r.target_id == ^bo.id, select: r.chat)) == [nil]
    end

    # once decided, a new report — with its own chat — is kept
    test "after an admin decided: a new report with its own chat", %{ann: ann, bo: bo} do
      :ok = Reports.report(ann.id, bo.id, "payment", nil)
      [%{upto: upto}] = Reports.open()
      :ok = Reports.dismiss(bo.id, "google:a", upto)
      a = said(bo, ann, "worse now", ann)
      assert Reports.report(ann.id, bo.id, "harassment", nil, [a]) == :ok
      assert [%{reports: [r]}] = Reports.open()
      assert r.reason == "harassment" and Enum.map(r.chat, & &1.text) == ["worse now"]
    end

    test "no chat between them now: its messages kept all the same", %{ann: ann, bo: bo} do
      old = said(bo, ann, "said, then ended", ann)
      :ok = Chat.end_chat(bo.id, ann.id)

      assert Reports.report(ann.id, bo.id, "harassment", nil, [old]) == :ok
      assert Enum.map(chat_shown(), & &1.text) == ["said, then ended"]
    end

    # (round 6) a kept chat that can't be read (a hand edit, a cut-off
    # write): the report shown without it — never the page down
    test "a kept chat that can't be read: the report without one", %{ann: ann, bo: bo} do
      :ok = Reports.report(ann.id, bo.id, "harassment", nil, [said(bo, ann, "hi", ann)])

      # (round 10: a time or text of the wrong kind, a time no date can be —
      # the admin's page wrote each as a date: down)
      for bad <- [
            "not json",
            ~s({"a": 1}),
            ~s([1, 2]),
            ~s([{"from": 1}]),
            ~s([{"from": 1, "ts": "x", "text": "a"}]),
            ~s([{"from": 1, "ts": 99999999999999999999, "text": "a"}]),
            ~s([{"from": 1, "ts": 1.5, "text": "a"}]),
            ~s([{"from": 1, "ts": 1, "text": 7}])
          ] do
        Repo.update_all("reports", set: [chat: bad])
        assert chat_shown() == [], bad
      end
    end

    test "none real: the report kept, without a chat", %{ann: ann, bo: bo} do
      forged = %{"id" => 1, "ts" => 1, "mine" => false, "text" => "x", "tag" => "nope"}
      assert Reports.report(ann.id, bo.id, "harassment", nil, [forged]) == :ok
      assert Repo.all(from(r in "reports", select: r.chat)) == [nil]
    end

    test "not messages at all — wrong types, missing parts, a mark too long: left out, never a crash",
         %{
           ann: ann,
           bo: bo
         } do
      real = said(bo, ann, "real", ann)

      junk = [
        "a string",
        42,
        nil,
        [real],
        %{},
        Map.delete(real, "ts"),
        %{real | "id" => "#{real["id"]}"},
        %{real | "ts" => "#{real["ts"]}"},
        %{real | "mine" => "false"},
        %{real | "text" => 12},
        %{real | "tag" => 12},
        %{real | "tag" => real["tag"] <> String.duplicate("A", 30)}
      ]

      assert Reports.report(ann.id, bo.id, "harassment", nil, [real | junk]) == :ok
      assert Enum.map(chat_shown(), & &1.text) == ["real"]
    end

    test "a text longer than any message can be: left out before its mark is checked", %{
      ann: ann,
      bo: bo
    } do
      long = String.duplicate("x", Hoodride.Limits.message_chars() + 1)
      # (a true mark for it, made here: only the size check can refuse it)
      ts = System.system_time(:second)
      # (their chat, as it is now: ids from its start on)
      first = said(bo, ann, "hi", ann)["id"]
      # (on Ann's phone: it waits no more — only what's sent is checked here)
      Chat.delivered(ann.id, bo.id, [first])

      tagged = %{
        "id" => first + 5,
        "ts" => ts,
        "mine" => false,
        "text" => long,
        "tag" => ChatTag.tag(first + 5, bo.id, ann.id, ts, long)
      }

      ok = String.duplicate("y", Hoodride.Limits.message_chars())

      tagged_ok = %{
        "id" => first + 6,
        "ts" => ts,
        "mine" => false,
        "text" => ok,
        "tag" => ChatTag.tag(first + 6, bo.id, ann.id, ts, ok)
      }

      assert Reports.checked_chat([tagged, tagged_ok], ann.id, bo.id) == [
               %{"id" => first + 6, "from" => bo.id, "ts" => ts, "text" => ok}
             ]
    end

    # (owner, 2026-12-17) an earlier chat's last chat_history and the
    # current one's: at most Limits.report_chat_messages in all
    test "more than a report carries, or not a list: refused, nothing kept, nothing counted", %{
      ann: ann,
      bo: bo
    } do
      one = said(bo, ann, "hi", ann)
      too_many = List.duplicate(one, Hoodride.Limits.report_chat_messages() + 1)
      assert Reports.report(ann.id, bo.id, "harassment", nil, too_many) == {:error, :chat}
      assert Reports.report(ann.id, bo.id, "harassment", nil, "chat") == {:error, :chat}
      assert Reports.report(ann.id, bo.id, "harassment", nil, %{"0" => one}) == {:error, :chat}
      assert Reports.report(ann.id, bo.id, "harassment", nil, nil) == {:error, :chat}
      assert Repo.aggregate("reports", :count) == 0

      # (exactly a chat's worth: fine — and the day's reports untouched by
      # the refusals: this one still goes)
      assert Reports.report(
               ann.id,
               bo.id,
               "harassment",
               nil,
               List.duplicate(one, Hoodride.Limits.report_chat_messages())
             ) == :ok
    end

    # (owner, 2026-12-17) a chat ended and kept, then a new one with them:
    # the earlier chat's own last chat_history and the current one's — kept
    # apart (never one flushing the other), the earlier ones marked so the
    # admin sees where the new chat began
    test "an earlier chat and the current one: each its newest chat_history, the earlier marked",
         %{
           ann: ann,
           bo: bo
         } do
      n = Hoodride.Limits.chat_history()
      # (each on Ann's phone as it comes: a chat holds 20 waiting)
      got = fn text ->
        m = said(bo, ann, text, ann)
        Chat.delivered(ann.id, bo.id, [m["id"]])
        m
      end

      old = for i <- 1..(n + 2), do: got.("old #{i}")
      :ok = Chat.end_chat(bo.id, ann.id)
      new = for i <- 1..(n + 3), do: got.("new #{i}")

      marked = Enum.map(Enum.take(old, -n), &Map.put(&1, "e", true))
      assert Reports.report(ann.id, bo.id, "harassment", nil, marked ++ Enum.take(new, -n)) == :ok
      shown = chat_shown()
      {earlier, current} = Enum.split_with(shown, & &1.earlier)
      assert length(earlier) == n and length(current) == n
      assert hd(earlier).text == "old 3" and List.last(earlier).text == "old #{n + 2}"
      assert hd(current).text == "new 4" and List.last(current).text == "new #{n + 3}"
      # (oldest first: the earlier chat above the current one)
      assert Enum.map(shown, & &1.earlier) == List.duplicate(true, n) ++ List.duplicate(false, n)
    end

    test "an ended chat alone (no chat with them now): one chat, nothing marked earlier", %{
      ann: ann,
      bo: bo
    } do
      a = said(bo, ann, "said", ann)
      :ok = Chat.end_chat(bo.id, ann.id)
      assert Reports.report(ann.id, bo.id, "harassment", nil, [a]) == :ok
      assert [%{text: "said", earlier: false}] = chat_shown()
    end

    test "deleted with the report — when it's pruned, with the reporter's account; kept when the reported person deletes theirs",
         %{
           ann: ann,
           bo: bo,
           cy: cy
         } do
      :ok = Reports.report(ann.id, bo.id, "harassment", nil, [said(bo, ann, "one", ann)])
      :ok = Reports.report(cy.id, bo.id, "harassment", nil, [said(bo, cy, "two", cy)])
      assert Repo.aggregate(from(r in "reports", where: not is_nil(r.chat)), :count) == 2

      # pruned: decided, then past the keep time
      :ok = Reports.dismiss(bo.id, "google:a", hd(Reports.open()).upto)
      Reports.prune(System.os_time(:second) + div(Hoodride.Limits.report_keep_ms(), 1000) + 1)
      assert Repo.aggregate("reports", :count) == 0

      # an account deleted: its reports, and their chats, with it
      :ok = Reports.report(ann.id, bo.id, "harassment", nil, [said(bo, ann, "three", ann)])
      :ok = Hoodride.AccountDeletion.delete(ann.id)
      assert Repo.aggregate("reports", :count) == 0

      # (owner, 2026-12-17) …the reported person's: an OPEN report about
      # them stays, its chat with it, until an admin decides it (a deleted
      # account can still be reported — Hoodride.ReportsDeletedTest)
      :ok = Reports.report(cy.id, bo.id, "harassment", nil, [said(bo, cy, "four", cy)])
      assert Repo.aggregate(from(r in "reports", where: not is_nil(r.chat)), :count) == 1
      :ok = Hoodride.AccountDeletion.delete(bo.id)
      assert Repo.aggregate(from(r in "reports", where: not is_nil(r.chat)), :count) == 1
    end
  end

  # (next batch, owner OK 2026-12-20 — Mastodon's resolved filter on
  # reports, Discourse's review status filter) the Resolved view: what was
  # decided — kept Limits.report_keep_ms — newest decision first, a group
  # per person and decision, read-only, n at a time
  describe "resolved_page/2" do
    defp decided_at(target_id, at) do
      import Ecto.Query

      Repo.update_all(from(r in "reports", where: r.target_id == ^target_id),
        set: [decided_at: at]
      )
    end

    test "decided only — newest first — each with its decision, who, when and its reports", %{
      ann: ann,
      bo: bo,
      cy: cy
    } do
      dee = user("g-dee", "Dee")
      :ok = Reports.report(ann.id, bo.id, "harassment", "Rude")
      :ok = Reports.report(cy.id, bo.id, "scam", nil)
      :ok = Reports.dismiss(bo.id, "google:g-admin")
      decided_at(bo.id, 1_000)
      :ok = Reports.report(ann.id, cy.id, "offensive", nil)
      :ok = Hoodride.Moderation.ban(cy.id, "spam", "google:g-admin")
      decided_at(cy.id, 2_000)
      # still open: never in it
      :ok = Reports.report(ann.id, dee.id, "other", nil)

      {page, next} = Reports.resolved_page(nil, 50)
      assert next == nil
      assert Enum.map(page, &{&1.name, &1.decision}) == [{"Cy", "banned"}, {"Bo", "dismissed"}]
      [cy_row, bo_row] = page
      assert cy_row.decided_by == "google:g-admin" and cy_row.decided_at == 2_000
      assert bo_row.reporters == 2
      assert Enum.map(bo_row.reports, & &1.reason) |> Enum.sort() == ["harassment", "scam"]
      assert Enum.find(bo_row.reports, &(&1.reason == "harassment")).details == "Rude"
    end

    test "n at a time, on from the last shown — never a row twice, none skipped", %{
      ann: ann,
      bo: bo,
      cy: cy
    } do
      for {t, at} <- [{bo, 1_000}, {cy, 1_000}] do
        :ok = Reports.report(ann.id, t.id, "other", nil)
        :ok = Reports.dismiss(t.id, "google:g-admin")
        decided_at(t.id, at)
      end

      {first, next} = Reports.resolved_page(nil, 1)
      assert length(first) == 1 and next != nil
      {second, last} = Reports.resolved_page(next, 1)
      assert length(second) == 1 and last == nil
      assert Enum.sort(Enum.map(first ++ second, & &1.name)) == ["Bo", "Cy"]
    end

    # (the privacy page: a deleted account's DECIDED reports go with it;
    # open ones stay until an admin decides them — keep_about_deleted/1)
    test "a deleted person: decided before — gone with the account; decided after — shown, marked deleted, no name",
         %{ann: ann, bo: bo, cy: cy} do
      :ok = Reports.report(ann.id, bo.id, "scam", nil)
      :ok = Reports.dismiss(bo.id, "google:g-admin")
      :ok = Hoodride.AccountDeletion.delete(bo.id)
      assert Reports.resolved_page(nil, 50) == {[], nil}

      :ok = Reports.report(ann.id, cy.id, "scam", nil)
      :ok = Hoodride.AccountDeletion.delete(cy.id)
      :ok = Reports.dismiss(cy.id, "google:g-admin")
      {[row], nil} = Reports.resolved_page(nil, 50)
      assert row.deleted
      assert row.name == nil
      assert row.decision == "dismissed"
    end

    # (review round N1 test gap) one person, two decisions (dismissed, then
    # later banned): two cards, one a page — each once, never merged
    test "one person decided twice: a card each, paged without gaps", %{ann: ann, bo: bo, cy: cy} do
      import Ecto.Query
      :ok = Reports.report(ann.id, bo.id, "other", "first")
      :ok = Reports.dismiss(bo.id, "google:g-admin")
      Repo.update_all(from(r in "reports", where: r.details == "first"), set: [decided_at: 1_000])
      :ok = Reports.report(cy.id, bo.id, "scam", "second")
      :ok = Hoodride.Moderation.ban(bo.id, "spam", "google:g-admin")

      Repo.update_all(from(r in "reports", where: r.details == "second"),
        set: [decided_at: 2_000]
      )

      {[a], next} = Reports.resolved_page(nil, 1)
      {[b], nil} = Reports.resolved_page(next, 1)
      assert {a.decision, hd(a.reports).details} == {"banned", "second"}
      assert {b.decision, hd(b.reports).details} == {"dismissed", "first"}
      assert a.name == "Bo" and b.name == "Bo"
    end

    # (review round N5) two people decided in the same second: one a page,
    # each once — the keyset's own tie-break (the group's first report id)
    test "two decided in the same second: one a page, each once", %{ann: ann, bo: bo, cy: cy} do
      import Ecto.Query
      :ok = Reports.report(ann.id, bo.id, "other", "b")
      :ok = Reports.report(ann.id, cy.id, "other", "c")
      :ok = Reports.dismiss(bo.id, "google:g-admin")
      :ok = Reports.dismiss(cy.id, "google:g-admin")
      Repo.update_all(from(r in "reports"), set: [decided_at: 5_000])

      {[a], next} = Reports.resolved_page(nil, 1)
      {[b], nil} = Reports.resolved_page(next, 1)
      assert Enum.sort([a.name, b.name]) == ["Bo", "Cy"]
    end

    # (review round N6) three people decided in one second, and one earlier:
    # one a page — each once, the earlier last
    test "three decided in one second and one earlier: one a page, each once", %{
      ann: ann,
      bo: bo,
      cy: cy
    } do
      import Ecto.Query
      dee = user("g-dee", "Dee")

      for {t, d} <- [{bo, "b"}, {cy, "c"}, {dee, "d"}] do
        :ok = Reports.report(ann.id, t.id, "other", d)
        :ok = Reports.dismiss(t.id, "google:g-admin")
      end

      Repo.update_all(from(r in "reports"), set: [decided_at: 5_000])
      ed = user("g-ed", "Ed")
      :ok = Reports.report(ann.id, ed.id, "other", "e")
      :ok = Reports.dismiss(ed.id, "google:g-admin")
      Repo.update_all(from(r in "reports", where: r.details == "e"), set: [decided_at: 4_000])

      names =
        Stream.unfold(:start, fn
          nil -> nil
          :start -> Reports.resolved_page(nil, 1) |> then(fn {[g], n} -> {g.name, n} end)
          next -> Reports.resolved_page(next, 1) |> then(fn {[g], n} -> {g.name, n} end)
        end)
        |> Enum.to_list()

      assert length(names) == 4
      assert Enum.sort(Enum.take(names, 3)) == ["Bo", "Cy", "Dee"]
      assert List.last(names) == "Ed"
    end

    # (review round N5) a report held by a gone account's code, decided on
    # the account made again (and so linked to it): gone with THAT account
    # when it's deleted too — the privacy page
    test "decided on the account made again: gone when that account is deleted", %{
      ann: ann,
      cy: cy
    } do
      :ok = Reports.report(ann.id, cy.id, "scam", "before")
      :ok = Hoodride.AccountDeletion.delete(cy.id)
      cy2 = user("g-cy", "Cy")
      :ok = Reports.dismiss(cy2.id, "google:g-admin")
      {[_], nil} = Reports.resolved_page(nil, 50)
      :ok = Hoodride.AccountDeletion.delete(cy2.id)
      assert Reports.resolved_page(nil, 50) == {[], nil}
    end

    # (review round N1) reported, the account deleted, the same person
    # signed up again — Open shows ONE card (matched by the sign-in code);
    # decided there: Resolved shows that one card too, under their name —
    # the decision recorded on the account it was about (the code itself
    # never kept past the decision: the privacy page)
    test "reported, deleted, signed up again, then decided: one Resolved card, their name", %{
      ann: ann,
      bo: bo,
      cy: cy
    } do
      :ok = Reports.report(ann.id, cy.id, "scam", "before")
      :ok = Hoodride.AccountDeletion.delete(cy.id)
      cy2 = user("g-cy", "Cy")
      :ok = Reports.report(bo.id, cy2.id, "other", "after")
      :ok = Reports.dismiss(cy2.id, "google:g-admin")

      {[row], nil} = Reports.resolved_page(nil, 50)
      assert row.name == "Cy" and row.target_id == cy2.id
      refute row.deleted
      assert row.reporters == 2
      assert Enum.sort(Enum.map(row.reports, & &1.details)) == ["after", "before"]
      # (the code itself: gone, as every decided report's)
      assert Repo.all(from(r in "reports", select: r.target_hash)) == [nil, nil]
    end
  end
end
