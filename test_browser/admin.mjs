// The admin panel (owner, 2026-12-10): only a one-time admin link, used by
// someone signed in, makes an admin (Hoodride.Admin); then the panel — the
// currency from the browser's own list, the error log, LiveDashboard live
// through the strict CSP (its scripts and styles by this page's nonce) —
// and nobody else gets near it. The confirming Google round trip is the dev
// sign-in's `admin: true` here (no Google in tests): the same admin step.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";
// (a page landed: loaded, or put in place after a save — admin.js
// counts those on <html data-swaps>: owner, 2026-12-15)
const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;

const text = (p) => p.eval(`document.body.innerText`);
const where = (p) => p.eval(`location.pathname + location.search`);

await journey("admin: a one-time link makes an admin; currency, log, the live dashboard; others kept out", async (browser) => {
  await server("admin_reset");

  step("Ann, signed in, not the admin: only the Google confirmation, nothing of the panel");
  const ann = await browser.person("BT-AdminAnn");
  await ann.goto(`${BASE}/admin`);
  check(await ann.eval(`!!document.querySelector('a[href="/auth/google?admin=1"]')`), "the confirmation's button");
  // (owner, 2026-12-31) signed in as someone who isn't the admin: the way to
  // pick another account — seen, in reach of a tap, the picker asked for
  // (Google itself isn't reached here)
  const sw = await ann.eval(`(() => {
    const a = document.querySelector('a[href="/auth/google?admin=1&switch=1"]');
    if (!a) return null;
    const r = a.getBoundingClientRect();
    const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
    return { text: a.textContent, tap: hit === a, onScreen: r.top >= 0 && r.bottom <= innerHeight && r.right <= innerWidth };
  })()`);
  check(sw && sw.text === "Switch accounts" && sw.tap && sw.onScreen, "Switch accounts: there, tappable", sw);
  check(!(await text(ann)).includes("Server dashboard"), "no panel", await text(ann));

  step("the one-time link (out of the address at once), the confirming sign-in: she's the admin");
  const code = await serverAsk("admin_link");
  await ann.goto(`${BASE}/admin/claim?code=${code}`);
  check((await where(ann)) === "/admin", "the code gone from the address", await where(ann));
  check((await text(ann)).includes("become this install"), "told what the sign-in will do", await text(ann));
  const r = await ann.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-AdminAnn", admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, "the admin step: made admin", r);
  await ann.goto(`${BASE}/admin`);
  check((await text(ann)).includes("Server dashboard"), "the panel", await text(ann));

  // (owner, 2026-12-11: one narrow column, the desktop's width unused) —
  // Google's "feed" layout: cards side by side when there's room, one
  // column on a phone; the title and Sign out of admin in a top bar
  step("on a desktop: the cards side by side, Sign out at the top; on a phone: one column, nothing sideways");
  const layout = `(() => {
    const r = (el) => el.getBoundingClientRect();
    const cards = [...document.querySelectorAll(".admin-card")].map((c) => { const b = r(c); return { top: Math.round(b.top), left: Math.round(b.left), width: Math.round(b.width) }; });
    const out = document.querySelector(".admin-bar form button");
    const h1 = document.querySelector(".admin-bar h1");
    return { cards, out: out && { top: Math.round(r(out).top), left: Math.round(r(out).left) }, h1: h1 && { top: Math.round(r(h1).top), right: Math.round(r(h1).right) },
             sideways: document.documentElement.scrollWidth > window.innerWidth, w: window.innerWidth };
  })()`;
  await ann.desktop(1280, 800);
  let L = await ann.eval(layout);
  // (eight cards since Today, approvals, look, links and legal: three fit beside the menu's rail
  // at 1280)
  check(L.cards.length === 8 && L.cards.filter((c) => c.top === L.cards[0].top).length >= 3, "desktop: three cards side by side in a row", L);
  check(L.cards.every((c) => c.width >= 300), "desktop: each card at least 300 px", L);
  check(L.out && L.h1 && L.out.left > L.h1.right && L.out.top < L.cards[0].top, "desktop: Sign out of admin at the top, right of the title", L);
  check(!L.sideways, "desktop: nothing sideways", L);
  // (owner's screenshots, 2026-12-12) a card's content from its top — the
  // Today numbers were pushed to the bottom, an empty space above them; and
  // each approvals choice a radio BESIDE its words, one line, from the left
  const T = await ann.eval(`(() => {
    const card = document.querySelector(".admin-card");
    const h2 = card.querySelector("h2").getBoundingClientRect();
    const stats = card.querySelector(".admin-stats").getBoundingClientRect();
    const choices = [...document.querySelectorAll(".admin-choice")].map((c) => {
      const box = c.getBoundingClientRect();
      const radio = c.querySelector("input").getBoundingClientRect();
      return { h: Math.round(box.height), radioLeft: Math.round(radio.left - box.left), sameLine: Math.abs((radio.top + radio.bottom) / 2 - (box.top + box.bottom) / 2) < 6 };
    });
    // (each card's last part too — it was pushed to the card's bottom: the
    // Today card's "Updated" line, the Approvals card's choices)
    const foot = card.querySelector(".admin-stats-foot").getBoundingClientRect();
    const appr = document.querySelector('form[action="/admin/approval"]').closest(".admin-card");
    const apprText = appr.querySelector("p").getBoundingClientRect();
    const firstChoice = appr.querySelector(".admin-choice").getBoundingClientRect();
    return { gap: Math.round(stats.top - h2.bottom), footGap: Math.round(foot.top - stats.bottom), choicesGap: Math.round(firstChoice.top - apprText.bottom), choices };
  })()`);
  check(T.gap < 40 && T.footGap < 40, "desktop: the Today numbers and their 'Updated' line right under the title", T);
  check(T.choicesGap < 40, "desktop: the approvals choices right under their words", T);
  check(T.choices.length === 3 && T.choices.every((c) => c.h < 40 && c.radioLeft < 8 && c.sameLine), "desktop: each choice one line, its radio on the left", T);
  await ann.desktop(390, 844);
  L = await ann.eval(layout);
  check(L.cards.length === 8 && L.cards.every((c, i) => i === 0 || L.cards[i - 1].top < c.top) && new Set(L.cards.map((c) => c.left)).size === 1, "phone: one column, in order", L);
  check(L.out && L.out.top < L.cards[0].top, "phone: Sign out of admin still at the top", L);
  check(!L.sideways, "phone: nothing sideways", L);
  await ann.normalView();

  // (owner, 2026-12-12; Shopify's reports: every 60 s) the Today card
  // refreshes itself: Refresh asks now; a failed or signed-out answer keeps
  // the numbers; the next ask in 60 s ±20%; a hidden tab stops it, seen again
  // asks at once. (Spies set up first; each check after its call settled)
  step("Today card: Refresh, failures keep the numbers, every 60 s only while seen");
  await ann.eval(`(() => {
    const T = (window.__today = { timers: [], cleared: [], asks: 0, mode: "real", last: null });
    const st = window.setTimeout, ct = window.clearTimeout, f = window.fetch;
    window.setTimeout = function (fn, ms) { const id = st.apply(window, arguments); if (ms > 30000) T.timers.push({ id, ms, fn }); return id; };
    window.clearTimeout = function (id) { T.cleared.push(id); return ct.apply(window, arguments); };
    window.fetch = function (url) {
      if (String(url).indexOf("/admin/stats") === -1) return f.apply(window, arguments);
      T.asks++;
      let p;
      if (T.mode === "fail") p = Promise.reject(new TypeError("offline"));
      else if (T.mode === "500") p = Promise.resolve(new Response("{}", { status: 500 }));
      // (a connection that never answers: only its signal ends it)
      else if (T.mode === "hang") { const sig = arguments[1] && arguments[1].signal; p = new Promise((_, no) => sig && sig.addEventListener("abort", () => no(new DOMException("gave up", "AbortError")))); }
      // (round 38: the answer's head came, its body never — only the
      // signal ends it, as a real body's read: MDN AbortSignal, WPT)
      else if (T.mode === "stall") { const sig = arguments[1] && arguments[1].signal; p = Promise.resolve(new Response(new ReadableStream({ start(c) { sig && sig.addEventListener("abort", () => c.error(new DOMException("gave up", "AbortError"))); } }), { status: 200, headers: { "content-type": "application/json" } })); }
      // (signed out meanwhile: sent elsewhere — its body numbers, so only
      // the "redirected" rule can keep them off the card)
      else if (T.mode === "away") { const r = new Response('{"accounts":5,"drivers_online":5,"rides_today":5,"rides_week":5,"requests_waiting":5}', { status: 200, headers: { "content-type": "application/json" } }); Object.defineProperty(r, "redirected", { value: true }); p = Promise.resolve(r); }
      else p = f.apply(window, arguments);
      T.last = p.then(() => {}, () => {}).then(() => new Promise((ok) => setTimeout(ok, 0)));
      return p;
    };
    return true;
  })()`);
  // (an ask's whole answer handled — shown or not: the next ask only goes
  // out once it is; so asked again until one goes out, then waited for)
  await ann.eval(`(window.__settle = async () => {
    const T = window.__today, a = T.asks, m = T.mode;
    T.mode = "fail";
    // (bounded: a Refresh that never sends fails here, said — not the
    // runner's whole budget: round 44)
    for (let i = 0; T.asks === a; i++) { if (i > 200) throw new Error("__settle: Refresh sent nothing in 10 s"); document.getElementById("stats-refresh").click(); await new Promise((r) => setTimeout(r, 50)); }
    await T.last;
    T.mode = m;
  }, true)`);
  // (the page's own timer, set before the spies: replaced — hidden, then
  // seen: it asks and sets its next under the spies)
  await ann.eval(`(document.getElementById("stats-updated").textContent = "old", Object.defineProperty(document, "hidden", { configurable: true, get: () => true }), document.dispatchEvent(new Event("visibilitychange")), Object.defineProperty(document, "hidden", { configurable: true, get: () => false }), document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(`document.getElementById("stats-updated").textContent !== "old" && window.__today.timers.length > 0`, "the card's own timer under the spies");
  check(await ann.eval(`!document.getElementById("stats-refresh").hidden && document.getElementById("stats-refresh").getBoundingClientRect().width > 0`), "Refresh shown");
  // (round 38) "Updated … · Refresh" right under the numbers, on one line —
  // the button's own link margin pushed the line ~36 px down
  const foot = await ann.eval(`(() => { const s = document.querySelector(".admin-stats").getBoundingClientRect(), u = document.getElementById("stats-updated").getBoundingClientRect(), r = document.getElementById("stats-refresh").getBoundingClientRect(); return { gap: Math.round(Math.min(u.top, r.top) - s.bottom), oneLine: Math.abs(u.top + u.height / 2 - (r.top + r.height / 2)) < 8 }; })()`);
  check(foot.gap <= 16 && foot.oneLine, "'Updated' and Refresh: one line, right under the numbers", foot);
  const num = `document.querySelector('[data-stat="accounts"]').textContent`;
  const realAccounts = await ann.eval(num);
  check(/^\d+$/.test(realAccounts), "the Accounts number shown", realAccounts);
  check(/\d/.test(await ann.eval(`document.getElementById("stats-updated").textContent`)), "'Updated' with a time");
  for (const mode of ["fail", "500", "away"]) {
    const asked = await ann.eval(`window.__today.asks`);
    await ann.eval(`(window.__today.mode = ${JSON.stringify(mode)}, document.querySelector('[data-stat="accounts"]').textContent = "999", document.getElementById("stats-updated").textContent = "old", document.getElementById("stats-refresh").click(), true)`);
    check((await ann.eval(`window.__today.asks`)) === asked + 1, `${mode}: Refresh asked`);
    await ann.eval(`window.__settle()`);
    const after = await ann.eval(`[${num}, document.getElementById("stats-updated").textContent]`);
    check(after[0] === "999" && after[1] === "old", `${mode}: the numbers and their time kept`, after);
  }
  await ann.eval(`(window.__today.mode = "real", document.getElementById("stats-refresh").click(), true)`);
  // (the answer's body read after the call settles: waited for as shown)
  await ann.waitFor(`document.getElementById("stats-updated").textContent !== "old"`, "the numbers refreshed");
  const fresh = await ann.eval(`[${num}, document.getElementById("stats-updated").textContent]`);
  check(fresh[0] === realAccounts && fresh[1] !== "old" && /\d/.test(fresh[1]), "Refresh: the real numbers, 'Updated' now", fresh);
  // (round 37) its time says its zone — the card's day is UTC's, the time
  // the computer's own: never a bare 20:05 under "Today (UTC)"
  const zone = await ann.eval(`(() => { const t = document.getElementById("stats-updated").textContent; const z = new Intl.DateTimeFormat(document.documentElement.lang, { hour: "numeric", minute: "2-digit", timeZoneName: "short" }).formatToParts(new Date()).find((p) => p.type === "timeZoneName").value; return { t, z, ok: t.includes(z) }; })()`);
  check(zone.ok, "'Updated' says its time zone", zone);
  // (round 37) an ask that never answers is given up (a limit, as uploads'):
  // the card asks again — never stuck with Refresh doing nothing
  const beforeHang = await ann.eval(`window.__today.asks`);
  // (the limit shortened for the hung and stalled asks only — put back for
  // the real ones: a real answer slower than 500 ms under load was given up
  // and the step failed for nothing: round 40)
  const waitMs = await ann.eval(`document.getElementById("today-card").getAttribute("data-wait-ms")`);
  const shortWait = (on) => ann.eval(`(document.getElementById("today-card").setAttribute("data-wait-ms", ${JSON.stringify(on ? "500" : null)} || ${JSON.stringify(waitMs)}), true)`);
  await ann.eval(`(document.getElementById("today-card").setAttribute("data-wait-ms", "500"), window.__today.mode = "hang", document.querySelector('[data-stat="accounts"]').textContent = "999", document.getElementById("stats-updated").textContent = "old", document.getElementById("stats-refresh").click(), document.getElementById("stats-refresh").click(), true)`);
  check((await ann.eval(`window.__today.asks`)) === beforeHang + 1, "one ask at a time: a second tap while asking sends nothing");
  await ann.eval(`window.__today.last`);
  check((await ann.eval(num)) === "999", "a hung ask given up: the numbers kept");
  await shortWait(false);
  await ann.eval(`(window.__today.mode = "real", document.getElementById("stats-refresh").click(), true)`);
  await ann.waitFor(`document.getElementById("stats-updated").textContent !== "old"`, "Refresh works again after a hung ask");
  check((await ann.eval(num)) === realAccounts, "…the real numbers");
  // (round 38) an answer whose body stalls after its head: given up too —
  // the limit covers the body's read, not only the head's
  const beforeStall = await ann.eval(`window.__today.asks`);
  await shortWait(true);
  await ann.eval(`(window.__today.mode = "stall", document.querySelector('[data-stat="accounts"]').textContent = "999", document.getElementById("stats-updated").textContent = "old", document.getElementById("stats-refresh").click(), true)`);
  check((await ann.eval(`window.__today.asks`)) === beforeStall + 1, "stalled body: asked");
  // (the stalled ask keeps its short limit, read as it went out; the
  // retries below are real asks, at the page's own)
  await shortWait(false);
  await ann.eval(`(window.__today.mode = "real", true)`);
  await ann.waitFor(`(document.getElementById("stats-refresh").click(), document.getElementById("stats-updated").textContent !== "old")`, "Refresh works again after a body that stalled", 5000);
  check((await ann.eval(num)) === realAccounts, "…the real numbers");
  const next = await ann.eval(`window.__today.timers[window.__today.timers.length - 1]`);
  // (the page's numbers — Limits.admin_stats_refresh_ms and its spread)
  const [every, spread] = await ann.eval(`["data-refresh-ms", "data-spread"].map((a) => Number(document.getElementById("today-card").getAttribute(a)))`);
  // (the numbers themselves: Limits' — AdminPolishTest checks the page
  // carries them; here, that they're there and sane)
  check(every >= 10000 && spread > 0 && spread < 1, "the page's refresh and spread", { every, spread });
  check(next && next.ms >= every * (1 - spread) && next.ms <= every * (1 + spread), "the next ask in 60 s ±20%", next);
  // (its time come: it asks — the timer itself, run now. Round 42: the
  // wait above clicked Refresh at each look, its last ask maybe still out —
  // one at a time, the timer's ask was rightly skipped: settled first)
  await ann.eval(`window.__settle()`);
  // (round 43: the timer run is the one set last — settling set a new one —
  // and "sets the next" means one after IT; its ask finished before the
  // tab is hidden and seen again, so "asked at once" isn't skipped)
  const fired = await ann.eval(`window.__today.timers[window.__today.timers.length - 1]`);
  const beforeTick = await ann.eval(`window.__today.asks`);
  await ann.eval(`(window.__today.timers[window.__today.timers.length - 1].fn(), true)`);
  check((await ann.eval(`window.__today.asks`)) === beforeTick + 1, "its time come: it asks");
  await ann.eval(`window.__today.last`);
  await ann.waitFor(`window.__today.timers[window.__today.timers.length - 1].id !== ${fired.id}`, "…and sets the next");
  const next2 = await ann.eval(`window.__today.timers[window.__today.timers.length - 1]`);
  const asksBefore = await ann.eval(`window.__today.asks`);
  await ann.eval(`(Object.defineProperty(document, "hidden", { configurable: true, get: () => true }), document.dispatchEvent(new Event("visibilitychange")), true)`);
  check(await ann.eval(`window.__today.cleared.includes(${next2.id}) && window.__today.asks === ${asksBefore}`), "hidden: the timer stopped, nothing asked");
  await ann.eval(`(Object.defineProperty(document, "hidden", { configurable: true, get: () => false }), document.dispatchEvent(new Event("visibilitychange")), true)`);
  check(await ann.eval(`window.__today.asks === ${asksBefore + 1}`), "seen again: asked at once");
  await ann.waitFor(`window.__today.timers.length > 0 && window.__today.timers[window.__today.timers.length - 1].id !== ${next2.id}`, "the next ask set again");
  const again = await ann.eval(`window.__today.timers[window.__today.timers.length - 1]`);
  check(again.id !== next2.id && again.ms >= every * (1 - spread) && again.ms <= every * (1 + spread), "…and the next ask set again", again);
  // (the page reloaded: every spy and the hidden override gone)
  await ann.goto(`${BASE}/admin`);

  step("the link again: used — nobody else made admin with it");
  const bob = await browser.person("BT-AdminBob");
  await bob.goto(`${BASE}/admin/claim?code=${code}`);
  // (a used link is refused at once — only a waiting code is kept: review
  // round 1 — and he's told)
  check((await where(bob)) === "/admin?signin=link", "refused at the link: told", await where(bob));
  check((await text(bob)).includes("This admin link didn"), "the words", await text(bob));
  const rb = await bob.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-AdminBob", admin: true})}).then((r) => r.json())`
  );
  check(rb.admin === false, "not made admin", rb);

  step("the currency: the browser's own list, in her language, searched; saved — the app's page carries it");
  await ann.waitFor(`!!document.querySelector("select#currency-code") && !document.getElementById("currency-search").hidden`, "the list, not the plain box");
  check((await ann.eval(`document.getElementById("currency-code").value`)) === "USD", "USD chosen to begin with");
  const found = await ann.eval(`(() => {
    const s = document.getElementById("currency-search");
    s.value = "euro";
    s.dispatchEvent(new Event("input"));
    // (the options that ARE there: iPhone's Safari ignores hidden ones —
    // the search must take them out, review round 1)
    const shown = [...document.querySelectorAll("#currency-code option")];
    return { shown: shown.length, eur: shown.some((o) => o.value === "EUR" && /Euro/.test(o.textContent) && o.textContent.includes("EUR") && o.textContent.includes("€")) };
  })()`);
  check(found.eur && found.shown < 10, "searched: only the matches in the list — the euro, named, with its sign", found);
  const back = await ann.eval(`(() => { const s = document.getElementById("currency-search"); s.value = ""; s.dispatchEvent(new Event("input")); return document.querySelectorAll("#currency-code option").length; })()`);
  check(back > 100, "search cleared: the whole list again", back);
  const before = await ann.eval(LANDED);
  await ann.eval(`(document.getElementById("currency-code").value = "EUR", document.querySelector(".admin-currency button").click(), true)`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(before)} && document.body.innerText.includes("Saved")`, "saved", 15000);
  const meta = await ann.eval(`fetch("/").then((r) => r.text()).then((t) => (t.match(/hoodride-currency" content="([A-Z]{3})"/) || [])[1])`);
  check(meta === "EUR", "the app's page: EUR", meta);

  // (owner, 2026-12-19) the time zone the counts go by: never saved — this
  // computer's own suggested (picked, not saved); saved — the card says it
  step("the counts' time zone: this computer's suggested, searched, saved — the card says whose day");
  await ann.timeZone("Asia/Kolkata");
  // (round B3) a browser's list as Firefox gives it — old bare names, Etc/
  // zones, UTC both ways — and Chrome's old city names: the picker's own
  // filtering and renaming tested, whatever this Chrome lists
  await ann.onEveryPage(`(() => { const real = Intl.supportedValuesOf; Intl.supportedValuesOf = (k) => k === "timeZone" ? ["America/Los_Angeles", "Asia/Calcutta", "Asia/Katmandu", "Asia/Tokyo", "CET", "EST", "Etc/GMT+5", "Etc/UTC", "Factory", "GMT", "MST7MDT", "UTC"] : real.call(Intl, k); })();`);
  await ann.goto(`${BASE}/admin`);
  await ann.waitFor(`!!document.querySelector("select#zone-name") && !document.getElementById("zone-search").hidden`, "the zone list, not the plain box");
  check((await ann.eval(`document.querySelector("#today-card h2").textContent`)) === "Today (\u2068UTC\u2069)", "UTC until one is saved", await ann.eval(`document.querySelector("#today-card h2").textContent`));
  const suggested = await ann.eval(`document.getElementById("zone-name").value`);
  // (Chrome says "Asia/Calcutta" — its current name shown and saved)
  check(suggested === "Asia/Kolkata", "this computer's zone suggested, by its current name", suggested);
  const zfound = await ann.eval(`(() => {
    const s = document.getElementById("zone-search");
    s.value = "kathmandu";
    s.dispatchEvent(new Event("input"));
    const shown = [...document.querySelectorAll("#zone-name option")];
    const k = shown.find((o) => o.value === "Asia/Kathmandu");
    s.value = "";
    s.dispatchEvent(new Event("input"));
    return { shown: shown.length, label: k ? k.textContent : null, all: document.querySelectorAll("#zone-name option").length, kept: document.getElementById("zone-name").value };
  })()`);
  check(zfound.label && /Kathmandu/.test(zfound.label) && /5:45/.test(zfound.label) && zfound.shown < 5 && zfound.all >= 5 && zfound.kept === suggested, "searched: Kathmandu, its offset; cleared: the whole list, the pick kept", zfound);
  // (round B1) UTC once; never Etc/GMT+5 and the like — IANA's signs read
  // backwards (five hours BEHIND), a pick ten hours off
  const zlist = await ann.eval(`[...document.querySelectorAll("#zone-name option")].map((o) => o.value)`);
  check(JSON.stringify([...zlist].sort()) === JSON.stringify(["America/Los_Angeles", "Asia/Kathmandu", "Asia/Kolkata", "Asia/Tokyo", "UTC"]), "places only, by their current names; UTC once — no EST, CET, Etc/GMT+5, Factory", zlist);
  // (round B2) a pick not saved yet, never saved before: kept when another
  // card's save lands
  const keepBefore = await ann.eval(LANDED);
  await ann.eval(`(document.getElementById("zone-name").value = "Asia/Tokyo", document.querySelector(".admin-currency button").click(), true)`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(keepBefore)}`, "the currency saved", 15000);
  await ann.waitFor(`!!document.querySelector("select#zone-name")`, "the zone list again", 10000);
  check((await ann.eval(`document.getElementById("zone-name").value`)) === "Asia/Tokyo", "the unsaved pick kept", await ann.eval(`document.getElementById("zone-name").value`));
  await ann.eval(`(document.getElementById("zone-name").value = "Asia/Kolkata", true)`);
  const zbefore = await ann.eval(LANDED);
  await ann.eval(`(document.querySelector(".admin-zone button").click(), true)`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(zbefore)} && document.querySelector("#today-card h2").textContent === "Today (\u2068Kolkata, IST\u2069)"`, "saved: Today (Kolkata, IST)", 15000);
  // (round B1) another admin changes it: this card's refresh says so with
  // its numbers — never the old zone's name over the new zone's counts
  await server("set_zone America/Los_Angeles");
  await ann.eval(`(document.getElementById("stats-refresh").click(), true)`);
  await ann.waitFor(`["Today (\u2068Los Angeles, PST\u2069)", "Today (\u2068Los Angeles, PDT\u2069)"].includes(document.querySelector("#today-card h2").textContent)`, "the title follows: Today (Los Angeles, PST)", 15000);
  await ann.timeZone("");

  step("the error log: a text file, the build named");
  const log = await ann.eval(`fetch("/admin/log").then((r) => r.text().then((t) => ({ ok: r.ok, type: r.headers.get("content-type"), file: r.headers.get("content-disposition"), start: t.slice(0, 19) })))`);
  check(log.ok && log.type.startsWith("text/plain") && /attachment/.test(log.file) && log.start === "Hood Ride error log", "downloaded", log);

  step("the server dashboard: LiveDashboard, connected live, styled — through the strict CSP");
  // (what the CSP refused, if anything — the browser says so in an event,
  // not as a page error)
  await ann.onEveryPage(`window.__csp = []; document.addEventListener("securitypolicyviolation", (e) => window.__csp.push(e.violatedDirective + " " + (e.blockedURI || "inline") + " " + (e.sample || "")));`);
  await ann.goto(`${BASE}/admin/dashboard/home`);
  await ann.waitFor(`!!document.querySelector("[data-phx-main].phx-connected")`, "its live connection up (its scripts ran)", 15000);
  const look = await ann.eval(`({ margin: getComputedStyle(document.body).margin, sheets: document.styleSheets.length, cspNonce: !!document.querySelector("style[nonce], link[nonce]") })`);
  check(look.margin === "0px" && look.sheets > 0 && look.cspNonce, "its styles applied, by the page's nonce (not the browser's plain page)", look);
  // (once its fonts have loaded — the inline font was the one refused —
  // and two frames painted: what the CSP would refuse, it has by then;
  // each page's own list — a new page starts a new one)
  const settled = `document.fonts.ready.then(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))).then(() => window.__csp)`;
  const homeRefused = await ann.eval(settled);
  check(homeRefused.length === 0, "the home page: nothing refused by the CSP", homeRefused);
  // (refreshing every second, so the CSP sees its live updates too — not
  // only the first drawing; "CPU": only the OS page has it — every page's
  // menu says "Memory Allocators")
  await ann.goto(`${BASE}/admin/dashboard/os_mon?refresh=1`);
  await ann.waitFor(`location.pathname === "/admin/dashboard/os_mon" && document.body.innerText.includes("CPU")`, "the server's OS page (os_mon)", 15000);
  await new Promise((r) => setTimeout(r, 2500));
  const osRefused = await ann.eval(settled);
  check(osRefused.length === 0, "the OS page: nothing refused by the CSP", osRefused);
  // (owner, 2026-12-11) back to the panel from the dashboard's own menu
  const inDash = await ann.eval(LANDED);
  await ann.eval(`([...document.querySelectorAll("a")].find((a) => a.textContent.trim() === "← Admin").click(), true)`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(inDash)} && location.pathname === "/admin" && document.body.innerText.includes("Server dashboard")`, "'← Admin': back on the panel", 15000);
  check(ann.errors.length === 0, "no page errors", ann.errors);

  step("signing out of admin: the confirmation again; the dashboard closed to her");
  await ann.goto(`${BASE}/admin`);
  const out = await ann.eval(LANDED);
  await ann.eval(`(document.querySelector('form[action="/admin/sign-out"] button').click(), true)`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(out)} && !!document.querySelector('a[href="/auth/google?admin=1"]')`, "the confirmation", 15000);
  await ann.goto(`${BASE}/admin/dashboard/home`);
  check((await where(ann)) === "/admin", "the dashboard: back to /admin", await where(ann));

  step("Bob, signed in, never an admin: every admin page sends him to /admin");
  await bob.goto(`${BASE}/admin/dashboard/home`);
  check((await where(bob)) === "/admin", "the dashboard: /admin", await where(bob));
  // the log: gone to (its button), he's sent to /admin; asked for by a
  // script, a plain 401 (AdminAuth) — never a word of it either way
  await bob.goto(`${BASE}/admin/log`);
  check((await where(bob)) === "/admin", "the log: /admin, nothing downloaded", await where(bob));
  const bl = await bob.eval(`fetch("/admin/log").then((r) => r.text().then((t) => ({ status: r.status, redirected: r.redirected, text: t })))`);
  check(bl.status === 401 && !bl.redirected && bl.text === "", "the log, a script's ask: a 401, nothing in it", bl);
  check(ann.errors.length === 0 && bob.errors.length === 0, "no page errors", [ann.errors, bob.errors]);

  await server("admin_reset");
});
