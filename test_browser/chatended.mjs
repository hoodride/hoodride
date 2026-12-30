// A chat ended, kept to report (owner, 2026-12-16/17 — "B"): ended by the
// other person (End chat, a block either way, someone away, an account gone
// or banned), it STAYS — a row of its own, read-only, its last line how it
// ended ("Dan ended the chat"), "You can report it until {date}", the box
// greyed ("Chat ended"), End chat becomes Remove (this phone only, tap
// twice). It survives a reload; it can be reported with its messages; a new
// chat with them is a row of its OWN beside it (never merged — never
// replaced); 14 days after its last message it goes by itself. Ended by
// your own End chat: gone at once — with every ended row of theirs.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";
import { goOnline, sees, openChatWith, typeText, send } from "./app.mjs";

// the live chat with them (keyed by the person)
const hasChatWith = (id) => `chats.has(realPeersById.get(${id}))`;
// their newest ended row's chat (its own key: endedRowsOf) — null: none
const endedWith = (id) => `(endedRowsOf(${id}).length ? chats.get(endedRowsOf(${id})[0]) : null)`;
const endedCount = (id) => `endedRowsOf(${id}).length`;
const noteText = `[...document.querySelectorAll(".chat-ended-note p")].map((p) => p.textContent)`;
const boxState = `(() => { const i = document.getElementById("chat-input"); const b = document.querySelector('#chat-form button[type="submit"]'); return { disabled: i.disabled, placeholder: i.placeholder, send: b.disabled }; })()`;
const storeKey = (me, peer) => JSON.stringify(`hoodride_chat_${me}_${peer}`);
// her phone's ended copies with them (hoodride_chat_{me}_{peer}_{key})
const endedKeys = (me, peer) => `Object.keys(localStorage).filter((k) => k.startsWith(${JSON.stringify(`hoodride_chat_${me}_${peer}_`)}))`;

async function endChat(p) {
  await p.click("chat-end");
  await p.click("chat-end");
}

await journey("chatended: a chat they ended stays, a row of its own, read-only to report — its line, the box greyed, Remove; survives a reload; reported with its messages; a new chat is its own row beside it; your End chat takes both; gone after 14 days", async (browser) => {
  await server("admin_reset");

  step("Dan drives; Rita messages him, he answers");
  const dan = await browser.person("BT-CeDan");
  const rita = await browser.person("BT-CeRita");
  const danId = await dan.id();
  const ritaId = await rita.id();
  await goOnline(dan);
  await sees(rita, danId, "(Dan's car)");
  await openChatWith(rita, danId);
  await typeText(rita, "hi Dan");
  await send(rita);
  await dan.waitFor(hasChatWith(ritaId), "Dan has the chat");
  await dan.eval(`openChat(realPeersById.get(${ritaId})), true`);
  await typeText(dan, "pay me double or walk");
  await send(dan);
  await rita.waitFor(`chatFor(realPeersById.get(${danId})).msgs.some((m) => m.text === "pay me double or walk" && m.tag)`, "Rita has his, with its mark");

  step("Dan ends the chat: Rita's stays, on screen — an ended row of its own, its line, until when, the box greyed, Remove");
  await endChat(dan);
  await dan.waitFor(`!${hasChatWith(ritaId)}`, "gone for Dan, who ended it");
  await rita.waitFor(endedWith(danId), "Rita's: ended, kept", 10000);
  check(!(await rita.eval(hasChatWith(danId))), "no live chat with him: the ended one is its own row");
  check((await rita.eval(`isEndedRow(state.chatPeer) && state.chatPeer.id`)) === danId && !(await rita.eval(`document.getElementById("chat").classList.contains("hidden")`)), "still on her screen — as its row");
  const texts = await rita.eval(`${endedWith(danId)}.msgs.map((m) => m.text)`);
  check(JSON.stringify(texts) === JSON.stringify(["hi Dan", "pay me double or walk"]), "every message still there", texts);
  const lines = await rita.eval(noteText);
  check(lines[0] === "BT-CeDan ended the chat" && /^You can report it until .+ — then it's deleted\.$/.test(lines[1]), "its last lines: how, and until when", lines);
  // (owner, 2026-12-17: from its LAST message)
  const until = await rita.eval(`tripDay(HoodChatList.localAt(lastTsOf(${endedWith(danId)}.msgs) + KEEP_S, chatSkew))`);
  check(lines[1].includes(until), "until 14 days after its last message", { lines, until });
  const bx = await rita.eval(boxState);
  check(bx.disabled && bx.placeholder === "Chat ended" && bx.send, "the box greyed: Chat ended, no Send", bx);
  check((await rita.eval(`document.getElementById("chat-end").textContent`)) === "Remove", "End chat is Remove");
  check(!(await rita.eval(`document.getElementById("chat-report").classList.contains("hidden")`)), "Report there");
  check(!(await rita.eval(`document.getElementById("chat-block").classList.contains("hidden")`)), "Block there");
  check(JSON.stringify(await rita.eval(endedKeys(ritaId, danId))).length > 2 && (await rita.eval(`localStorage.getItem(${storeKey(ritaId, danId)})`)) === null, "on her phone: an ended copy of its own, no live one");
  // (a send anyway — a script, an old tab's Enter: nothing goes)
  await rita.eval(`(document.getElementById("chat-input").disabled = false, document.getElementById("chat-input").value = "still there?", document.getElementById("chat-form").requestSubmit(), true)`);
  await rita.eval(`new Promise((ok) => setTimeout(() => ok(true), 500))`);
  check((await rita.eval(`${endedWith(danId)}.msgs.length`)) === 2 && !(await rita.eval(hasChatWith(danId))), "nothing sent, no chat made");
  await rita.eval(`(document.getElementById("chat-input").value = "", renderChat(), true)`);

  // (a reconnect's light reload with the ended row on screen: the same row,
  // still on screen — never a live chat made for him, never the list)
  step("a light reload (a reconnect) with it open: the same ended row, still on screen");
  const rowBefore = await rita.eval(`(window.__row = state.chatPeer, isEndedRow(state.chatPeer))`);
  await rita.eval(`(window.__reloaded = false, softReload().then(() => (window.__reloaded = true)), true)`);
  await rita.waitFor(`window.__reloaded && hydrated && !reloading`, "reloaded", 15000);
  check(rowBefore && (await rita.eval(`state.chatPeer === window.__row && chatOnScreen(window.__row) && chats.has(window.__row)`)), "the same row, on screen");
  check(!(await rita.eval(hasChatWith(danId))) && (await rita.eval(`document.getElementById("chat-input").disabled`)), "no live chat made; the box still greyed");

  step("the list: Dan's row, how it ended, greyed");
  await rita.click("chat-back");
  const row = await rita.eval(`(() => { const r = [...document.querySelectorAll(".chat-item")].find((i) => i.innerText.includes("BT-CeDan")); return r && { ended: r.classList.contains("chat-item-ended"), line: r.querySelector(".chat-item-info .muted").textContent }; })()`);
  check(row && row.ended && row.line === "BT-CeDan ended the chat", "the row: greyed, how it ended", row);

  step("a reload: still there, ended, its messages and its line");
  await rita.reload();
  await rita.waitFor(`liveNow() && ${endedWith(danId)}`, "back, still ended", 15000);
  check((await rita.eval(`${endedWith(danId)}.ended.why`)) === "peer", "how: kept");
  check(JSON.stringify(await rita.eval(`${endedWith(danId)}.msgs.map((m) => m.text)`)) === JSON.stringify(["hi Dan", "pay me double or walk"]), "its messages kept");
  check((await rita.eval(`${endedWith(danId)}.unread`)) === 0, "read before: still read");

  step("Rita reports Dan from the ended row: its messages go with it — the admin reads them");
  await rita.eval(`openChat(endedRowsOf(${danId})[0]), true`);
  await rita.click("chat-report");
  await rita.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report sheet");
  check((await rita.eval(`reportAsk.peer === realPeersById.get(${danId})`)), "the report: about Dan — the person, not the row");
  // (owner, 2026-12-18) his avatar beside "Report …" — the right person
  const reportPhoto = await rita.eval(`(() => { const i = document.getElementById("report-photo"); return i && { shown: !i.classList.contains("hidden") && i.getBoundingClientRect().width > 0, src: i.getAttribute("src"), want: realPeersById.get(${danId}).photo || HoodAvatar.url(realPeersById.get(${danId}).name) }; })()`);
  check(reportPhoto && reportPhoto.shown && reportPhoto.src === reportPhoto.want, "his avatar beside the title", reportPhoto);
  check(await rita.eval(`!document.getElementById("report-chat-note").classList.contains("hidden")`), "the note: the chat goes with it");
  await rita.eval(`(document.querySelector('input[name="report-reason"][value="harassment"]').checked = true, document.getElementById("report-also-block").checked = false, true)`);
  await rita.click("report-send");
  await rita.waitFor(`document.getElementById("toast").textContent === "Report sent."`, "Report sent.", 10000);
  const ann = await browser.person("BT-CeAnn");
  const code = await serverAsk("admin_link");
  await ann.goto(`${BASE}/admin/claim?code=${code}`);
  await ann.eval(`fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-CeAnn", admin: true})}).then((r) => r.json())`);
  await ann.goto(`${BASE}/admin/reports`);
  await ann.waitFor(`document.querySelector(".admin-report-chat")`, "the chat under the report");
  const fold = await ann.eval(`(() => { const d = document.querySelector(".admin-report-chat"); d.open = true; return [...d.querySelectorAll("li p")].map((p) => p.textContent); })()`);
  check(JSON.stringify(fold) === JSON.stringify(["hi Dan", "pay me double or walk"]), "the ended chat's messages, read by the admin", fold);
  check(!(await ann.eval(`!!document.querySelector(".admin-chat-break")`)), "one chat: no break");

  step("Remove: tap twice — gone from this phone, not back after a reload");
  await rita.waitFor(`document.getElementById("report-sheet").classList.contains("hidden")`, "the sheet closed");
  await rita.eval(`openChat(endedRowsOf(${danId})[0]), true`);
  await rita.click("chat-end");
  check((await rita.eval(`document.getElementById("chat-end").textContent`)) === "Tap again to remove", "one tap: asks again");
  check(await rita.eval(endedWith(danId)) != null, "one tap: nothing removed");
  await rita.click("chat-end");
  await rita.waitFor(`!${endedWith(danId)}`, "removed");
  check(JSON.stringify(await rita.eval(endedKeys(ritaId, danId))) === "[]", "its copy gone");
  await rita.reload();
  await rita.waitFor(`liveNow()`, "back", 15000);
  check(!(await rita.eval(`!!${endedWith(danId)} || ${hasChatWith(danId)}`)), "not back after a reload");

  step("Rita blocks Tom after he writes: kept — 'You blocked', no Block, Report there");
  const tom = await browser.person("BT-CeTom");
  const tomId = await tom.id();
  await goOnline(tom);
  await sees(rita, tomId, "(Tom's car)");
  await openChatWith(rita, tomId);
  await typeText(rita, "hey Tom");
  await send(rita);
  await tom.waitFor(hasChatWith(ritaId), "Tom has it");
  await rita.waitFor(`chats.get(state.chatPeer).msgs.some((m) => m.id != null)`, "sent");
  await rita.click("chat-block");
  await rita.waitFor(`!document.getElementById("block-sheet").classList.contains("hidden")`, "the block sheet");
  await rita.click("block-yes");
  await rita.waitFor(`${endedWith(tomId)} && ${endedWith(tomId)}.ended.why === "blocked"`, "kept, as blocked", 10000);
  check(JSON.stringify(await rita.eval(noteText)).includes("You blocked BT-CeTom"), "its line: You blocked", await rita.eval(noteText));
  check(await rita.eval(`document.getElementById("chat-block").classList.contains("hidden")`), "no Block again");
  check(!(await rita.eval(`document.getElementById("chat-report").classList.contains("hidden")`)), "Report there");

  step("Sam's chat with Rita ends while she's away (gone, not ended by her): kept as ended when she's back");
  const sam = await browser.person("BT-CeSam");
  const samId = await sam.id();
  await goOnline(sam);
  await sees(rita, samId, "(Sam's car)");
  await openChatWith(rita, samId);
  await typeText(rita, "hello Sam");
  await send(rita);
  await sam.waitFor(hasChatWith(ritaId), "Sam has it");
  await rita.waitFor(`(JSON.parse(localStorage.getItem(${storeKey(ritaId, samId)}) || '{"m":[]}').m.length === 1)`, "kept on her phone");
  // (his name with it: an ended chat shown after a reload by it — someone
  // off her map, else "…": round 11)
  check((await rita.eval(`JSON.parse(localStorage.getItem(${storeKey(ritaId, samId)})).n`)) === "BT-CeSam", "his name kept with it");
  await rita.goto(`${BASE}/privacy`);
  await sam.eval(`openChat(realPeersById.get(${ritaId})), true`);
  await sam.waitFor(`!document.getElementById("chat-end").classList.contains("hidden")`, "Sam's End chat");
  await endChat(sam);
  await sam.waitFor(`!${hasChatWith(ritaId)}`, "gone for Sam");
  await rita.goto(`${BASE}/`);
  await rita.waitFor(`liveNow() && ${endedWith(samId)}`, "back: Sam's kept, ended", 15000);
  check((await rita.eval(`${endedWith(samId)}.ended.why`)) === "neutral", "how, she can't know: the neutral line");

  // (owner, 2026-12-17 — B) never replaced, never merged: a new chat is a
  // row of its own — the harasser can't wipe what can be reported by
  // writing again
  step("Sam writes again: a new chat — a row of its OWN, the ended one untouched beside it");
  await rita.eval(`(closeChat(), true)`);
  await rita.click("btn-hand");
  await rita.waitFor("state.handRaised", "Rita's ✋ up");
  await sees(sam, ritaId, "(Rita's ✋)");
  await openChatWith(sam, ritaId, "hand");
  await typeText(sam, "need a ride?");
  await send(sam);
  await rita.waitFor(`${hasChatWith(samId)} && chatFor(realPeersById.get(${samId})).msgs.map((m) => m.text).join("|") === "need a ride?"`, "a live chat, only its new message", 10000);
  check(JSON.stringify(await rita.eval(`${endedWith(samId)}.msgs.map((m) => m.text)`)) === JSON.stringify(["hello Sam"]) && (await rita.eval(endedCount(samId))) === 1, "the ended chat: its own row, as it was");
  const live = await rita.eval(`JSON.parse(localStorage.getItem(${storeKey(ritaId, samId)}) || "null")`);
  check(live && live.m.length === 1 && (await rita.eval(`${endedKeys(ritaId, samId)}.length`)) === 1, "on her phone: the live copy, and the ended one apart", live);
  await rita.eval(`openChatList(), true`);
  const samRows = await rita.eval(`[...document.querySelectorAll(".chat-item")].filter((i) => i.innerText.includes("BT-CeSam")).map((i) => ({ ended: i.classList.contains("chat-item-ended"), line: i.querySelector(".chat-item-info .muted").textContent }))`);
  check(samRows.length === 2 && samRows.filter((r) => r.ended).length === 1 && samRows.some((r) => !r.ended && r.line === "need a ride?"), "the list: two Sam rows — the new chat and the ended one", samRows);
  await rita.eval(`openChat(realPeersById.get(${samId})), true`);
  const drawn = await rita.eval(`[...document.getElementById("chat-messages").children].map((e) => e.classList.contains("chat-ended-note") ? "—" + e.querySelector("p").textContent : e.innerText.split(String.fromCharCode(10))[0])`);
  check(drawn.length === 1 && drawn[0].includes("need a ride?"), "drawn: the new chat alone — nothing of the ended one in it", drawn);
  check(!(await rita.eval(`document.getElementById("chat-input").disabled`)) && (await rita.eval(`document.getElementById("chat-end").textContent`)) === "End chat", "the box live, End chat");

  step("a report from the new chat: both — the ended one marked — the admin sees where the new one began");
  await rita.click("chat-report");
  await rita.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report sheet");
  const both = await rita.eval(`reportAsk.chat.map((m) => m.text + (m.e ? "*" : ""))`);
  check(JSON.stringify(both) === JSON.stringify(["hello Sam*", "need a ride?"]), "her phone sends both chats, the ended one marked", both);
  await rita.eval(`(document.querySelector('input[name="report-reason"][value="harassment"]').checked = true, document.getElementById("report-also-block").checked = false, true)`);
  await rita.click("report-send");
  await rita.waitFor(`document.getElementById("toast").textContent === "Report sent."`, "Report sent.", 10000);
  await ann.goto(`${BASE}/admin/reports`);
  await ann.waitFor(`document.querySelector(".admin-chat-break")`, "the line where the new chat began");
  const fold2 = await ann.eval(`(() => { const d = [...document.querySelectorAll(".admin-report-chat")].find((x) => x.querySelector(".admin-chat-break")); d.open = true; return [...d.querySelectorAll("li")].map((li) => li.classList.contains("admin-chat-break") ? "—" + li.textContent : li.querySelector("p").textContent); })()`);
  check(JSON.stringify(fold2) === JSON.stringify(["hello Sam", "—A new chat started here", "need a ride?"]), "the admin: the ended chat, the line, the new one", fold2);

  step("Val ends their chat; Message on Val's card: a new chat of its own — nothing sent and closed: dropped, the ended row as it was; sent: a live row beside it");
  const val = await browser.person("BT-CeVal");
  const valId = await val.id();
  await goOnline(val);
  await rita.eval(`(closeChat(), true)`);
  await sees(rita, valId, "(Val's car)");
  await openChatWith(rita, valId);
  await typeText(rita, "hi Val");
  await send(rita);
  await val.waitFor(hasChatWith(ritaId), "Val has it");
  await rita.waitFor(`chats.get(state.chatPeer).msgs.some((m) => m.id != null)`, "sent");
  await val.eval(`openChat(realPeersById.get(${ritaId})), true`);
  await endChat(val);
  await rita.waitFor(endedWith(valId), "Rita's: ended, kept", 10000);
  await rita.eval(`(closeChat(), true)`);
  const msgOnCard = async () => {
    await rita.eval(`(openMarkerCard(realPeersById.get(${valId}), "driver"), true)`);
    await rita.waitFor(`!document.getElementById("peer-card").classList.contains("hidden") && !document.getElementById("btn-msg").disabled`, "Val's card");
    await rita.click("btn-msg");
    await rita.waitFor(`state.chatPeer && state.chatPeer.id === ${valId} && !document.getElementById("chat").classList.contains("hidden")`, "Val's chat open");
  };
  await msgOnCard();
  check(await rita.eval(`!isEndedRow(state.chatPeer) && !document.getElementById("chat-input").disabled && chats.get(state.chatPeer).msgs.length === 0`), "a new, empty chat — the box live");
  check((await rita.eval(`${endedWith(valId)}.msgs.length`)) === 1 && (await rita.eval(`${endedKeys(ritaId, valId)}.length`)) === 1, "the ended row as it was");
  await rita.eval(`(closeChat(), true)`);
  check(await rita.eval(`!${hasChatWith(valId)} && !!${endedWith(valId)}`), "closed with nothing sent: the empty chat dropped, the ended row kept");
  await msgOnCard();
  await typeText(rita, "sorry, still need a ride");
  await send(rita);
  await rita.waitFor(`chats.get(realPeersById.get(${valId})).msgs.some((m) => m.text === "sorry, still need a ride" && m.id != null)`, "sent");
  check(await rita.eval(`${hasChatWith(valId)} && ${endedCount(valId)} === 1 && ${endedWith(valId)}.msgs.map((m) => m.text).join("|") === "hi Val"`), "a live row and the ended row, each its own");
  await val.waitFor(`chatFor(realPeersById.get(${ritaId})).msgs.some((m) => m.text === "sorry, still need a ride")`, "Val has it");

  // (owner, 2026-12-17) her own End chat: everything with them — the ended
  // row too ("she wants it all gone")
  step("Rita ends the new chat herself: both Val rows gone — here and on her phone");
  // (and an ended copy of theirs not shown here — forgetPeer: every one)
  await rita.eval(`(localStorage.setItem(${JSON.stringify(`hoodride_chat_${ritaId}_${valId}_1`)}, JSON.stringify({ m: [[1, 1, 0, "old"]], a: 1, w: "peer" })), true)`);
  await rita.eval(`openChat(realPeersById.get(${valId})), true`);
  await endChat(rita);
  await rita.waitFor(`!${hasChatWith(valId)} && !${endedWith(valId)}`, "both gone", 10000);
  check((await rita.eval(`localStorage.getItem(${storeKey(ritaId, valId)})`)) === null && (await rita.eval(`${endedKeys(ritaId, valId)}.length`)) === 0, "nothing of Val's left on her phone");
  await rita.eval(`(closeChat(), true)`);

  // (owner, 2026-12-17) the 14 days count from the LAST message — on screen
  // too, no reload: the list opened drops what's past it
  step("an ended row whose last message is 14 days old: gone when the list opens — no reload needed; the live chat with them stays");
  await rita.eval(`(() => { const row = endedRowsOf(${samId})[0]; chats.get(row).msgs.forEach((m) => (m.ts -= ENDED_CHAT_KEEP_MS / 1000 + 60)); openChatList(); return true; })()`);
  check(await rita.eval(`!${endedWith(samId)}`), "Sam's ended row: gone");
  check((await rita.eval(`${endedKeys(ritaId, samId)}.length`)) === 0, "and from her phone");
  check(await rita.eval(`${hasChatWith(samId)} && chats.get(realPeersById.get(${samId})).msgs.some((m) => m.text === "need a ride?")`), "the live chat with Sam kept");
  await rita.eval(`(closeChat(), true)`);

  step("14 days after its last message: Tom's goes by itself at a reload");
  await rita.eval(`(() => {
    for (const k of ${endedKeys(ritaId, tomId)}) { const v = JSON.parse(localStorage.getItem(k)); v.m.forEach((r) => (r[1] -= ENDED_CHAT_KEEP_MS / 1000)); localStorage.setItem(k, JSON.stringify(v)); }
    return true;
  })()`);
  await rita.reload();
  await rita.waitFor(`liveNow()`, "back", 15000);
  check(!(await rita.eval(`!!${endedWith(tomId)}`)), "Tom's ended chat: gone");
  check((await rita.eval(`${endedKeys(ritaId, tomId)}.length`)) === 0, "its copy gone");
  await rita.waitFor(hasChatWith(samId), "Sam's live chat back");
});
