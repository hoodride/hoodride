// The admin panel (owner, 2026-12-10): only a one-time admin link, used by
// someone signed in, makes an admin (Hoodride.Admin); then the panel — the
// currency from the browser's own list, the error log, LiveDashboard live
// through the strict CSP (its scripts and styles by this page's nonce) —
// and nobody else gets near it. The confirming Google round trip is the dev
// sign-in's `admin: true` here (no Google in tests): the same admin step.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";

const text = (p) => p.eval(`document.body.innerText`);
const where = (p) => p.eval(`location.pathname + location.search`);

await journey("admin: a one-time link makes an admin; currency, log, the live dashboard; others kept out", async (browser) => {
  await server("admin_reset");

  step("Ann, signed in, not the admin: only the Google confirmation, nothing of the panel");
  const ann = await browser.person("BT-AdminAnn");
  await ann.goto(`${BASE}/admin`);
  check(await ann.eval(`!!document.querySelector('a[href="/auth/google?admin=1"]')`), "the confirmation's button");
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
  check(L.cards.length === 3 && new Set(L.cards.map((c) => c.top)).size === 1, "desktop: the three cards in one row", L);
  check(L.cards.every((c) => c.width >= 300), "desktop: each card at least 300 px", L);
  check(L.out && L.h1 && L.out.left > L.h1.right && L.out.top < L.cards[0].top, "desktop: Sign out of admin at the top, right of the title", L);
  check(!L.sideways, "desktop: nothing sideways", L);
  await ann.desktop(390, 844);
  L = await ann.eval(layout);
  check(L.cards.length === 3 && L.cards[0].top < L.cards[1].top && L.cards[1].top < L.cards[2].top && new Set(L.cards.map((c) => c.left)).size === 1, "phone: one column, in order", L);
  check(L.out && L.out.top < L.cards[0].top, "phone: Sign out of admin still at the top", L);
  check(!L.sideways, "phone: nothing sideways", L);
  await ann.normalView();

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
  const before = await ann.eval(`performance.timeOrigin`);
  await ann.eval(`(document.getElementById("currency-code").value = "EUR", document.querySelector(".admin-currency button").click(), true)`);
  await ann.waitFor(`performance.timeOrigin !== ${before} && document.body.innerText.includes("Saved.")`, "saved", 15000);
  const meta = await ann.eval(`fetch("/").then((r) => r.text()).then((t) => (t.match(/hoodride-currency" content="([A-Z]{3})"/) || [])[1])`);
  check(meta === "EUR", "the app's page: EUR", meta);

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
  const inDash = await ann.eval(`performance.timeOrigin`);
  await ann.eval(`([...document.querySelectorAll("a")].find((a) => a.textContent.trim() === "← Admin").click(), true)`);
  await ann.waitFor(`performance.timeOrigin !== ${inDash} && location.pathname === "/admin" && document.body.innerText.includes("Server dashboard")`, "'← Admin': back on the panel", 15000);
  check(ann.errors.length === 0, "no page errors", ann.errors);

  step("signing out of admin: the confirmation again; the dashboard closed to her");
  await ann.goto(`${BASE}/admin`);
  const out = await ann.eval(`performance.timeOrigin`);
  await ann.eval(`(document.querySelector('form[action="/admin/sign-out"] button').click(), true)`);
  await ann.waitFor(`performance.timeOrigin !== ${out} && !!document.querySelector('a[href="/auth/google?admin=1"]')`, "the confirmation", 15000);
  await ann.goto(`${BASE}/admin/dashboard/home`);
  check((await where(ann)) === "/admin", "the dashboard: back to /admin", await where(ann));

  step("Bob, signed in, never an admin: every admin page sends him to /admin");
  await bob.goto(`${BASE}/admin/dashboard/home`);
  check((await where(bob)) === "/admin", "the dashboard: /admin", await where(bob));
  const bl = await bob.eval(`fetch("/admin/log").then((r) => ({ redirected: r.redirected, url: new URL(r.url).pathname, text: r.headers.get("content-type") }))`);
  check(bl.redirected && bl.url === "/admin", "the log: /admin, nothing downloaded", bl);
  check(ann.errors.length === 0 && bob.errors.length === 0, "no page errors", [ann.errors, bob.errors]);

  await server("admin_reset");
});
