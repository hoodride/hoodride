// A driver's waiting ride requests in one place (owner, 2026-12-04): the
// 📋 Requests button (drivers only, while any wait — hidden in a ride) and
// its list, oldest first: each rider's photo, name, how long ago, how far,
// where to, the amount (or "Free ride"), the note — and [Chat] [Accept]. A
// Chat with a count when they wrote after asking. A request arriving says
// so in its own banner, longer than a message's.
import { journey, step, check, BASE, HOME } from "./cdp.mjs";
import { goOnline, sees, openChatWith, typeText, send, SHOWN } from "./app.mjs";

const AWAY = { latitude: HOME.latitude + 0.006, longitude: HOME.longitude };
const shownEl = (id) => `!document.getElementById(${JSON.stringify(id)}).classList.contains("hidden")`;
const textOf = (p, id) => p.eval(`${SHOWN}(document.getElementById(${JSON.stringify(id)}))`);
const rows = (p) =>
  p.eval(`[...document.querySelectorAll("#requests-list .req-row")].map((r) => ({
    name: r.querySelector("strong").textContent,
    text: r.textContent,
    chat: ${SHOWN}(r.querySelector(".req-row-chat")),
    accept: !!r.querySelector(".req-row-accept"),
  }))`);

await journey("requestslist: the 📋 Requests button and list, the request's own banner", async (browser) => {
  step("Ria asks Dan: his request banner says who, how far, where to, the amount — and stays longer than a message's");
  const ria = await browser.person("BT-ListRia");
  const rosa = await browser.person("BT-ListRosa");
  const dan = await browser.person("BT-ListDan", AWAY);
  await goOnline(dan);
  const [riaId, rosaId, danId] = [await ria.id(), await rosa.id(), await dan.id()];
  check(!(await dan.eval(shownEl("btn-requests"))), "no requests: no button");
  await sees(ria, danId);
  await openChatWith(ria, danId);
  await ria.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await ria.click("btn-ride-action");
  await ria.waitFor(`state.ride && state.ride.status === "requested"`, "requested");
  await dan.waitFor(`${shownEl("banner")} && document.getElementById("banner").textContent.startsWith("📩 BT-ListRia wants a ride")`, "the request banner");
  const banner = await dan.banner();
  check(banner.includes(" away") && banner.includes("to BT destination") && banner.includes("Free ride") && !banner.includes("💬"), "who, how far, where to, the amount", banner);
  // (a message's banner goes at 3.5 s; this one stays about 6 — 4.5 s
  // counted from when the request ARRIVED, not from when this test noticed
  // the banner: a slow look made it seem gone early, 2026-12-05)
  await dan.eval(`new Promise((done) => setTimeout(() => done(true), Math.max(0, realPeersById.get(${riaId}).reqAt + 4500 - Date.now())))`);
  check((await dan.banner()).startsWith("📩 BT-ListRia wants a ride"), "still there at 4.5 s", await dan.banner());

  step("the 📋 Requests button: Dan's count of waiting requests");
  await dan.waitFor(shownEl("btn-requests"), "the button");
  check((await textOf(dan, "btn-requests")) === "📋 Requests (1)", "one waiting", await textOf(dan, "btn-requests"));

  step("Rosa asks too, then Ria writes after asking: two waiting; Ria's Chat counts what she wrote");
  await dan.eval(`new Promise((done) => setTimeout(() => done(true), 1100))`);
  await sees(rosa, danId);
  await openChatWith(rosa, danId);
  await rosa.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await rosa.click("btn-ride-action");
  await rosa.waitFor(`state.ride && state.ride.status === "requested"`, "requested");
  await dan.waitFor(`document.getElementById("btn-requests").textContent.includes("(2)")`, "two waiting");
  await typeText(ria, "we're 3 people");
  await send(ria);
  await dan.waitFor(`chats.has(realPeersById.get(${riaId})) && chats.get(realPeersById.get(${riaId})).msgs.some((m) => m.text === "we're 3 people")`, "Dan has her message");

  step("the list: oldest first — name, where to, the amount; [Chat (1)] for Ria, [Chat] for Rosa; Accept on each");
  await dan.click("btn-requests");
  await dan.waitFor(shownEl("requests-sheet"), "the list");
  const list = await rows(dan);
  check(JSON.stringify(list.map((r) => r.name)) === JSON.stringify(["BT-ListRia", "BT-ListRosa"]), "oldest first", list);
  check(list[0].text.includes("to BT destination") && list[0].text.includes("Free ride") && list[0].text.includes(" away"), "where to, the amount, how far", list[0].text);
  // (round AG2 review, 2026-12-06) each on its own line: they ran together
  // — "to Riverside Mall$8.00📝 1 bag" — the amount glued to the place
  const stacked = await dan.eval(`(() => {
    const lines = [...document.querySelector("#requests-list .req-row").querySelectorAll(".req-row-line")];
    const tops = lines.map((l) => Math.round(l.getBoundingClientRect().top));
    return { n: lines.length, tops, ok: lines.length >= 3 && tops.every((t, i) => i === 0 || t > tops[i - 1]) };
  })()`);
  check(stacked.ok, "a row's lines one under another", stacked);
  check(list[0].chat === "💬 Chat (1)" && list[1].chat === "💬 Chat", "a count where she wrote after asking", list.map((r) => r.chat));
  check(list.every((r) => r.accept), "Accept on each");
  // (review round 1, 2026-12-04) the app redraws on every location reading
  // — about once a second: the rows' buttons must stay the same buttons, or
  // a tap landing mid-redraw is lost
  const same = await dan.eval(`(() => {
    const before = [...document.querySelectorAll("#requests-list button")];
    for (let i = 0; i < 3; i++) refreshControls();
    return before.every((b) => b.isConnected);
  })()`);
  check(same, "the buttons survive a redraw");

  // (round C4 review, 2026-12-05) a person forgotten while the list stays
  // open (no request, no chat, nothing on the map for a minute), then asking
  // again — made anew: one row for them, not a grey one and a live one
  const ghost = await dan.eval(`(() => {
    const id = 999000111;
    const old = ensurePeer({ id, name: "BT-Ghost", photo: null });
    Object.assign(old, { pending: true, reqAt: Date.now(), reqDetails: { dest_text: "Pier 1", amount: 0 } });
    renderRequests();
    old.pending = false;
    realPeersById.delete(id);
    const fresh = ensurePeer({ id, name: "BT-Ghost", photo: null });
    Object.assign(fresh, { pending: true, reqAt: Date.now(), reqDetails: { dest_text: "Pier 1", amount: 0 } });
    renderRequests();
    const ghosts = [...document.querySelectorAll("#requests-list .req-row")].filter((r) => r.querySelector("strong").textContent === "BT-Ghost");
    const out = { rows: ghosts.length, fresh: ghosts.length === 1 && ghosts[0].peer === fresh, ended: ghosts.some((r) => r.classList.contains("req-row-ended")) };
    fresh.pending = false;
    realPeersById.delete(id);
    return out;
  })()`);
  check(ghost.rows === 1 && ghost.fresh && !ghost.ended, "one live row, the person made anew", ghost);
  // (round F3 review, 2026-12-05) a row on the open list keeps its person:
  // their request ended (greyed), nothing else holds them — not forgotten
  // while the list shows them (its Chat would open a chat for a forgotten
  // copy, their replies landing in a second one)
  const kept = await dan.eval(`(() => {
    const id = 999000222;
    const p = ensurePeer({ id, name: "BT-Kept", photo: null });
    Object.assign(p, { pending: true, reqAt: Date.now(), reqDetails: { dest_text: "Pier 2", amount: 0 } });
    renderRequests();
    p.pending = false;
    renderRequests();
    const t0 = performance.now();
    forgetUnusedPeers(t0);
    forgetUnusedPeers(t0 + PEER_QUIET_MS + 1);
    const out = realPeersById.get(id) === p;
    realPeersById.delete(id);
    return out;
  })()`);
  check(kept, "a greyed row's person kept while the list is open");

  // (review round 1, 2026-12-04) after a reload her chat isn't loaded — what
  // she wrote after asking is still counted (the server's summary)
  step("Dan reloads: the list again — Ria's Chat still counts what she wrote after asking");
  await dan.reload();
  await dan.waitFor(`realPeersById.has(${riaId}) && realPeersById.get(${riaId}).pending && realPeersById.has(${rosaId}) && realPeersById.get(${rosaId}).pending && ${shownEl("btn-requests")}`, "both back");
  await dan.click("btn-requests");
  await dan.waitFor(shownEl("requests-sheet"), "the list");
  const reloaded = await rows(dan);
  check(JSON.stringify(reloaded.map((r) => [r.name, r.chat])) === JSON.stringify([["BT-ListRia", "💬 Chat (1)"], ["BT-ListRosa", "💬 Chat"]]), "the counts, after a reload", reloaded.map((r) => [r.name, r.chat]));
  // …and with her chat only a summary (one from a later page of chats:
  // applyConversation without messages — its messages come when opened,
  // the request's line put back beside it: restoreRequestNote)
  await dan.eval(`(() => {
    closeRequestsSheet();
    const c = chats.get(realPeersById.get(${riaId}));
    const note = c.msgs.filter((m) => m.id == null && !m.mine).pop();
    if (!note) throw new Error("no request line to keep");
    const theirs = c.msgs.filter((m) => !m.mine && m.id != null).map((m) => ({ id: m.id, ts: m.ts }));
    const last = c.msgs.filter((m) => m.id != null).pop();
    c.loaded = false;
    c.summary = { last: { id: last.id, ts: last.ts, mine: last.mine, preview: last.text }, theirs };
    c.msgs = [note];
    return true;
  })()`);
  await dan.click("btn-requests");
  await dan.waitFor(shownEl("requests-sheet"), "the list");
  const light = await rows(dan);
  check(JSON.stringify(light.map((r) => [r.name, r.chat])) === JSON.stringify([["BT-ListRia", "💬 Chat (1)"], ["BT-ListRosa", "💬 Chat"]]), "the counts, her chat a summary", light.map((r) => [r.name, r.chat]));

  step("Chat on Ria's row: the list closes, her chat opens");
  await dan.eval(`(document.querySelector("#requests-list .req-row .req-row-chat").click(), true)`);
  await dan.waitFor(`!${shownEl("requests-sheet")} && state.chatPeer === realPeersById.get(${riaId}) && ${shownEl("chat")}`, "her chat");
  await dan.eval(`(closeChat(), true)`);

  step("Accept on Rosa's row: the ride with Rosa — the button gone; Ria's request ends (one ride at a time)");
  await dan.click("btn-requests");
  await dan.waitFor(shownEl("requests-sheet"), "the list again");
  // (owner, 2026-12-04) Accept while the connection's down: said at once,
  // as every button that needs the server — nothing sent, the list as it was
  await dan.drop();
  await dan.waitFor(`!liveNow()`, "Dan: disconnected");
  await dan.eval(`(window.__pushed = [], window.__origPush = userChannel.push.bind(userChannel), userChannel.push = (ev, p, t) => (window.__pushed.push(ev), window.__origPush(ev, p, t)), document.querySelectorAll("#requests-list .req-row .req-row-accept")[1].click(), true)`);
  // (round R4 review, 2026-12-05) said IN the list — the banner sits behind
  // the sheet: the tap did nothing visible
  check(await dan.eval(`${shownEl("requests-error")} && document.getElementById("requests-error").textContent === "Can't reach Hood Ride — try again" && document.getElementById("requests-sheet").contains(document.getElementById("requests-error"))`), "said at once, in the list", await dan.eval(`(document.getElementById("requests-error") || {}).textContent`));
  check(await dan.eval(`!window.__pushed.includes("accept_request") && !rideActionInFlight && ${shownEl("requests-sheet")}`), "nothing sent, the list still open");
  await dan.eval(`(userChannel.push = window.__origPush, true)`);
  await dan.restore();
  await dan.waitFor(`liveNow() && realPeersById.get(${riaId}).pending && realPeersById.get(${rosaId}).pending`, "Dan: back, both still waiting", 15000);
  // (round S4 review, 2026-12-05) back online: the "Can't reach" in the
  // list goes — it stayed until the list was opened again
  check(await dan.eval(`!${shownEl("requests-error")}`), "back online: no 'Can't reach' left in the list");
  // (closed and opened again: the old word gone)
  await dan.eval(`(closeRequestsSheet(), openRequestsSheet(), true)`);
  check(await dan.eval(`!${shownEl("requests-error")}`), "opened again: no old 'Can't reach'");
  await dan.eval(`(closeRequestsSheet(), true)`);
  // (round R2 review, 2026-12-05) a reconnect's re-read is a background
  // redraw: a note up (e.g. "Couldn't refresh automatically") stays its
  // time — an online driver's re-read wiped it
  await dan.eval(`(transientBanner("BT note to keep", 8000), true)`);
  await dan.eval(`(softReload(), true)`);
  await dan.waitFor(`!reloading`, "Dan: re-read");
  check((await dan.banner()) === "BT note to keep", "the note kept through a re-read", await dan.banner());
  await dan.eval(`(openRequestsSheet(), true)`);
  // (review round 3, 2026-12-04) Ria withdraws while the list is open: her
  // row stays where it was, greyed, "Request ended" — Rosa's Accept doesn't
  // slide up under a thumb aimed at Ria's
  await ria.eval(`(endRide(), true)`);
  await dan.waitFor(`!realPeersById.get(${riaId}).pending`, "Ria's request withdrawn");
  const after = await rows(dan);
  check(JSON.stringify(after.map((r) => r.name)) === JSON.stringify(["BT-ListRia", "BT-ListRosa"]), "the rows where they were", after.map((r) => r.name));
  // (round H3 review, 2026-12-05) the app's own "(request withdrawn)" line is
  // not a message from her: her Chat still counts the one she wrote
  check(after[0].chat === "💬 Chat (1)", "her Chat: still her one message", after[0].chat);
  check(await dan.eval(`(() => { const b = document.querySelectorAll("#requests-list .req-row-accept"); return b[0].disabled && b[0].textContent === "Request ended" && !b[1].disabled; })()`), "hers ended, greyed; Rosa's Accept as it was");
  // (round D review, 2026-12-05) the Accept names the request seen ("req"),
  // and a start that failed leaves the request standing (the server put it
  // back): it stays in the list, Accept again — it vanished, the rider
  // waiting for good
  const failed = await dan.eval(`(() => {
    const orig = userChannel.push.bind(userChannel);
    let sent = null;
    userChannel.push = (ev, payload, t) => {
      if (ev !== "accept_request") return orig(ev, payload, t);
      userChannel.push = orig;
      sent = payload;
      const ans = { receive: (st, cb) => (st === "error" && setTimeout(() => cb({ reason: "unavailable" }), 50), ans) };
      return ans;
    };
    document.querySelectorAll("#requests-list .req-row .req-row-accept")[1].click();
    return new Promise((done) => setTimeout(() => done({ sent, pending: realPeersById.get(${rosaId}).pending, req: realPeersById.get(${rosaId}).pendingReq }), 300));
  })()`);
  check(failed.sent && failed.sent.req === failed.req, "the Accept names the request seen", failed);
  check(failed.pending === true, "a failed start: her request still waits", failed);
  // (round E4 review, 2026-12-05) a "gone" answer is about the request the
  // Accept named: a newer one from her, arrived meanwhile, stays
  const stale = await dan.eval(`(async () => {
    while (rideActionInFlight) await new Promise((r) => setTimeout(r, 20));
    const p = realPeersById.get(${rosaId});
    const real = p.pendingReq;
    const orig = userChannel.push.bind(userChannel);
    userChannel.push = (ev, payload, t) => {
      if (ev !== "accept_request") return orig(ev, payload, t);
      userChannel.push = orig;
      // her newer request arrives before the answer about the old one
      p.pendingReq = real + 9;
      const ans = { receive: (st, cb) => (st === "error" && setTimeout(() => cb({ reason: "gone" }), 50), ans) };
      return ans;
    };
    rideAction(null, p);
    await new Promise((r) => setTimeout(r, 300));
    const out = p.pending;
    p.pendingReq = real;
    return out;
  })()`);
  check(stale === true, "a 'gone' for the old request: the newer one still waits", stale);
  await dan.waitFor(`!rideActionInFlight`, "(the Accept's answer handled)");
  await dan.click("btn-requests");
  await dan.waitFor(shownEl("requests-sheet"), "the list again");
  check(await dan.eval(`[...document.querySelectorAll("#requests-list .req-row")].some((r) => r.querySelector("strong").textContent === "BT-ListRosa" && !r.querySelector(".req-row-accept").disabled)`), "Rosa's row, Accept ready");

  // (review round 1, 2026-12-04) the Accept held on its way: the screen
  // says so — and another rider's chat doesn't read "Accepting…"
  await dan.eval(`(() => {
    const orig = userChannel.push.bind(userChannel);
    userChannel.push = (ev, payload, t) => {
      if (ev !== "accept_request") return orig(ev, payload, t);
      userChannel.push = orig;
      const hooks = [];
      const held = { receive: (st, cb) => (hooks.push([st, cb]), held) };
      window.__release = () => {
        let r = orig(ev, payload, t);
        for (const [st, cb] of hooks) r = r.receive(st, cb);
      };
      return held;
    };
    [...document.querySelectorAll("#requests-list .req-row")].find((r) => r.querySelector("strong").textContent === "BT-ListRosa").querySelector(".req-row-accept").click();
    return true;
  })()`);
  check((await dan.banner()) === "Accepting BT-ListRosa's ride…", "said: accepting Rosa", await dan.banner());
  await dan.eval(`(openChat(realPeersById.get(${riaId})), true)`);
  await dan.waitFor(`state.chatPeer === realPeersById.get(${riaId})`, "Ria's chat");
  check((await dan.eval(`document.getElementById("btn-ride-action").textContent`)) === "Accept ride", "Ria's chat: not 'Accepting…'", await dan.eval(`document.getElementById("btn-ride-action").textContent`));
  // (round G3 review, 2026-12-05) …but greyed while the other is answered:
  // it looked ready and ignored the tap
  check(await dan.eval(`document.getElementById("btn-ride-action").disabled`), "Ria's chat: Accept greyed meanwhile");
  await dan.eval(`(closeChat(), window.__release(), true)`);
  await dan.waitFor(`state.ride && state.ride.status === "connected" && state.ride.peer === realPeersById.get(${rosaId})`, "in the ride with Rosa");
  check(!(await dan.eval(shownEl("requests-sheet"))), "the list closed");
  check(!(await dan.eval(shownEl("btn-requests"))), "no button in a ride");
  await rosa.waitFor(`state.ride && state.ride.status === "connected"`, "Rosa: accepted");
  await ria.waitFor(`!state.ride`, "Ria: her request ended");

  // (review round 1, 2026-12-04) going offline ends every waiting request
  // (the server's rule) — one whose chat he'd ended too: no 📋 left behind
  step("a request whose chat Dov ended: still in the list; Dov goes offline — it's gone, and stays gone back online");
  const rex = await browser.person("BT-ListRex");
  const dov = await browser.person("BT-ListDov", { latitude: HOME.latitude - 0.006, longitude: HOME.longitude });
  await goOnline(dov);
  const [rexId, dovId] = [await rex.id(), await dov.id()];
  await sees(rex, dovId);
  await openChatWith(rex, dovId);
  await rex.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  // (owner, 2026-12-04) Send while the connection's down: said at once;
  // what was typed kept for the next try
  await rex.drop();
  await rex.waitFor(`!liveNow()`, "Rex: disconnected");
  await rex.click("btn-ride-action");
  check((await rex.banner()) === "Can't reach Hood Ride — try again", "said at once", await rex.banner());
  check(await rex.eval(`!state.ride && !rideActionInFlight && !!reqDraft && reqDraft.values["req-dest-text"] === "BT destination"`), "nothing asked; the draft kept");
  await rex.restore();
  await rex.waitFor(`liveNow()`, "Rex: back", 15000);
  await rex.click("btn-ride-action");
  await rex.waitFor(`state.ride && state.ride.status === "requested"`, "requested");
  await dov.waitFor(`realPeersById.has(${rexId}) && realPeersById.get(${rexId}).pending`, "Dov has it");
  await typeText(rex, "by the bakery");
  await send(rex);
  await dov.waitFor(`chats.has(realPeersById.get(${rexId})) && chats.get(realPeersById.get(${rexId})).msgs.some((m) => m.id != null)`, "his message on the server");
  await dov.eval(`(openChat(realPeersById.get(${rexId})), true)`);
  await dov.click("chat-end");
  await dov.click("chat-end");
  await dov.waitFor(`!chats.has(realPeersById.get(${rexId}))`, "the chat ended");
  await dov.waitFor(shownEl("btn-requests"), "still waiting: the button");
  await dov.click("btn-online");
  await dov.waitFor(`!state.online`, "offline");
  check(!(await dov.eval(shownEl("btn-requests"))), "offline: no button");
  await rex.waitFor(`!state.ride`, "Rex: his request ended");
  await dov.click("btn-online");
  await dov.waitFor(`state.online`, "online again");
  check(!(await dov.eval(shownEl("btn-requests"))), "back online: no button — nothing waits");

  step("the demo, as a driver: the pretend request in the list");
  const vic = await browser.visitor("BT-ListDemo");
  await vic.goto(`${BASE}/?demo`);
  await vic.waitFor(`typeof DEMO !== "undefined" && DEMO && !!map && drivers.length > 1 && !!state.me`, "the demo", 15000);
  await vic.click("btn-mode");
  await vic.waitFor(`state.mode === "driver"`, "Drive mode");
  await vic.click("btn-online");
  await vic.waitFor(`state.online`, "online");
  if (await vic.eval(shownEl("phoneask-sheet"))) await vic.click("phoneask-skip");
  await vic.waitFor(shownEl("btn-requests"), "the button", 30000);
  await vic.click("btn-requests");
  await vic.waitFor(shownEl("requests-sheet"), "the list");
  const demoRows = await rows(vic);
  check(demoRows.length === 1 && demoRows[0].text.includes("Riverside Mall"), "her request", demoRows);
  // (review round 2, 2026-12-04) a second pretend rider waiting too — the
  // demo's people have no id: each still its own row
  await vic.eval(`(window.__asker = { name: "Jaylen", kind: "rider", pending: true, reqAt: Date.now(), pos: state.me, photo: HoodAvatar.url("Jaylen"), visible: false }, receiveMsg(__asker, "can you grab me too?"), true)`);
  await vic.waitFor(`document.querySelectorAll("#requests-list .req-row").length === 2`, "two rows");
  check(JSON.stringify((await rows(vic)).map((r) => r.name)) === JSON.stringify(["Aaliyah", "Jaylen"]), "each its own row", (await rows(vic)).map((r) => r.name));
  await vic.eval(`(document.querySelector("#requests-list .req-row .req-row-accept").click(), true)`);
  await vic.waitFor(`state.ride && state.ride.status === "connected"`, "the pretend ride");
  check([ria, rosa, dan, rex, dov, vic].every((p) => p.errors.length === 0), "no page errors", [ria.errors, rosa.errors, dan.errors, rex.errors, dov.errors, vic.errors]);
});
