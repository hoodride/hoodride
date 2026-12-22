// The admin's history views (next batch, owner OK 2026-12-20 — Mastodon's
// resolved filter on reports, Discourse's review status filter): Reports
// "Open | Resolved", Appeals "Waiting | Decided", People "All | Approved |
// Rejected". Read-only, newest decision first; the switch says which view
// is shown; a search in People keeps its filter as you type.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";

async function becomeAdmin(p, name) {
  const code = await serverAsk("admin_link");
  await p.goto(`${BASE}/admin/claim?code=${code}`);
  const r = await p.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}, admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, `${name}: made admin`, r);
}

const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;
async function submitAndWait(p, js, what) {
  const before = await p.eval(LANDED);
  await p.eval(`(${js}, true)`);
  await p.waitFor(`${LANDED} !== ${JSON.stringify(before)} && document.readyState !== "loading"`, what, 15000);
}

const shown = `(document.querySelector("nav.admin-views a[aria-current=page]") || {}).textContent`;
const names = `[...document.querySelectorAll("ul.admin-people > li .admin-person-text > strong")].map((s) => s.textContent.trim())`;

await journey("adminhistory: Resolved reports, Decided appeals, People's Approved and Rejected", async (browser) => {
  await server("history Hy");
  const ann = await browser.person("BT-HyAnn");
  await becomeAdmin(ann, "BT-HyAnn");

  step("Reports: Open first; a tap on Resolved shows what was decided — read-only");
  await ann.goto(`${BASE}/admin/reports`);
  check((await ann.eval(shown)) === "Open", "Open shown first");
  await ann.eval(`(document.querySelector('nav.admin-views a[href$="view=resolved"]').click(), true)`);
  await ann.waitFor(`location.search.includes("view=resolved") && document.readyState === "complete"`, "Resolved opened", 10000);
  check((await ann.eval(shown)) === "Resolved", "Resolved shown");
  check((await ann.eval(names)).includes("HyBo"), "HyBo's dismissed report there", await ann.eval(names));
  const row = await ann.eval(`[...document.querySelectorAll("ul.admin-people > li")].find((li) => li.textContent.includes("HyBo")).textContent`);
  check(row.includes("Dismissed") && row.includes("Rude in chat"), "what was decided, and the report", row);
  check(!(await ann.eval(`!!document.querySelector('form[action="/admin/reports/dismiss"], form[action="/admin/people/ban"]')`)), "nothing to act on");

  step("Appeals: Waiting first; Decided shows the kept ban and the appeal");
  await ann.goto(`${BASE}/admin/appeals`);
  check((await ann.eval(shown)) === "Waiting", "Waiting shown first");
  await ann.goto(`${BASE}/admin/appeals?view=decided`);
  check((await ann.eval(names)).includes("HyKim"), "HyKim's decided appeal there", await ann.eval(names));
  const kim = await ann.eval(`[...document.querySelectorAll("ul.admin-people > li")].find((li) => li.textContent.includes("HyKim")).textContent`);
  check(kim.includes("Ban kept") && kim.includes("I'm sorry"), "the decision and the appeal", kim);

  step("People: Approved, then a search typed — the filter kept, live");
  await ann.goto(`${BASE}/admin/people?view=approved`);
  check((await ann.eval(shown)) === "Approved", "Approved shown");
  const approved = await ann.eval(names);
  check(approved.includes("HyAmy") && !approved.includes("HyTed"), "approved only", approved);
  await ann.eval(`(() => { const i = document.querySelector('form.admin-search input[name="q"]'); i.focus(); i.value = "HyA"; i.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  // (the search's own answer — its words in the address — else this
  // proves nothing: the Approved list matched before it ran)
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "HyA"`, "the live search's answer", 10000);
  check(new URL(await ann.eval(`location.href`)).searchParams.get("view") === "approved", "the filter in the address", await ann.eval(`location.href`));
  check((await ann.eval(shown)) === "Approved", "still Approved after typing", await ann.eval(shown));
  // (BT-HyAnn's name has "HyA" in it, and she isn't approved: shown only
  // if the filter was dropped)
  check(JSON.stringify(await ann.eval(names)) === JSON.stringify(["HyAmy"]), "within the filter only", await ann.eval(names));

  // (next batch, owner OK 2026-12-20 — an undo puts things back as they
  // were) two admins: Ann's page still shows HyW001 waiting when another
  // admin turns them down; her Approve lands (approving overrides), and her
  // Undo — the greyed row's — brings the turn-down back, its reason too,
  // never "waiting" as if no one had decided
  step("another admin turns HyW001 down; Ann, on her older page, approves — then Undo: rejected again, its reason kept");
  await server("make_waiting 1 HyW");
  await ann.goto(`${BASE}/admin/approvals`);
  const wRow = `[...document.querySelectorAll(".admin-person")].find((li) => li.textContent.includes("HyW001"))`;
  check(await ann.eval(`!!${wRow}`), "HyW001 waiting on Ann's page");
  await server("reject_named HyW001 Photo unclear");
  await submitAndWait(ann, `${wRow}.querySelector('form[action="/admin/approvals/approve"] button').click()`, "approved");
  check(await ann.eval(`!!${wRow}.querySelector(".admin-undo-form")`), "the greyed row's Undo");
  await submitAndWait(ann, `${wRow}.querySelector(".admin-undo-form button").click()`, "undone");
  await ann.goto(`${BASE}/admin/people?view=rejected&q=HyW001`);
  check(JSON.stringify(await ann.eval(names)) === JSON.stringify(["HyW001"]), "HyW001 rejected again", await ann.eval(names));
  check((await ann.eval(`document.querySelector("ul.admin-people").textContent`)).includes("Photo unclear"), "the other admin's reason kept", await ann.eval(`document.querySelector("ul.admin-people").textContent`));

  step("People: Rejected shows the rejected");
  await ann.goto(`${BASE}/admin/people?view=rejected`);
  check((await ann.eval(shown)) === "Rejected", "Rejected shown");
  check(JSON.stringify(await ann.eval(names)) === JSON.stringify(["HyTed", "HyW001"]), "HyTed and HyW001", await ann.eval(names));

  // (next batch, owner OK 2026-12-20: Activity's bar, as the other lists')
  // another admin acts while Activity is open: the bar says so, the page
  // isn't reloaded under her; Refresh shows the new entry. (The page's next
  // look stood in for by coming back to it: the Page Visibility API)
  step("another admin acts while Activity is open: 'This list has changed.' — Refresh shows it");
  await server("make_waiting 1 HyX");
  await ann.goto(`${BASE}/admin/activity`);
  await ann.eval(`(window.__stay = 1, true)`);
  // (after a poll's answer — before one, "no bar" proves nothing: review
  // round N2)
  const POLLED = `(() => { if (!window.__pollWrap) { window.__pollWrap = 1; window.__polled = 0; const f = window.fetch; window.fetch = function (u) { const p = f.apply(this, arguments); if (String(u).includes("/admin/waiting")) p.then((r) => r.clone().json()).then(() => setTimeout(() => window.__polled++, 300), () => {}); return p; }; } return true; })()`;
  await ann.eval(POLLED);
  const polled0 = await ann.eval(`window.__polled`);
  await ann.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(`window.__polled > ${polled0}`, "a poll answered", 10000);
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 200))`);
  check(await ann.eval(`document.querySelector(".admin-changed").hidden`), "no bar while the list is as shown — after a poll");
  check(!(await ann.eval(`document.querySelector("ul.admin-activity").textContent`)).includes("Too dark"), "the new entry not there yet");
  await server("reject_named HyX001 Too dark");
  // (asked again while it waits — a poll already on its way, answered
  // before the reject, swallows one ask: review round N4)
  await ann.waitFor(`(document.dispatchEvent(new Event("visibilitychange")), !document.querySelector(".admin-changed").hidden)`, "the bar", 15000);
  check((await ann.eval(`window.__stay`)) === 1, "the page as it was — not reloaded under her");
  await submitAndWait(ann, `document.querySelector(".admin-changed button").click()`, "activity");
  check((await ann.eval(`document.querySelector("ul.admin-activity").textContent`)).includes("Too dark"), "Refresh: the new entry shown", await ann.eval(`document.querySelector("ul.admin-activity").textContent`));
  const polled1 = await ann.eval(`window.__polled`);
  await ann.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(`window.__polled > ${polled1}`, "a poll answered after Refresh", 10000);
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 200))`);
  check(await ann.eval(`document.querySelector(".admin-changed").hidden`), "the bar gone after Refresh — and stays, after a poll");
});
