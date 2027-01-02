// The app updated under an open admin page (adminnewversion), its other
// saves: a ban, a picture, an admin removed — each made once, then the new
// page; a new report, its number, the list's own bar and the version's all
// at once; a tab in the background; Back to an old page.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";
const look = (p) => p.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
const SHOWN = `(() => { const b = document.getElementById("admin-new"); return !!b && !b.hidden && b.getClientRects().length > 0; })()`;
const VERSION = `document.querySelector("nav.admin-nav").dataset.version`;
const FRESH = `window.__stay !== 1 && document.readyState === "complete" && !!document.querySelector("nav.admin-nav")`;
const stay = (p) => p.eval(`(window.__stay = 1, true)`);

async function becomeAdmin(p, name) {
  const code = await serverAsk("admin_link");
  await p.goto(`${BASE}/admin/claim?code=${code}`);
  const r = await p.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}, admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, `${name}: made admin`, r);
}

await journey("adminnewversion2: from a page older than the running app — ban, picture, remove an admin, a new report, Back", async (browser) => {
  await server("admin_reset");
  await server("admin_build one");
  const bo = await browser.person("BT-Nv2Bo");
  const cy = await browser.person("BT-Nv2Cy");
  const ids = [await cy.id(), await bo.id()];
  const ann = await browser.person("BT-Nv2Ann");
  await becomeAdmin(ann, "BT-Nv2Ann");
  const cleo = await browser.person("BT-Nv2Cleo");
  await becomeAdmin(cleo, "BT-Nv2Cleo");

  step("a report comes as the app is updated, Reports open: its number, 'This list has changed.' and the new version, all said — nothing reloaded");
  await ann.goto(`${BASE}/admin/reports`);
  await stay(ann);
  await server("admin_build two");
  await server(`report ${ids[0]} ${ids[1]}`);
  await look(ann);
  await ann.waitFor(SHOWN, "the version's bar", 10000);
  const both = await ann.eval(`({ list: !document.querySelector(".admin-changed").hidden, n: [...document.querySelectorAll(".admin-badge")].map((b) => b.textContent.trim()), stay: window.__stay === 1 })`);
  check(both.list && both.stay && both.n.length === 2 && both.n.every((n) => n === "1"), "the list's bar; 1 in the menu and on the tab", both);
  check(
    await ann.eval(`(() => { const a = document.getElementById("admin-new").getBoundingClientRect(), b = document.querySelector(".admin-changed").getBoundingClientRect(); return a.top >= b.bottom || b.top >= a.bottom; })()`),
    "the two bars apart"
  );

  step("the list's own Refresh: the new page whole, the report in it");
  await ann.eval(`(document.querySelector(".admin-changed button").click(), true)`);
  await ann.waitFor(FRESH, "the new page", 15000);
  check((await ann.eval(VERSION)) === "two" && (await ann.eval(`document.body.innerText`)).includes("BT-Nv2Bo"), "two, the report there");

  step("a ban from an old People page: made once, then the new page, its person banned");
  await ann.goto(`${BASE}/admin/people?q=BT-Nv2Bo`);
  await stay(ann);
  await server("admin_build three");
  const bans = await ann.holdRequests([`${BASE}/admin/people/ban`]);
  await ann.eval(`(document.querySelector(".admin-ban summary").click(), document.querySelector('.admin-ban textarea[name="reason"]').value = "Spam", document.querySelector(".admin-ban form").requestSubmit(), true)`);
  const t0 = Date.now();
  while (bans.count(`${BASE}/admin/people/ban`) < 1 && Date.now() - t0 < 10000) await new Promise((r) => setTimeout(r, 50));
  await bans.release();
  await ann.waitFor(FRESH, "the new page", 15000);
  check(bans.count(`${BASE}/admin/people/ban`) === 1, "sent once", bans.count(`${BASE}/admin/people/ban`));
  const after = await ann.eval(`({ v: ${VERSION}, q: new URL(location.href).searchParams.get("q"), text: document.body.innerText })`);
  check(after.v === "three" && after.q === "BT-Nv2Bo" && after.text.includes("Lift ban"), "banned; her search kept", after);

  step("a picture from an old Home page: saved, then the new page with it");
  await ann.goto(`${BASE}/admin`);
  const logo0 = await ann.eval(`document.getElementById("logo-current").getAttribute("src")`);
  await stay(ann);
  await server("admin_build four");
  await ann.eval(`(async () => {
    const c = document.createElement("canvas"); c.width = c.height = 64; const x = c.getContext("2d"); x.fillStyle = "#c02"; x.fillRect(0, 0, 64, 64);
    const b = await new Promise((r) => c.toBlob(r, "image/png"));
    const dt = new DataTransfer(); dt.items.add(new File([b], "logo.png", { type: "image/png" }));
    const i = document.getElementById("logo-file"); i.files = dt.files; i.dispatchEvent(new Event("change")); return true;
  })()`);
  await ann.waitFor(FRESH, "the new page", 20000);
  check((await ann.eval(VERSION)) === "four" && (await ann.eval(`document.getElementById("logo-current").getAttribute("src")`)) !== logo0, "the new version, the new logo");

  step("a page in the background: nothing asked there; told as she comes back to it");
  await stay(ann);
  await ann.eval(`(Object.defineProperty(document, "hidden", { configurable: true, get: () => true }), document.dispatchEvent(new Event("visibilitychange")), true)`);
  await server("admin_build five");
  await new Promise((r) => setTimeout(r, 1000));
  check(!(await ann.eval(SHOWN)), "hidden: nothing");
  await ann.eval(`(delete document.hidden, document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(SHOWN, "back: told", 10000);
  check(await ann.eval(`window.__stay === 1`), "not reloaded");

  step("another admin removed from an old Admins page: once, then the new page without them");
  await ann.goto(`${BASE}/admin/admins`);
  await stay(ann);
  await server("admin_build six");
  await ann.eval(`([...document.querySelectorAll(".admin-person")].find((r) => r.innerText.includes("Cleo")).querySelector("form button").click(), true)`);
  await ann.waitFor(FRESH, "the new page", 15000);
  check((await ann.eval(VERSION)) === "six" && !(await ann.eval(`document.querySelector("main").innerText`)).includes("BT-Nv2Cleo"), "Cleo removed");

  step("a tap meant for what was under it as it comes up: nothing — the typing kept; a moment later: reloads");
  await ann.goto(`${BASE}/admin`);
  await stay(ann);
  const name = `document.querySelector('form[action="/admin/look/name"] [name="name"]')`;
  await ann.eval(`(${name}.value = "Half typed", hoodAdmin.newer("x"), true)`);
  const at = await ann.eval(`(() => { const r = document.getElementById("admin-new").getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; })()`);
  // (its half a second made longer: a busy PC's tap can come late)
  const settle = (ms) => ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", ${ms}), true)`);
  await settle(8000);
  await ann.eval(`(hoodAdmin.newer(${VERSION}), hoodAdmin.newer("x"), true)`);
  await ann.tapAt(at[0], at[1]);
  await new Promise((r) => setTimeout(r, 700));
  await settle(1);
  check((await ann.eval(`window.__stay === 1 && ${name}.value`)) === "Half typed", "kept");

  step("a save on its way: the bar waits for it");
  await ann.eval(`(document.documentElement.classList.add("admin-sending"), document.getElementById("admin-new").click(), true)`);
  await new Promise((r) => setTimeout(r, 400));
  check(await ann.eval(`window.__stay === 1`), "not cut off");
  await ann.eval(`(document.documentElement.classList.remove("admin-sending"), true)`);
  await ann.tapAt(at[0], at[1]);
  await ann.waitFor(FRESH, "a tap of its own: reloaded", 15000);

  step("a currency picked, then the search made narrower — the saved one off the list: still an unsaved pick, kept by another card's save");
  const pick = await ann.eval(`(() => {
    const s = document.getElementById("currency-search"), list = () => document.getElementById("currency-code");
    const type = (w) => { s.value = w; s.dispatchEvent(new Event("input")); };
    type("eur"); list().value = "EUR"; type("(eur");
    return { options: list().options.length, value: list().value, unsaved: hoodAdmin.unsaved() };
  })()`);
  check(pick.value === "EUR" && pick.unsaved === true, "counts as unsaved", pick);
  await stay(ann);
  const swaps = await ann.eval(`document.documentElement.getAttribute("data-swaps")`);
  await server("admin_build six-b");
  await ann.eval(`(document.querySelector('form[action="/admin/look/name"]').requestSubmit(), true)`);
  await ann.waitFor(`document.documentElement.getAttribute("data-swaps") !== ${JSON.stringify(swaps)}`, "the other card saved", 15000);
  check((await ann.eval(`window.__stay === 1 && document.getElementById("currency-code").value`)) === "EUR", "the pick still there");

  step("words typed in People's search while a save is on its way from an old page: kept");
  await ann.goto(`${BASE}/admin/people?q=BT-Nv2Cy`);
  await stay(ann);
  await server("admin_build six-c");
  await ann.eval(`(document.querySelector(".admin-ban summary").click(), document.querySelector('.admin-ban textarea[name="reason"]').value = "Spam", document.querySelector(".admin-ban form").requestSubmit(), (() => { const q = document.querySelector('form.admin-search [name="q"]'); q.focus(); q.value = "BT-Nv2Bo"; q.dispatchEvent(new Event("input", { bubbles: true })); })(), true)`);
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Nv2Bo" || window.__stay !== 1`, "landed", 15000);
  check((await ann.eval(`document.querySelector('form.admin-search [name="q"]').value`)) === "BT-Nv2Bo", "her words kept");

  step("Back to a page from before the update: the new one, or told");
  await ann.goto(`${BASE}/admin/people`);
  await ann.goto(`${BASE}/privacy`);
  await server("admin_build seven");
  await ann.eval(`(history.back(), true)`);
  await ann.waitFor(`location.pathname === "/admin/people" && document.readyState === "complete" && (${VERSION} === "seven" || ${SHOWN})`, "never an old page that doesn't say so", 15000);
  check(ann.errors.length === 0, "no page errors", ann.errors);
  await ann.goto(`${BASE}/admin`);
  await ann.eval(`(document.querySelector('form[action="/admin/look/reset"] input[value="logo"]').closest("form").requestSubmit(), true)`);
  await ann.waitFor(`document.getElementById("logo-current").getAttribute("src") === ${JSON.stringify(logo0)}`, "the logo put back", 15000);
  await server("admin_reset");
});
