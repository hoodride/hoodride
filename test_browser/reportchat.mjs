// A report carries the chat (owner, 2026-12-16; Hoodride.Reports,
// Hoodride.ChatTag): each chat message comes with the server's mark; the
// phone keeps it with the message (HoodChatStore), and a report sends the
// newest ones with their marks; the server keeps only real ones, and the
// admin reads them under the report. A message changed on the phone is
// left out. The report sheet says the chat goes with it — only when there
// is one.
import { journey, step, check, server, serverAsk, BASE, HOME } from "./cdp.mjs";
import { goOnline, sees, openChatWith, typeText, send } from "./app.mjs";

async function becomeAdmin(p, name) {
  const code = await serverAsk("admin_link");
  await p.goto(`${BASE}/admin/claim?code=${code}`);
  const r = await p.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}, admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, `${name}: made admin`, r);
}

const sheetOpen = `!document.getElementById("report-sheet").classList.contains("hidden")`;
const noteShown = `!document.getElementById("report-chat-note").classList.contains("hidden")`;

async function openReport(p, id) {
  await p.eval(`(openMarkerCard(realPeersById.get(${id}), "driver"), true)`);
  await p.waitFor(`!document.getElementById("peer-card").classList.contains("hidden") && !document.getElementById("btn-msg").disabled`, `${p.name}: the card`);
  await p.click("peer-report");
  await p.waitFor(sheetOpen, `${p.name}: the report sheet`);
}

async function sendReport(p, reason) {
  await p.eval(`(document.querySelector('input[name="report-reason"][value="${reason}"]').checked = true, document.getElementById("report-also-block").checked = false, true)`);
  await p.click("report-send");
  await p.waitFor(`document.getElementById("report-sheet").classList.contains("hidden") && document.getElementById("toast").textContent === "Report sent."`, `${p.name}: Report sent.`, 10000);
}

// this phone's kept copy of the chat with `peer`: { m: [id, ts, mine, text] rows, t: { id: mark } }
const keptCopy = (p, me, peer) => p.eval(`JSON.parse(localStorage.getItem("hoodride_chat_${me}_${peer}") || '{"m":[]}')`);

await journey("reportchat: a report carries the chat — marked by the server, kept on the phone, checked, read by the admin; a changed message left out", async (browser) => {
  await server("admin_reset");

  step("Dan drives; Rita and Tess ride and see his car; Ann is an admin");
  const dan = await browser.person("BT-RcDan", { latitude: HOME.latitude + 0.004, longitude: HOME.longitude });
  await goOnline(dan);
  const danId = await dan.id();
  const rita = await browser.person("BT-RcRita");
  const ritaId = await rita.id();
  await sees(rita, danId, "(Dan's car)");
  const tess = await browser.person("BT-RcTess");
  const tessId = await tess.id();
  await sees(tess, danId, "(Dan's car)");
  const ann = await browser.person("BT-RcAnn");
  await becomeAdmin(ann, "BT-RcAnn");

  step("no chat with Dan yet: Tess's report sheet doesn't say a chat goes with it");
  await openReport(tess, danId);
  check(!(await tess.eval(noteShown)), "no chat: no note");
  check((await tess.eval(`reportChat(realPeersById.get(${danId})).length`)) === 0, "nothing to send");
  await tess.click("report-cancel");

  step("Rita and Dan chat: each message comes with the server's mark, kept on Rita's phone with it");
  await openChatWith(rita, danId);
  await typeText(rita, "hi Dan");
  await send(rita);
  await rita.waitFor(`chats.get(state.chatPeer).msgs.some((m) => m.text === "hi Dan" && typeof m.tag === "string")`, "her own message: the mark in the server's answer");
  await dan.waitFor(`chats.has(realPeersById.get(${ritaId})) && chatFor(realPeersById.get(${ritaId})).msgs.some((m) => m.text === "hi Dan" && typeof m.tag === "string")`, "Dan has it, with its mark");
  await dan.eval(`openChat(realPeersById.get(${ritaId})), true`);
  await typeText(dan, "cash <b>first</b> or no ride");
  await send(dan);
  await rita.waitFor(`chatFor(realPeersById.get(${danId})).msgs.some((m) => m.text === "cash <b>first</b> or no ride" && typeof m.tag === "string")`, "Rita has Dan's, with its mark");
  await rita.waitFor(`(${JSON.stringify(`hoodride_chat_${ritaId}_${danId}`)} in localStorage) && JSON.parse(localStorage.getItem(${JSON.stringify(`hoodride_chat_${ritaId}_${danId}`)})).m.length === 2`, "both kept on her phone");
  const copy = await keptCopy(rita, ritaId, danId);
  // (rows of four, as the app before the marks reads them; the marks apart,
  // by id — round 6: a rollback lost the history)
  check(
    copy.m.length === 2 && copy.m.every((r) => r.length === 4 && typeof (copy.t || {})[r[0]] === "string" && copy.t[r[0]].length === 43),
    "kept with their marks",
    copy
  );

  step("Rita away; Dan writes again — it waits on the server; Rita back: the chat from her phone's copy and what waited, and she reports Dan");
  await rita.goto(`${BASE}/privacy`);
  await typeText(dan, "are you there?");
  await send(dan);
  // (round 6) a message that waited for her comes with a reload — another
  // way in (fromServer): its mark with it too
  await rita.goto(`${BASE}/`);
  await rita.waitFor(`liveNow() && realPeersById.has(${danId})`, "back, Dan's car known", 15000);
  await rita.waitFor(`reportChat(realPeersById.get(${danId})).some((m) => m.text === "are you there?")`, "what waited: with its mark", 15000);
  await openReport(rita, danId);
  check(await rita.eval(noteShown), "the note shown");
  const note = await rita.eval(`document.getElementById("report-chat-note").textContent`);
  check(note === "Your recent messages with \u2068BT-RcDan\u2069 go with the report, so the admins can read them.", "the note's words — the name isolated (round 10)", note);
  check((await rita.eval(`document.getElementById("report-chat-note").getAttribute("dir")`)) === null, "the note: the page's direction, never the name's (round 10)");
  const sent = await rita.eval(`reportChat(realPeersById.get(${danId}))`);
  check(
    JSON.stringify(sent.map((m) => [m.text, m.mine])) === JSON.stringify([["hi Dan", true], ["cash <b>first</b> or no ride", false], ["are you there?", false]]),
    "her phone sends all three, oldest first, whose each is",
    sent
  );

  // (seven reasons and the note: on a small phone, Send still reachable —
  // the sheet scrolls, nothing sideways)
  await rita.phone(320, 568);
  const fits = await rita.eval(`(() => {
    const sheet = document.getElementById("report-sheet"), b = document.getElementById("report-send");
    b.scrollIntoView({ block: "nearest" });
    const r = b.getBoundingClientRect();
    return { sideways: sheet.scrollWidth > sheet.clientWidth + 1, top: Math.round(r.top), bottom: Math.round(r.bottom), h: innerHeight };
  })()`);
  check(!fits.sideways && fits.top >= 0 && fits.bottom <= fits.h, "320×568: Send reachable, nothing sideways", fits);
  await rita.normalView();
  await sendReport(rita, "payment");

  step("Tess and Dan chat; Tess's phone copy of Dan's message is changed — then she reports him");
  await openChatWith(tess, danId);
  await typeText(tess, "hey");
  await send(tess);
  await dan.waitFor(`chats.has(realPeersById.get(${tessId})) && chatFor(realPeersById.get(${tessId})).msgs.some((m) => m.text === "hey")`, "Dan has Tess's");
  await dan.eval(`openChat(realPeersById.get(${tessId})), true`);
  await typeText(dan, "see you at 5");
  await send(dan);
  await tess.waitFor(`chatFor(realPeersById.get(${danId})).msgs.some((m) => m.text === "see you at 5")`, "Tess has Dan's");
  await tess.waitFor(`(JSON.parse(localStorage.getItem(${JSON.stringify(`hoodride_chat_${tessId}_${danId}`)}) || {m: []}).m.length === 2)`, "both kept on her phone");
  // (the words changed on her phone, its mark kept)
  await tess.eval(`(() => {
    const k = ${JSON.stringify(`hoodride_chat_${tessId}_${danId}`)}, v = JSON.parse(localStorage.getItem(k));
    v.m.forEach((r) => { if (r[3] === "see you at 5") r[3] = "I know where you live"; });
    localStorage.setItem(k, JSON.stringify(v));
    return true;
  })()`);
  await tess.reload();
  await tess.waitFor(`liveNow() && realPeersById.has(${danId})`, "back, Dan's car known", 15000);
  const tessSends = await tess.eval(`reportChat(realPeersById.get(${danId})).map((m) => m.text)`);
  check(JSON.stringify(tessSends) === JSON.stringify(["hey", "I know where you live"]), "her phone sends the changed one", tessSends);
  await openReport(tess, danId);
  await sendReport(tess, "harassment");

  // (owner, 2026-12-16 — "B") her first report still waiting: a second
  // is "already reported" — nothing of it kept, its reason nor its chat
  step("Dan writes Rita more; she reports him again: already reported — nothing of the second kept");
  // (round 10) her sheet open first: what it sends is what it saw as it
  // opened — the note said so then; a message arriving meanwhile isn't sent
  await openReport(rita, danId);
  await dan.eval(`openChat(realPeersById.get(${ritaId})), true`);
  await typeText(dan, "worse now");
  await send(dan);
  await rita.waitFor(`reportChat(realPeersById.get(${danId})).some((m) => m.text === "worse now")`, "Rita has it, with its mark", 15000);
  await rita.eval(`(() => { const o = sendReport; window.__sentReport = null; sendReport = function (p, payload, tries) { if (!window.__sentReport) window.__sentReport = payload; return o(p, payload, tries); }; return true; })()`);
  await rita.eval(`(document.querySelector('input[name="report-reason"][value="harassment"]').checked = true, document.getElementById("report-also-block").checked = false, true)`);
  await rita.click("report-send");
  const sentAgain = await rita.eval(`window.__sentReport && window.__sentReport.chat.map((m) => m.text)`);
  check(
    JSON.stringify(sentAgain) === JSON.stringify(["hi Dan", "cash <b>first</b> or no ride", "are you there?"]),
    "her phone sends what the sheet saw as it opened — not the message that came after (round 10)",
    sentAgain
  );
  await rita.waitFor(
    `document.getElementById("report-error").textContent === "You've already reported BT-RcDan — an admin will look at it."`,
    "Rita: already reported",
    10000
  );
  await rita.click("report-cancel");

  step("Ann's Reports: Rita's report with both messages — whose, escaped; Tess's with only the real one");
  await ann.goto(`${BASE}/admin/reports`);
  await ann.waitFor(`document.querySelector(".admin-report-chat")`, "a chat under a report");
  const folds = await ann.eval(`[...document.querySelectorAll(".admin-report-chat")].map((d) => {
    d.open = true;
    return {
      by: d.closest("li").innerText,
      count: d.querySelector("summary").textContent,
      lines: [...d.querySelectorAll("li")].map((li) => ({ who: [...li.querySelector("strong").childNodes].filter((n) => !(n.classList && n.classList.contains("admin-avatar"))).map((n) => n.textContent).join(""), avatar: !!li.querySelector("strong .admin-avatar-mini"), text: li.querySelector("p").textContent, time: (li.querySelector("time") || {}).textContent || "" })),
    };
  })`);
  check(folds.length === 2, "two reports, each with its chat", folds);
  const ritas = folds.find((f) => f.by.includes("BT-RcRita"));
  const tesss = folds.find((f) => f.by.includes("BT-RcTess"));
  check(ritas && ritas.count === "Messages sent with it: 3", "Rita's: 3 — the second report's \"worse now\" never added", ritas);
  check(ritas.by.includes("Payment problem") && !ritas.by.includes("Harassment"), "Rita's: her first reason only", ritas.by);
  check(!(await ann.eval(`document.body.innerText.includes("worse now")`)), "the second report's message: nowhere on the page");
  check(
    JSON.stringify(ritas.lines.map((l) => [l.who, l.text])) === JSON.stringify([["BT-RcRita (reporter)", "hi Dan"], ["BT-RcDan", "cash <b>first</b> or no ride"], ["BT-RcDan", "are you there?"]]) && ritas.lines.every((l) => /\d:\d\d/.test(l.time)) && ritas.lines.every((l) => l.avatar),
    "Rita's chat: hers then Dan's, oldest first, the words as typed, each with its time of day (round 6: the panel's day-only rewrite took the hour) and its avatar (2026-12-18)",
    ritas.lines
  );
  check(!(await ann.eval(`!!document.querySelector(".admin-report-chat b")`)), "a message's markup shown as text, never as markup");
  // (round 10: Dan's REAL message may still wait on the server for Tess —
  // her phone's "got" not in yet: the server adds its own copy; never the
  // changed one)
  const tessLines = JSON.stringify(tesss && tesss.lines.map((l) => [l.who, l.text]));
  check(
    tessLines === JSON.stringify([["BT-RcTess (reporter)", "hey"]]) || tessLines === JSON.stringify([["BT-RcTess (reporter)", "hey"], ["BT-RcDan", "see you at 5"]]),
    "Tess's chat: hers — and Dan's only as he wrote it, never the changed one",
    tesss
  );
  check(!(await ann.eval(`document.body.innerText.includes("I know where you live")`)), "the changed message: nowhere on the page");

  // (round 8) the chats Ann opened stay open when the page is put in place
  // again — a save, a Refresh: shut, everything below them moved up under
  // her thumb (a fold holds no form: only forms' folds were kept open)
  step("Ann's open chats: still open after the page is put in place again");
  const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;
  // (round 9) each chat its own: Rita's open, Tess's shut — two reports on
  // one person, one row: a key per row opened both
  const whose = `[...document.querySelectorAll(".admin-report-chat")].map((d) => ({ by: d.closest("li").innerText.includes("BT-RcRita") ? "Rita" : "Tess", open: d.open }))`;
  await ann.eval(`([...document.querySelectorAll(".admin-report-chat")].forEach((d) => (d.open = d.closest("li").innerText.includes("BT-RcRita"))), true)`);
  const shown = await ann.eval(whose);
  const before = await ann.eval(LANDED);
  await ann.eval(`(hoodAdmin.go(location.href), true)`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(before)} && document.readyState !== "loading"`, "put in place", 15000);
  const open = await ann.eval(whose);
  check(open.length === 2 && JSON.stringify(open) === JSON.stringify(shown), "Rita's chat still open, Tess's still shut", { shown, open });

  // (round 10) a fold known by ITS report: Vic reports Dan after Ann's page
  // came (past its "up to"); Dismiss decides Rita's and Tess's, Vic's stays
  // — first in the row now: kept open by its place, it opened as if Ann had
  step("Vic reports Dan after Ann's page came; Ann, Rita's chat open, dismisses: Vic's chat stays shut");
  const vic = await browser.person("BT-RcVic");
  await sees(vic, danId, "(Dan's car)");
  await openChatWith(vic, danId);
  await typeText(vic, "where are you");
  await send(vic);
  await vic.waitFor(`reportChat(realPeersById.get(${danId})).length === 1`, "Vic's message, with its mark");
  await openReport(vic, danId);
  await sendReport(vic, "scam");
  check(await ann.eval(`[...document.querySelectorAll(".admin-report-chat")].some((d) => d.open && d.closest("li").innerText.includes("BT-RcRita"))`), "Rita's chat open before Dismiss");
  const beforeDismiss = await ann.eval(LANDED);
  await ann.eval(`(document.querySelector('form[action="/admin/reports/dismiss"] button').click(), true)`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(beforeDismiss)} && document.readyState !== "loading"`, "dismissed", 15000);
  const after = await ann.eval(`[...document.querySelectorAll(".admin-report-chat")].map((d) => ({ by: d.closest("li").innerText.includes("BT-RcVic") ? "Vic" : "other", open: d.open }))`);
  check(JSON.stringify(after) === JSON.stringify([{ by: "Vic", open: false }]), "Vic's chat: there, shut — never opened by Rita's", after);
});
