defmodule HoodrideWeb.LightReloadSourceTest do
  @moduledoc """
  Light reload (owner, 2026-11-08) — the app half. A reload asks for the chat
  LIST (summaries); a chat's messages are loaded when it's opened
  (loadChat → GET /api/chat), held messages put together with them
  (HoodChatMerge, test_js/chatmerge.test.mjs). app.js is glue the Node tests
  can't load, so the rules a journey can't show are read from the file here;
  test_browser/lightreload.mjs and lightreload2.mjs run it for real.
  """
  use ExUnit.Case, async: true

  @app File.read!("priv/static/app.js")

  defp body(fun) do
    [b] = Regex.run(~r/(?:async )?function #{fun}\(.*?\n}\n/s, @app)
    b
  end

  test "every /api/state ask is for the chat list; only a reload names the chat on screen" do
    asks = Regex.scan(~r/apiFetch\("\/api\/state[^)]*\)/, @app) |> Enum.map(&hd/1)
    # (4: + the approval wait's check — admin batch 2)
    assert length(asks) == 4
    assert Enum.all?(asks, &String.contains?(&1, "/api/state?chats=list")), inspect(asks)
    # (two: a reload's chat on screen, and the page's first load naming the
    # chat that was on screen before the app's own reload — later list
    # #15, 2026-12-10: reopenChatAcross)
    assert length(Regex.scan(~r/open_peer=/, @app)) == 2

    assert @app =~
             ~s[const open = Number.isSafeInteger(openChatAcross.open) ? openChatAcross.open : null;]

    assert @app =~ "(open ? `&open_peer=${encodeURIComponent(open)}` : \"\")"

    # inside the reload's fetch (asked again on each try), and only for a chat
    # on screen — not the list, nor an ended chat's row (no chat the server
    # has: owner, 2026-12-17)
    assert body("softReload") =~
             ~s[const onScreen = !$("chat").classList.contains("hidden") && state.chatView === "msgs" && !isEndedRow(state.chatPeer) && state.chatPeer;]

    assert body("softReload") =~
             "(onScreen ? `&open_peer=${encodeURIComponent(onScreen.id)}` : \"\")"
  end

  test "a reload's chat: in full → loaded; a summary → not loaded, its summary kept" do
    # (each chat in its own function since the chat list came in pages —
    # owner, 2026-11-14: a page of older chats is applied the same way)
    assert body("hydrate") =~ "(st.conversations || []).forEach(applyConversation);"
    h = body("applyConversation")
    assert h =~ "if (Array.isArray(c.messages)) {"
    assert h =~ "chat.loaded = true;"
    assert h =~ "chat.loaded = false;"
    assert h =~ "chat.summary = { last: c.last || null, theirs: c.theirs || [] };"
    assert h =~ "settleLast(chat);"
  end

  test "a chat made on this phone is loaded; one already there keeps its state" do
    f = body("chatFor")
    assert f =~ ~r/if \(!chats\.has\(peer\)\) \{.*loaded: true, summary: null, since: null \}\);/s
    # (set only when it's made)
    assert length(Regex.scan(~r/loaded: true/, f)) == 1
  end

  test "opening a chat not loaded: Loading…, nothing read, no line — one load at a time" do
    o = body("openChat")
    [unloaded] = Regex.run(~r/if \(c\.loaded === false\) \{.*?\n    return;\n  \}/s, o)
    assert unloaded =~ "chatLineMsg = null;"
    assert unloaded =~ "c.failed = false;"
    assert unloaded =~ "if (!c.loading) loadChat(peer, c);"
    refute unloaded =~ "markSeen"
    refute unloaded =~ "unread = 0"
    refute unloaded =~ "openAtLine"
  end

  test "the load: marks on the chat, given up after 20 s with the answer's reading counted" do
    l = body("loadChat")
    assert @app =~ "const CHAT_LOAD_MS = 20000;"
    assert l =~ "c.loading = true;"
    assert l =~ "const timer = setTimeout(() => stop.abort(), CHAT_LOAD_MS);"
    assert l =~ "{ signal: stop.signal }"
    # the reading of the answer is inside, before the finally that stops the clock
    [try_part, after_finally] = String.split(l, "} finally {", parts: 2)
    assert try_part =~ "body = await res.json();"
    assert after_finally =~ "clearTimeout(timer);"
    assert after_finally =~ "c.loading = false;"
  end

  test "every outcome is for THIS chat object, or dropped (a reload or a closed chat since)" do
    l = body("loadChat")
    [_, after_finally] = String.split(l, "} finally {", parts: 2)
    [_, outcomes] = String.split(after_finally, "c.loading = false;\n  }", parts: 2)
    assert outcomes =~ ~r/\A\s*\/\/[^\n]*\n\s*if \(chats\.get\(peer\) !== c\) return;/
  end

  test "signed out or new Terms first; only Hood Ride's own 404 \"none\" closes the chat" do
    l = body("loadChat")
    assert l =~ "if (chats.get(peer) === c && refusedReload(await ownRefusal(res))) return;"
    {own, _} = :binary.match(l, "ownRefusal(res)")
    {ok, _} = :binary.match(l, "if (res.ok)")
    assert own < ok
    assert l =~ ~s[if (b && b.error === "none") outcome = "none";]
    # (found gone: the neutral line — why, we can't know)
    assert l =~ ~s[if (outcome === "none") return closeChatWith(peer, "neutral");]
    # anything else is a failure: Try again
    assert l =~ "c.failed = true;"
  end

  test "loaded: put together, then — only for the chat on screen — the line, drawn, placed, read as seen" do
    l = body("loadChat")
    # (then kept to the newest CHAT_KEEP, as everywhere — 2026-11-19)
    # (what waited, with what this phone kept of it — store and forward, 4b)
    assert l =~ "const waiting = body.messages.map(fromServer);"

    assert l =~
             "c.msgs = HoodChatMerge.keep(placeRestored(HoodChatMerge.merge(reply, c.msgs)), CHAT_KEEP);"

    assert l =~ "c.loaded = true;"
    assert l =~ "c.summary = null;"
    [on_screen] = Regex.run(~r/if \(chatOnScreen\(peer\)\) \{\n.*?\n  \} else if/s, l)

    # (read as SEEN once drawn and placed — owner, 2026-11-20)
    order = [
      "HoodChatScroll.firstUnread",
      "chatLineMsg =",
      "renderChat();",
      "openAtLine();",
      "readSeenSoon();"
    ]

    refute on_screen =~ "c.unread = 0;"

    positions = Enum.map(order, fn s -> elem(:binary.match(on_screen, s), 0) end)
    assert positions == Enum.sort(positions), inspect(Enum.zip(order, positions))
    # the line is never set for a chat that isn't on screen
    assert length(Regex.scan(~r/chatLineMsg =/, l)) == 1
  end

  test "Loading… where the messages go, the header kept; the note tests failed, never loading" do
    r = body("renderChat")
    {header, _} = :binary.match(r, ~s[$("chat-form").classList.remove("hidden");])
    {branch, _} = :binary.match(r, "if (chatFor(state.chatPeer).loaded === false) {")
    assert header < branch
    assert r =~ "box.appendChild(chatLoadingNote(chatFor(state.chatPeer)));"

    n = body("chatLoadingNote")
    assert n =~ "if (!c.failed) {"
    refute n =~ "c.loading"
    # Try again opens it again (one load at a time, the failure cleared)
    assert n =~ ~s[again.id = "chatRetry";]
    assert n =~ "openChat(state.chatPeer)"
  end

  test "Send does nothing while the chat isn't loaded — before anything is drawn or cleared" do
    [h] = Regex.run(~r/\$\("chat-form"\)\.addEventListener\("submit".*?\n}\);\n/s, @app)
    {guard, _} = :binary.match(h, "if (chats.get(peer)?.loaded === false) return;")
    {push, _} = :binary.match(h, "chatFor(peer).msgs.push(sentMsg);")
    {clear, _} = :binary.match(h, ~s[input.value = "";])
    assert guard < push and guard < clear
  end

  test "a message heard twice counts once — only messages with an id, before anything changes" do
    r = body("receiveMsg")
    {dedupe, _} = :binary.match(r, "if (id != null && (c.msgs.some((m) => m.id === id)")
    {last, _} = :binary.match(r, "c.lastAt = at;")
    {push, _} = :binary.match(r, "c.msgs.push(msg);")
    assert dedupe < last and dedupe < push
    assert r =~ "((c.summary && c.summary.theirs) || []).some((m) => m.id === id)"
    # a note in a chat not loaded remembers what it came after
    assert r =~ "if (c.loaded === false && id == null) msg.after = newestKnownId(c);"
    # not drawn or read while loading; no banner for the chat on screen
    assert r =~ "const viewingThis = onScreen && c.loaded !== false;"
    # (drawn, not read, in its chat covered — a place picked, the request
    # form — with its banner: rounds K3/L2/M2, 2026-12-05)
    assert r =~ "const seen = onScreen && !chatCovered();"
    assert r =~ "if (!seen && (!inRide || state.ride.peer === peer)) {"
  end

  test "unread counts the summary's messages too, each once" do
    t = body("theirMsgs")
    assert t =~ "const s = (c.summary && c.summary.theirs) || [];"
    assert t =~ "here.filter((m) => !ids.has(m.id))"
  end

  test "a reconnect: the list as before; a chat drawn before and back in full as before; else opened" do
    s = body("softReload")

    assert s =~
             "const wasLoaded = !!openChatPeerId && !!chats.get(state.chatPeer) && chats.get(state.chatPeer).loaded !== false;"

    assert s =~
             ~s[if (reopen && state.chatView !== "list" && !(wasLoaded && chatFor(reopen).loaded)) {\n    // on screen but not drawn before]

    [branch3] =
      Regex.run(
        ~r/!\(wasLoaded && chatFor\(reopen\)\.loaded\)\) \{.*?\n  \} else if \(reopen\) \{/s,
        s
      )

    assert branch3 =~ "openChat(reopen);"
    refute branch3 =~ "markSeen"
  end

  test "a chat's place in the list: its last message, else its summary's, else when it began" do
    s = body("settleLast")
    # (a reload's request note older than the summary's last: that one —
    # restoreRequestNote, 2026-11-24)
    assert s =~ "if (last && !(last.behind && s)) {"
    assert s =~ "} else if (s) {"
    assert s =~ "c.lastAt = c.emptyAt;"
    # a refused message's chat goes back by the same rule
    assert @app =~
             "      settleLast(c);\n      if (!$(\"chat\").classList.contains(\"hidden\") && state.chatView === \"list\") renderChat();"
  end

  test "closing a chat — the server's word, or a load that finds it gone — one function" do
    # (and who ended it, if someone did — End chat, 2026-11-12; or a
    # neutral close, no reason given — a block, 2026-11-15)
    assert @app =~ ~s[userChannel.on("chat_closed", ({ peer_id, ended_by, reason }) => {]
    assert @app =~ "    const peer = realPeersById.get(peer_id);\n"
    assert @app =~ ~s[        : reason === "ended"\n          ? "neutral"]

    assert body("closeChatWith") =~ "HoodBrowse.chatClosedActions({"
    assert body("closeChatWith") =~ "    endedBy,\n"
  end
end
