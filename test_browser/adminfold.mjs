// The confirm folds' tap guards (rounds B3–B7, owner 2026-12-19 — moved
// here from adminreport, which outgrew its time): one rule, the
// leading-edge guard against double clicks — a click on a fold's opener
// acts at once, another within the settle time of its last open or shut is
// dropped, either way (Chromium's InputEventActivationProtector, by time:
// an iPhone's taps all say one click); a press within the settle time after
// a fold opened or shut is the old layout's — nothing sent; after it: sent.
// "Nothing sent" counted as requests leave and as the page makes them
// (Playwright's request assertions). On Approvals' Reject fold.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";

const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;
const PAGEPOSTS = (part) => `(() => { const f = window.fetch; window.__posted = 0; window.fetch = function (u, o) { if (o && String(o.method || "").toUpperCase() === "POST" && String(u).includes(${JSON.stringify(part)})) window.__posted++; return f.apply(this, arguments); }; return true; })()`;

async function becomeAdmin(p, name) {
  const code = await serverAsk("admin_link");
  await p.goto(`${BASE}/admin/claim?code=${code}`);
  const r = await p.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}, admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, `${name}: made admin`, r);
}

await journey("adminfold: a confirm fold's opener and button — double clicks, double taps, a press just after it moved: nothing sent", async (browser) => {
  await server("admin_reset");
  const ann = await browser.person("BT-FoldAnn");
  await becomeAdmin(ann, "BT-FoldAnn");
  await server("make_waiting 3 BT-Fd");
  await ann.goto(`${BASE}/admin/approvals`);

  const FOLD = `document.querySelector('[id^="reject-fold-"]')`;
  const posts = await ann.countPosts("/admin/approvals/reject");
  const settle = await ann.eval(`document.querySelector("nav.admin-nav").getAttribute("data-settle-ms")`);
  check(Number(settle) > 0, "the page's settle time", settle);
  // (the guard's time made long enough that a busy PC's two clicks of one
  // double-click always fall in it; the page's own value put back after)
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "2000"), true)`);
  const pause = () => new Promise((r) => setTimeout(r, 2200));
  const isOpen = () => ann.eval(`${FOLD}.open`);
  const opener = await ann.eval(`(() => { const r = ${FOLD}.querySelector("summary").getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) }; })()`);
  const tap = async (pt) => {
    await ann.press(pt.x, pt.y);
    await ann.release(pt.x, pt.y);
  };

  step("a double-click opens the fold and leaves it open; on an open one, shuts it and leaves it shut");
  await ann.doubleClick(opener.x, opener.y);
  await new Promise((r) => setTimeout(r, 300));
  check((await isOpen()) === true, "double-clicked: the fold open — not shut by the second click");
  await pause();
  await ann.doubleClick(opener.x, opener.y);
  await new Promise((r) => setTimeout(r, 300));
  check((await isOpen()) === false, "an open fold double-clicked: shut — not opened again by the second click");

  step("an iPhone's double tap — two taps that each say one click: the same");
  await pause();
  await tap(opener);
  await tap(opener);
  await new Promise((r) => setTimeout(r, 300));
  check((await isOpen()) === true, "two quick single taps: the fold open");
  await pause();
  await tap(opener);
  await tap(opener);
  await new Promise((r) => setTimeout(r, 300));
  check((await isOpen()) === false, "…and on an open fold: shut");

  step("the button pressed just after the fold opened: nothing sent; once settled: sent");
  await pause();
  // (when the fold opened and the button was pressed, on the page's own
  // clock — the press must fall inside the settle time, else this proves
  // nothing)
  await ann.eval(`(() => { window.__openAt = 0; window.__pressAt = 0; document.addEventListener("click", (e) => { if (e.target.closest('[id^="reject-fold-"] > summary')) window.__openAt = performance.now(); }, true); document.addEventListener("pointerdown", (e) => { if (e.target.closest('form[action="/admin/approvals/reject"] button')) window.__pressAt = performance.now(); }, true); return true; })()`);
  await tap(opener);
  check((await isOpen()) === true, "opened");
  // (round B8: wider now it's open — a busy PC's round trips before the
  // press never outlast it; opening itself was under the 2 s rule)
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "6000"), true)`);
  const btn = await ann.eval(`(() => { const r = ${FOLD}.querySelector('button[type="submit"]').getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) }; })()`);
  // (the button itself under the finger — else a press that misses it
  // sends nothing and proves nothing)
  check(await ann.eval(`(() => { const e = document.elementFromPoint(${btn.x}, ${btn.y}); return !!(e && e.closest('form[action="/admin/approvals/reject"] button')); })()`), "the Reject button under the finger");
  await ann.eval(PAGEPOSTS("/admin/approvals/reject"));
  await tap(btn);
  await new Promise((r) => setTimeout(r, 600));
  const pressGap = await ann.eval(`Math.round(window.__pressAt - window.__openAt)`);
  check(pressGap > 0 && pressGap < 6000, "the press inside the settle time (else this proves nothing)", pressGap);
  check(posts.count() === 0 && (await ann.eval(`window.__posted`)) === 0, "pressed right after the fold opened: nothing sent", { net: posts.count(), page: await ann.eval(`window.__posted`), pressGap });
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", ${JSON.stringify(settle)}), true)`);
  // (the opener, once settled, shuts it — the way back out)
  await pause();
  await tap(opener);
  check((await isOpen()) === false, "the opener again, later: shut");
  // (the control: opened, settled, the same real press — sent, once)
  await pause();
  await tap(opener);
  await pause();
  const before = await ann.eval(LANDED);
  await tap(btn);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(before)} && document.readyState !== "loading"`, "rejected", 15000);
  check(posts.count() === 1, "the settled press: sent, once", posts.count());
  posts.stop();

  // (owner, 2026-12-29 — Material's confirmation: Cancel beside the named
  // action) Cancel shuts the fold and sends nothing; under the opener's
  // guard — tapped within the settle time of opening: dropped
  step("Cancel: tapped at once after opening — dropped; once settled — the fold shut, nothing sent");
  await ann.goto(`${BASE}/admin/approvals`);
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "2000"), true)`);
  const cancelPosts = await ann.countPosts("/admin/approvals/reject");
  await ann.eval(PAGEPOSTS("/admin/approvals/reject"));
  const opener2 = await ann.eval(`(() => { const r = ${FOLD}.querySelector("summary").getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) }; })()`);
  await ann.eval(`(window.__cOpen = 0, window.__cPress = 0, addEventListener("pointerdown", () => { if (!window.__cOpen) window.__cOpen = performance.now(); else if (!window.__cPress) window.__cPress = performance.now(); }, { capture: true }), true)`);
  await tap(opener2);
  check((await isOpen()) === true, "opened");
  const cancel = await ann.eval(`(() => { const b = ${FOLD}.querySelector("[data-fold-cancel]"); const r = b.getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), type: b.type, text: b.textContent }; })()`);
  check(cancel.type === "button" && cancel.text === "Cancel", "a Cancel in the fold, never a submit", cancel);
  // (test-gap review — GOV.UK: shown by the script that makes it work;
  // Apple's 44 pt: a finger's width even for a short word — 取消)
  const cancelLook = await ann.eval(`(() => { const b = ${FOLD}.querySelector("[data-fold-cancel]"); const t = b.textContent; b.textContent = "取消"; const w = b.getBoundingClientRect().width; b.textContent = t; return { shown: w > 0, w: Math.round(w) }; })()`);
  check(cancelLook.shown && cancelLook.w >= 44, "Cancel shown by the script; at least 44 px wide, even as 取消", cancelLook);
  check(await ann.eval(`(() => { const e = document.elementFromPoint(${cancel.x}, ${cancel.y}); return !!(e && e.closest("[data-fold-cancel]")); })()`), "Cancel under the finger");
  await tap(cancel);
  await new Promise((r) => setTimeout(r, 300));
  const cGap = await ann.eval(`Math.round(window.__cPress - window.__cOpen)`);
  check(cGap > 0 && cGap < 2000, "Cancel pressed within the settle time (else this proves nothing)", cGap);
  check((await isOpen()) === true, "Cancel at once after opening: dropped — the fold still open");
  await pause();
  await tap(cancel);
  await new Promise((r) => setTimeout(r, 300));
  check((await isOpen()) === false, "Cancel once settled: the fold shut");
  check(await ann.eval(`document.activeElement === ${FOLD}.querySelector("summary")`), "focus back on the opener");
  await new Promise((r) => setTimeout(r, 600));
  check(cancelPosts.count() === 0 && (await ann.eval(`window.__posted`)) === 0, "Cancel: nothing sent", { net: cancelPosts.count(), page: await ann.eval(`window.__posted`) });
  cancelPosts.stop();
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", ${JSON.stringify(settle)}), true)`);

  // (rounds B8–B12 — web.dev's CLS rule) the "This list has changed." bar
  // shows without moving a single row: its space reserved in the page
  step("the list changed: its bar shows — and no row moves");
  await ann.goto(`${BASE}/admin/approvals`);
  const firstRow = `document.querySelector("ul.admin-people[data-paged] > li").getBoundingClientRect().top`;
  const topBefore = await ann.eval(firstRow);
  check(await ann.eval(`document.querySelector(".admin-changed").hidden`), "no bar before");
  await server("make_waiting 1 BT-Fz");
  await ann.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(`!document.querySelector(".admin-changed").hidden`, "the bar", 15000);
  const topAfter = await ann.eval(firstRow);
  check(Math.abs(topAfter - topBefore) < 1, "the rows where they were", { topBefore, topAfter });
  // (round B11 — web.dev's placeholder pattern: the bar in a space of its
  // own, reserved above the list — never floating over the page: nothing
  // under it, nothing moved by it, on a phone or a computer)
  await ann.phone(360, 740);
  await new Promise((r) => setTimeout(r, 300));
  const bar = await ann.eval(`(() => { const b = document.querySelector(".admin-changed"); const r = b.getBoundingClientRect(); const btn = b.querySelector("button").getBoundingClientRect(); const first = document.querySelector("ul.admin-people[data-paged] > li").getBoundingClientRect(); const h1 = document.querySelector("h1").getBoundingClientRect(); let fixed = false; for (let e = b; e && e !== document.body; e = e.parentElement) if (["fixed", "sticky", "absolute"].includes(getComputedStyle(e).position)) fixed = true; return { fixed, w: Math.round(r.width), screen: innerWidth, inside: btn.right <= r.right + 1 && btn.left >= r.left - 1, clearOfRows: r.bottom <= first.top + 1, clearOfHeading: r.top >= h1.bottom - 1 }; })()`);
  check(!bar.fixed && bar.inside && bar.clearOfRows && bar.clearOfHeading, "the bar in its own space in the page — over nothing, Refresh inside it", bar);
  // (scrolled to the very end: nothing hidden — the last row's buttons all
  // reachable)
  await ann.eval(`(window.scrollTo(0, document.documentElement.scrollHeight), true)`);
  await new Promise((r) => setTimeout(r, 300));
  const end = await ann.eval(`(() => { const rows = document.querySelectorAll("ul.admin-people[data-paged] > li"); const last = rows[rows.length - 1]; return [...last.querySelectorAll("button, summary")].filter((b) => { const r = b.getBoundingClientRect(); return r.height > 0 && r.top >= 0 && r.bottom <= innerHeight; }).map((b) => { const r = b.getBoundingClientRect(); const e = document.elementFromPoint(Math.round(r.left + r.width / 2), Math.round(r.top + r.height / 2)); return !!(e && (e === b || b.contains(e))); }); })()`);
  check(end.length > 0 && end.every(Boolean), "scrolled to the end: the last row's buttons all reachable", end);
  // (round B12 — measured: "Muat ulang" wrapped the bar to 94 px over a
  // 70 px guess) the bar's own space, in Indonesian on a 320 px phone with
  // bigger text: shown, the rows where they were
  await ann.eval(`(document.cookie = "hoodride_lang=id; path=/", true)`);
  await ann.phone(320, 640);
  await ann.goto(`${BASE}/admin/approvals`);
  await ann.waitFor(`document.documentElement.lang === "id"`, "the page in Indonesian", 10000);
  await ann.eval(`(document.body.style.fontSize = "21px", true)`);
  await new Promise((r) => setTimeout(r, 300));
  const idBefore = await ann.eval(firstRow);
  await server("make_waiting 1 BT-Fy");
  await ann.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(`!document.querySelector(".admin-changed").hidden`, "the bar (Indonesian)", 15000);
  await new Promise((r) => setTimeout(r, 300));
  const idAfter = await ann.eval(firstRow);
  check(Math.abs(idAfter - idBefore) < 1, "Indonesian, 320 px, bigger text: the rows where they were", { idBefore, idAfter });
  // (round B13 — WCAG 1.4.10 reflow: Refresh inside the bar, the page
  // never wider than the screen)
  const idFit = await ann.eval(`(() => { const b = document.querySelector(".admin-changed").getBoundingClientRect(); const r = document.querySelector(".admin-changed button").getBoundingClientRect(); return { inside: r.left >= b.left - 1 && r.right <= b.right + 1, page: document.documentElement.scrollWidth, screen: innerWidth }; })()`);
  check(idFit.inside && idFit.page <= idFit.screen, "Indonesian, 320 px, bigger text: Refresh inside the bar, nothing sideways", idFit);
  await ann.eval(`(document.cookie = "hoodride_lang=en; path=/", true)`);
  await ann.normalView();

  // (round B8 — Chromium's InputEventActivationProtector: one backstop) the
  // page moving for any reason the admin didn't cause — rows added or gone
  // above, a note — the press just after is the old layout's: nothing sent
  step("the page moved under the finger, for any reason: the press just after sends nothing");
  await ann.goto(`${BASE}/admin/approvals`);
  // (round B9: the settle time wide enough that a busy PC's round trips
  // between the move and the press never outlast it; the waits before the
  // move longer still — the move, never an earlier change, is what counts)
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "3000"), true)`);
  const approves = await ann.countPosts("/admin/approvals/approve");
  await ann.eval(PAGEPOSTS("/admin/approvals/approve"));
  // (one row's step of something above the list, settled; the finger on the
  // first row's Approve; then that something gone — the rows move up, the
  // next row's Approve comes under the finger, as anything the admin didn't
  // do might)
  await ann.eval(`(() => { const rs = document.querySelectorAll("ul.admin-people[data-paged] > li"); const step = rs[1].getBoundingClientRect().top - rs[0].getBoundingClientRect().top; const p = document.createElement("div"); p.id = "bt-above"; p.style.height = step + "px"; rs[0].parentNode.prepend(p); return true; })()`);
  await new Promise((r) => setTimeout(r, 3500));
  const ap = await ann.eval(`(() => { const b = document.querySelector('ul.admin-people[data-paged] > li form[action="/admin/approvals/approve"] button'); const r = b.getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) }; })()`);
  await ann.eval(`(document.getElementById("bt-above").remove(), true)`);
  const now = await ann.eval(`(() => { const e = document.elementFromPoint(${ap.x}, ${ap.y}); const b = e && e.closest('form[action="/admin/approvals/approve"] button'); return !!b; })()`);
  check(now, "an Approve button under the finger now — another row's", now);
  await ann.press(ap.x, ap.y);
  await ann.release(ap.x, ap.y);
  await new Promise((r) => setTimeout(r, 600));
  check(approves.count() === 0 && (await ann.eval(`window.__posted`)) === 0, "pressed just after the page moved: nothing sent", { net: approves.count(), page: await ann.eval(`window.__posted`) });

  // (round B12, owner — the control itself, Chromium's protector and
  // IntersectionObserver v2: a press counts on a control that has been
  // still) something ELSEWHERE moving while the button pressed stays where
  // it is: the tap is sent — never one swallowed for a change it didn't see
  step("something elsewhere moved, the button pressed stayed still: sent");
  await ann.goto(`${BASE}/admin/approvals`);
  // (round B13: a wide settle time, the move timed on the page's clock — a
  // wrong "moved" mark could never run out before the press and pass)
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "3000"), true)`);
  await new Promise((r) => setTimeout(r, 3500));
  const ap2 = await ann.eval(`(() => { const b = document.querySelector('ul.admin-people[data-paged] > li form[action="/admin/approvals/approve"] button'); const r = b.getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), top: Math.round(r.top) }; })()`);
  // (rows below the button pushed down — the button itself unchanged)
  await ann.eval(`(() => { const rs = document.querySelectorAll("ul.admin-people[data-paged] > li"); const p = document.createElement("div"); p.style.height = "120px"; rs[0].after(p); window.__movedAt = performance.now(); return true; })()`);
  await ann.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  check(await ann.eval(`Math.round(document.querySelector('ul.admin-people[data-paged] > li form[action="/admin/approvals/approve"] button').getBoundingClientRect().top)`) === ap2.top, "the button itself didn't move");
  await ann.eval(`(window.__pressE = 0, addEventListener("pointerdown", () => { window.__pressE = performance.now(); }, { capture: true, once: true }), true)`);
  const sentE = approves.count();
  const landedE = await ann.eval(LANDED);
  await ann.press(ap2.x, ap2.y);
  await ann.release(ap2.x, ap2.y);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(landedE)} && document.readyState !== "loading"`, "approved (moved elsewhere)", 15000);
  const gapE = await ann.eval(`Math.round(window.__pressE - window.__movedAt)`);
  check(gapE > 0 && gapE < 3000, "pressed within the settle time of the move (else this proves nothing)", gapE);
  check(approves.count() === sentE + 1, "the still button's tap sent", approves.count() - sentE);
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", ${JSON.stringify(settle)}), true)`);

  // (round B12) rows swapped one for one under the finger — the page's
  // size the same (only its own changes show it): the Approve now under
  // the finger moved there — nothing sent
  step("rows swapped one for one under the finger: nothing sent");
  await ann.goto(`${BASE}/admin/approvals`);
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "3000"), true)`);
  await new Promise((r) => setTimeout(r, 3500));
  const ap3s = await ann.eval(`(() => { const b = document.querySelectorAll('ul.admin-people[data-paged] > li form[action="/admin/approvals/approve"] button')[1]; const r = b.getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), h: document.documentElement.scrollHeight }; })()`);
  await ann.eval(PAGEPOSTS("/admin/approvals/approve"));
  const sentS = approves.count();
  await ann.eval(`(() => { const rs = document.querySelectorAll("ul.admin-people[data-paged] > li"); rs[0].parentNode.insertBefore(rs[1], rs[0]); return true; })()`);
  await ann.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  const swapped = await ann.eval(`({ h: document.documentElement.scrollHeight, under: !!(document.elementFromPoint(${ap3s.x}, ${ap3s.y}) || document.body).closest('form[action="/admin/approvals/approve"] button') })`);
  check(swapped.h === ap3s.h && swapped.under, "the same size, another row's Approve under the finger", swapped);
  await ann.press(ap3s.x, ap3s.y);
  await ann.release(ap3s.x, ap3s.y);
  await new Promise((r) => setTimeout(r, 600));
  check(approves.count() === sentS && (await ann.eval(`window.__posted`)) === 0, "swapped under the finger: nothing sent", { net: approves.count() - sentS, page: await ann.eval(`window.__posted`) });
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", ${JSON.stringify(settle)}), true)`);

  // (round B9 — web.dev's CLS: only a VISIBLE element moving counts; the
  // CSS scroll-anchoring spec's anchor) rows added below the screen — a
  // Show more batch — move nothing seen: the tap goes through
  step("rows added below the screen: nothing seen moved — the tap is sent");
  await ann.goto(`${BASE}/admin/approvals`);
  await new Promise((r) => setTimeout(r, 1500));
  const ap3 = await ann.eval(`(() => { const b = document.querySelector('ul.admin-people[data-paged] > li form[action="/admin/approvals/approve"] button'); const r = b.getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) }; })()`);
  await ann.eval(`(() => { const p = document.createElement("div"); p.style.height = (innerHeight * 2) + "px"; document.querySelector("main").append(p); const q = document.createElement("div"); q.style.height = "300px"; document.querySelector("main").append(q); return true; })()`);
  const sentBefore = approves.count();
  const landed = await ann.eval(LANDED);
  await ann.press(ap3.x, ap3.y);
  await ann.release(ap3.x, ap3.y);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(landed)} && document.readyState !== "loading"`, "approved", 15000);
  check(approves.count() === sentBefore + 1, "the tap went through — once", approves.count());

  // (round B10) scrolled into a long list — the anchor re-picked as the
  // admin scrolls; rows added below: sent; a row gone ABOVE the screen with
  // the browser's own scroll anchoring keeping the rows still: sent; the
  // same with anchoring off (as Safari) — the rows really move: nothing
  step("scrolled: rows added below — sent; a row gone above, rows kept still — sent; rows moved — nothing");
  await server("make_waiting 40 BT-Fs");
  await ann.goto(`${BASE}/admin/approvals?shown=80`);
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "3000"), window.scrollTo(0, Math.round(document.documentElement.scrollHeight / 2) - Math.round(innerHeight / 2)), true)`);
  await new Promise((r) => setTimeout(r, 3500));
  const midApprove = `(() => { const bs = [...document.querySelectorAll('ul.admin-people[data-paged] > li:not(.admin-row-done) form[action="/admin/approvals/approve"] button')].filter((b) => { const r = b.getBoundingClientRect(); return r.top > innerHeight * 0.4 && r.bottom < innerHeight * 0.8; }); const b = bs[0]; const r = b.getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), top: Math.round(r.top) }; })()`;
  // (A) below the screen
  let spot = await ann.eval(midApprove);
  await ann.eval(`(() => { const p = document.createElement("div"); p.style.height = "600px"; document.querySelector("main").append(p); return true; })()`);
  let sentAt = approves.count();
  let landedA = await ann.eval(LANDED);
  await ann.press(spot.x, spot.y);
  await ann.release(spot.x, spot.y);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(landedA)} && document.readyState !== "loading"`, "approved (rows added below)", 15000);
  check(approves.count() === sentAt + 1, "rows added below the screen: the tap sent", approves.count());
  // (B) a row gone above the screen, the browser keeping the rows still
  await ann.eval(`(window.scrollTo(0, Math.round(document.documentElement.scrollHeight / 2) - Math.round(innerHeight / 2)), true)`);
  await new Promise((r) => setTimeout(r, 3500));
  spot = await ann.eval(midApprove);
  await ann.eval(`(window.__keptRow = document.elementFromPoint(${spot.x}, ${spot.y}).closest("li"), window.__keptRowTop = window.__keptRow.getBoundingClientRect().top, true)`);
  await ann.eval(`(() => { const above = [...document.querySelectorAll("ul.admin-people[data-paged] > li")].find((l) => l.getBoundingClientRect().bottom < 0); above.remove(); return true; })()`);
  await new Promise((r) => setTimeout(r, 100));
  // (round B12: the SAME row before and after — kept still by the browser
  // means its own top unchanged, not merely some row at the same place)
  const keptTop = await ann.eval(`Math.round(window.__keptRow.getBoundingClientRect().top - window.__keptRowTop)`);
  sentAt = approves.count();
  const landedB = await ann.eval(LANDED);
  await ann.press(spot.x, spot.y);
  await ann.release(spot.x, spot.y);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(landedB)} && document.readyState !== "loading"`, "approved (a row gone above, kept still)", 15000);
  check(Math.abs(keptTop) <= 1 && approves.count() === sentAt + 1, "a row gone above, the rows kept still by the browser: the tap sent", { sent: approves.count() - sentAt, keptTop, was: spot.top });
  // (C) the same, scroll anchoring off — the rows really move up
  await ann.eval(`(document.documentElement.style.overflowAnchor = "none", window.scrollTo(0, Math.round(document.documentElement.scrollHeight / 2) - Math.round(innerHeight / 2)), true)`);
  await new Promise((r) => setTimeout(r, 3500));
  spot = await ann.eval(midApprove);
  await ann.eval(PAGEPOSTS("/admin/approvals/approve"));
  sentAt = approves.count();
  await ann.eval(`(() => { const above = [...document.querySelectorAll("ul.admin-people[data-paged] > li")].find((l) => l.getBoundingClientRect().bottom < 0); above.remove(); return true; })()`);
  // (round B11: two frames — the check runs once a frame — and an Approve
  // still under the finger, another row's: else this proves nothing)
  await ann.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  check(await ann.eval(`!!(document.elementFromPoint(${spot.x}, ${spot.y}) || document.body).closest('form[action="/admin/approvals/approve"] button')`), "an Approve under the finger after the move");
  await ann.press(spot.x, spot.y);
  await ann.release(spot.x, spot.y);
  await new Promise((r) => setTimeout(r, 600));
  check(approves.count() === sentAt && (await ann.eval(`window.__posted`)) === 0, "the rows moved under the finger: nothing sent", { net: approves.count() - sentAt, page: await ann.eval(`window.__posted`) });
  // (D — round B11, W3C Layout Instability: a move the scroll explains is
  // no shift) the admin's own scroll, then a tap at once: sent
  await ann.eval(`(document.documentElement.style.overflowAnchor = "", true)`);
  await new Promise((r) => setTimeout(r, 3500));
  await ann.eval(`(() => { window.__lastScroll = 0; addEventListener("scroll", () => { window.__lastScroll = performance.now(); }, { passive: true }); return true; })()`);
  await ann.wheel(200, 300, 0, 180);
  // (round B12: Chrome smooth-scrolls a wheel — waited for until it has
  // stopped: scrollY the same over a few frames)
  await ann.eval(`new Promise((ok) => { let last = -1, same = 0; const tick = () => { if (scrollY === last) same++; else same = 0; last = scrollY; if (same >= 3) ok(true); else requestAnimationFrame(tick); }; requestAnimationFrame(tick); })`);
  spot = await ann.eval(midApprove);
  sentAt = approves.count();
  const landedD = await ann.eval(LANDED);
  await ann.eval(`(window.__pressedAt = 0, addEventListener("pointerdown", () => { window.__pressedAt = performance.now(); }, { capture: true, once: true }), true)`);
  await ann.press(spot.x, spot.y);
  await ann.release(spot.x, spot.y);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(landedD)} && document.readyState !== "loading"`, "approved right after a scroll", 15000);
  const scrollGap = await ann.eval(`Math.round(window.__pressedAt - window.__lastScroll)`);
  check(scrollGap > 0 && scrollGap < 3000, "the tap came within the settle time of the scroll (else this proves nothing)", scrollGap);
  check(approves.count() === sentAt + 1, "pressed right after the admin's own scroll: sent", approves.count() - sentAt);

  // (F — round B13, W3C Layout Instability: a shift is a move between one
  // frame and the next, counted when on screen in either frame) a row
  // moved while wholly OFF screen — a fold opened above it — then
  // scrolled into view and tapped at once: sent, never judged against where
  // it was long before
  step("moved while off screen, then scrolled into view and tapped at once: sent");
  await ann.goto(`${BASE}/admin/approvals?shown=80`);
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "3000"), window.scrollTo(0, 0), true)`);
  await new Promise((r) => setTimeout(r, 3500));
  // (a row below the screen, marked; a fold above it opened — it moves while unseen)
  await ann.eval(`(() => { const rows = [...document.querySelectorAll("ul.admin-people[data-paged] > li")]; window.__fRow = rows.find((l) => l.getBoundingClientRect().top > innerHeight + 50); window.__fTop = window.__fRow.getBoundingClientRect().top; document.querySelector('[id^="reject-fold-"]').open = true; return true; })()`);
  const movedUnseen = await ann.eval(`Math.round(window.__fRow.getBoundingClientRect().top - window.__fTop)`);
  check(movedUnseen > 20, "the row moved while off screen", movedUnseen);
  await new Promise((r) => setTimeout(r, 3500));
  const wheelAt = await ann.eval(`(window.__wheelAt = performance.now(), Math.round(window.__fRow.getBoundingClientRect().top - innerHeight / 2))`);
  await ann.wheel(200, 300, 0, wheelAt);
  await ann.eval(`new Promise((ok) => { let last = -1, same = 0; const tick = () => { if (scrollY === last) same++; else same = 0; last = scrollY; if (same >= 3) ok(true); else requestAnimationFrame(tick); }; requestAnimationFrame(tick); })`);
  // (a phone's flick goes on a few frames after the row arrives — momentum:
  // a last small scroll, as checks run on it)
  await ann.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => { window.scrollBy(0, 2); requestAnimationFrame(() => requestAnimationFrame(() => ok(true))); })))`);
  const fSpot = await ann.eval(`(() => { const b = window.__fRow.querySelector('form[action="/admin/approvals/approve"] button'); const r = b.getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), seen: r.top > 0 && r.bottom < innerHeight }; })()`);
  check(fSpot.seen, "the row now on screen", fSpot);
  const sentF = approves.count();
  const landedF = await ann.eval(LANDED);
  await ann.eval(`(window.__fPress = 0, addEventListener("pointerdown", () => { window.__fPress = performance.now(); }, { capture: true, once: true }), true)`);
  await ann.press(fSpot.x, fSpot.y);
  await ann.release(fSpot.x, fSpot.y);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(landedF)} && document.readyState !== "loading"`, "approved (scrolled into view)", 15000);
  const fGap = await ann.eval(`Math.round(window.__fPress - window.__wheelAt)`);
  check(fGap > 0 && fGap < 3000, "the tap came within the settle time of scrolling it in (else this proves nothing)", fGap);
  check(approves.count() === sentF + 1, "moved while unseen, tapped as it came into view: sent", approves.count() - sentF);

  // (F2 — round B15) the same, the tap within the settle time of the
  // UNSEEN move itself (F waits past it): a row shifting while wholly off
  // screen — watched, in the margin — is no shift: sent
  step("moved while off screen, scrolled in and tapped within the settle time of the move: sent");
  await ann.goto(`${BASE}/admin/approvals?shown=80`);
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "3000"), window.scrollTo(0, 0), true)`);
  await new Promise((r) => setTimeout(r, 3500));
  await ann.eval(`(() => { const rows = [...document.querySelectorAll("ul.admin-people[data-paged] > li")]; window.__f2Row = rows.find((l) => l.getBoundingClientRect().top > innerHeight + 50); window.__f2Top = window.__f2Row.getBoundingClientRect().top; window.__f2Moved = performance.now(); document.querySelector('[id^="reject-fold-"]').open = true; return true; })()`);
  check((await ann.eval(`Math.round(window.__f2Row.getBoundingClientRect().top - window.__f2Top)`)) > 20, "the row moved while off screen");
  check(await ann.eval(`window.__f2Row.getBoundingClientRect().top < innerHeight * 2`), "within the watched margin (a screen away)");
  // (the move's frame checked first — the row watched, judged unseen)
  await ann.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  await ann.wheel(200, 300, 0, await ann.eval(`Math.round(window.__f2Row.getBoundingClientRect().top - innerHeight / 2)`));
  await ann.eval(`new Promise((ok) => { let last = -1, same = 0; const tick = () => { if (scrollY === last) same++; else same = 0; last = scrollY; if (same >= 3) ok(true); else requestAnimationFrame(tick); }; requestAnimationFrame(tick); })`);
  const f2Spot = await ann.eval(`(() => { const b = window.__f2Row.querySelector('form[action="/admin/approvals/approve"] button'); const r = b.getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), seen: r.top > 0 && r.bottom < innerHeight }; })()`);
  check(f2Spot.seen, "the row now on screen", f2Spot);
  const sentF2 = approves.count();
  const landedF2 = await ann.eval(LANDED);
  await ann.eval(`(window.__f2Press = 0, addEventListener("pointerdown", () => { window.__f2Press = performance.now(); }, { capture: true, once: true }), true)`);
  await ann.press(f2Spot.x, f2Spot.y);
  await ann.release(f2Spot.x, f2Spot.y);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(landedF2)} && document.readyState !== "loading"`, "approved (moved unseen, within the settle time)", 15000);
  const f2Gap = await ann.eval(`Math.round(window.__f2Press - window.__f2Moved)`);
  check(f2Gap > 0 && f2Gap < 3000, "the tap came within the settle time of the unseen move (else this proves nothing)", f2Gap);
  check(approves.count() === sentF2 + 1, "moved wholly unseen, tapped within the settle time: sent", approves.count() - sentF2);

  // (G — round B14, W3C Layout Instability: on screen in either frame is a
  // shift) a button just BELOW the screen pushed INTO view by the page —
  // something above it gone, not the admin's scroll — under the finger,
  // tapped at once: nothing sent
  step("a button pushed into view by the page, under the finger: nothing sent");
  await ann.goto(`${BASE}/admin/approvals?shown=80`);
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "3000"), window.scrollTo(0, 0), true)`);
  await new Promise((r) => setTimeout(r, 1000));
  // (a spacer at the list's top; once settled, the first Approve below the
  // screen — and where it will land when the spacer goes)
  await ann.eval(`(() => { const ul = document.querySelector("ul.admin-people[data-paged]"); const sp = document.createElement("div"); sp.id = "bt-spacer"; sp.style.height = "300px"; ul.parentNode.insertBefore(sp, ul); return true; })()`);
  await new Promise((r) => setTimeout(r, 3500));
  const gSpot = await ann.eval(`(() => { const bs = [...document.querySelectorAll('ul.admin-people[data-paged] > li form[action="/admin/approvals/approve"] button')]; const b = bs.find((x) => x.getBoundingClientRect().top > innerHeight); const r = b.getBoundingClientRect(); window.__gBtn = b; return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top - 300 + r.height / 2), below: Math.round(r.top) }; })()`);
  check(gSpot.y > 0 && gSpot.y < (await ann.eval(`innerHeight`)), "it will land on screen", gSpot);
  await ann.eval(PAGEPOSTS("/admin/approvals/approve"));
  const sentG = approves.count();
  await ann.eval(`(document.getElementById("bt-spacer").remove(), true)`);
  await ann.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => ok(true))))`);
  check(await ann.eval(`(document.elementFromPoint(${gSpot.x}, ${gSpot.y}) || document.body).closest("button") === window.__gBtn`), "that button now under the finger", gSpot);
  await ann.press(gSpot.x, gSpot.y);
  await ann.release(gSpot.x, gSpot.y);
  await new Promise((r) => setTimeout(r, 600));
  check(approves.count() === sentG && (await ann.eval(`window.__posted`)) === 0, "pushed into view under the finger: nothing sent", { net: approves.count() - sentG, page: await ann.eval(`window.__posted`) });

  // (H — round B14) ANY fold opened or shut — not a confirm fold: a
  // report's chat, say — pauses presses page-wide for the settle time (the
  // landing guard, as confirm folds since B7): a press just after, on a
  // control even if it didn't move, is the old layout's — dropped; once
  // settled, the same press is sent (round B15: the guards below)
  step("any fold opened, a press at once: nothing sent");
  await ann.goto(`${BASE}/admin/approvals`);
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "3000"), true)`);
  await ann.eval(`(() => { const li = document.querySelector("ul.admin-people[data-paged] > li"); const d = document.createElement("details"); d.id = "bt-plain-fold"; d.innerHTML = "<summary>more</summary><p>details</p>"; li.prepend(d); return true; })()`);
  await new Promise((r) => setTimeout(r, 3500));
  const hSum = await ann.eval(`(() => { const r = document.querySelector("#bt-plain-fold > summary").getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) }; })()`);
  const hBtn = await ann.eval(`(() => { const b = document.querySelectorAll('ul.admin-people[data-paged] > li form[action="/admin/approvals/approve"] button')[2]; const r = b.getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) }; })()`);
  await ann.eval(PAGEPOSTS("/admin/approvals/approve"));
  const sentH = approves.count();
  await ann.eval(`(window.__hFold = 0, window.__hPress = 0, addEventListener("pointerdown", (e) => { if (!window.__hFold) window.__hFold = performance.now(); else if (!window.__hPress) window.__hPress = performance.now(); }, { capture: true }), true)`);
  await ann.press(hSum.x, hSum.y);
  await ann.release(hSum.x, hSum.y);
  const hNow = await ann.eval(`(() => { const b = document.querySelectorAll('ul.admin-people[data-paged] > li form[action="/admin/approvals/approve"] button')[2]; const r = b.getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) }; })()`);
  check(await ann.eval(`document.getElementById("bt-plain-fold").open`), "the plain fold opened");
  check(await ann.eval(`(document.elementFromPoint(${hNow.x}, ${hNow.y}) || document.body).closest("button") === document.querySelectorAll('ul.admin-people[data-paged] > li form[action="/admin/approvals/approve"] button')[2]`), "an Approve under the finger (else this proves nothing)", hNow);
  await ann.press(hNow.x, hNow.y);
  await ann.release(hNow.x, hNow.y);
  await new Promise((r) => setTimeout(r, 600));
  const hGap = await ann.eval(`Math.round(window.__hPress - window.__hFold)`);
  check(hGap > 0 && hGap < 3000, "the press came within the settle time of the fold (else this proves nothing)", hGap);
  check(approves.count() === sentH && (await ann.eval(`window.__posted`)) === 0, "pressed just after a plain fold opened: nothing sent", { net: approves.count() - sentH, page: await ann.eval(`window.__posted`), hBtn, hNow });
  // (once settled — the pause, not a block: the same press sent)
  await new Promise((r) => setTimeout(r, 3500));
  const landedH = await ann.eval(LANDED);
  await ann.press(hNow.x, hNow.y);
  await ann.release(hNow.x, hNow.y);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(landedH)} && document.readyState !== "loading"`, "approved once settled (plain fold)", 15000);
  check(approves.count() === sentH + 1, "once settled after a plain fold: sent", approves.count() - sentH);
  // (review round N1 — round B7's case) a fold shut at the very bottom of a
  // page: the page gets shorter, the browser pulls the view up, the rows
  // above come down under the finger — the browser's move, not the
  // admin's scroll: a press at once is the old layout's, nothing sent
  step("a fold shut at the bottom of the page — the rows come down under the finger: nothing sent");
  await ann.goto(`${BASE}/admin/approvals`);
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "3000"), true)`);
  await ann.eval(`(() => { const d = document.createElement("details"); d.id = "bt-end-fold"; d.open = true; d.innerHTML = "<summary>more</summary>" + "<p>details</p>".repeat(12); document.querySelector("main").append(d); return true; })()`);
  await ann.eval(`(scrollTo(0, document.documentElement.scrollHeight), true)`);
  await new Promise((r) => setTimeout(r, 3500));
  const kSum = await ann.eval(`(() => { const r = document.querySelector("#bt-end-fold > summary").getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) }; })()`);
  const kRow = `[...document.querySelectorAll('ul.admin-people[data-paged] > li form[action="/admin/approvals/approve"] button')].filter((b) => { const r = b.getBoundingClientRect(); return r.top > 0 && r.bottom < innerHeight; }).pop()`;
  check(await ann.eval(`!!${kRow}`), "an Approve on screen above the fold (else this proves nothing)");
  await ann.eval(`(window.__kBtn = ${kRow}, window.__kTop = Math.round(window.__kBtn.getBoundingClientRect().top), true)`);
  await ann.eval(PAGEPOSTS("/admin/approvals/approve"));
  const sentK = approves.count();
  await ann.eval(`(window.__kFold = 0, window.__kPress = 0, addEventListener("pointerdown", (e) => { if (!window.__kFold) window.__kFold = performance.now(); else if (!window.__kPress) window.__kPress = performance.now(); }, { capture: true }), true)`);
  await ann.press(kSum.x, kSum.y);
  await ann.release(kSum.x, kSum.y);
  check(!(await ann.eval(`document.getElementById("bt-end-fold").open`)), "the fold shut");
  // (the button the finger now finds: one that came down there)
  const kNow = await ann.eval(`(() => { const r = window.__kBtn.getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), top: Math.round(r.top) }; })()`);
  check(kNow.top > (await ann.eval(`window.__kTop`)), "it came down (else this proves nothing)", { kNow, before: await ann.eval(`window.__kTop`) });
  // (the press lands on it — on screen, the top element there: else a
  // press on nothing sends nothing and proves nothing — review round N2)
  check(await ann.eval(`(() => { const e = document.elementFromPoint(${kNow.x}, ${kNow.y}); return ${kNow.y} > 0 && ${kNow.y} < innerHeight && !!e && window.__kBtn.contains(e); })()`), "an Approve under the finger (else this proves nothing)", kNow);
  await ann.press(kNow.x, kNow.y);
  await ann.release(kNow.x, kNow.y);
  await new Promise((r) => setTimeout(r, 600));
  const kGap = await ann.eval(`Math.round(window.__kPress - window.__kFold)`);
  check(kGap > 0 && kGap < 3000, "the press came within the settle time of the shut (else this proves nothing)", kGap);
  check(approves.count() === sentK && (await ann.eval(`window.__posted`)) === 0, "pressed as the rows came down: nothing sent", { net: approves.count() - sentK, page: await ann.eval(`window.__posted`) });
  approves.stop();
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", ${JSON.stringify(settle)}), true)`);
});
