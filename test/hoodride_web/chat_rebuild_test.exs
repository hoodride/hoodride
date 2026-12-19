defmodule HoodrideWeb.ChatRebuildTest do
  @moduledoc """
  Chats across a reconnect or reopening the app, and sending safely
  (owner, 2026-10-30):

    1. a new chat you had open (nothing sent yet) stays open across a
       reconnect — the server decides at Send whether they can be messaged
    2. the two "can't message them" refusals say so by name and close the
       chat: "isn't in view" keeps your text, "isn't available" drops it
    3. the box's text belongs to the person it was typed for: opening
       someone else's chat clears it (never sent to the wrong person)
    4. messages that came while you were disconnected or the app was closed
       are unread — a "read up to" bookmark per chat on the device
       (HoodReadStore, test_js/readstore.test.mjs), on the server's clock

  app.js is glue the Node tests can't load, so this reads the files.
  """
  use ExUnit.Case, async: true

  @app File.read!("priv/static/app.js")
  @html File.read!("priv/static/index.html")
  @sw File.read!("priv/static/sw.js")

  defp body(fun) do
    [b] = Regex.run(~r/function #{fun}\(.*?\n}\n/s, @app)
    b
  end

  defp send_handler do
    [send] = Regex.run(~r/\$\("chat-form"\)\.addEventListener\("submit".*?\n\}\);/s, @app)
    send
  end

  defp before?(text, a, b) do
    {at_a, _} = :binary.match(text, a)
    {at_b, _} = :binary.match(text, b)
    at_a < at_b
  end

  test "readstore.js loads before app.js, is cached offline, and served" do
    assert before?(@html, ~s(src="readstore.js"), ~s(src="app.js"))
    assert @sw =~ ~s("readstore.js")
    assert "readstore.js" in HoodrideWeb.static_paths()
  end

  describe "1. a new chat survives a reconnect" do
    test "the chat that was open comes back — a server chat or a new one" do
      b = body("softReload")
      assert b =~ "const reopen = openChatPeerId && realPeersById.get(openChatPeerId);"
      assert b =~ "if (reopen) {\n    state.chatPeer = reopen;"
      refute b =~ "if (reopen && chats.has(reopen))"
    end

    test "reopened: read as it's seen — if it's the chat on screen, not the list" do
      [reopen] = Regex.run(~r/if \(reopen\) \{.*?\n  \}/s, body("softReload"))
      assert reopen =~ ~s[if (state.chatView !== "list") readSeenSoon();]
      refute reopen =~ "chatFor(reopen).unread = 0;"
    end
  end

  describe "2. can't message them" do
    test "by name: not in view (zoom in), not available" do
      s = send_handler()

      assert s =~
               ~s[out_of_view: t("{name} isn't in view — zoom in and find their car again", { name: peer.name }),]

      assert s =~ ~s[unavailable: t("{name} isn't available right now", { name: peer.name }),]
    end

    test "both close their chat if it's on screen (the list stays); not available drops the text" do
      s = send_handler()

      assert s =~
               ~s[if (e.reason === "out_of_view" || e.reason === "unavailable") {]

      [gone] =
        Regex.run(
          ~r/if \(e\.reason === "out_of_view" \|\| e\.reason === "unavailable"\) \{.*?\n        \}/s,
          s
        )

      # dropped from their chat's draft, and from the box if theirs is open
      assert gone =~ ~s[if (e.reason === "unavailable") {]
      assert gone =~ ~s[if (chats.has(peer)) chats.get(peer).draft = "";]
      assert gone =~ ~s[if (state.chatPeer === peer) {\n              $("chat-input").value = "";]
      # their chat closes if it's the one on screen (the list, if that's what
      # shows, stays — test_browser/chatsgone.mjs)
      assert gone =~
               ~s[const theirsOnScreen = !$("chat").classList.contains("hidden") && !listShowing && state.chatPeer === peer;]

      assert gone =~ "} else if (theirsOnScreen) closeChat();"
    end

    # the text goes back only into ITS person's box — never into another
    # chat you opened while it was on its way
    test "a refused or unanswered message's text goes back only to its own chat" do
      [unsay] = Regex.run(~r/const unsay = \(why\) => \{.*?\n    \};/s, send_handler())
      # back as ITS chat's draft (if nothing new was typed for them), in the
      # box only if their chat is the one open
      # (its chat: the one it was sent in — rebuilt if a reload dropped it,
      # never another chat: test_browser/reloadscreens.mjs, chatsgone.mjs)
      assert unsay =~ "let c = chats.get(peer);"
      assert unsay =~ "if (!c.draft && !c.ended) {\n        c.draft = text;"

      assert unsay =~ "if (state.chatPeer === peer) {\n          input.value = text;"
    end
  end

  # Request ride says the same, by name, as Send (owner, 2026-10-30)
  test "Request ride's refusals name the driver" do
    # (the Request/Accept work: rideAction — 2026-12-04, the request's form)
    [req] = Regex.run(~r/function rideAction\(details = null, who = null\) \{.*?\n\}\n/s, @app)
    assert req =~ ~s[driver_busy: t("{name} is on a ride right now", { name: peer.name }),]

    assert req =~
             ~s[driver_offline: t("{name}'s gone offline — try another driver", { name: peer.name }),]

    assert req =~
             ~s[unavailable: t("{name} isn't available right now — try another driver", { name: peer.name }),]

    assert req =~
             ~s[out_of_view: t("{name} isn't in view — zoom in and find their car again", { name: peer.name }),]

    refute req =~ "That driver"
  end

  describe "3. the box belongs to one person" do
    # each chat keeps its own draft (owner, 2026-11-07): opening a chat puts
    # ITS text in the box — never another person's
    test "opening a chat fills the box with that chat's own draft" do
      b = body("openChat")

      assert b =~
               ~s[const c = olderChat(peer, false);\n  // the box holds THIS chat's draft (another's stays with them)\n  $("chat-input").value = c.draft;]

      refute @app =~ "chatDraftFor"
    end
  end

  describe "4. unread across a reconnect or reopening the app" do
    test "messages keep the server's time and id (rebuild and live alike)" do
      h = body("hydrate")
      # (one builder for a server message — a reload, a page of older
      # chats, and a chat's opening)
      assert body("applyConversation") =~ "const waiting = c.messages.map(fromServer);"
      f = body("fromServer")
      assert f =~ "ts: m.ts,"
      assert f =~ "id: m.id,"
      # (the server's mark: what waited for this phone carries it too — a
      # report sends it; round 6)
      assert f =~ "tag: m.tag,"
      assert body("loadChat") =~ "body.messages.map(fromServer)"
      assert h =~ "chatSkew = HoodChatList.skew(st.now, Date.now());"

      # (with the server's mark: a report carries it — Hoodride.ChatTag)
      assert @app =~ "receiveMsg(peer, m.text, { ts: m.ts, id: m.id, tag: m.tag });"
      r = body("receiveMsg")
      assert r =~ "const id = meta ? meta.id : null;"
      assert r =~ "const at = meta ? HoodChatList.localAt(meta.ts, chatSkew) : Date.now();"
      assert r =~ "ts: meta ? meta.ts : null, id, tag: meta ? meta.tag : undefined };"
    end

    test "the rebuild counts unread from the bookmark (not the old counts)" do
      assert body("hydrate") =~ "applyReadState();"
      a = body("applyReadState")
      assert a =~ "if (DEMO) return;"
      # this phone's bookmarks only (the server's went with store and
      # forward, 4b — owner, 2026-11-30); none yet: everything here unread
      # (it's only what waited on the server)
      assert a =~ "const note = HoodReadStore.read(s, state.realUser.id) || {};"
      refute @app =~ "HoodReadStore.merge("
      assert a =~ "HoodReadStore.reconcile(note, convs, null)"
      # (+ a chat not loaded yet: the server's count from before its new
      # message; + this phone's unread notes, which the marks can't count —
      # never past what a chat keeps: 2026-11-19, 2026-11-20)
      assert a =~
               "(r.unread[p.id] || 0) + (c.loaded === false ? c.restUnread || 0 : 0) + unreadNotes(c, r.note[p.id]),"

      assert a =~ "c.loaded === false ? CHAT_KEEP : theirsKept(c)"
      # the chat being read: its count is what's on screen (readSeen)
      assert a =~ "if (chatOnScreen(p) && c.loaded !== false) return;"

      refute body("softReload") =~ "unread.get(p.id)"
    end

    test "only their messages from the server count (not your own, not local notes)" do
      assert body("theirMsgs") =~ ".filter((m) => !m.mine && m.id != null)"
    end

    # read only as SEEN (owner, 2026-11-20: opening read every unread one,
    # most below the screen): opening, a message arriving in the chat on
    # screen — unread until it's on screen (readSeen; test_browser/chatread.mjs)
    test "opening a chat, or a message arriving in the one on screen: read as it's seen" do
      o = body("openChat")
      assert o =~ "readSeenSoon();"
      refute o =~ "c.unread = 0;"
      refute o =~ "markSeen(peer);"
      [viewing] = Regex.run(~r/if \(viewingThis\) \{.*?\n  \}/s, body("receiveMsg"))
      assert viewing =~ "c.unread = Math.min(c.unread + 1, theirsKept(c));"
      assert viewing =~ "readSeenSoon();"
      refute viewing =~ "markSeen(peer);"
      # the mark: the last one seen, never more — on this phone only (no
      # "read" sent to the server any more: 4b, owner 2026-11-30)
      assert body("readSeen") =~ "markSeen(peer, [last.ts, last.id]);"
      refute @app =~ ~s[push("read"]
      assert body("readSeen") =~ "document.hidden"
    end

    test "erased on sign-out, account deletion, and a signed-out start" do
      [logout] = Regex.run(~r/async function signOutEverywhere\(\) \{.*?\n\}\n/s, @app)
      assert logout =~ "HoodReadStore.forget(storageOrNull(), state.realUser.id);"
      # (and the chats kept on this phone — store and forward, 4b)
      assert logout =~ "HoodChatStore.forgetAccount(storageOrNull(), state.realUser.id);"
      # (and the ride requests seen as a driver: who asked, when — 2026-11-25)
      assert logout =~ "forgetSeenReqs(storageOrNull(), state.realUser.id);"
      # (and the trips and your own phone number — owner, 2026-12-03)
      assert logout =~ "HoodTripStore.forgetAccount(storageOrNull(), state.realUser.id);"

      # deleting the account: the same clean-up
      assert @app =~
               "HoodViewStore.forget(storageOrNull(), state.realUser.id);\n    HoodReadStore.forget(storageOrNull(), state.realUser.id);\n    HoodChatStore.forgetAccount(storageOrNull(), state.realUser.id);\n    HoodTripStore.forgetAccount(storageOrNull(), state.realUser.id);\n    forgetSeenReqs(storageOrNull(), state.realUser.id);\n    loc.stop();"

      [out] = Regex.run(~r/onSignedOut: async \(\) => \{.*?\n  \},/s, @app)
      assert out =~ "HoodReadStore.forgetAll(storageOrNull());"
      assert out =~ "HoodChatStore.forgetAll(storageOrNull());"
      assert out =~ "forgetSeenReqs(storageOrNull());"
      assert out =~ "HoodTripStore.forgetAll(storageOrNull());"
    end
  end

  # store and forward (4b, owner 2026-11-30): the history on this phone —
  # kept FIRST, then the server told ("got"), its copy freed only then
  # (HoodChatStore, test_js/chatstore.test.mjs; journeys chatstore*.mjs)
  describe "5. the history on this phone" do
    test "chatstore.js loads before app.js, is cached offline, and served" do
      assert before?(@html, ~s(src="chatstore.js"), ~s(src="app.js"))
      assert @sw =~ ~s("chatstore.js")
      assert "chatstore.js" in HoodrideWeb.static_paths()
    end

    test "what waited is kept, then confirmed — a reload, a chat's opening, a live message" do
      a = body("applyConversation")
      assert a =~ "chat.msgs = withKept(peer, waiting, chat.since);"
      assert a =~ "keepHistory(peer, chat);\n    confirmGot(peer.id, waiting);"
      l = body("loadChat")
      assert l =~ "keepHistory(peer, c);\n  confirmGot(peer.id, [...waiting, ...held]);"
      r = body("receiveMsg")
      assert r =~ "keepHistory(peer, c);\n    confirmGot(peer.id, [msg]);"
      # (your own, once the server gave it its id: the only copy)
      assert @app =~ "if (c && c.msgs.includes(sentMsg)) keepHistory(peer, c);"
    end

    test "got: batched, many chats in one push, the server's caps; slow-down, try-again and no answer retried spread out, nothing else" do
      g = body("sendGot")
      assert g =~ "if (batch.length === GOT_CHATS) break;"
      assert g =~ "const ids = [...set].slice(0, GOT_MAX);"
      assert @app =~ "const GOT_MAX = CHAT_KEEP;"
      assert @app =~ "const GOT_CHATS = #{Hoodride.Limits.chat_page()};"
      assert g =~ ~s[.push("got", { chats: batch })]
      assert g =~ "HoodSync.spreadBackoff(gotTries, GOT_RETRY_MS, GOT_RETRY_MAX_MS)"
      # ("try_again": the sign-in couldn't be checked — dropped, the
      # messages stayed waiting on the server: round 1, 2026-12-06)
      assert g =~
               ~s[.receive("error", (e) => e && (e.reason === "rate_limited" || e.reason === "try_again") && again())]

      # (round 5, 2026-12-06) its backoff really waits: the "next batch" timer
      # (250 ms, more than 30 chats waiting) is cleared first — else the
      # retry rode it, ~4 a second, never backing off
      [again] = Regex.run(~r/const again = \(\) => \{.*?\n  \};/s, g)

      assert again =~
               "clearTimeout(gotTimer);\n    gotTimer = null;\n    scheduleGot(HoodSync.spreadBackoff("

      assert g =~ ~s[.receive("timeout", again);]
      # (round 6, 2026-12-06) back on the line, the receipts go at once: the
      # user channel's join "ok" (every rejoin) runs gotRejoined — what it
      # does is test_js/got.test.mjs's
      assert @app =~ ~s[.receive("ok", (reply) => {\n      onJoinedIn();\n      gotRejoined();]
      assert body("confirmGot") =~ ".filter((m) => !m.mine && m.id != null)"
    end

    # (owner, 2026-12-16/17) ended by your End chat (here or on another
    # device): everything with them goes — the live copy and every ended
    # row of theirs; ended any other way: kept, read-only, as an ended row of
    # its own (HoodChatStore.end) — one not loaded here too; a reload brings
    # the ended ones back (restoreEnded) and keeps any the server no longer
    # has as ended (prune with the time) — journey chatended
    test "a chat that ends: yours — everything with them goes; else kept as ended — one not loaded here too" do
      [closed] = Regex.run(~r/userChannel\.on\("chat_closed".*?\n  \}\);/s, @app)
      assert closed =~ "HoodChatStore.forgetPeer(storageOrNull(), state.realUser.id, peer_id);"
      assert closed =~ "endKeptCopy(peer_id,"
      assert body("endKeptCopy") =~ "if (e) syncEndedRows(peerId, showEnded(e), true);"

      assert body("closeChatWith") =~
               "HoodChatStore.forget(storageOrNull(), state.realUser.id, peer.id);"

      assert body("closeChatWith") =~ "endedRowsOf(peer.id).forEach(forgetEndedRow);"

      assert body("closeChatWith") =~
               "HoodChatStore.forgetPeer(storageOrNull(), state.realUser.id, peer.id);"

      assert body("closeChatWith") =~
               "const made = a.keep ? endHere(peer, had, a.keep, keptMsgs, isOpen) : null;"

      assert body("endHere") =~
               "HoodChatStore.end(storageOrNull(), state.realUser.id, peer.id, msgs,"

      assert body("pruneKept") =~
               "HoodChatStore.prune(s, state.realUser.id, new Set(ids), Date.now(), sinceOf);"

      assert body("hydrate") =~
               "pruneKept(st);\n  // (…and the ended ones kept here, back: owner, 2026-12-16)\n  restoreEnded();"
    end

    test "unread past the pages: this phone's copy past its mark, and what still waits — each once" do
      r = body("restUnread")
      assert r =~ "!keptIds.has(id) && unread.add(id)"
      assert r =~ "Math.min(unread.size, CHAT_KEEP)"
      assert body("hydrate") =~ "setUnreadRest(restUnread(st.rest));"
      assert body("loadOlderChats") =~ "const rest = restUnread(body.rest);"
    end
  end
end
