// A chat ended, kept to report — the rest of it (owner, 2026-12-16/17, "B":
// an ended chat is a row of its own; journey chatended has the main path).
// Here:
//   - its unread kept: unread before a reload, still after; read, then
//     read after a reload too — and never this phone's read mark for the
//     live chat with them;
//   - her own block on a chat that had already ended: "You blocked", no
//     Block again;
//   - Remove while offline: this phone only — gone, nothing asked of the
//     server;
//   - an ended row is read-only: no ride from it; a request from their
//     card makes a new chat — its own row, the ended one untouched;
//   - a chat that ended and began again while she was away: two rows,
//     never one wiping the other; a report from either row sends both;
//   - the driver's side: an ended row kept through a new chat that ends
//     with nothing in it;
//   - an ended chat's unread: its own row's — the new chat's apart.
import { journey, step, check, server, serverAsk, BASE, HOME } from "./cdp.mjs";
import { goOnline, sees, openChatWith, typeText, send, dropAndWait, restoreAndWait } from "./app.mjs";

const hasChatWith = (id) => `chats.has(realPeersById.get(${id}))`;
// their newest ended row's chat — null: none
const endedWith = (id) => `(endedRowsOf(${id}).length ? chats.get(endedRowsOf(${id})[0]) : null)`;
const endedRow = (id) => `endedRowsOf(${id})[0]`;
const shown = (id) => `!document.getElementById(${JSON.stringify(id)}).classList.contains("hidden")`;
const endedKeys = (me, peer) => `Object.keys(localStorage).filter((k) => k.startsWith(${JSON.stringify(`hoodride_chat_${me}_${peer}_`)}))`;

async function endChat(p) {
  await p.click("chat-end");
  await p.click("chat-end");
}

await journey("chatended2: an ended row's unread kept and read; her block on it; Remove offline; no ride from it — a request makes a row of its own; ended while away and begun again: two rows, both reported", async (browser) => {
  step("Kim drives; Rita writes; Kim answers while Rita's chat is closed, then ends it: kept, 1 unread");
  const rita = await browser.person("BT-Ce2Rita");
  const ritaId = await rita.id();
  const kim = await browser.person("BT-Ce2Kim", { latitude: HOME.latitude + 0.003, longitude: HOME.longitude });
  const kimId = await kim.id();
  await goOnline(kim);
  await sees(rita, kimId, "(Kim's car)");
  await openChatWith(rita, kimId);
  await typeText(rita, "hi Kim");
  await send(rita);
  await kim.waitFor(hasChatWith(ritaId), "Kim has it");
  await rita.eval(`(closeChat(), true)`);
  await kim.eval(`openChat(realPeersById.get(${ritaId})), true`);
  await typeText(kim, "not tonight, creep");
  await send(kim);
  await rita.waitFor(`chatFor(realPeersById.get(${kimId})).msgs.some((m) => m.text === "not tonight, creep")`, "Rita has it — unread");
  await endChat(kim);
  await rita.waitFor(endedWith(kimId), "Rita's: ended, kept", 10000);
  check((await rita.eval(`${endedWith(kimId)}.unread`)) === 1, "its unread: 1");
  check((await rita.eval(`document.getElementById("btn-chat").textContent`)).includes("1"), "the 💬 button counts it", await rita.eval(`document.getElementById("btn-chat").textContent`));

  step("a reload: still 1 unread; she reads it: 0 — and 0 after another reload; the read mark untouched");
  await rita.reload();
  await rita.waitFor(`liveNow() && ${endedWith(kimId)}`, "back, still ended", 15000);
  check((await rita.eval(`${endedWith(kimId)}.unread`)) === 1, "after a reload: still 1");
  const markBefore = await rita.eval(`JSON.stringify((HoodReadStore.read(localStorage, state.realUser.id) || {})[${kimId}] || null)`);
  await rita.eval(`openChat(${endedRow(kimId)}), true`);
  await rita.waitFor(`${endedWith(kimId)}.unread === 0`, "read");
  check((await rita.eval(`JSON.stringify((HoodReadStore.read(localStorage, state.realUser.id) || {})[${kimId}] || null)`)) === markBefore, "the read mark (the live chat's): untouched");
  await rita.eval(`(closeChat(), true)`);
  await rita.reload();
  await rita.waitFor(`liveNow() && ${endedWith(kimId)}`, "back again", 15000);
  check((await rita.eval(`${endedWith(kimId)}.unread`)) === 0, "read: still read after a reload");

  step("Rita blocks Kim from the ended row: 'You blocked BT-Ce2Kim', no Block again, Report there");
  await rita.eval(`openChat(${endedRow(kimId)}), true`);
  await rita.waitFor(shown("chat-block"), "Block shown on the ended row");
  await rita.click("chat-block");
  await rita.waitFor(shown("block-sheet"), "the block sheet");
  check(await rita.eval(`blockAsk.peer === realPeersById.get(${kimId})`), "the block: Kim — the person, not the row");
  // (owner, 2026-12-18) her avatar beside "Block …?", as the report sheet's
  const blockPhoto = await rita.eval(`(() => { const i = document.getElementById("block-photo"); return i && { shown: !i.classList.contains("hidden") && i.getBoundingClientRect().width > 0, src: i.getAttribute("src"), want: realPeersById.get(${kimId}).photo || HoodAvatar.url(realPeersById.get(${kimId}).name) }; })()`);
  check(blockPhoto && blockPhoto.shown && blockPhoto.src === blockPhoto.want, "her avatar beside the title", blockPhoto);
  await rita.click("block-yes");
  await rita.waitFor(`${endedWith(kimId)} && ${endedWith(kimId)}.ended.why === "blocked"`, "now: blocked by her", 10000);
  check(JSON.stringify(await rita.eval(`[...document.querySelectorAll(".chat-ended-note p")].map((p) => p.textContent)`)).includes("You blocked BT-Ce2Kim"), "its line: You blocked");
  check(!(await rita.eval(shown("chat-block"))), "no Block again");
  check(await rita.eval(shown("chat-report")), "Report there");
  check((await rita.eval(`JSON.parse(localStorage.getItem(${endedKeys(ritaId, kimId)}[0])).w`)) === "blocked", "kept so on her phone");

  step("Remove while offline: this phone only — gone, nothing asked of the server");
  await rita.eval(`(() => { window.__asked = []; const push = userChannel.push.bind(userChannel); userChannel.push = (ev, ...a) => (window.__asked.push(ev), push(ev, ...a)); return true; })()`);
  await dropAndWait(rita);
  await rita.click("chat-end");
  await rita.click("chat-end");
  await rita.waitFor(`!${endedWith(kimId)}`, "removed — offline");
  check((await rita.eval(`${endedKeys(ritaId, kimId)}.length`)) === 0, "its copy gone");
  check(!(await rita.eval(`window.__asked.includes("end_chat")`)), "nothing asked of the server", await rita.eval(`window.__asked`));
  check(!(await rita.eval(`document.getElementById("banner").textContent.includes("reach")`)), "never 'Can't reach'");
  await restoreAndWait(rita);

  step("Lee drives; Rita writes, Lee ends it: the ended row read-only — no ride from it; from his card: a request, a new chat of its own");
  const lee = await browser.person("BT-Ce2Lee", { latitude: HOME.latitude - 0.003, longitude: HOME.longitude });
  const leeId = await lee.id();
  await goOnline(lee);
  await sees(rita, leeId, "(Lee's car)");
  await openChatWith(rita, leeId);
  await typeText(rita, "free now?");
  await send(rita);
  await lee.waitFor(hasChatWith(ritaId), "Lee has it");
  await rita.waitFor(`chats.get(state.chatPeer).msgs.some((m) => m.id != null)`, "sent");
  await lee.eval(`openChat(realPeersById.get(${ritaId})), true`);
  await endChat(lee);
  await rita.waitFor(endedWith(leeId), "Rita's: ended, kept", 10000);
  check(await rita.eval(`isEndedRow(state.chatPeer) && state.chatPeer.id === ${leeId} && document.getElementById("chat-input").disabled`), "on her screen, greyed");
  check(!(await rita.eval(shown("btn-ride-action"))), "no Request ride on the ended row");
  await openChatWith(rita, leeId);
  await rita.waitFor(`!isEndedRow(state.chatPeer) && document.getElementById("btn-ride-action").textContent === "Request ride"`, "his new chat: Request ride");
  // (cdp's click: the form filled with a destination and sent — as a tap)
  await rita.click("btn-ride-action");
  await rita.waitFor(`state.ride && state.ride.status === "requested" && state.ride.peer === realPeersById.get(${leeId})`, "her request waiting — to Lee, the person", 10000);
  check(await rita.eval(`${hasChatWith(leeId)} && !chats.get(realPeersById.get(${leeId})).ended && !document.getElementById("chat-input").disabled`), "a live chat — the box live, she can write about her pickup");
  check((await rita.eval(`${endedWith(leeId)}.msgs.map((m) => m.text)`)).includes("free now?"), "the ended row: its own, as it was");

  // (round 12) a chat that ended and began again while she was away: the
  // reload saved the new chat first and the old one was gone — the other
  // person could wipe it by ending, then writing
  step("Mo: they chat; Rita away; Mo ends it and writes again — back: the new chat, and the old one its own row");
  // (her request to Lee withdrawn first: a request waiting keeps the map on it)
  await rita.eval(`(endRide(), true)`);
  await rita.waitFor(`!state.ride`, "her request to Lee withdrawn", 10000);
  const mo = await browser.person("BT-Ce2Mo", { latitude: HOME.latitude, longitude: HOME.longitude + 0.003 });
  const moId = await mo.id();
  await goOnline(mo);
  await rita.eval(`(closeChat(), true)`);
  await sees(rita, moId, "(Mo's car)");
  await openChatWith(rita, moId);
  await typeText(rita, "hi Mo");
  await send(rita);
  await mo.waitFor(hasChatWith(ritaId), "Mo has it");
  await rita.waitFor(`chats.get(state.chatPeer).msgs.some((m) => m.id != null && m.tag)`, "sent, marked");
  await rita.goto(`${BASE}/privacy`);
  await server(`end_chat ${moId} ${ritaId}`);
  await server(`many_msgs ${moId} ${ritaId} 1 again`);
  await rita.goto(`${BASE}/`);
  await rita.waitFor(`liveNow() && ${hasChatWith(moId)}`, "back: a live chat with Mo", 15000);
  await rita.eval(`openChat(realPeersById.get(${moId})), true`);
  await rita.waitFor(`chats.get(realPeersById.get(${moId})).loaded !== false && chats.get(realPeersById.get(${moId})).msgs.some((m) => m.text === "again1")`, "the new chat's message", 15000);
  check(JSON.stringify(await rita.eval(`chats.get(realPeersById.get(${moId})).msgs.map((m) => m.text)`)) === JSON.stringify(["again1"]), "the new chat: its own only");
  await rita.waitFor(endedWith(moId), "the old chat: an ended row of its own", 10000);
  check(JSON.stringify(await rita.eval(`${endedWith(moId)}.msgs.map((m) => m.text)`)) === JSON.stringify(["hi Mo"]) && (await rita.eval(`${endedWith(moId)}.ended.why`)) === "neutral", "kept — how, she can't know");

  step("Mo ends the new chat too: two ended rows; a report from either sends both — each numbered (owner, 2026-12-18)");
  await server(`end_chat ${moId} ${ritaId}`);
  await rita.waitFor(`endedRowsOf(${moId}).length === 2`, "ended again: two ended rows", 10000);
  await rita.eval(`openChat(endedRowsOf(${moId})[1]), true`);
  await rita.click("chat-report");
  await rita.waitFor(shown("report-sheet"), "the report sheet");
  const sent = await rita.eval(`reportAsk.chat.map((m) => m.text + (m.e ? "*" + m.e : ""))`);
  check(JSON.stringify(sent) === JSON.stringify(["hi Mo*1", "again1*2"]), "from the older row: both his chats, numbered", sent);
  await rita.click("report-cancel");
  // (from the newer one: the same — every chat kept with him, numbered)
  await rita.eval(`openChat(endedRowsOf(${moId})[0]), true`);
  await rita.click("chat-report");
  await rita.waitFor(shown("report-sheet"), "the report sheet again");
  check(JSON.stringify(await rita.eval(`reportAsk.chat.map((m) => m.text + (m.e ? "*" + m.e : ""))`)) === JSON.stringify(["hi Mo*1", "again1*2"]), "from the newer row: the same");
  await rita.eval(`(document.querySelector('input[name="report-reason"][value="harassment"]').checked = true, document.getElementById("report-also-block").checked = false, true)`);
  await rita.click("report-send");
  await rita.waitFor(`document.getElementById("toast").textContent === "Report sent."`, "Report sent.", 10000);
  const ann = await browser.person("BT-Ce2Ann");
  const code = await serverAsk("admin_link");
  await ann.goto(`${BASE}/admin/claim?code=${code}`);
  await ann.eval(`fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-Ce2Ann", admin: true})}).then((r) => r.json())`);
  await ann.goto(`${BASE}/admin/reports`);
  await ann.waitFor(`document.querySelector(".admin-report-chat")`, "the chat under the report");
  const moFold = await ann.eval(`(() => { const d = document.querySelector(".admin-report-chat"); d.open = true; return [...d.querySelectorAll("li")].map((li) => li.classList.contains("admin-chat-break") ? "—" : li.querySelector("p").textContent); })()`);
  check(JSON.stringify(moFold) === JSON.stringify(["hi Mo", "—", "again1"]), "the admin: both chats, a line where the second began", moFold);

  // (round 12) the driver's side: a new chat with her (a ride's, nothing
  // said in it) over his ended row — ended again with nothing in it, the
  // ended row is kept
  step("Nia drives; Rita writes, then ends it herself: Nia keeps it; a ride: Nia's new chat its own row; Rita blocks her: the old row kept");
  const nia = await browser.person("BT-Ce2Nia", { latitude: HOME.latitude, longitude: HOME.longitude - 0.003 });
  const niaId = await nia.id();
  await goOnline(nia);
  await rita.eval(`(closeChat(), true)`);
  await sees(rita, niaId, "(Nia's car)");
  await openChatWith(rita, niaId);
  await typeText(rita, "hello Nia");
  await send(rita);
  await nia.waitFor(`chatFor(realPeersById.get(${ritaId})).msgs.some((m) => m.text === "hello Nia" && m.tag)`, "Nia has it, marked");
  await endChat(rita);
  await nia.waitFor(endedWith(ritaId), "Nia's: ended, kept", 10000);
  await server(`start_ride ${ritaId} ${niaId}`);
  await nia.waitFor(`state.ride && state.ride.peer && state.ride.peer.id === ${ritaId}`, "Nia: the ride", 15000);
  check(await nia.eval(`${hasChatWith(ritaId)} && !chats.get(realPeersById.get(${ritaId})).ended && !!${endedWith(ritaId)}`), "the ride's chat: a live row — the ended one its own");
  check(await rita.eval(`new Promise((ok) => userChannel.push("block", { peer: ${niaId} }).receive("ok", () => ok(true)).receive("error", () => ok(false)))`), "Rita blocked Nia");
  await nia.waitFor(`!${hasChatWith(ritaId)}`, "Nia: the ride's empty chat gone", 10000);
  check(JSON.stringify(await nia.eval(`${endedWith(ritaId)}.msgs.map((m) => m.text)`)) === JSON.stringify(["hello Nia"]), "the old row kept — never deleted with the empty new one");
  check((await nia.eval(`${endedKeys(niaId, ritaId)}.length`)) === 1, "…and on her phone");

  // (owner, 2026-12-17 — B) the ended chat's unread: its own row's; the new
  // chat's apart — each read as it's seen
  step("Ola writes Rita twice, unread, and ends it; then writes again: 2 on the ended row, 1 on the new chat — 3 on 💬; each read when seen");
  const ola = await browser.person("BT-Ce2Ola", { latitude: HOME.latitude + 0.002, longitude: HOME.longitude + 0.002 });
  const olaId = await ola.id();
  await goOnline(ola);
  await rita.eval(`(closeChat(), true)`);
  await sees(rita, olaId, "(Ola's car)");
  await openChatWith(rita, olaId);
  await typeText(rita, "hi Ola");
  await send(rita);
  await ola.waitFor(hasChatWith(ritaId), "Ola has it");
  await rita.eval(`(closeChat(), true)`);
  await ola.eval(`openChat(realPeersById.get(${ritaId})), true`);
  for (const text of ["unread one", "unread two"]) {
    await typeText(ola, text);
    await send(ola);
  }
  await rita.waitFor(`chatFor(realPeersById.get(${olaId})).unread === 2`, "Rita: 2 unread");
  await endChat(ola);
  await rita.waitFor(endedWith(olaId), "ended, kept", 10000);
  await server(`many_msgs ${olaId} ${ritaId} 1 back`);
  await rita.waitFor(`${hasChatWith(olaId)} && chatFor(realPeersById.get(${olaId})).msgs.some((m) => m.text === "back1")`, "a new chat of its own", 10000);
  check((await rita.eval(`${endedWith(olaId)}.unread`)) === 2 && (await rita.eval(`chats.get(realPeersById.get(${olaId})).unread`)) === 1, "2 on the ended row, 1 on the new chat");
  check((await rita.eval(`document.getElementById("btn-chat").textContent`)).includes("3"), "the 💬 button counts all 3", await rita.eval(`document.getElementById("btn-chat").textContent`));
  await rita.eval(`openChat(${endedRow(olaId)}), true`);
  const afterLine = await rita.eval(`(() => { const l = document.querySelector("#chat-messages .chat-line"); const n = l && l.nextElementSibling; return n ? n.innerText.split(String.fromCharCode(10))[0] : null; })()`);
  check(afterLine === null, "no 'New messages' line: its two unread fit on screen", afterLine);
  await rita.waitFor(`${endedWith(olaId)}.unread === 0`, "the ended row's two: read — on screen as it opened", 10000);
  check((await rita.eval(`chats.get(realPeersById.get(${olaId})).unread`)) === 1, "the new chat's: still unread — not seen yet");
  await rita.eval(`openChat(realPeersById.get(${olaId})), true`);
  await rita.waitFor(`chats.get(realPeersById.get(${olaId})).unread === 0`, "the new chat's: read as it came on screen", 10000);
  await rita.eval(`(closeChat(), true)`);
  await rita.reload();
  await rita.waitFor(`liveNow() && ${hasChatWith(olaId)} && ${endedWith(olaId)}`, "back", 15000);
  check((await rita.eval(`${endedWith(olaId)}.unread`)) === 0, "the ended row: still read after a reload");
  await rita.eval(`openChat(realPeersById.get(${olaId})), true`);
  await rita.waitFor(`chats.get(realPeersById.get(${olaId})).loaded !== false`, "loaded", 15000);
  check((await rita.eval(`chats.get(realPeersById.get(${olaId})).unread`)) === 0, "the new chat: still read after a reload");

  check([rita, kim, lee, mo, nia, ola].every((p) => p.errors.length === 0), "no page errors", [...rita.errors, ...kim.errors, ...lee.errors, ...mo.errors, ...nia.errors, ...ola.errors]);
});
