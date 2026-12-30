// A chat ended, kept to report — round 14's gaps (owner, 2026-12-17, "B";
// journeys chatended, chatended2 have the main paths):
//   - a person's ended chats: at most 60 of their messages on the phone —
//     the oldest messages go; the list and the phone agree (one person
//     can't fill the storage; a few "hi"-and-end chats push out nothing);
//   - the 14 days count from an ended chat's LAST message — not its first;
//   - an ended row dropped never takes the live chat's copy with it;
//   - a report — from any row or the live chat: every ended chat kept with
//     them, each numbered, and the live one;
//   - a chat of theirs ending (one not loaded here) never moves the ended
//     row of theirs you're reading;
//   - a report about someone who deleted their account, "Also block"
//     ticked: sent — never "Couldn't block";
//   - unblock: their "You blocked" rows say the neutral line;
//   - another person's chat ending never moves the ended row you're reading;
//   - your own End chat on another device, the person not in memory here:
//     their rows gone too;
//   - an ended row's greyed box: never a new chat's draft after the app's
//     own reload;
//   - the chat open on screen, found gone at a reconnect: it stays, greyed,
//     as its row — where you were reading.
import { journey, step, check, server } from "./cdp.mjs";
import { openChatWith, goOnline, sees, typeText, send, dropAndWait, restoreAndWait } from "./app.mjs";

const hasChatWith = (id) => `chats.has(realPeersById.get(${id}))`;
const rowsOf = (id) => `endedRowsOf(${id})`;
const endedKeys = (me, peer) => `Object.keys(localStorage).filter((k) => k.startsWith(${JSON.stringify(`hoodride_chat_${me}_${peer}_`)}))`;
const liveKey = (me, peer) => JSON.stringify(`hoodride_chat_${me}_${peer}`);

await journey("chatended3: 60 ended messages per person; 14 days from the last message; a row dropped keeps the live copy; reports from an older row; unblock; reading place kept; End chat elsewhere; no draft into a new chat; found gone on screen stays greyed", async (browser) => {
  const rita = await browser.person("BT-Ce3Rita");
  const ritaId = await rita.id();
  const pat = await browser.person("BT-Ce3Pat");
  const patId = await pat.id();

  // (each round: Pat writes, Rita has it, Pat ends it — a new chat each time)
  const chatThenEnd = async (prefix, n = 1) => {
    const before = await rita.eval(`${rowsOf(patId)}.length`);
    await server(`many_msgs ${patId} ${ritaId} ${n} ${prefix}`);
    await rita.waitFor(`${hasChatWith(patId)} && chatFor(realPeersById.get(${patId})).msgs.some((m) => m.text === "${prefix}${n}" && m.tag)`, `Rita has ${prefix}`, 10000);
    await rita.waitFor(`!!HoodChatStore.read(localStorage, state.realUser.id, ${patId}).msgs.length`, `(${prefix} kept)`);
    await server(`end_chat ${patId} ${ritaId}`);
    await rita.waitFor(`!${hasChatWith(patId)} && ${rowsOf(patId)}.length === ${before + 1} && ${rowsOf(patId)}.some((r) => chats.get(r).msgs.some((m) => m.text === "${prefix}${n}"))`, `${prefix}: an ended row`, 10000);
  };

  step("Pat writes and ends 4 times: every one kept — 5 messages, far under his 60");
  await rita.eval(`true`);
  for (const p of ["a", "b", "c"]) await chatThenEnd(p);
  await chatThenEnd("d", 2);
  const texts = await rita.eval(`${rowsOf(patId)}.map((r) => chats.get(r).msgs.map((m) => m.text).join("+"))`);
  check(JSON.stringify(texts) === JSON.stringify(["d1+d2", "c1", "b1", "a1"]), "all four rows", texts);
  check((await rita.eval(`${endedKeys(ritaId, patId)}.length`)) === 4, "4 on her phone");

  step("14 days from the LAST message: the first one that old, the last not — kept");
  await rita.eval(`(chats.get(${rowsOf(patId)}[0]).msgs[0].ts -= ENDED_CHAT_KEEP_MS / 1000, openChatList(), true)`);
  check((await rita.eval(`${rowsOf(patId)}.length`)) === 4, "kept: its last message is new");

  step("Pat writes again: a live chat; an ended row past its time dropped — the live chat's copy stays on her phone");
  await server(`many_msgs ${patId} ${ritaId} 1 live`);
  await rita.waitFor(`${hasChatWith(patId)} && chatFor(realPeersById.get(${patId})).msgs.some((m) => m.text === "live1")`, "the live chat", 10000);
  await rita.waitFor(`!!localStorage.getItem(${liveKey(ritaId, patId)})`, "(its copy kept)");
  await rita.eval(`(chats.get(${rowsOf(patId)}[2]).msgs.forEach((m) => (m.ts -= ENDED_CHAT_KEEP_MS / 1000 + 60)), openChatList(), true)`);
  // (a minute past, not the very moment: it was under a second past, and
  // failed once in a full run, 2026-12-30 — what the page had, if it does again)
  const left = await rita.eval(`${rowsOf(patId)}.map((r) => ({ text: chats.get(r).msgs.map((m) => m.text).join("+"), past_s: Math.round(serverNowS() - chats.get(r).msgs.at(-1).ts - ENDED_CHAT_KEEP_MS / 1000), skew: chatSkew }))`);
  check(left.length === 3 && !left.some((r) => r.text === "b1"), "the old row (b): gone", left);
  check(!!(await rita.eval(`localStorage.getItem(${liveKey(ritaId, patId)})`)), "the live chat's copy: still on her phone");

  // (owner, 2026-12-18) everything kept with him goes, wherever she taps
  // Report — each ended chat numbered, oldest first
  step("a report from an older row, or from the live chat: every ended chat of his, numbered, and the live one");
  const everything = JSON.stringify(["a1*1", "c1*2", "d1*3", "d2*3", "live1"]);
  await rita.eval(`(openChat(${rowsOf(patId)}[1]), true)`);
  await rita.click("chat-report");
  await rita.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report sheet");
  const fromOld = await rita.eval(`reportAsk.chat.map((m) => m.text + (m.e ? "*" + m.e : ""))`);
  check(JSON.stringify(fromOld) === everything, "from an older row: all of it", fromOld);
  await rita.click("report-cancel");
  await rita.eval(`(openChat(realPeersById.get(${patId})), true)`);
  await rita.click("chat-report");
  await rita.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report sheet again");
  const fromLive = await rita.eval(`reportAsk.chat.map((m) => m.text + (m.e ? "*" + m.e : ""))`);
  check(JSON.stringify(fromLive) === everything, "from the live chat: the same", fromLive);
  await rita.click("report-cancel");

  step("Rita blocks Pat, then unblocks: his rows 'You blocked', then the neutral line again");
  check((await rita.eval(`new Promise((ok) => { sendBlockAction({ peer: realPeersById.get(${patId}), mode: "block", opener: null, row: null }); setTimeout(() => ok(true), 10); })`)), "(block sent)");
  await rita.waitFor(`${rowsOf(patId)}.length >= 2 && ${rowsOf(patId)}.every((r) => chats.get(r).ended.why === "blocked")`, "every row: You blocked", 10000);
  check(await rita.eval(`(sendBlockAction({ peer: realPeersById.get(${patId}), mode: "unblock", opener: null, row: null }), true)`), "(unblock sent)");
  await rita.waitFor(`${rowsOf(patId)}.every((r) => chats.get(r).ended.why === "neutral")`, "every row: the neutral line", 10000);
  check(await rita.eval(`${endedKeys(ritaId, patId)}.every((k) => JSON.parse(localStorage.getItem(k)).w === "neutral")`), "kept so on her phone");

  step("Rita reads Pat's ended row, scrolled up; Quinn's chat ends: her place never moves");
  const quinn = await browser.person("BT-Ce3Quinn");
  const quinnId = await quinn.id();
  await server(`many_msgs ${patId} ${ritaId} 20 long`);
  await rita.waitFor(`chatFor(realPeersById.get(${patId})).msgs.some((m) => m.text === "long20")`, "Pat's long chat", 10000);
  await rita.waitFor(`HoodChatStore.read(localStorage, state.realUser.id, ${patId}).msgs.length === 20`, "(kept)");
  await server(`end_chat ${patId} ${ritaId}`);
  await rita.waitFor(`${rowsOf(patId)}.some((r) => chats.get(r).msgs.length === 20)`, "his long chat: an ended row", 10000);
  await server(`many_msgs ${quinnId} ${ritaId} 1 q`);
  await rita.waitFor(`${hasChatWith(quinnId)}`, "Quinn's chat", 10000);
  await rita.waitFor(`!!HoodChatStore.read(localStorage, state.realUser.id, ${quinnId}).msgs.length`, "(kept)");
  await rita.eval(`(openChat(${rowsOf(patId)}.find((r) => chats.get(r).msgs.length === 20)), true)`);
  await rita.eval(`(() => { const b = document.getElementById("chat-messages"); b.scrollTop = 40; b.dispatchEvent(new Event("scroll")); return true; })()`);
  await rita.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  const topBefore = await rita.eval(`document.getElementById("chat-messages").scrollTop`);
  check(topBefore > 0 && topBefore < 200 && !(await rita.eval(`chatStick.stuck`)), "scrolled up, reading", topBefore);
  await server(`end_chat ${quinnId} ${ritaId}`);
  await rita.waitFor(`${rowsOf(quinnId)}.length === 1`, "Quinn's: an ended row", 10000);
  await rita.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  const topAfter = await rita.eval(`document.getElementById("chat-messages").scrollTop`);
  check(Math.abs(topAfter - topBefore) <= 2, "her place: where it was", { topBefore, topAfter });
  // (…and a chat closed with nothing in it — dropped, not kept: the list
  // or their own row redrawn, never another's row being read)
  await rita.eval(`(chatFor(ensurePeer({ id: 990031, name: "BT-Ce3Empty" })), closeChatWith(realPeersById.get(990031), "neutral"), true)`);
  await rita.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  const topEmpty = await rita.eval(`document.getElementById("chat-messages").scrollTop`);
  check(!(await rita.eval(`chats.has(realPeersById.get(990031))`)) && Math.abs(topEmpty - topBefore) <= 2, "an empty chat closed: dropped — her place where it was", { topBefore, topEmpty });
  // (round 15) a chat of HIS ending — one not loaded here (a later page):
  // a new row of his; the one she reads stays where it was
  await server(`many_msgs ${patId} ${ritaId} 1 pg`);
  await rita.waitFor(`${hasChatWith(patId)} && !!HoodChatStore.read(localStorage, state.realUser.id, ${patId}).msgs.length`, "a chat with him again, kept", 10000);
  await rita.eval(`(chats.delete(realPeersById.get(${patId})), true)`);
  const rowsBefore = await rita.eval(`${rowsOf(patId)}.length`);
  await server(`end_chat ${patId} ${ritaId}`);
  await rita.waitFor(`${rowsOf(patId)}.length === ${rowsBefore + 1}`, "his new row", 10000);
  await rita.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  const topHis = await rita.eval(`document.getElementById("chat-messages").scrollTop`);
  check(Math.abs(topHis - topBefore) <= 2, "his chat ended: her place in his older row where it was", { topBefore, topHis });

  // (round 14) her own chat on screen, scrolled up, ended by him: it
  // stays, greyed, where she was reading — never sent to the newest
  step("Rita reads Pat's live chat scrolled up; he ends it: on screen as its row — her place kept");
  await server(`many_msgs ${patId} ${ritaId} 20 lv`);
  await rita.waitFor(`${hasChatWith(patId)} && chatFor(realPeersById.get(${patId})).msgs.some((m) => m.text === "lv20")`, "his live chat", 10000);
  await rita.eval(`(openChat(realPeersById.get(${patId})), true)`);
  await rita.waitFor(`chats.get(realPeersById.get(${patId})).loaded !== false && HoodChatStore.read(localStorage, state.realUser.id, ${patId}).msgs.length === 20`, "open, kept");
  await rita.eval(`(() => { const b = document.getElementById("chat-messages"); b.scrollTop = 40; b.dispatchEvent(new Event("scroll")); return true; })()`);
  await rita.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  const liveTop = await rita.eval(`document.getElementById("chat-messages").scrollTop`);
  check(liveTop > 0 && liveTop < 200 && !(await rita.eval(`chatStick.stuck`)), "scrolled up, reading", liveTop);
  await server(`end_chat ${patId} ${ritaId}`);
  await rita.waitFor(`isEndedRow(state.chatPeer) && state.chatPeer.id === ${patId}`, "on screen as its row", 10000);
  await rita.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  const endTop = await rita.eval(`document.getElementById("chat-messages").scrollTop`);
  check(Math.abs(endTop - liveTop) <= 2, "her place: where it was", { liveTop, endTop });

  step("Rita's greyed box with text in it; the app reloads itself: never a draft of a new chat with Pat");
  await rita.eval(`(document.getElementById("chat-input").value = "abc", window.__before = true, setTimeout(reloadKeepingTrip, 50), true)`);
  await rita.waitFor(`!window.__before && hydrated && liveNow() && !reloading`, "reloaded", 20000);
  check(!(await rita.eval(`[...chats.values()].some((c) => (c.draft || "").includes("abc")) || Object.values(draftsWaiting).some((d) => d.text.includes("abc"))`)), "no 'abc' draft anywhere");

  step("Rita away: Pat writes, she reads it on screen; it ends while she's away — back: on screen, greyed, as its row");
  await server(`many_msgs ${patId} ${ritaId} 3 open`);
  await rita.waitFor(`${hasChatWith(patId)} && chatFor(realPeersById.get(${patId})).msgs.some((m) => m.text === "open3")`, "his new chat", 10000);
  await rita.eval(`(openChat(realPeersById.get(${patId})), true)`);
  await rita.waitFor(`chats.get(realPeersById.get(${patId})).loaded !== false && !!HoodChatStore.read(localStorage, state.realUser.id, ${patId}).msgs.length`, "open, kept");
  await dropAndWait(rita);
  await server(`close_chat ${patId} ${ritaId}`);
  await restoreAndWait(rita);
  await rita.waitFor(`isEndedRow(state.chatPeer) && state.chatPeer.id === ${patId} && chatOnScreen(state.chatPeer)`, "still on screen — as its row", 10000);
  check(await rita.eval(`chats.get(state.chatPeer).msgs.some((m) => m.text === "open3") && document.getElementById("chat-input").disabled`), "its messages, the box greyed");
  await rita.eval(`(closeChat(), true)`);

  step("Rita ends Pat's chat on another device; this phone doesn't hold Pat any more: his rows gone too");
  await server(`many_msgs ${patId} ${ritaId} 1 last`);
  await rita.waitFor(`${hasChatWith(patId)} && chatFor(realPeersById.get(${patId})).msgs.some((m) => m.text === "last1")`, "a chat with him again", 10000);
  // (as a chat on a later page with him forgotten here: not in `chats`, not known)
  await rita.eval(`(chats.delete(realPeersById.get(${patId})), realPeersById.delete(${patId}), true)`);
  check((await rita.eval(`${rowsOf(patId)}.length`)) > 0, "(his ended rows here)");
  await rita.eval(`openChatList(), true`);
  await server(`end_chat ${ritaId} ${patId}`);
  await rita.waitFor(`${rowsOf(patId)}.length === 0`, "his rows: gone", 10000);
  check((await rita.eval(`${endedKeys(ritaId, patId)}.length`)) === 0 && (await rita.eval(`localStorage.getItem(${liveKey(ritaId, patId)})`)) === null, "nothing of his on her phone");

  // (round 14) a chat not loaded here (a light reload loads only the list)
  // holds what came live meanwhile — real messages, marked: kept with it
  // when it ends before its load answers
  step("a chat not loaded yet (a later page): Pat's live message held in it; he ends it before the load answers — the message kept");
  await server(`many_msgs ${patId} ${ritaId} 1 h`);
  await rita.waitFor(`${hasChatWith(patId)} && !!HoodChatStore.read(localStorage, state.realUser.id, ${patId}).msgs.length`, "a chat with him, kept", 10000);
  // (as a chat on a later page of the list: here, its messages not loaded)
  await rita.eval(`(() => { closeChat(); const c = chats.get(realPeersById.get(${patId})); c.loaded = false; c.msgs = []; c.summary = { last: null, theirs: [] }; return true; })()`);
  // (its load never answers: as a slow one)
  // (the browser's own fetch: the app's names are minified in journeys)
  await rita.eval(`(() => { const f = window.fetch.bind(window); window.fetch = (u, o) => (String(u).includes("/api/chat?") ? new Promise(() => {}) : f(u, o)); return true; })()`);
  await server(`many_msgs ${patId} ${ritaId} 1 held`);
  await rita.waitFor(`chats.get(realPeersById.get(${patId})).msgs.some((m) => m.text === "held1" && m.tag)`, "held, not loaded", 10000);
  await server(`end_chat ${patId} ${ritaId}`);
  await rita.waitFor(`${rowsOf(patId)}.length > 0 && !${hasChatWith(patId)}`, "ended: a row", 10000);
  const heldRow = await rita.eval(`chats.get(${rowsOf(patId)}[0]).msgs.map((m) => m.text)`);
  check(heldRow.includes("held1") && heldRow.includes("h1"), "the row: the message that came live too", heldRow);

  // (round 14) a chat that ended while she was away: its unread not known
  // there (-1) — counted by her read marks: his two she never saw
  step("Pat writes twice, unread; it ends while Rita's away — back: its row 2 unread, kept so");
  await server(`many_msgs ${patId} ${ritaId} 2 u`);
  await rita.waitFor(`${hasChatWith(patId)} && chatFor(realPeersById.get(${patId})).unread === 2`, "2 unread", 10000);
  await rita.waitFor(`HoodChatStore.read(localStorage, state.realUser.id, ${patId}).msgs.length === 2`, "(kept)");
  await dropAndWait(rita);
  await server(`close_chat ${patId} ${ritaId}`);
  await restoreAndWait(rita);
  const uRow = `${rowsOf(patId)}.find((r) => chats.get(r).msgs.some((m) => m.text === "u2"))`;
  await rita.waitFor(`!!${uRow}`, "an ended row", 10000);
  check((await rita.eval(`chats.get(${uRow}).unread`)) === 2, "2 unread — by her read marks", await rita.eval(`chats.get(${uRow}).unread`));
  check((await rita.eval(`HoodChatStore.readEnded(localStorage, state.realUser.id, ${patId}, ${uRow}.endedKey).unread`)) === 2, "kept so on her phone");

  // (round 15) a report about someone who deleted their account, "Also
  // block" ticked (as it is by default): sent — nothing to block, nothing
  // said ("Couldn't block — try again" could never work)
  const blockOld = async (id, lost) => {
    if (lost)
      await rita.eval(`(() => {
        const orig = userChannel.push.bind(userChannel);
        userChannel.push = (ev, payload, t) => {
          if (ev !== "block") return orig(ev, payload, t);
          userChannel.push = orig;
          // (sent — its answer lost: a timeout after 300 ms)
          orig(ev, payload, t);
          const gone = { receive: (st, cb) => (st === "timeout" && setTimeout(cb, 300), gone) };
          return gone;
        };
        return true;
      })()`);
    await rita.eval(`(openChat(${rowsOf(id)}[0]), true)`);
    await rita.waitFor(`!document.getElementById("chat-block").classList.contains("hidden")`, "Block on his old row");
    await rita.click("chat-block");
    await rita.waitFor(`!document.getElementById("block-sheet").classList.contains("hidden")`, "asked first");
    await rita.click("block-yes");
  };
  step("Zed writes Rita, then deletes his account; she reports him from his greyed chat, Also block ticked: 'Report sent.', 'Blocked.' — his row 'You blocked', never 'Couldn't block'");
  const zed = await browser.person("BT-Ce3Zed");
  const zedId = await zed.id();
  await server(`many_msgs ${zedId} ${ritaId} 1 zz`);
  await rita.waitFor(`${hasChatWith(zedId)} && !!HoodChatStore.read(localStorage, state.realUser.id, ${zedId}).msgs.length`, "Zed's chat, kept", 10000);
  check((await zed.eval(`apiFetch("/api/account/delete", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ confirm: "DELETE" }) }).then((r) => r.status)`)) === 200, "Zed's account deleted");
  await rita.waitFor(`${rowsOf(zedId)}.length === 1`, "his chat: an ended row", 10000);
  await rita.eval(`(window.__banners = [], new MutationObserver(() => window.__banners.push(document.getElementById("banner").textContent)).observe(document.getElementById("banner"), { childList: true, characterData: true, subtree: true }), openChat(${rowsOf(zedId)}[0]), true)`);
  await rita.click("chat-report");
  await rita.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report sheet");
  check(await rita.eval(`document.getElementById("report-also-block").checked`), "(Also block: ticked)");
  await rita.eval(`(document.querySelector('input[name="report-reason"][value="harassment"]').checked = true, true)`);
  await rita.click("report-send");
  await rita.waitFor(`document.getElementById("toast").textContent === "Report sent."`, "Report sent.", 10000);
  // (owner, 2026-12-19 — round 19) gone, not back: her block kept by his
  // code, for when he comes back — "Blocked." alone (he's in no list yet)
  await rita.waitFor(`window.__banners.some((b) => b.trim() === "Blocked.")`, "'Blocked.'", 10000);
  await rita.waitFor(`${rowsOf(zedId)}.every((r) => chats.get(r).ended.why === "blocked")`, "his row: 'You blocked'", 5000);
  check(!(await rita.eval(`window.__banners.some((b) => b.includes("Couldn't") || b.includes("deleted"))`)), "never 'Couldn't block', never 'deleted'", await rita.eval(`window.__banners`));
  await rita.eval(`(closeChat(), true)`);

  // (round 19) the same from Block on an old row, its answer lost: settled
  // by asking — "Blocked."
  step("Yan deletes; Block on his old row, the answer lost: settled — 'Blocked.', never 'Couldn't'");
  const yan = await browser.person("BT-Ce3Yan");
  const yanId = await yan.id();
  await server(`many_msgs ${yanId} ${ritaId} 1 ya`);
  await rita.waitFor(`${hasChatWith(yanId)}`, "Yan's chat", 10000);
  check((await yan.eval(`apiFetch("/api/account/delete", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ confirm: "DELETE" }) }).then((r) => r.status)`)) === 200, "Yan's account deleted");
  await rita.waitFor(`${rowsOf(yanId)}.length === 1`, "his chat: an ended row", 10000);
  await rita.eval(`(document.getElementById("banner").textContent = "", window.__banners = [], true)`);
  await blockOld(yanId, true);
  await rita.waitFor(`window.__banners.some((b) => b.trim() === "Blocked.")`, "'Blocked.' (settled)", 20000);
  await rita.waitFor(`${rowsOf(yanId)}.every((r) => chats.get(r).ended.why === "blocked")`, "his row: 'You blocked' (settled)", 5000);
  check(await rita.eval(`document.getElementById("block-sheet").classList.contains("hidden")`), "the Block sheet closed");
  check(!(await rita.eval(`window.__banners.some((b) => b.includes("Couldn't"))`)), "never 'Couldn't …'", await rita.eval(`window.__banners`));
  await rita.eval(`(closeChat(), true)`);

  // (round 20) a slow save: the Block's answer lost and its save landing
  // only after the first look — "gone" then, but keepable: asked on, never
  // "That account was deleted" for a block that went through
  step("Val deletes; Block on his old row, its save slow (lands after the first look): settled — 'Blocked.', never 'deleted'");
  const val = await browser.person("BT-Ce3Val");
  const valId = await val.id();
  await server(`many_msgs ${valId} ${ritaId} 1 va`);
  await rita.waitFor(`${hasChatWith(valId)}`, "Val's chat", 10000);
  check((await val.eval(`apiFetch("/api/account/delete", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ confirm: "DELETE" }) }).then((r) => r.status)`)) === 200, "Val's account deleted");
  await rita.waitFor(`${rowsOf(valId)}.length === 1`, "his chat: an ended row", 10000);
  await rita.eval(`(() => {
    document.getElementById("banner").textContent = "";
    window.__banners = [];
    const orig = userChannel.push.bind(userChannel);
    userChannel.push = (ev, payload, t) => {
      if (ev !== "block") return orig(ev, payload, t);
      userChannel.push = orig;
      // (not sent here: the server's save comes later, below)
      const gone = { receive: (st, cb) => (st === "timeout" && setTimeout(cb, 300), gone) };
      return gone;
    };
    return true;
  })()`);
  await rita.eval(`(openChat(${rowsOf(valId)}[0]), true)`);
  await rita.waitFor(`!document.getElementById("chat-block").classList.contains("hidden")`, "Block on his old row");
  await rita.click("chat-block");
  await rita.waitFor(`!document.getElementById("block-sheet").classList.contains("hidden")`, "asked first");
  await rita.click("block-yes");
  await rita.eval(`new Promise((ok) => setTimeout(() => ok(true), 1500))`);
  await server(`keep_block ${ritaId} ${valId}`);
  await rita.waitFor(`window.__banners.some((b) => b.trim() === "Blocked.")`, "'Blocked.' (settled after the slow save)", 30000);
  await rita.waitFor(`${rowsOf(valId)}.every((r) => chats.get(r).ended.why === "blocked")`, "his row: 'You blocked'", 5000);
  check(!(await rita.eval(`window.__banners.some((b) => b.includes("deleted") || b.includes("Couldn't"))`)), "never 'deleted', never 'Couldn't'", await rita.eval(`window.__banners`));
  await rita.eval(`(closeChat(), true)`);

  // (round 17) gone past his window (nothing kept of him to block by): the
  // fact said — the answer lost, settled the same
  step("Wes deleted, his window over; Block on his old row, the answer lost: settled — 'That account was deleted', never 'Couldn't'");
  const wes = await browser.person("BT-Ce3Wes");
  const wesId = await wes.id();
  await server(`many_msgs ${wesId} ${ritaId} 1 we`);
  await rita.waitFor(`${hasChatWith(wesId)}`, "Wes's chat", 10000);
  check((await wes.eval(`apiFetch("/api/account/delete", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ confirm: "DELETE" }) }).then((r) => r.status)`)) === 200, "Wes's account deleted");
  await rita.waitFor(`${rowsOf(wesId)}.length === 1`, "his chat: an ended row", 10000);
  await server(`forget_deleted ${wesId}`);
  await rita.eval(`(document.getElementById("banner").textContent = "", window.__banners = [], true)`);
  await blockOld(wesId, true);
  await rita.waitFor(`window.__banners.some((b) => b.includes("That account was deleted"))`, "'That account was deleted' (settled)", 20000);
  check(await rita.eval(`document.getElementById("block-sheet").classList.contains("hidden")`), "the Block sheet closed");
  check(!(await rita.eval(`window.__banners.some((b) => b.includes("Couldn't"))`)), "never 'Couldn't …'", await rita.eval(`window.__banners`));
  await rita.eval(`(closeChat(), true)`);

  // (owner, 2026-12-19 — round 19) Zed back within 14 days: a new account,
  // the same sign-in — blocked by her from the start (her block followed
  // him); in her Blocked people, his old row still "You blocked"
  step("Zed signs up again: blocked by Rita from the start — in her Blocked people; his old row 'You blocked'");
  const zed2 = await browser.person("BT-Ce3Zed");
  const zed2Id = await zed2.id();
  check(zed2Id !== zedId, "a new account", { zedId, zed2Id });
  const listed = await rita.eval(`apiFetch("/api/blocks").then((r) => r.json()).then((j) => j.blocked.map((b) => b.id))`);
  check(listed.includes(zed2Id), "in her Blocked people", listed);
  check(await rita.eval(`${rowsOf(zedId)}.every((r) => chats.get(r).ended.why === "blocked")`), "his old row: 'You blocked'");

  // (round 17) unblocked from Blocked people (his new account): his old row
  // says "You blocked" no more — stored so
  step("she unblocks him (his new account): neither row says 'You blocked'");
  await rita.eval(`(closeChat(), sendBlockAction({ peer: realPeersById.get(${zed2Id}) || { id: ${zed2Id}, name: "BT-Ce3Zed" }, mode: "unblock", opener: null, row: null }), true)`);
  const noneBlocked = `${rowsOf(zedId)}.every((r) => chats.get(r).ended.why !== "blocked") && ${rowsOf(zed2Id)}.every((r) => chats.get(r).ended.why !== "blocked")`;
  await rita.waitFor(noneBlocked, "neither: 'You blocked'", 10000);
  check(await rita.eval(`HoodChatStore.kept(localStorage, state.realUser.id, 0, 1e15).filter((e) => e.msgs.some((m) => /^z[zb]/.test(m.text || ""))).every((e) => e.why !== "blocked")`), "stored so");

  // (owner, 2026-12-18 — round 17) Block from his OLD row blocks the account
  // he uses now — his new chat kept as "You blocked", as a block from it would
  step("Zed writes Rita; she blocks him from his OLD row: his new chat and his old row both 'You blocked'");
  await server(`many_msgs ${zed2Id} ${ritaId} 1 zb`);
  await rita.waitFor(`${hasChatWith(zed2Id)}`, "his new chat", 10000);
  await blockOld(zedId, false);
  const bothBlocked = `!${hasChatWith(zed2Id)} && ${rowsOf(zed2Id)}.length > 0 && ${rowsOf(zed2Id)}.every((r) => chats.get(r).ended.why === "blocked") && ${rowsOf(zedId)}.every((r) => chats.get(r).ended.why === "blocked")`;
  await rita.waitFor(bothBlocked, "both: 'You blocked'", 10000);

  // (round 20) unblocked by his OLD id — a Blocked list drawn before he came
  // back: the account he uses now named in the answer, its rows cleared too
  step("she unblocks him by his old id, after a reload: the answer names his new account — neither row 'You blocked'");
  // (a reload: this page's memory of which account the block reached gone —
  // only the answer names it)
  await rita.eval(`(window.__marker = 1, location.reload(), true)`);
  await rita.waitFor(`window.__marker === undefined && typeof hydrated !== "undefined" && hydrated && ${rowsOf(zed2Id)}.length > 0`, "Rita's page again, his rows", 30000);
  await rita.eval(`(window.__banners = [], new MutationObserver(() => window.__banners.push(document.getElementById("banner").textContent)).observe(document.getElementById("banner"), { childList: true, characterData: true, subtree: true }), true)`);
  await rita.eval(`(closeChat(), sendBlockAction({ peer: { id: ${zedId}, name: "BT-Ce3Zed" }, mode: "unblock", opener: null, row: null }), true)`);
  await rita.waitFor(noneBlocked, "neither: 'You blocked' (by his old id)", 10000);
  check(await rita.eval(`HoodChatStore.kept(localStorage, state.realUser.id, 0, 1e15).filter((e) => e.msgs.some((m) => /^z[zb]/.test(m.text || ""))).every((e) => e.why !== "blocked")`), "stored so (by his old id)");

  // (round 20) the same, its answer lost: this phone knows which account
  // its block from his old row reached — that one's rows cleared too
  step("blocked from his old row again; unblocked by his old id, the answer lost: settled — neither row 'You blocked'");
  await blockOld(zedId, false);
  await rita.waitFor(bothBlocked, "both: 'You blocked' (again)", 10000);
  await rita.eval(`(() => {
    closeChat();
    const orig = userChannel.push.bind(userChannel);
    userChannel.push = (ev, payload, t) => {
      if (ev !== "unblock") return orig(ev, payload, t);
      userChannel.push = orig;
      orig(ev, payload, t);
      const gone = { receive: (st, cb) => (st === "timeout" && setTimeout(cb, 300), gone) };
      return gone;
    };
    sendBlockAction({ peer: { id: ${zedId}, name: "BT-Ce3Zed" }, mode: "unblock", opener: null, row: null });
    return true;
  })()`);
  await rita.waitFor(noneBlocked, "neither: 'You blocked' (by his old id, settled)", 30000);

  // (round 17) the same, its answer lost: settled by the person — the
  // account he uses now — never "Couldn't block"
  step("she blocks him from his old row again, the answer lost: settled — both 'You blocked', never 'Couldn't block'");
  await rita.eval(`(window.__banners = [], true)`);
  await blockOld(zedId, true);
  await rita.waitFor(bothBlocked, "both: 'You blocked' (settled)", 30000);
  check(!(await rita.eval(`window.__banners.some((b) => b.includes("Couldn't"))`)), "never 'Couldn't …'", await rita.eval(`window.__banners`));
  await rita.eval(`(closeChat(), true)`);

  // (round 19) unblocked from Blocked people, its answer lost: settled — the
  // server names no old account to someone who no longer blocks him; the
  // list row's own `was` clears his old row
  step("she unblocks him from Blocked people, the answer lost: settled — his old row 'You blocked' no more");
  await rita.eval(`(() => {
    const orig = userChannel.push.bind(userChannel);
    userChannel.push = (ev, payload, t) => {
      if (ev !== "unblock") return orig(ev, payload, t);
      userChannel.push = orig;
      orig(ev, payload, t);
      const gone = { receive: (st, cb) => (st === "timeout" && setTimeout(cb, 300), gone) };
      return gone;
    };
    const row = document.createElement("div");
    row.was = [${zedId}];
    sendBlockAction({ peer: { id: ${zed2Id}, name: "BT-Ce3Zed" }, mode: "unblock", opener: null, row });
    return true;
  })()`);
  await rita.waitFor(noneBlocked, "neither: 'You blocked' (settled)", 30000);
  check(await rita.eval(`HoodChatStore.kept(localStorage, state.realUser.id, 0, 1e15).filter((e) => e.msgs.some((m) => /^z[zb]/.test(m.text || ""))).every((e) => e.why !== "blocked")`), "stored so (settled)");

  // (owner, 2026-12-18) at most 60 of his ended messages: the oldest go —
  // a row only when it's empty; the list shows what the phone keeps
  step("Pat writes 20 and ends, three times: at most 60 of his ended messages — the oldest gone; the list and the phone agree");
  for (const round of ["x", "y", "w"]) {
    await server(`many_msgs ${patId} ${ritaId} 20 ${round}`);
    await rita.waitFor(`${hasChatWith(patId)} && HoodChatStore.read(localStorage, state.realUser.id, ${patId}).msgs.some((m) => m.text === "${round}20")`, `${round}: kept`, 10000);
    await server(`end_chat ${patId} ${ritaId}`);
    await rita.waitFor(`!${hasChatWith(patId)} && ${rowsOf(patId)}.some((r) => chats.get(r).msgs.some((m) => m.text === "${round}20"))`, `${round}: an ended row`, 10000);
  }
  const shownN = await rita.eval(`${rowsOf(patId)}.reduce((n, r) => n + chats.get(r).msgs.length, 0)`);
  const keptN = await rita.eval(`HoodChatStore.kept(localStorage, state.realUser.id, 0, 1e12).filter((e) => e.peer === ${patId}).reduce((n, e) => n + e.msgs.length, 0)`);
  check(shownN === 60 && keptN === 60, "60 in all — the list as the phone", { shownN, keptN });
  check(await rita.eval(`${rowsOf(patId)}.slice(0, 3).every((r) => chats.get(r).msgs.length === 20)`), "the three newest whole; the oldest gone first");

  // (round 16) the budget takes messages from the row she's reading,
  // scrolled up: it's drawn again where she was — never sent to its newest
  step("Rita reads his oldest row scrolled up; his next chat ends and the budget trims that row: her place kept");
  // (round 17: all his unread — the "New messages" line above its oldest,
  // the message the budget takes)
  await rita.eval(`(chats.get(${rowsOf(patId)}[2]).unread = chats.get(${rowsOf(patId)}[2]).msgs.length, openChat(${rowsOf(patId)}[2]), true)`);
  check(await rita.eval(`chatLineMsg === chats.get(state.chatPeer).msgs[0]`), "the line above his oldest");
  await rita.eval(`(() => { const b = document.getElementById("chat-messages"); b.scrollTop = 40; b.dispatchEvent(new Event("scroll")); return true; })()`);
  await rita.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  const trimTop = await rita.eval(`document.getElementById("chat-messages").scrollTop`);
  check(trimTop > 0 && trimTop < 200 && !(await rita.eval(`chatStick.stuck`)), "scrolled up, reading", trimTop);
  await server(`many_msgs ${patId} ${ritaId} 1 one`);
  await rita.waitFor(`${hasChatWith(patId)} && HoodChatStore.read(localStorage, state.realUser.id, ${patId}).msgs.length === 1`, "his next chat, kept", 10000);
  await server(`end_chat ${patId} ${ritaId}`);
  await rita.waitFor(`chats.get(state.chatPeer).msgs.length === 19`, "the row she reads: trimmed by one", 10000);
  await rita.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  const trimAfter = await rita.eval(`document.getElementById("chat-messages").scrollTop`);
  check(Math.abs(trimAfter - trimTop) <= 60 && !(await rita.eval(`chatStick.stuck`)), "her place kept — not the newest", { trimTop, trimAfter });
  // (round 17) its message trimmed away: the line above the first of his left
  check(await rita.eval(`chatLineMsg === chats.get(state.chatPeer).msgs[0] && !!document.querySelector("#chat-messages .chat-line")`), "the line: above the first of his left");
  await rita.eval(`(closeChat(), true)`);

  // (round 16) storage that takes nothing more (full, or blocked): a row kept
  // only on this page stays — and the budget holds here too
  step("Rita's storage full: Pat's ended chats kept on this page — the budget held here, none of them lost");
  await rita.eval(`(window.__setItem = Storage.prototype.setItem, Storage.prototype.setItem = function () { throw new DOMException("full", "QuotaExceededError"); }, true)`);
  for (const round of ["p", "q"]) {
    const n = round === "p" ? 20 : 1;
    await server(`many_msgs ${patId} ${ritaId} ${n} ${round}`);
    await rita.waitFor(`${hasChatWith(patId)} && chatFor(realPeersById.get(${patId})).msgs.some((m) => m.text === "${round}${n}")`, `${round}: his chat`, 10000);
    await server(`end_chat ${patId} ${ritaId}`);
    await rita.waitFor(`${rowsOf(patId)}.some((r) => chats.get(r).msgs.some((m) => m.text === "${round}${n}"))`, `${round}: an ended row (this page)`, 10000);
  }
  const memTotal = await rita.eval(`${rowsOf(patId)}.reduce((n, r) => n + chats.get(r).msgs.length, 0)`);
  check(memTotal <= 60, "at most 60 here too", memTotal);
  check(await rita.eval(`${rowsOf(patId)}.some((r) => chats.get(r).msgs.some((m) => m.text === "p20"))`), "the chat kept only on this page: still there");
  // (round 17) a reconnect (the app's own reload of its state): a row kept
  // only on this page is still there
  await rita.eval(`softReload().then(() => true)`);
  await rita.waitFor(`${hasChatWith(patId)} || ${rowsOf(patId)}.length > 0`, "the list again", 10000);
  check(await rita.eval(`${rowsOf(patId)}.some((r) => chats.get(r).msgs.some((m) => m.text === "p20"))`), "after a reconnect: the row only on this page still there");
  await rita.eval(`(Storage.prototype.setItem = window.__setItem, true)`);

  // (round 17) storage takes copies again: his next chat ends and is kept —
  // the row kept only on this page stays (never read back as gone)
  step("storage free again: Pat's next chat ends, kept — the row only on this page stays");
  await server(`many_msgs ${patId} ${ritaId} 1 r`);
  await rita.waitFor(`${hasChatWith(patId)} && chatFor(realPeersById.get(${patId})).msgs.some((m) => m.text === "r1")`, "r: his chat", 10000);
  await server(`end_chat ${patId} ${ritaId}`);
  await rita.waitFor(`${rowsOf(patId)}.some((r) => chats.get(r).msgs.some((m) => m.text === "r1"))`, "r: an ended row (kept)", 10000);
  check(await rita.eval(`${rowsOf(patId)}.some((r) => chats.get(r).msgs.some((m) => m.text === "p20"))`), "the row only on this page: still there", await rita.eval(`${rowsOf(patId)}.map((r) => chats.get(r).msgs.length)`));
  const memTotal2 = await rita.eval(`${rowsOf(patId)}.reduce((n, r) => n + chats.get(r).msgs.length, 0)`);
  check(memTotal2 <= 60, "at most 60 still", memTotal2);
  // (round 19) a reconnect reads his kept rows back whole: the budget here
  // again, the row only on this page counted with them — and his other
  // kept chats each their own row, never taken into the page's one
  const keptPat = `HoodChatStore.kept(localStorage, state.realUser.id, 0, 1e15).filter((e) => e.peer === ${patId}).length`;
  const keptBefore = await rita.eval(keptPat);
  const patRows = await rita.eval(`${rowsOf(patId)}.length`);
  await rita.eval(`softReload().then(() => true)`);
  await rita.waitFor(`${rowsOf(patId)}.some((r) => chats.get(r).msgs.some((m) => m.text === "p20"))`, "after a reconnect: his rows", 10000);
  const memTotal3 = await rita.eval(`${rowsOf(patId)}.reduce((n, r) => n + chats.get(r).msgs.length, 0)`);
  check((await rita.eval(keptPat)) === keptBefore && (await rita.eval(`${rowsOf(patId)}.length`)) === patRows, "his other kept chats: each still its own", { keptBefore, patRows, kept: await rita.eval(keptPat), rows: await rita.eval(`${rowsOf(patId)}.length`) });
  check(memTotal3 <= 60, "after a reconnect: at most 60", { memTotal3, rows: await rita.eval(`${rowsOf(patId)}.map((r) => [chats.get(r).msgs.length, !!chats.get(r).onlyHere])`) });

  // (round 18) her phone kept an older live copy (storage full since): the
  // chat ends only on this page; storage free again, a reconnect turns that
  // older copy into an ended one — never a second row, never a message twice
  step("Uma's chat: storage full after her first message; it ends; storage free, a reconnect: one row, each message once");
  const uma = await browser.person("BT-Ce3Uma");
  const umaId = await uma.id();
  await server(`many_msgs ${umaId} ${ritaId} 1 ua`);
  await rita.waitFor(`${hasChatWith(umaId)} && HoodChatStore.read(localStorage, state.realUser.id, ${umaId}).msgs.length === 1`, "her chat, kept with 1", 10000);
  // (full: nothing new fits — the copy it just removed fits back, as on a phone)
  await rita.eval(`(() => {
    const k = HoodChatStore.key(state.realUser.id, ${umaId});
    const was = localStorage.getItem(k);
    window.__setItem2 = Storage.prototype.setItem;
    Storage.prototype.setItem = function (key, v) {
      if (key === k && v === was) return window.__setItem2.call(this, key, v);
      throw new DOMException("full", "QuotaExceededError");
    };
    return true;
  })()`);
  await server(`many_msgs ${umaId} ${ritaId} 2 ub`);
  await rita.waitFor(`chatFor(realPeersById.get(${umaId})).msgs.some((m) => m.text === "ub2")`, "her next two (not kept)", 10000);
  await server(`end_chat ${umaId} ${ritaId}`);
  await rita.waitFor(`${rowsOf(umaId)}.length === 1 && chats.get(${rowsOf(umaId)}[0]).onlyHere === true`, "an ended row only on this page", 10000);
  await rita.eval(`(Storage.prototype.setItem = window.__setItem2, true)`);
  await rita.eval(`softReload().then(() => true)`);
  // (round 19: waited for — the older copy made ended and merged, gone from
  // the phone; a fixed second passed without the merge ever running)
  await rita.waitFor(`HoodChatStore.read(localStorage, state.realUser.id, ${umaId}).msgs.length === 0 && HoodChatStore.kept(localStorage, state.realUser.id, 0, 1e15).every((e) => e.peer !== ${umaId} || e.msgs.length === 3)`, "her older copy: merged, never kept on its own", 10000);
  const umaRows = await rita.eval(`${rowsOf(umaId)}.map((r) => chats.get(r).msgs.map((m) => m.text))`);
  check(umaRows.length === 1 && umaRows[0].length === 3 && new Set(umaRows[0]).size === 3, "one row, each message once", umaRows);

  check([rita, pat, quinn, zed, zed2, yan, val, wes, uma].every((p) => p.errors.length === 0), "no page errors", [...rita.errors, ...pat.errors, ...quinn.errors, ...zed.errors, ...zed2.errors, ...yan.errors, ...val.errors, ...wes.errors, ...uma.errors]);
});
