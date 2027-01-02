// A save in place (owner, 2026-12-15: "every time i hit save.. it
// refreshes the site and goes to the top… show like a snackbar top right"):
// every admin form sent from the page (admin.js — Turbo Drive's pattern),
// the server's page put in place where the admin was scrolled to; what came
// of it in its corner (top right on a computer, just above the menu on a
// phone); what didn't happen staying in the page too; the address the
// page's own; Back never sending it again; the page's own parts started
// again once — not twice.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";
// (a page landed: loaded, or put in place after a save — admin.js
// counts those on <html data-swaps>: owner, 2026-12-15)
const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;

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

// the currency form's own Save, the code typed in its box (the picker's
// list, when the browser has one, writes the same box)
const saveCurrency = (code) =>
  `(() => { const f = document.querySelector('form[action="/admin/currency"]'); f.querySelector('[name="currency"]').value = ${JSON.stringify(code)}; f.requestSubmit(f.querySelector('button[type="submit"]')); })()`;

const toast = (p) =>
  p.eval(`(() => { const t = document.querySelector(".admin-toast"); if (!t) return null; const r = t.getBoundingClientRect(); return { text: t.textContent, error: t.classList.contains("admin-toast-error"), top: r.top, bottom: r.bottom, left: r.left, right: r.right, w: innerWidth, h: innerHeight }; })()`);

const asks = (p, path) => p.eval(`performance.getEntriesByType("resource").filter((r) => new URL(r.name).pathname === ${JSON.stringify(path)}).length`);

await journey("adminsave: a save in place — where the admin was, said in its corner; errors kept in the page; Back never sends it again", async (browser) => {
  await server("admin_reset");

  step("Ann, an admin, on a computer: Home, scrolled down to Currency");
  const ann = await browser.person("BT-SaveAnn");
  await becomeAdmin(ann, "BT-SaveAnn");
  await ann.desktop(1280, 420);
  await ann.goto(`${BASE}/admin`);
  await ann.eval(`(document.querySelector('form[action="/admin/currency"]').scrollIntoView({ block: "center" }), window.__stay = 1, true)`);
  const y0 = await ann.eval(`scrollY`);
  check(y0 > 100, "scrolled down", y0);
  const hist0 = await ann.eval(`history.length`);

  step("Save: the page in place, where she was; 'Saved.' top right; the address its own");
  await submitAndWait(ann, saveCurrency("EUR"), "saved");
  const at = await ann.eval(`({ stay: window.__stay, y: scrollY, search: location.search, path: location.pathname, hist: history.length, code: document.querySelector('[name="currency"]').value })`);
  check(at.stay === 1, "not loaded again: the same page", at);
  check(Math.abs(at.y - y0) <= 2, "where she was — not the top", { y0, at });
  check(at.path === "/admin" && at.search === "", "the address its own: no one-time 'saved'", at);
  check(at.hist === hist0, "no new history entry: Back goes where it did", { hist0, at });
  check(at.code === "EUR", "the saved value shown", at);
  let t = await toast(ann);
  check(t && t.text === "Saved" && !t.error, "said in its corner", t);
  check(t.top <= 40 && t.w - t.right <= 40, "top right on a computer (its 16 px, the scrollbar)", t);
  check((await ann.eval(`!document.querySelector("main .admin-ok")`)) === true, "said once: not in the page too");
  await ann.waitFor(`!document.querySelector(".admin-toast")`, "'Saved.' fades", 12000);

  step("a code that isn't one: said in its corner, red — and kept in the page");
  await submitAndWait(ann, saveCurrency("ZZZ"), "refused");
  t = await toast(ann);
  check(t && t.error && t.text === "Not a currency code — pick one from the list.", "the error in its corner", t);
  check((await ann.eval(`(document.querySelector("main [data-result]") || {}).textContent`)) === t.text, "and in the page", t);
  check((await ann.eval(`window.__stay === 1 && !location.search`)) === true, "in place; the address its own");

  // (2026-12-31) the page put in place takes the open list's "open" mark off:
  // the list gone, the page behind it still locked
  step("the languages open as a save lands: still open, its search kept; closed, the page answers again");
  const sheet = () =>
    ann.eval(`(() => { const s = document.getElementById("lang-sheet"); return { open: s.open, modal: !!document.querySelector("dialog:modal"), search: document.getElementById("lang-search").value, rows: Array.from(document.getElementById("lang-list").children).filter((r) => r.getBoundingClientRect().height > 0).map((r) => r.textContent.trim()).join() }; })()`);
  // what a real press at the picker's middle would reach
  const reach = () =>
    ann.eval(`(() => { const b = document.getElementById("admin-lang"); b.scrollIntoView({ block: "center" }); const r = b.getBoundingClientRect(); const e = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return !!e && (e === b || b.contains(e)); })()`);
  await ann.click("admin-lang");
  await ann.eval(`(() => { const s = document.getElementById("lang-search"); s.value = "espanol"; s.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  const open = await sheet();
  check(open.open && open.modal && open.rows === "Español", "open, searched", open);
  await submitAndWait(ann, saveCurrency("USD"), "saved behind it");
  const still = await sheet();
  check(JSON.stringify(still) === JSON.stringify(open), "as it was", { open, still });
  await submitAndWait(ann, saveCurrency("ZZZ"), "refused behind it");
  const again = await sheet();
  check(JSON.stringify(again) === JSON.stringify(open), "as it was, the save refused", { open, again });
  await submitAndWait(ann, saveCurrency("USD"), "saved again behind it");
  await ann.key("Escape");
  await ann.waitFor(`!document.querySelector("dialog:modal") && !document.getElementById("lang-sheet").open`, "Esc closes it", 5000);
  check(await reach(), "the page answers again");
  await ann.click("admin-lang");
  const back = await sheet();
  check(back.open && back.search === "" && back.rows.split(",").length > 40, "opened again after a save: every language, the search empty", back);
  check((await ann.eval(`(() => { const l = document.getElementById("lang-list").getBoundingClientRect(), n = document.querySelector('#lang-list [aria-current="true"]').getBoundingClientRect(); return n.top >= l.top && n.bottom <= l.bottom; })()`)), "the one in use in view");
  // (past a double press's time: its second one is never taken as beside it)
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 700))`);
  await ann.tapAt(5, 5);
  await ann.waitFor(`!document.querySelector("dialog:modal")`, "a tap beside it closes it", 5000);

  step("the page's parts started again once — not once per save");
  // (each live poller asks once when the tab is seen again — the Page
  // Visibility API: twice the asks would be a part left running)
  await submitAndWait(ann, saveCurrency("USD"), "saved again");
  const w0 = await asks(ann, "/admin/waiting");
  const s0 = await asks(ann, "/admin/stats");
  await ann.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(`performance.getEntriesByType("resource").filter((r) => new URL(r.name).pathname === "/admin/stats").length > ${s0} && performance.getEntriesByType("resource").filter((r) => new URL(r.name).pathname === "/admin/waiting").length > ${w0}`, "asked", 10000);
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 1500))`);
  const asked = { waiting: (await asks(ann, "/admin/waiting")) - w0, stats: (await asks(ann, "/admin/stats")) - s0 };
  check(asked.waiting === 1 && asked.stats === 1, "each asked once", asked);

  // (review round 3) half typed elsewhere while a save is on its way: kept
  // in the page put in place, the field still the one she's in; the form
  // sent shows what the server saved
  step("typing elsewhere kept through a save; the field still hers");
  await submitAndWait(ann, `(() => {
    const name = document.querySelector('form[action="/admin/look/name"] input[name="name"]');
    name.focus(); name.value = "Typed, not saved";
    ${saveCurrency("CAD")};
  })()`, "saved while typing");
  const kept = await ann.eval(`(() => { const name = document.querySelector('form[action="/admin/look/name"] input[name="name"]'); return { value: name.value, focused: document.activeElement === name, code: document.querySelector('[name="currency"]').value }; })()`);
  check(kept.value === "Typed, not saved" && kept.focused && kept.code === "CAD", "what she typed and where: kept; the save shown", kept);
  await ann.goto(`${BASE}/admin`);

  // (review round 4) what the server says wins over what's carried:
  // another admin's change to a list she never touched; the form she sent
  // (its value the server's, "  Northside   Cabs " kept as the server keeps
  // it); "Back to the default" over the name typed before it; a choice she
  // made and didn't save — kept, what it stood on unchanged
  step("carried only what she changed, over what the server still has");
  const otherAdmin = (path, fields) =>
    ann.eval(`fetch(${JSON.stringify(path)}, { method: "POST", credentials: "same-origin", headers: { "content-type": "application/x-www-form-urlencoded" }, body: new URLSearchParams(Object.assign({ _csrf_token: document.querySelector('input[name="_csrf_token"]').value }, ${JSON.stringify(fields)})) }).then((r) => r.ok)`);
  check(await otherAdmin("/admin/currency", { currency: "EUR" }), "another admin: EUR");
  await submitAndWait(ann, `(() => { const r = [...document.querySelectorAll('form[action="/admin/approval"] input[name="mode"]')].find((x) => !x.checked); r.checked = true; const f = document.querySelector('form[action="/admin/look/name"]'); f.querySelector('[name="name"]').value = "Northside Cabs"; f.requestSubmit(f.querySelector('button[type="submit"]')); })()`, "name saved");
  const after = await ann.eval(`({ code: document.querySelector('[name="currency"]').value, mode: [...document.querySelectorAll('form[action="/admin/approval"] input[name="mode"]')].filter((x) => x.checked !== x.defaultChecked).length })`);
  check(after.code === "EUR", "a list she never touched: the server's (another admin's EUR)", after);
  await submitAndWait(ann, `(() => { const c = document.querySelector('[name="currency"]'); c.value = "JPY"; const f = document.querySelector('form[action="/admin/look/name"]'); f.requestSubmit(f.querySelector('button[type="submit"]')); })()`, "saved: a currency picked, not saved");
  check((await ann.eval(`document.querySelector('[name="currency"]').value`)) === "JPY", "a currency she picked, unsaved: still hers");
  // (review round 5) …through a search in the list (a refill: its saved
  // option added selected unselected her pick), and through a second save
  // (her pick taken for the saved one); another admin's change still wins
  // (a pick that sorts before the saved one — Afghan Afghani before Euro:
  // the saved option, added after it already selected, took the choice)
  check((await ann.eval(`(() => { const c = document.querySelector('[name="currency"]'); c.value = "AFN"; const s = document.getElementById("currency-search"); s.value = "a"; s.dispatchEvent(new Event("input")); const v = c.value; s.value = ""; s.dispatchEvent(new Event("input")); const w = c.value; c.value = "JPY"; return v + "/" + w; })()`)) === "AFN/AFN", "a search in the list: her pick kept");
  await submitAndWait(ann, `(() => { const f = document.querySelector('form[action="/admin/look/name"]'); f.requestSubmit(f.querySelector('button[type="submit"]')); })()`, "saved again: the pick still unsaved");
  check((await ann.eval(`document.querySelector('[name="currency"]').value`)) === "JPY", "a second save: her pick still hers");
  check(await otherAdmin("/admin/currency", { currency: "GBP" }), "another admin: GBP");
  await submitAndWait(ann, `(() => { const f = document.querySelector('form[action="/admin/look/name"]'); f.requestSubmit(f.querySelector('button[type="submit"]')); })()`, "saved: the currency moved meanwhile");
  check((await ann.eval(`document.querySelector('[name="currency"]').value`)) === "GBP", "what it stood on moved: the server's GBP");
  check(after.mode === 2, "a choice she made, unsaved: still hers", after);
  // (…until what it stood on moves: another admin sets the mode — hers,
  // unsaved, gives way to the server's)
  const picked = await ann.eval(`[...document.querySelectorAll('form[action="/admin/approval"] input[name="mode"]')].find((x) => x.checked).value`);
  const theirs = await ann.eval(`[...document.querySelectorAll('form[action="/admin/approval"] input[name="mode"]')].map((x) => x.value).find((v) => v !== ${JSON.stringify(picked)} && v !== [...document.querySelectorAll('form[action="/admin/approval"] input[name="mode"]')].find((x) => x.defaultChecked).value)`);
  check(await otherAdmin("/admin/approval", { mode: theirs }), "another admin: the mode", theirs);
  await submitAndWait(ann, saveCurrency("EUR"), "saved: the mode moved meanwhile");
  check((await ann.eval(`[...document.querySelectorAll('form[action="/admin/approval"] input[name="mode"]')].find((x) => x.checked).value`)) === theirs, "the mode moved: the server's, not her unsaved pick", { picked, theirs });
  await submitAndWait(ann, `(() => { const f = document.querySelector('form[action="/admin/look/name"]'); f.querySelector('[name="name"]').value = "  Northside   Cabs "; f.requestSubmit(f.querySelector('button[type="submit"]')); })()`, "name saved again");
  check((await ann.eval(`document.querySelector('form[action="/admin/look/name"] [name="name"]').value`)) === "Northside Cabs", "the form sent: as the server keeps it");
  const resetName = `(() => { const f = [...document.querySelectorAll('form[action="/admin/look/reset"]')].find((x) => x.querySelector('input[name="what"]').value === "name"); f.requestSubmit(f.querySelector('button[type="submit"]')); })()`;
  await submitAndWait(ann, resetName, "name back to the default (first)");
  await submitAndWait(ann, `(() => {
    document.querySelector('form[action="/admin/look/name"] [name="name"]').value = "Foo";
    const f = [...document.querySelectorAll('form[action="/admin/look/reset"]')].find((x) => x.querySelector('input[name="what"]').value === "name");
    f.requestSubmit(f.querySelector('button[type="submit"]'));
  })()`, "name back to the default");
  const reset = await ann.eval(`({ name: document.querySelector('form[action="/admin/look/name"] [name="name"]').value, card: document.getElementById("share-title").textContent })`);
  check(reset.name !== "Foo" && reset.card !== "Foo", "'Back to the default': never the name typed before it", reset);
  await ann.goto(`${BASE}/admin`);

  // (review round 5) a save the server refuses: what was typed in that
  // form stays (a link to the wrong site: every box she filled, kept)
  step("a save refused: her typing in it kept");
  const links = await ann.eval(`[...document.querySelectorAll('form[action="/admin/links"] input[type="url"], form[action="/admin/links"] input[type="text"]')].map((i) => i.name).slice(0, 2)`);
  await submitAndWait(ann, `(() => { const f = document.querySelector('form[action="/admin/links"]'); f.querySelector('[name="${links[0]}"]').value = "https://example.com/not-this-site"; f.querySelector('[name="${links[1]}"]').value = "https://example.org/also"; f.requestSubmit(f.querySelector('button[type="submit"]')); })()`, "links refused");
  const refusedLinks = await ann.eval(`({ error: !!document.querySelector(".admin-toast-error"), a: document.querySelector('form[action="/admin/links"] [name="${links[0]}"]').value, b: document.querySelector('form[action="/admin/links"] [name="${links[1]}"]').value })`);
  check(refusedLinks.error && refusedLinks.a === "https://example.com/not-this-site" && refusedLinks.b === "https://example.org/also", "refused, said — what she typed still there", refusedLinks);
  await ann.goto(`${BASE}/admin`);

  // (review round 5) the field she's in: its caret where it was, not at
  // the end
  step("the caret kept where it was");
  await submitAndWait(ann, `(() => { const n = document.querySelector('form[action="/admin/look/name"] [name="name"]'); n.focus(); n.value = "Northside Cabs!"; n.setSelectionRange(3, 3); ${saveCurrency("CHF")}; })()`, "saved while editing mid-word");
  check((await ann.eval(`(() => { const n = document.querySelector('form[action="/admin/look/name"] [name="name"]'); return document.activeElement === n && n.selectionStart === 3 && n.selectionEnd === 3; })()`)) === true, "the caret where it was");

  // (review round 5) a real click landing just after the page was put in
  // place (a double-click's second — the next row now under the pointer):
  // nothing sent; a moment later, sent. (The menu's settle time widened
  // for the test, then narrowed: the same rule, measured)
  step("a click just after the page changed: not sent; a moment later: sent");
  await ann.goto(`${BASE}/admin`);
  const btnAt = await ann.eval(`(() => { const b = document.querySelector('form[action="/admin/currency"] button[type="submit"]'); b.scrollIntoView({ block: "center" }); const r = b.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
  await submitAndWait(ann, saveCurrency("USD"), "saved");
  // (3 s, and the click past the script's own 500 ms: only a script that
  // reads the menu's word stops it — round 7)
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "3000"), true)`);
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 1000))`);
  const cur0 = await asks(ann, "/admin/currency");
  const landed0 = await ann.eval(LANDED);
  await ann.tapAt(btnAt.x, btnAt.y);
  // (round 10: a send shows at once — a slow one wasn't counted yet by the
  // time the count was read)
  check((await ann.eval(`document.documentElement.classList.contains("admin-sending")`)) === false, "a click just after: no send begun");
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 800))`);
  check((await asks(ann, "/admin/currency")) === cur0 && (await ann.eval(LANDED)) === landed0, "a click just after: not sent, nothing landed");
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "1"), true)`);
  const landed = await ann.eval(LANDED);
  await ann.tapAt(btnAt.x, btnAt.y);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(landed)}`, "a click a moment later: sent", 10000);

  // (round 7) a double tap's second finger down while the first save is on
  // its way, lifted once the page has landed: its click comes at the lift,
  // on whatever is there now — the same Save, or on People a Lift ban
  // where Ban was. Not sent
  step("a finger down while a save is on its way, lifted after the page lands: not sent");
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "500"), true)`);
  const btn2 = await ann.eval(`(() => { const b = document.querySelector('form[action="/admin/currency"] button[type="submit"]'); b.scrollIntoView({ block: "center" }); const r = b.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
  const heldSave = await ann.holdRequests("*/admin/currency");
  const was = await ann.eval(LANDED);
  const asked0 = await asks(ann, "/admin/currency");
  await ann.eval(`(${saveCurrency("EUR")}, true)`);
  await ann.waitFor(`document.documentElement.classList.contains("admin-sending")`, "on its way");
  const finger = await ann.fingerDown(btn2.x, btn2.y);
  await heldSave.release();
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(was)}`, "landed", 10000);
  const lift = await finger.up();
  // (the lift was a tap — a click came of it: else this step proves nothing,
  // round 8)
  check(lift.clicked === true, "the held finger's lift: a click", lift);
  // (round 10: a send shows at once — the count below alone missed a slow one)
  check((await ann.eval(`document.documentElement.classList.contains("admin-sending")`)) === false, "the held finger's lift: no send begun");
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 1500))`);
  check((await asks(ann, "/admin/currency")) - asked0 === 1, "the save sent once; the held finger's lift sent nothing", { asked0, now: await asks(ann, "/admin/currency"), lift });

  // (round 9) a tap begun while a save was on its way that then failed —
  // "Couldn't reach", the page as it was, nothing under the finger changed:
  // the tap is the admin's, sent (only a page put in place makes it stale)
  step("a tap begun during a save that failed: sent");
  const failing = await ann.holdRequests("*/admin/currency");
  const was4 = await ann.eval(LANDED);
  await ann.eval(`(${saveCurrency("EUR")}, true)`);
  await ann.waitFor(`document.documentElement.classList.contains("admin-sending")`, "on its way");
  const tapping = await ann.fingerDown(btn2.x, btn2.y);
  await failing.fail();
  await ann.waitFor(`!document.documentElement.classList.contains("admin-sending")`, "failed, released", 10000);
  check((await ann.eval(LANDED)) === was4, "the page not put in place");
  const tapped = await tapping.up();
  check(tapped.clicked === true, "the lift: a click", tapped);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(was4)}`, "the tap: sent", 10000);

  // (round 8) a press during a save that became a scroll — no click — then
  // the keyboard's Go/Enter in a field once the page has landed: a save of
  // its own, sent (the guard is a pointer's click's, never the keyboard's)
  step("a press that became a scroll during a save, then Enter in a field: sent");
  const heldScroll = await ann.holdRequests("*/admin/currency");
  const was2 = await ann.eval(LANDED);
  const asked1 = await asks(ann, "/admin/currency");
  await ann.eval(`(${saveCurrency("USD")}, true)`);
  await ann.waitFor(`document.documentElement.classList.contains("admin-sending")`, "on its way");
  const scroll = await ann.fingerDown(btn2.x, btn2.y);
  await scroll.cancel();
  await heldScroll.release();
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(was2)}`, "landed", 10000);
  const was3 = await ann.eval(LANDED);
  // (the search box — a text field, as a phone's Go is pressed in — not the
  // list: Enter in a list box submits in Chrome only; round 9)
  await ann.eval(`(() => { const i = document.getElementById("currency-search"); i.hidden = false; i.focus(); return true; })()`);
  await ann.key("Enter");
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(was3)}`, "Enter: sent", 10000);
  check((await asks(ann, "/admin/currency")) - asked1 === 2, "the save, then Enter's own", { asked1, now: await asks(ann, "/admin/currency") });

  step("the color saved: the page in the new color at once (the head's own link)");
  await submitAndWait(ann, `(() => { const f = document.querySelector('form[action="/admin/look/accent"]'); f.querySelector('[name="accent"]').value = "#4fc3f7"; f.requestSubmit(f.querySelector('button[type="submit"]')); })()`, "color saved");
  check((await ann.eval(`document.querySelector('link[href^="/brand.css"]').getAttribute("href")`)).includes("4fc3f7"), "the new color's stylesheet", { toast: await toast(ann), link: await ann.eval(`document.querySelector('link[href^="/brand.css"]').getAttribute("href")`) });

  step("Back: never the save again — the page before");
  const before = await ann.eval(`history.length`);
  check(before === hist0, "still one entry for Home", { before, hist0 });

  // (review round 1) a page come by the browser's own way with what came
  // of an action (another page's answer): said in its corner, the address
  // cleaned — the list's Refresh (in place) never says it again; and a
  // page that says nothing puts the last word away
  step("a page loaded with its result: said once; Refresh never again");
  await ann.goto(`${BASE}/admin/reports?done=dismissed`);
  t = await toast(ann);
  check(t && t.text === "Dismissed" && (await ann.eval(`location.search`)) === "" && (await ann.eval(`!document.querySelector("main .admin-ok")`)), "said in its corner; the address its own", t);
  // (put away first: a Refresh leaves the last word to fade on its own —
  // review round 2 — what's checked is that it isn't said again)
  await ann.eval(`(document.querySelector(".admin-toast").click(), true)`);
  await submitAndWait(ann, `hoodAdmin.go(location.href)`, "refreshed");
  check((await toast(ann)) === null, "Refresh: not said again", await toast(ann));
  // (review round 1) a save whose page says nothing (approvals set to a
  // mode there isn't: the server's own silence) puts the last word away —
  // "Saved." never stands for it
  await ann.goto(`${BASE}/admin`);
  await submitAndWait(ann, saveCurrency("EUR"), "saved");
  check(((await toast(ann)) || {}).text === "Saved", "the last word: Saved");
  await submitAndWait(ann, `(() => { const f = document.querySelector('form[action="/admin/approval"]'); const r = f.querySelector('input[name="mode"]'); r.value = "nonesuch"; r.checked = true; f.requestSubmit(f.querySelector('button[type="submit"]')); })()`, "said nothing");
  check((await toast(ann)) === null, "a save that says nothing: the last word put away", await toast(ann));

  // (review round 1) a picture's upload is a send too: while it's on its
  // way no form is sent (nothing put in place under it); a page asked
  // again meanwhile is asked once it's done — never dropped
  step("one send at a time with a picture's upload; a Refresh meanwhile comes after it");
  await ann.goto(`${BASE}/admin`);
  const posts0 = await asks(ann, "/admin/currency");
  check((await ann.eval(`hoodAdmin.begin()`)) === true, "the upload's turn");
  await ann.eval(`(document.querySelector('form[action="/admin/currency"]').requestSubmit(), hoodAdmin.go(location.href), true)`);
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 800))`);
  check((await asks(ann, "/admin/currency")) === posts0 && (await ann.eval(`document.documentElement.getAttribute("data-swaps")`)) === null, "nothing sent or put in place meanwhile");
  // (review round 2) while it's on its way: every save visibly off, the
  // pickers off — never a control that looks ready and does nothing; a
  // file picked anyway isn't sent; another trip stopping (a menu link, the
  // browser's Stop) never releases a send in place
  const held = await ann.eval(`(() => {
    const btn = document.querySelector('form[action="/admin/currency"] button[type="submit"]');
    const logo = document.getElementById("logo-file");
    navigation.dispatchEvent(new ErrorEvent("navigateerror", { message: "aborted" }));
    return { off: getComputedStyle(btn).pointerEvents === "none" && Number(getComputedStyle(btn).opacity) < 1, picker: logo.disabled, still: hoodAdmin.begin() === false };
  })()`);
  check(held.off && held.picker && held.still, "everything off while it's on its way; still held after another trip stopped", held);
  const logos0 = await asks(ann, "/admin/look/logo");
  await ann.eval(`(async () => {
    const c = document.createElement("canvas"); c.width = 64; c.height = 64; c.getContext("2d").fillRect(0, 0, 64, 64);
    const b = await new Promise((ok) => c.toBlob(ok, "image/png"));
    const dt = new DataTransfer(); dt.items.add(new File([b], "logo.png", { type: "image/png" }));
    const input = document.getElementById("logo-file"); input.files = dt.files; input.dispatchEvent(new Event("change"));
    return true;
  })()`);
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 800))`);
  check((await asks(ann, "/admin/look/logo")) === logos0, "a file picked while a save is on its way: not sent");
  await submitAndWait(ann, `hoodAdmin.end()`, "asked after it");
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 800))`);
  check((await asks(ann, "/admin/look/logo")) === logos0, "…still not sent once it's done");
  check((await ann.eval(`(() => { const btn = document.querySelector('form[action="/admin/currency"] button[type="submit"]'); return getComputedStyle(btn).pointerEvents !== "none" && !document.getElementById("logo-file").disabled; })()`)) === true, "on again once it's done");

  // (review round 1) no answer within the menu's limit: the save may have
  // been made all the same — never "Couldn't reach" for a slow answer; the
  // page as the server has it now
  step("a save past its limit: the page loaded again — never 'Couldn't reach'");
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-save-ms", "1"), true)`);
  const slow = await ann.eval(`performance.timeOrigin`);
  await ann.eval(`(${saveCurrency("GBP")}, true)`);
  await ann.waitFor(`performance.timeOrigin !== ${slow} && document.readyState !== "loading"`, "loaded again", 10000);
  check((await ann.eval(`!document.querySelector(".admin-toast-error")`)) === true, "nothing said that may not be so");
  // (review round 3) …and that page's trip stopped (the browser's Stop —
  // the navigation cancelled here): the panel not left busy for good
  const stayAt = await ann.eval(`performance.timeOrigin`);
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-save-ms", "1"), navigation.addEventListener("navigate", (e) => { if (!e.hashChange) e.preventDefault(); }, { once: true }), navigation.addEventListener("navigateerror", () => { window.__stopped = true; }, { once: true }), true)`);
  await ann.eval(`(${saveCurrency("GBP")}, true)`);
  await ann.waitFor(`!document.documentElement.classList.contains("admin-sending")`, "not left busy", 10000);
  // (review round 4: the trip really stopped — the page never left)
  check((await ann.eval(`window.__stopped === true && performance.timeOrigin === ${stayAt}`)) === true, "the trip stopped, the page as it was");
  check((await ann.eval(`(() => { const ok = hoodAdmin.begin(); if (ok) hoodAdmin.end(); return ok; })()`)) === true, "ready for the next save");
  await ann.goto(`${BASE}/admin`);

  // (review round 2) the answer came, its body then cut off: the save was
  // made — the page as the server has it, never "Couldn't reach" (a fetch
  // of the page's own stood in: its answer, then a dropped body)
  step("an answer cut off after it came: the page loaded again — never 'Couldn't reach'");
  await ann.goto(`${BASE}/admin`);
  const cutAt = await ann.eval(`performance.timeOrigin`);
  await ann.eval(`(() => { const real = fetch; window.fetch = (u, o) => (o && o.method === "POST") ? real(u, o).then((r) => ({ redirected: r.redirected, url: r.url, status: r.status, ok: r.ok, text: () => Promise.reject(new TypeError("network error")) })) : real(u, o); return true; })()`);
  await ann.eval(`(${saveCurrency("EUR")}, true)`);
  await ann.waitFor(`performance.timeOrigin !== ${cutAt} && document.readyState !== "loading"`, "loaded again", 10000);
  check((await ann.eval(`!document.querySelector(".admin-toast-error")`)) === true, "nothing said that isn't so");

  // (review round 2) a picture saved, then its page busy: "Saved." still
  // said — the browser loads the page it asked for, its words kept
  step("a picture saved, its page then busy: 'Saved.' still said");
  const savedAt = await ann.eval(`performance.timeOrigin`);
  await ann.eval(`(() => { const real = fetch; window.fetch = (u, o) => (!o || !o.method || o.method === "GET") && String(u).includes("saved=look") ? Promise.resolve(new Response("busy", { status: 503 })) : real(u, o); return true; })()`);
  await ann.eval(`(async () => {
    const c = document.createElement("canvas"); c.width = 64; c.height = 64; c.getContext("2d").fillRect(0, 0, 64, 64);
    const b = await new Promise((ok) => c.toBlob(ok, "image/png"));
    const dt = new DataTransfer(); dt.items.add(new File([b], "logo.png", { type: "image/png" }));
    const input = document.getElementById("logo-file"); input.files = dt.files; input.dispatchEvent(new Event("change"));
    return true;
  })()`);
  await ann.waitFor(`performance.timeOrigin !== ${savedAt} && document.readyState !== "loading" && !!document.querySelector(".admin-toast")`, "the page loaded, said", 20000);
  t = await toast(ann);
  check(t && t.text === "Saved" && !t.error, "the picture's 'Saved.' said", t);

  step("on a phone: 'Saved.' at the bottom, just above the menu");
  await ann.phone(390, 800);
  await ann.goto(`${BASE}/admin`);
  // (review round 1: Malayalam, Hungarian labels wrap — the bar taller)
  // (a sheet of the page's own — it stays through the swap)
  await ann.eval(`(() => { const sheet = new CSSStyleSheet(); sheet.replaceSync("nav.admin-nav { padding-top: 40px; }"); document.adoptedStyleSheets = [sheet]; return true; })()`);
  await submitAndWait(ann, saveCurrency("EUR"), "saved on a phone");
  t = await toast(ann);
  const navTop = await ann.eval(`document.querySelector("nav.admin-nav").getBoundingClientRect().top`);
  check(t && t.text === "Saved" && t.bottom <= navTop && t.bottom > navTop - 60, "just above the menu's bar", { t, navTop });
  check(Math.abs((t.left + t.right) / 2 - t.w / 2) <= 2, "in the middle", t);
  // (review round 2) turned sideways while it shows (a big phone: the
  // computer's layout): its corner, its own height — never stretched
  await ann.desktop(1000, 700);
  await ann.eval(`new Promise((ok) => requestAnimationFrame(() => ok(true)))`);
  const turned = await toast(ann);
  check(turned && turned.bottom - turned.top < 120 && turned.top <= 40, "turned sideways: still its own size, in its corner", turned);
  // (review round 3) on a phone, typing in a box (its keyboard up): said at
  // the top — never placed under a keyboard the page can't measure
  await ann.phone(390, 800);
  await ann.goto(`${BASE}/admin`);
  await submitAndWait(ann, `(() => { document.querySelector('form[action="/admin/look/name"] input[name="name"]').focus(); ${saveCurrency("USD")}; })()`, "saved while typing on a phone");
  const typingToast = await toast(ann);
  check(typingToast && typingToast.top <= 60, "typing: said at the top", typingToast);
  await ann.normalView();

  // (hunt 2) the sheet gone at the first press, the second reached what was
  // behind it: a Save, sent
  step("Cancel pressed twice: a Save right behind it isn't sent");
  await ann.goto(`${BASE}/admin`);
  await ann.click("admin-lang");
  const spot = await ann.eval(`(() => {
    const r = document.getElementById("lang-cancel").getBoundingClientRect();
    const f = document.createElement("form");
    f.method = "post"; f.action = "/admin/currency"; f.id = "behind";
    f.style.position = "fixed"; f.style.left = r.left + "px"; f.style.top = r.top + "px";
    const b = document.createElement("button");
    b.style.width = r.width + "px"; b.style.height = r.height + "px"; b.style.margin = 0;
    f.append(b); document.body.append(f);
    window.__sent = 0; window.__reached = 0;
    b.addEventListener("click", () => window.__reached++);
    // (after the page's own guard, which has the say — and never really sent)
    window.addEventListener("submit", (e) => { if (!e.defaultPrevented) window.__sent++; e.preventDefault(); });
    return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
  })()`);
  // (there a while, as a page's own: one just come on screen is guarded)
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 1200))`);
  const swaps0 = await ann.eval(LANDED);
  const behind0 = await asks(ann, "/admin/currency");
  await ann.doubleClick(spot.x, spot.y);
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 800))`);
  const twice = { reached: await ann.eval(`window.__reached`), sent: await ann.eval(`window.__sent`), posts: (await asks(ann, "/admin/currency")) - behind0, same: (await ann.eval(LANDED)) === swaps0 };
  check(twice.reached === 1 && twice.sent === 0 && twice.posts === 0 && twice.same, "the second press reached the Save, and sent nothing", twice);

  step("a language picked on People: that page again, in it; then back");
  await ann.goto(`${BASE}/admin/people`);
  // (People's search landing starts the page's parts again: the open list
  // jumped back to the language in use)
  await ann.click("admin-lang");
  const at0 = await ann.eval(`(() => { const l = document.getElementById("lang-list"); l.scrollTop = 1200; return l.scrollTop; })()`);
  await ann.eval(`(hoodAdmin.start(), true)`);
  check(Math.abs((await ann.eval(`document.getElementById("lang-list").scrollTop`)) - at0) < 2, "the parts started again: the open list where it was", at0);
  await ann.click("lang-cancel");
  for (const [tag, name] of [["es", "Español"], ["en", "English"]]) {
    await ann.click("admin-lang");
    await ann.eval(`(document.querySelector('#lang-list [data-tag="${tag}"]').click(), true)`);
    await ann.waitFor(`document.readyState === "complete" && document.documentElement.lang === "${tag}" && location.pathname === "/admin/people" && document.getElementById("admin-lang").textContent === "${name}"`, `People in ${name}`, 15000);
  }
});
