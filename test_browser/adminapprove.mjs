// Approvals (admin batch 2, part 3 — owner, 2026-12-11; Hoodride.Approvals):
// the admin turns on "Drivers only" — a driver online who isn't approved is
// taken off the map, back to rider mode, told why; a rider's Drive opens
// "Apply to be a driver" (one tap) instead of switching; approved, Drive
// works. Then "Everyone": someone new opens on "Waiting for approval", the
// server refusing the rest; approved, the app.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";
import { goOnline } from "./app.mjs";
// (a page landed: loaded, or put in place after a save — admin.js
// counts those on <html data-swaps>: owner, 2026-12-15)
const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;

const text = (p) => p.eval(`document.body.innerText`);

async function becomeAdmin(p, name) {
  const code = await serverAsk("admin_link");
  await p.goto(`${BASE}/admin/claim?code=${code}`);
  const r = await p.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}, admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, `${name}: made admin`, r);
}

async function submitAndWait(p, js, what) {
  const before = await p.eval(LANDED);
  await p.eval(`(${js}, true)`);
  await p.waitFor(`${LANDED} !== ${JSON.stringify(before)} && document.readyState !== "loading"`, what, 15000);
}

async function setMode(ann, mode) {
  await ann.goto(`${BASE}/admin`);
  await submitAndWait(ann, `(document.querySelector('input[name="mode"][value="${mode}"]').checked = true, document.querySelector('form[action="/admin/approval"]').requestSubmit())`, `saved: ${mode}`);
  check((await text(ann)).includes("Saved"), `${mode}: saved`, await text(ann));
}

const sheetShown = `!document.getElementById("drive-sheet").classList.contains("hidden")`;

await journey("adminapprove: Drivers only — an unapproved driver off the map, Apply in one tap, approved drives; Everyone — waiting screen until approved", async (browser) => {
  await server("admin_reset");

  step("Ann is an admin; Fay drives (online); Dee rides");
  const ann = await browser.person("BT-ApAnn");
  await becomeAdmin(ann, "BT-ApAnn");
  const fay = await browser.person("BT-ApFay");
  await goOnline(fay);
  const dee = await browser.person("BT-ApDee");
  // (as in real use, the apps open a while: a refused reconnect asks at once
  // only past 5 s — app.js socket.onError)
  await fay.waitFor(`performance.now() - socketTokenAt > 5500`, "Fay's app open a while", 15000);
  // Gus drives Rae — a ride in progress when the setting comes on
  const gus = await browser.person("BT-ApGus");
  await goOnline(gus);
  const rae = await browser.person("BT-ApRae");
  await server(`start_ride ${await rae.id()} ${await gus.id()}`);
  await gus.waitFor(`!!state.ride && state.ride.status !== "requested"`, "Gus: the ride", 15000);

  step("Ann turns on Drivers only: Fay, not approved — off the map, a rider again, told why");
  await setMode(ann, "drivers");
  await fay.waitFor(`state.mode === "rider" && !state.online && ${sheetShown}`, "Fay: a rider, the sheet up", 30000);
  check((await fay.eval(`document.getElementById("drive-title").textContent`)).includes("approval"), "why: approval");
  // the server refuses too, not only the app: a page pushing "online"
  // past its own checks (a changed app) is told no — never on the map
  const pushed = await fay.eval(`new Promise((ok) => userChannel.push("driver_update", { spot: currentSpot() })
    .receive("ok", () => ok("ok")).receive("error", (e) => ok(e && e.reason)).receive("timeout", () => ok("timeout")))`);
  check(pushed === "not_approved", "the server refuses her car", pushed);
  const fayId = await fay.id();
  check((await serverAsk(`driver_cell ${fayId}`)) === "none", "no car of hers on the server");

  // never cut a ride (the owner's rule): Gus, not approved either, keeps
  // his — and a reload mid-ride brings the ride back, never the Apply sheet
  // over it (review round 1: hydrate made him a rider, the sheet on top)
  step("Gus, mid-ride, reloads: the ride as it was — a driver still, no Apply sheet");
  check((await gus.eval(`state.mode`)) === "driver" && !(await gus.eval(sheetShown)), "Gus: still driving his ride");
  await gus.reload();
  await gus.waitFor(`!!state.realUser && !!state.ride && state.ride.status !== "requested"`, "Gus: the ride again", 20000);
  check((await gus.eval(`state.mode`)) === "driver", "Gus: a driver", await gus.eval(`state.mode`));
  check(!(await gus.eval(sheetShown)), "no Apply sheet over the ride");

  step("Dee taps Drive: no switch — the sheet; Apply: one tap, it waits");
  await dee.click("btn-mode");
  await dee.waitFor(sheetShown, "the sheet", 5000);
  check((await dee.eval(`state.mode`)) === "rider", "still a rider");
  check(!(await dee.eval(`document.getElementById("drive-apply").classList.contains("hidden")`)), "Apply offered");
  await dee.click("drive-apply");
  await dee.waitFor(`document.getElementById("drive-title").textContent.includes("Waiting")`, "waiting", 10000);
  check(await dee.eval(`document.getElementById("drive-apply").classList.contains("hidden")`), "no second Apply");
  await dee.click("drive-close");

  step("Ann: People's badge — one asked; the Approvals tab: approve Dee");
  await ann.goto(`${BASE}/admin`);
  const badge = await ann.eval(`(document.querySelector('nav.admin-nav a[href="/admin/people"] .admin-badge') || {}).textContent`);
  check(badge === "1", "People: 1", badge);
  await ann.goto(`${BASE}/admin/approvals`);
  check((await text(ann)).includes("BT-ApDee"), "Dee asked", await text(ann));
  // (owner, 2026-12-31) the Approvals tab says it too; gone once handled
  const tabSays = `(document.querySelector('nav.admin-tabs a[href="/admin/approvals"] .admin-badge') || {}).textContent || ""`;
  check((await ann.eval(tabSays)) === "1", "the Approvals tab: 1", await ann.eval(tabSays));
  await submitAndWait(ann, `document.querySelector('form[action="/admin/approvals/approve"] button').click()`, "approved");
  check((await text(ann)).includes("Approved"), "told", await text(ann));
  check((await ann.eval(tabSays)) === "", "the Approvals tab: none left", await ann.eval(tabSays));

  // (review round 2: a double tap asked twice — the second answer
  // switched her back to a rider)
  step("Dee double-taps Drive: approved now — a driver, and stays one");
  await dee.eval(`(document.getElementById("btn-mode").click(), document.getElementById("btn-mode").click(), true)`);
  await dee.waitFor(`state.mode === "driver"`, "Dee: driver mode", 10000);
  // (the standard: both taps' asks answered — no ask under way — then
  // looked at once; never a sleep: round 30)
  await dee.waitFor(`!driveAsking`, "both answers in", 10000);
  check((await dee.eval(`state.mode`)) === "driver", "still a driver after both answers");
  check(!(await dee.eval(sheetShown)), "no sheet");

  // (round 13) a background refresh answered "waiting" (or "banned"): the
  // page loaded again to its screen — never that answer taken as the app's
  step("A background refresh answered 'waiting': the page loads again, not that answer as the map");
  await fay.eval(`(window.__marker = 1, window.__af = apiFetch, apiFetch = async (u, o) => u.startsWith("/api/state") ? { status: 200, ok: true, json: async () => ({ user: state.realUser, approval: { state: "waiting" } }) } : window.__af(u, o), softReload(), true)`);
  await fay.waitFor(`window.__marker === undefined`, "the page loaded again", 15000);
  await fay.waitFor(`typeof hydrated !== "undefined" && hydrated`, "Fay back on the map", 30000);

  // (round 19) Apply answered with the app's own refusal ("approval" — the
  // server says she waits for approval now): the page loads again to that
  // screen — never "Couldn't save that — try again"
  // (round 36) Apply failed, then tapped again: the last failure's message
  // gone while the new try runs
  step("Apply failed, then tapped again: the old message gone while it runs");
  await fay.eval(`(() => {
    window.__af36 = apiFetch;
    window.__n36 = 0;
    apiFetch = (u, o) => {
      if (u !== "/api/apply") return window.__af36(u, o);
      window.__n36++;
      return window.__n36 === 1 ? Promise.reject(new TypeError("offline")) : new Promise((ok) => (window.__held36 = () => ok(new Response('{"error":"busy"}', { status: 503 }))));
    };
    openDriveSheet();
    return true;
  })()`);
  await fay.waitFor(`!document.getElementById("drive-sheet").classList.contains("hidden")`, "the drive sheet");
  await fay.click("drive-apply");
  await fay.waitFor(`!document.getElementById("drive-error").classList.contains("hidden")`, "the first Apply failed, said");
  await fay.click("drive-apply");
  await fay.waitFor(`typeof window.__held36 === "function"`, "the second Apply under way");
  check(await fay.eval(`document.getElementById("drive-error").classList.contains("hidden")`), "the old message gone while it runs");
  await fay.eval(`(window.__held36(), apiFetch = window.__af36, closeDriveSheet(), true)`);

  step("Apply refused 'approval' by the server: the page loads again, not 'try again'");
  await fay.eval(`(window.__marker = 1, window.__af = apiFetch, apiFetch = async (u, o) => u === "/api/apply" ? new Response('{"error":"approval"}', { status: 403 }) : window.__af(u, o), openDriveSheet(), true)`);
  await fay.waitFor(`!document.getElementById("drive-sheet").classList.contains("hidden")`, "the drive sheet");
  await fay.click("drive-apply");
  await fay.waitFor(`window.__marker === undefined`, "the page loaded again", 15000);
  await fay.waitFor(`typeof hydrated !== "undefined" && hydrated`, "Fay back on the map", 30000);

  // (round 19) a page load where the server still has her on the map as a
  // driver (its "take off now" failed) though driving isn't approved: the
  // server's state stands — never the drive sheet over an online driver;
  // her next update's "not_approved" decides
  step("Not approved, but the server still has her on the map: no drive sheet over her online car");
  const sheetOverOnline = await fay.eval(`(async () => {
    // (round 30 — traced: a refresh still running from the step before
    // loaded the REAL state with the mode already saved as "driver" and
    // rightly opened the sheet. Now: nothing running first, the stub in
    // place BEFORE the mode is saved, and kept until after the check — the
    // standard: set up, one positive "done" signal, then check once)
    while (reloading) await new Promise((r) => setTimeout(r, 50));
    const real = await (await window.__af0("/api/state?chats=list")).json();
    // (her updates held meanwhile: the server's "not_approved" reply to them
    // opens the sheet, rightly — it raced this check, a flaky failure; what's
    // checked is the page load alone: round 30)
    window.__push30 = userChannel.push.bind(userChannel);
    userChannel.push = (ev, p, ms) => {
      if (ev !== "driver_update") return window.__push30(ev, p, ms);
      const fake = { receive: () => fake };
      return fake;
    };
    window.__sheetStacks = [];
    const realOpen = openDriveSheet;
    openDriveSheet = (...a) => { window.__sheetStacks.push(new Error().stack.split(String.fromCharCode(10)).slice(1, 6).join(" | ")); return realOpen(...a); };
    const af = apiFetch;
    apiFetch = async (u, o) => u.startsWith("/api/state") ? new Response(JSON.stringify({ ...real, on_map: true, drive: { status: "waiting", reason: null } }), { status: 200 }) : af(u, o);
    // (a refresh begun with the REAL answer while that was fetched: done
    // before the mode is saved — traced, round 30)
    while (reloading) await new Promise((r) => setTimeout(r, 50));
    HoodModeStore.save(storageOrNull(), state.realUser.id, "driver");
    // (a refresh already running would only queue this one: none running
    // first, and none left after — round 20: it checked the real state)
    while (reloading) await new Promise((r) => setTimeout(r, 50));
    await softReload();
    while (reloading) await new Promise((r) => setTimeout(r, 50));
    await new Promise((r) => setTimeout(r, 0));
    const r = { online: state.online, mode: state.mode, sheet: !document.getElementById("drive-sheet").classList.contains("hidden") };
    apiFetch = af;
    if (userChannel) userChannel.push = window.__push30;
    return r;
  })()`.replace("window.__af0", "apiFetch"));
  // (the case itself first: she IS an online driver after that load — round 20)
  check(sheetOverOnline.online === true && sheetOverOnline.mode === "driver", "an online driver after the load", sheetOverOnline);
  check(!sheetOverOnline.sheet, "no drive sheet over an online driver", await fay.eval(`JSON.stringify({ stacks: window.__sheetStacks, drive: state.drive, mode: state.mode })`));
  await fay.eval(`(window.__marker = 1, HoodModeStore.save(storageOrNull(), state.realUser.id, "rider"), location.reload(), true)`);
  await fay.waitFor(`window.__marker === undefined && typeof hydrated !== "undefined" && hydrated`, "Fay's page again", 30000);

  // (round 55) her ride ended while her phone was locked, and driving isn't
  // approved now: back, a rider, the drive sheet — and "Your ride ended"
  // said. It was drawn, then wiped in the same instant (the switch's
  // clearing meant only "tap GO ONLINE"). (The ride's end stood in for:
  // what the reload finds lost, reported as the ride and the shift)
  step("Her ride ended while away, driving not approved now: 'Your ride ended' said, never 'tap GO ONLINE'");
  const rideSaid = await fay.eval(`(async () => {
    while (reloading) await new Promise((r) => setTimeout(r, 50));
    const real = await (await apiFetch("/api/state?chats=list")).json();
    const af = apiFetch, lost = HoodRehydrate.lost;
    apiFetch = async (u, o) => u.startsWith("/api/state") ? new Response(JSON.stringify({ ...real, on_map: false, ride: null, drive: { status: "waiting", reason: null } }), { status: 200 }) : af(u, o);
    HoodRehydrate.lost = () => ["ride", "shift"];
    HoodModeStore.save(storageOrNull(), state.realUser.id, "driver");
    await softReload();
    while (reloading) await new Promise((r) => setTimeout(r, 50));
    await new Promise((r) => setTimeout(r, 0));
    const bn = document.getElementById("banner");
    // (shown: its text stays in the page when hidden)
    const r = { banner: bn.classList.contains("hidden") ? "" : bn.textContent, mode: state.mode, sheet: !document.getElementById("drive-sheet").classList.contains("hidden") };
    apiFetch = af;
    HoodRehydrate.lost = lost;
    return r;
  })()`);
  check(rideSaid.mode === "rider" && rideSaid.sheet, "a rider now, the drive sheet open (the case itself)", rideSaid);
  check(rideSaid.banner.includes("Your ride ended") && !rideSaid.banner.includes("GO ONLINE"), "'Your ride ended' said; never 'tap GO ONLINE'", rideSaid);
  // (round 56) …and her shift the only loss — the usual case: never "tap
  // GO ONLINE" (the ride's line above hid whether it was dropped)
  await fay.eval(`(window.__marker = 1, HoodModeStore.save(storageOrNull(), state.realUser.id, "rider"), location.reload(), true)`);
  await fay.waitFor(`window.__marker === undefined && typeof hydrated !== "undefined" && hydrated`, "Fay's page again", 30000);
  const shiftOnly = await fay.eval(`(async () => {
    while (reloading) await new Promise((r) => setTimeout(r, 50));
    const real = await (await apiFetch("/api/state?chats=list")).json();
    const af = apiFetch, lost = HoodRehydrate.lost;
    apiFetch = async (u, o) => u.startsWith("/api/state") ? new Response(JSON.stringify({ ...real, on_map: false, ride: null, drive: { status: "waiting", reason: null } }), { status: 200 }) : af(u, o);
    HoodRehydrate.lost = () => ["shift"];
    HoodModeStore.save(storageOrNull(), state.realUser.id, "driver");
    await softReload();
    while (reloading) await new Promise((r) => setTimeout(r, 50));
    await new Promise((r) => setTimeout(r, 0));
    const bn = document.getElementById("banner");
    const r = { banner: bn.classList.contains("hidden") ? "" : bn.textContent, mode: state.mode, sheet: !document.getElementById("drive-sheet").classList.contains("hidden") };
    apiFetch = af;
    HoodRehydrate.lost = lost;
    return r;
  })()`);
  check(shiftOnly.mode === "rider" && shiftOnly.sheet && !shiftOnly.banner.includes("GO ONLINE"), "only her shift lost: a rider, the sheet — never 'tap GO ONLINE'", shiftOnly);
  await fay.eval(`(window.__marker = 1, HoodModeStore.save(storageOrNull(), state.realUser.id, "rider"), location.reload(), true)`);
  await fay.waitFor(`window.__marker === undefined && typeof hydrated !== "undefined" && hydrated`, "Fay's page again", 30000);

  // (round 30) a delete under way from Settings, a background refresh
  // answered "banned": never a reload over the delete's answer
  step("A delete under way, a background refresh answered 'banned': no reload over it");
  await fay.eval(`(async () => {
    while (reloading) await new Promise((r) => setTimeout(r, 50));
    window.__marker = 1;
    window.__afD = apiFetch;
    apiFetch = async (u, o) => u.startsWith("/api/state") ? new Response(JSON.stringify({ user: state.realUser, banned: { reason: "x", appeal: null } }), { status: 200 }) : window.__afD(u, o);
    deleteInFlight = true;
    await softReload();
    return true;
  })()`);
  // (the standard: the refresh awaited above; its held reload noted for the
  // delete's answer — the positive sign it was held, not skipped: round 30)
  check(await fay.eval(`window.__marker === 1 && refusedWhileDeleting === true`), "no reload while the delete is under way — held for its answer");
  await fay.eval(`(apiFetch = window.__afD, deleteInFlight = false, refusedWhileDeleting = false, gateReloading = false, true)`);
  // (round 41, traced: that made-up "banned" answer left her page on its
  // banned screen, which looks again with the real server — "not banned" —
  // and reloads, rightly: that reload landed in the middle of the next
  // steps. A fresh page first, as after step 10)
  await fay.eval(`(window.__marker = 1, location.reload(), true)`);
  await fay.waitFor(`window.__marker === undefined && typeof hydrated !== "undefined" && hydrated`, "Fay's page again", 30000);

  // (round 31) Drive's look answered "signed out" while a Settings delete is
  // under way: held for the delete's answer — never a reload over it
  step("Drive's look answered 'signed out' during a Settings delete: held, no reload over it");
  // (round 41: a page still loading — the app's script not run yet: wait
  // for it, as after any reload)
  await fay.waitFor(`typeof reloading !== "undefined" && typeof hydrated !== "undefined" && hydrated`, "Fay's page loaded", 30000);
  const held31 = await fay.eval(`(async () => {
    while (reloading) await new Promise((r) => setTimeout(r, 50));
    window.__marker = 1;
    window.__af31 = apiFetch;
    apiFetch = async (u, o) => u.startsWith("/api/state") ? new Response('{"error":"unauthenticated"}', { status: 401 }) : window.__af31(u, o);
    deleteInFlight = true;
    refusedWhileDeleting = false;
    await gateState();
    const r = { marker: window.__marker === 1, held: refusedWhileDeleting };
    apiFetch = window.__af31;
    deleteInFlight = false;
    refusedWhileDeleting = false;
    gateReloading = false;
    return r;
  })()`);
  check(held31.marker && held31.held, "no reload; held for the delete's answer", held31);

  // (round B3) Ivy signed up before approvals were on and never asked for
  // anything — her app open, a rider: Everyone puts her on the waiting
  // screen, and opening it is her asking (Mastodon's model: no
  // grandfathering — owner, 2026-12-11)
  const ivy = await browser.person("BT-ApIvy");
  const ivyId = await ivy.id();
  // (as Fay's, below: a pass under 5 s old is retried, never fetched anew,
  // until it's a minute old — app.js's onError, against a whole city asking
  // at once in an outage. Pre-existing; reported to the owner, round B3)
  await ivy.waitFor(`performance.now() - socketTokenAt > 5500`, "Ivy's app open a while", 15000);
  // (round B4: not in the queue before — never asked)
  await ann.goto(`${BASE}/admin/approvals`);
  // (round B5: the Approvals page itself — a sign-in or error page lacks
  // her name too, and would prove nothing)
  check((await ann.eval(`location.pathname === "/admin/approvals" && [...document.querySelectorAll("h1, h2")].some((h) => h.textContent.trim() === "Approvals")`)), "on the Approvals page", { href: await ann.eval(`location.href`), t: (await text(ann)).slice(0, 300) });
  check(!(await text(ann)).includes("BT-ApIvy"), "Ivy not waiting before Everyone", await text(ann));
  step("Everyone: Fay, connected and not approved — her waiting screen, never back on a held pass");
  await fay.waitFor(`performance.now() - socketTokenAt > 5500`, "Fay's app open a while", 15000);
  await fay.eval(`(window.__tokAsks = [], window.__af41 = apiFetch, apiFetch = async (u, o) => { const r = await window.__af41(u, o); if (String(u).includes("socket_token")) window.__tokAsks.push({ at: Math.round(performance.now()), status: r.status }); return r; }, true)`);
  await setMode(ann, "everyone");
  // (told to reconnect; the pass she held refused — a new one refused
  // "approval": the reload shows her screen. Review round 1: she came back
  // on the old pass, the app as before)
  // (on a failure: what her app knew of its pass and the reload's holds —
  // it failed intermittently with "Reconnecting…" for good: round 41)
  try {
    await fay.waitFor(`document.getElementById("screen-banned").classList.contains("active")`, "Fay: her waiting screen", 30000);
  } catch (err) {
    const diag = await fay.eval(`({ now: Math.round(performance.now()), tokenAt: Math.round(socketTokenAt), fails: failsSinceOpen, asks: window.__tokAsks, deleteInFlight, deleteSignedOut, gateReloading, steppedAside: steppedAside(), refusedWhileDeleting })`).catch((e) => String(e));
    console.log("Fay's pass and holds: " + JSON.stringify(diag));
    throw err;
  }
  check((await fay.eval(`document.getElementById("gate-title").textContent`)) === "Waiting for approval", "Fay: Waiting for approval");
  // (the owner's phone, 2026-12-31: the title centered, its text to the left)
  const lines = await fay.eval(`["gate-title", "gate-lead"].map((id) => getComputedStyle(document.getElementById(id)).textAlign)`);
  check(lines.join() === "center,center", "the title and its text: both centered", lines);
  // …as drawn: every line the same room either side, inside the card — a long
  // text and a right-to-left page too
  for (const [dir, words] of [["", ""], ["", "Ein Administrator sieht sich dein Konto an. Dieser Bildschirm aktualisiert sich von selbst."], ["rtl", "سيراجع أحد المشرفين حسابك. تتحدّث هذه الشاشة من تلقاء نفسها."]]) {
    const room = await fay.eval(`(() => {
      const p = document.getElementById("gate-lead"), was = p.textContent, dir = document.documentElement.dir;
      if (${JSON.stringify(words)}) p.textContent = ${JSON.stringify(words)};
      document.documentElement.dir = ${JSON.stringify(dir)} || dir;
      const r = document.createRange(); r.selectNodeContents(p);
      const box = p.getBoundingClientRect(), rows = new Map();
      for (const q of r.getClientRects()) { const k = Math.round(q.top), o = rows.get(k); rows.set(k, o ? [Math.min(o[0], q.left), Math.max(o[1], q.right)] : [q.left, q.right]); }
      const off = [...rows.values()].map(([l, e]) => Math.round(Math.abs((l - box.left) - (box.right - e))));
      const out = { off, sideways: document.documentElement.scrollWidth > innerWidth };
      p.textContent = was; document.documentElement.dir = dir;
      return out;
    })()`);
    check(room.off.length > 0 && room.off.every((n) => n <= 4) && !room.sideways, "the waiting text drawn in the middle", { dir, room });
  }
  try {
    await ivy.waitFor(`document.getElementById("screen-banned").classList.contains("active")`, "Ivy: her waiting screen too", 30000);
  } catch (err) {
    const diag = await ivy.eval(`({ now: Math.round(performance.now()), tokenAt: Math.round(socketTokenAt), fails: failsSinceOpen, screen: (document.querySelector(".screen.active") || {}).id, gate: gateReloading, href: location.href, conn: typeof socket !== "undefined" && socket ? socket.connectionState() : null })`).catch((e) => String(e));
    console.log("Ivy: " + JSON.stringify(diag));
    throw err;
  }
  check((await ivy.eval(`document.getElementById("gate-title").textContent`)) === "Waiting for approval", "Ivy: Waiting for approval");
  await ann.goto(`${BASE}/admin/approvals`);
  check((await text(ann)).includes("BT-ApIvy"), "Ivy in the Approvals queue — asked by opening the app", await text(ann));
  void ivyId;

  step("Everyone: Eve, new, opens the app — 'Waiting for approval', the server refusing the rest");
  const eve = await browser.visitor("BT-ApEve");
  await eve.goto(`${BASE}/privacy`);
  check(
    await eve.eval(`fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-ApEve", agree_terms: true})}).then((r) => r.ok)`),
    "Eve signed in"
  );
  await eve.goto(`${BASE}/`);
  await eve.waitFor(`document.getElementById("screen-banned").classList.contains("active")`, "her screen", 15000);
  check((await eve.eval(`document.getElementById("gate-title").textContent`)) === "Waiting for approval", "Waiting for approval");
  check((await eve.eval(`fetch("/api/socket_token").then((r) => r.status)`)) === 403, "no connection for her");
  // (Hal, new too: a second row to approve — B's rows carried through a
  // second save)
  const hal = await browser.visitor("BT-ApHal");
  await hal.goto(`${BASE}/privacy`);
  check(
    await hal.eval(`fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-ApHal", agree_terms: true})}).then((r) => r.ok)`),
    "Hal signed in"
  );
  // (opening the app is what asks: as Eve's)
  await hal.goto(`${BASE}/`);
  await hal.waitFor(`document.getElementById("screen-banned").classList.contains("active")`, "Hal: his waiting screen", 15000);

  step("Ann approves Eve; Eve opens the app again: the map");
  await ann.goto(`${BASE}/admin/approvals`);
  // (Eve's row: Fay, not approved either, is waiting too since Everyone)
  const rowsAt = `[...document.querySelectorAll("ul.admin-people > li")].map((li) => ({ who: li.textContent.includes("BT-ApEve") ? "Eve" : li.textContent.includes("BT-ApFay") ? "Fay" : li.textContent.includes("BT-ApHal") ? "Hal" : "?", top: Math.round(li.getBoundingClientRect().top), h: Math.round(li.getBoundingClientRect().height), done: li.classList.contains("admin-row-done"), says: (li.querySelector(".admin-done") || {}).textContent || "" }))`;
  // (a phone: a row's buttons wrap under the name — the greyed row, without
  // them, came out shorter and pulled every row below up)
  await ann.phone(360, 740);
  const before = await ann.eval(rowsAt);
  check(["Eve", "Fay", "Hal"].every((w) => before.some((r) => r.who === w)), "Eve, Fay and Hal waiting", before);
  await submitAndWait(
    ann,
    `[...document.querySelectorAll(".admin-person")].find((li) => li.textContent.includes("BT-ApEve")).querySelector('form[action="/admin/approvals/approve"] button').click()`,
    "approved"
  );
  // (owner, 2026-12-16 — as the app's Requests list) Eve's row stays where
  // it was, greyed, "Approved." in it; nothing below slides up under the
  // pointer. A Refresh: the list as it is
  const afterRows = await ann.eval(rowsAt);
  const eveRow = afterRows.find((r) => r.who === "Eve");
  check(eveRow && eveRow.done && eveRow.says === "Approved", "Eve's row: in place, greyed, 'Approved.'", afterRows);
  check(JSON.stringify(afterRows.map((r) => [r.who, r.top, r.h])) === JSON.stringify(before.map((r) => [r.who, r.top, r.h])), "no row moved, none a different height", { before, afterRows });
  // (owner, 2026-12-19: Approve's undo — the one thing left to tap in it)
  check((await ann.eval(`[...document.querySelectorAll('.admin-row-done form')].map((f) => f.getAttribute("action")).join(",")`)) === "/admin/approvals/take-back", "nothing to tap in it but Undo");
  // (round 7) a phone's address bar going away as the admin scrolls: the
  // window only taller — every greyed row keeps its height (a resize let
  // them all go, and the rows below jumped under the thumb)
  // (the resize itself waited for — a check before it was handled proved
  // nothing: round 8)
  await ann.eval(`(window.__resized = new Promise((ok) => addEventListener("resize", () => ok(true), { once: true })), true)`);
  await ann.phone(360, 640);
  await ann.eval(`window.__resized.then(() => new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true)))))`);
  const shorter = await ann.eval(rowsAt);
  check(JSON.stringify(shorter.map((r) => [r.who, r.h])) === JSON.stringify(afterRows.map((r) => [r.who, r.h])), "only the height changed (a scroll's address bar): no row a different height", { afterRows, shorter, width: await ann.eval(`document.documentElement.clientWidth`) });
  // (and held: its height still set — a released row the same size by
  // chance proved nothing: round 9)
  check(await ann.eval(`[...document.querySelectorAll(".admin-row-done")].every((li) => li.style.height !== "")`), "address bar: the greyed rows' heights still held");
  await ann.phone(360, 740);
  // (round 8) a pinch-zoom in Safari or Firefox: window.innerWidth is the
  // part on screen there (the visual viewport) — a resize with it smaller
  // but the page's own width the same: no greyed row lets go (Chrome's
  // innerWidth doesn't move with a pinch: Safari's way stood in for)
  const pinched = await ann.eval(`(() => {
    const own = Object.getOwnPropertyDescriptor(window, "innerWidth");
    Object.defineProperty(window, "innerWidth", { configurable: true, get: () => 180 });
    dispatchEvent(new Event("resize"));
    if (own) Object.defineProperty(window, "innerWidth", own); else delete window.innerWidth;
    return ${rowsAt};
  })()`);
  check(JSON.stringify(pinched.map((r) => [r.who, r.h])) === JSON.stringify(afterRows.map((r) => [r.who, r.h])), "a pinch-zoom (Safari's innerWidth): no row a different height", { afterRows, pinched });
  // (and held: its height still set — a released row the same size by
  // chance proved nothing: round 9)
  check(await ann.eval(`[...document.querySelectorAll(".admin-row-done")].every((li) => li.style.height !== "")`), "pinch-zoom: the greyed rows' heights still held");
  // (round B3) held as the browser draws them — the Content-Security-Policy
  // refuses a style ATTRIBUTE (style-src 'self'): a morph copying one left
  // the row its natural height, the rows below moving up
  const held = await ann.eval(`[...document.querySelectorAll(".admin-row-done")].map((li) => ({ held: li.style.height, drawn: Math.round(li.getBoundingClientRect().height) + "px", attr: li.getAttribute("style") }))`);
  check(held.length > 0 && held.every((r) => r.held === r.drawn), "the greyed rows drawn at their held heights", held);
  // a second approval — on a computer this time: Eve's row still there,
  // as it was; Hal's greyed too; still nothing moved
  await ann.normalView();
  // (the window's resize handled — a wider window lets the greyed rows'
  // heights go — before the rows are looked at)
  await ann.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  const before2 = await ann.eval(rowsAt);
  // (round 6) meanwhile another admin turns Fay down: her row goes with
  // Ann's save — gone, never greyed with "Approved." (only the row Ann's
  // own save acted on stays, saying what came of it)
  await server(`reject ${fayId}`);
  await submitAndWait(
    ann,
    `[...document.querySelectorAll(".admin-person:not(.admin-row-done)")].find((li) => li.textContent.includes("BT-ApHal")).querySelector('form[action="/admin/approvals/approve"] button').click()`,
    "Hal approved"
  );
  const afterTwo = await ann.eval(rowsAt);
  check(
    ["Eve", "Hal"].every((w) => afterTwo.some((r) => r.who === w && r.done && r.says === "Approved")),
    "after a second save: Eve's row still there, greyed — and Hal's",
    afterTwo
  );
  check(!afterTwo.some((r) => r.who === "Fay"), "Fay, turned down by another admin meanwhile: gone, not greyed", afterTwo);
  // (Fay's row went: Eve and Hal as they were to each other — less Fay's
  // own room when hers was between them. Where she is depends on when her
  // app asked again, before or after Eve's: the test's race, not the app's
  // — round B2, a run where she was between)
  const at = (rows, w) => rows.find((r) => r.who === w);
  const gap = (rows) => at(rows, "Hal").top - at(rows, "Eve").top;
  const fayRow = at(before2, "Fay");
  const between = fayRow && fayRow.top > at(before2, "Eve").top && fayRow.top < at(before2, "Hal").top;
  const want = between ? fayRow.top - at(before2, "Eve").top : gap(before2);
  const hs = (rows) => rows.filter((r) => r.who !== "Fay").map((r) => [r.who, r.h]);
  check(gap(afterTwo) === want && JSON.stringify(hs(afterTwo)) === JSON.stringify(hs(before2)), "Eve's and Hal's rows: none moved apart (but for Fay's room), none a different height", { before2, afterTwo, between });
  // (round 6) the window made narrow after: a greyed row's height was its
  // old one, its words wrapped past it — over the next row's buttons, which
  // a tap couldn't reach (its opacity paints it above them). None spills
  await ann.phone(320, 640);
  await ann.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  const spill = await ann.eval(`[...document.querySelectorAll(".admin-row-done")].map((li) => ({ who: li.textContent.slice(0, 20), box: Math.round(li.getBoundingClientRect().height), content: li.scrollHeight }))`);
  check(spill.length === 2 && spill.every((r) => r.content <= r.box + 1), "narrower: no greyed row's words past its edge", spill);
  await ann.normalView();
  await submitAndWait(ann, `hoodAdmin.go(location.href)`, "refreshed");
  check((await ann.eval(`!document.querySelector(".admin-row-done") && ![...document.querySelectorAll(".admin-person")].some((li) => li.textContent.includes("BT-ApEve"))`)) === true, "Refresh: the list as it is — Eve gone");
  check((await ann.eval(`![...document.querySelectorAll(".admin-person")].some((li) => li.textContent.includes("BT-ApHal"))`)) === true, "…and Hal");
  await eve.goto(`${BASE}/`);
  await eve.waitFor(`typeof liveNow === "function" && liveNow() && !!state.realUser`, "Eve in the app, connected", 20000);

  // (review round 1: "Not approved" never looked again — approved later
  // from People, the app had to be reopened by hand)
  step("Fay turned down — her screen says so when she comes back to it; approved later: the app");
  const toFront = (p) =>
    p.eval(`(() => { for (const v of ["hidden", "visible"]) { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => v }); document.dispatchEvent(new Event("visibilitychange")); } delete document.visibilityState; return true; })()`);
  await server(`reject ${fayId}`);
  await toFront(fay);
  await fay.waitFor(`document.getElementById("gate-title").textContent === "Not approved"`, "Fay: Not approved", 10000);
  await server(`approve ${fayId}`);
  await toFront(fay);
  await fay.waitFor(`typeof liveNow === "function" && liveNow() && !!state.realUser && !document.getElementById("screen-banned").classList.contains("active")`, "Fay: the app", 20000);

  check(
    [ann, fay, dee, eve, gus, rae, hal].every((p) => p.errors.length === 0),
    "no page errors",
    [ann.errors, fay.errors, dee.errors, eve.errors, gus.errors, rae.errors, hal.errors]
  );

  await server("admin_reset");
});
