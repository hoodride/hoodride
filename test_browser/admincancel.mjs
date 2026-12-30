// A confirm fold's Cancel (owner, 2026-12-29 — Material's confirmation:
// the action named, Cancel beside it; test-gap review the same day): shown
// by the script that makes it work — on rows loaded later too — and never a
// dead button without it (GOV.UK's progressive enhancement); a double tap
// on it never reaches the next row's Approve; it shuts a fold a refused
// save left open, and one of an appeal's two; a done row has none; inside a
// phone's screen, right to left too. (Its guard, focus and "nothing sent":
// adminfold.)
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";

const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;
const wait = (ms) => new Promise((r) => setTimeout(r, ms));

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

const row = (name) => `[...document.querySelectorAll("ul.admin-people > li")].find((li) => li.textContent.includes(${JSON.stringify(name)}))`;
const settle = (p, ms) => p.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", ${JSON.stringify(String(ms))}), true)`);
// a control's middle on screen
const spot = (p, js) => p.eval(`(() => { const r = (${js}).getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), w: Math.round(r.width), left: r.left, right: r.right }; })()`);
const tap = async (p, at) => {
  await p.press(at.x, at.y);
  await p.release(at.x, at.y);
};

await journey("admincancel: a confirm fold's Cancel — on rows loaded later, without the script, a double tap, after a refusal, an appeal's two, a done row, a phone", async (browser) => {
  await server("admin_reset");
  const ann = await browser.person("BT-CancelAnn");
  await becomeAdmin(ann, "BT-CancelAnn");
  await server("make_waiting 55 BT-Ca");

  step("a row loaded later (Show more): its Cancel shown, and shuts its fold");
  await ann.goto(`${BASE}/admin/approvals`);
  check(!(await ann.eval(`!!(${row("BT-Ca055")})`)), "BT-Ca055 not on the first batch (else this proves nothing)");
  await ann.eval(`(document.querySelector("p.admin-more a[data-more]").click(), true)`);
  await ann.waitFor(`!!(${row("BT-Ca055")})`, "BT-Ca055 loaded", 15000);
  await ann.eval(`(${row("BT-Ca055")}.querySelector("details.admin-confirm").open = true, ${row("BT-Ca055")}.scrollIntoView({ block: "center" }), true)`);
  await wait(700);
  const later = await spot(ann, `${row("BT-Ca055")}.querySelector("[data-fold-cancel]")`);
  check(later.w >= 44, "its Cancel shown", later);
  await tap(ann, later);
  await ann.waitFor(`!${row("BT-Ca055")}.querySelector("details.admin-confirm").open`, "its fold shut", 5000);

  step("without the script: no Cancel shown — the opener still opens and shuts the fold");
  const blocked = await ann.failRequests("*/admin.js*");
  await ann.goto(`${BASE}/admin/approvals`);
  check(blocked.count() >= 1 && (await ann.eval(`typeof hoodAdmin`)) === "undefined", "the script really missing", blocked.count());
  const FOLD = `${row("BT-Ca001")}.querySelector("details.admin-confirm")`;
  await ann.eval(`(${FOLD}.querySelector("summary").click(), true)`);
  check(await ann.eval(`${FOLD}.open && ${FOLD}.querySelector('button[type="submit"]').getBoundingClientRect().width > 0`), "opened, its button there");
  check((await spot(ann, `${FOLD}.querySelector("[data-fold-cancel]")`)).w === 0, "no dead Cancel");
  await ann.eval(`(${FOLD}.querySelector("summary").click(), true)`);
  check(!(await ann.eval(`${FOLD}.open`)), "the opener shuts it");
  await blocked.stop();

  step("a row's name never squeezed by its open confirm, at any width (People's and Approvals' rows too)");
  await ann.goto(`${BASE}/admin/approvals`);
  const squeezed = await ann.eval(`(() => {
    const ul = document.querySelector("ul.admin-people"), li = ${row("BT-Ca002")};
    const strong = li.querySelector(".admin-person-text strong"), was = strong.textContent;
    li.querySelector("details.admin-confirm").open = true;
    const bad = [];
    for (const name of ["Maria", "Maria Lopez", "김민서"]) {
      strong.textContent = name;
      for (const b of li.querySelectorAll("details bdi")) b.textContent = name;
      for (let w = 300; w <= 760; w += 5) {
        ul.style.width = w + "px";
        const line = parseFloat(getComputedStyle(strong).lineHeight) || parseFloat(getComputedStyle(strong).fontSize) * 1.5;
        const r = strong.getBoundingClientRect();
        if (r.height > line * 1.6) bad.push(name + " at " + w + " px: " + Math.round(r.width) + " wide, " + Math.round(r.height) + " tall");
      }
    }
    ul.style.width = ""; strong.textContent = was;
    for (const b of li.querySelectorAll("details bdi")) b.textContent = was;
    li.querySelector("details.admin-confirm").open = false;
    return bad;
  })()`);
  check(squeezed.length === 0, "a short name on one line at every width, Reject open", squeezed.slice(0, 6));

  step("a double tap on Cancel: the rows come up, the second tap on another row's Approve — nothing sent; once settled, sent");
  await ann.goto(`${BASE}/admin/approvals`);
  await settle(ann, 3000);
  const approves = await ann.countPosts("/admin/approvals/approve");
  await ann.eval(`(${FOLD}.open = true, true)`);
  await wait(3300);
  await tap(ann, await spot(ann, `${FOLD}.querySelector("[data-fold-cancel]")`));
  await ann.waitFor(`!${FOLD}.open`, "the fold shut", 3000);
  const NEXT = `${row("BT-Ca002")}.querySelector('form[action="/admin/approvals/approve"] button')`;
  const next = await spot(ann, NEXT);
  check(await ann.eval(`${NEXT}.contains(document.elementFromPoint(${next.x}, ${next.y}))`), "the next row's Approve under the finger (else this proves nothing)", next);
  await tap(ann, next);
  await wait(500);
  check(approves.count() === 0, "the tap just after Cancel: nothing sent", approves.count());
  await wait(3300);
  await tap(ann, next);
  await ann.waitFor(`${row("BT-Ca002")}.classList.contains("admin-row-done")`, "approved once settled", 15000);
  check(approves.count() === 1, "the same tap once settled: sent, once", approves.count());
  approves.stop();

  step("a refused save leaves its fold open: Cancel shuts it; a done row has no Cancel");
  await ann.goto(`${BASE}/admin/approvals`);
  await ann.eval(`(() => { const d = ${FOLD}; d.open = true; const t = d.querySelector("textarea"); t.removeAttribute("maxlength"); t.value = "x".repeat(2000); return true; })()`);
  await submitAndWait(ann, `${FOLD}.querySelector('button[type="submit"]').click()`, "refused: too long");
  check(await ann.eval(`${FOLD}.open && !!document.querySelector("[data-result]")`), "refused, the fold still open");
  await wait(800);
  await ann.eval(`(${FOLD}.scrollIntoView({ block: "center" }), true)`);
  await wait(700);
  await tap(ann, await spot(ann, `${FOLD}.querySelector("[data-fold-cancel]")`));
  await ann.waitFor(`!${FOLD}.open`, "Cancel shut it", 5000);
  await wait(800);
  await ann.eval(`(${FOLD}.open = true, ${FOLD}.querySelector("textarea").value = "", true)`);
  await submitAndWait(ann, `${FOLD}.querySelector('button[type="submit"]').click()`, "rejected");
  const done = await ann.eval(`(() => { const li = ${row("BT-Ca001")}; return { grey: li.classList.contains("admin-row-done"), cancels: li.querySelectorAll("[data-fold-cancel]").length }; })()`);
  check(done.grey && done.cancels === 0, "the done row: greyed, no Cancel", done);

  step("an appeal's Lift and Keep: one open at a time, Cancel shuts the open one");
  await server("make_appeals 1 BT-Cp");
  await ann.goto(`${BASE}/admin/appeals`);
  const open = () => ann.eval(`[document.querySelector('[id^="lift-fold-"]').open, document.querySelector('[id^="keep-fold-"]').open]`);
  await ann.eval(`(document.querySelector('[id^="lift-fold-"] summary').click(), true)`);
  await wait(700);
  await ann.eval(`(document.querySelector('[id^="keep-fold-"] summary').click(), true)`);
  check(JSON.stringify(await open()) === "[false,true]", "Keep opened: Lift shut", await open());
  await wait(700);
  await tap(ann, await spot(ann, `document.querySelector('[id^="keep-fold-"] [data-fold-cancel]')`));
  await wait(300);
  check(JSON.stringify(await open()) === "[false,false]", "Cancel: both shut", await open());

  step("a phone, English and Arabic: Cancel inside the screen, nothing sideways");
  await ann.phone(360, 740);
  for (const lang of ["en", "ar"]) {
    await ann.eval(`(document.cookie = "hoodride_lang=${lang}; path=/", true)`);
    await ann.goto(`${BASE}/admin/approvals`);
    await ann.waitFor(`document.documentElement.lang === "${lang}"`, `the page in ${lang}`, 10000);
    const D = `document.querySelector('[id^="reject-fold-"]')`;
    await ann.eval(`(${D}.open = true, true)`);
    const at = await spot(ann, `${D}.querySelector("[data-fold-cancel]")`);
    const page = await ann.eval(`({ wide: document.documentElement.scrollWidth, screen: innerWidth })`);
    check(at.w >= 44 && at.left >= 0 && at.right <= page.screen + 1 && page.wide <= page.screen, `${lang}: Cancel on screen`, { at, page });
  }
  await ann.eval(`(document.cookie = "hoodride_lang=en; path=/", true)`);
  await ann.normalView();
  check(ann.errors.length === 0, "no page errors", ann.errors);
});
