// Bans and appeals (admin batch 2, part 2 — owner, 2026-12-11;
// Hoodride.Moderation): an admin finds Bo on the People page and bans him
// with a reason; Bo, in the app, is out at once; signing in again he gets
// only the banned screen — the reason as written, one appeal — and the
// server refuses the rest; the admin lifts the ban on the Appeals page
// (the menu's badge says one waits); Bo is back in the app.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";
// (a page landed: loaded, or put in place after a save — admin.js
// counts those on <html data-swaps>: owner, 2026-12-15)
const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;

const text = (p) => p.eval(`document.body.innerText`);
const active = (p, id) => p.eval(`document.getElementById(${JSON.stringify(id)}).classList.contains("active")`);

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

await journey("adminban: banned with a reason — out at once, only the banned screen, one appeal; lifted on the Appeals page", async (browser) => {
  await server("admin_reset");

  step("Ann is an admin; Bo is in the app");
  const ann = await browser.person("BT-BanAnn");
  await becomeAdmin(ann, "BT-BanAnn");
  const bo = await browser.person("BT-BanBo");
  check(await bo.eval(`liveNow() && !!state.realUser`), "Bo connected");
  // (as in real use, his app open a while: a refused reconnect asks "still
  // signed in?" at once only once its pass is over 5 s old — app.js
  // socket.onError; a fresh one waits, not to hammer the server)
  await bo.waitFor(`performance.now() - socketTokenAt > 5500`, "Bo's app open a while", 15000);

  step("Ann's own row: no Ban, no Stop their reports (the spare-server test, 2026-12-31)");
  await ann.goto(`${BASE}/admin/people?q=${encodeURIComponent("BT-BanAnn")}`);
  const own = await ann.eval(`[...document.querySelectorAll(".admin-person")].map((r) => ({ name: r.querySelector("strong").textContent, buttons: r.querySelectorAll("button, summary").length }))`);
  check(own.length === 1 && own[0].buttons === 0, "her own row offers nothing to do to herself", own);

  step("Ann finds Bo on the People page and bans him — the reason he'll see");
  await ann.goto(`${BASE}/admin/people?q=${encodeURIComponent("BT-BanBo")}`);
  check((await text(ann)).includes("BT-BanBo"), "found", await text(ann));
  await ann.eval(`(document.querySelector(".admin-ban summary").click(), true)`);
  await ann.eval(`(document.querySelector('.admin-ban textarea[name="reason"]').value = "Spam in chats <b>x</b>", true)`);
  // (owner, 2026-12-15: a save in place) what didn't happen, said in its
  // corner; the page as it was, the form ready again — an answer that's no
  // page ("Couldn't save that"), and no answer at all ("Couldn't reach")
  await ann.eval(`(window.__banStay = 1, true)`);
  const notPage = await ann.answerRequests([{ urlPattern: `${BASE}/admin/people/ban`, status: 503, headers: { "content-type": "text/plain" }, body: "busy" }]);
  // (review round 2) and a Refresh asked meanwhile (queued behind it):
  // what the save said stays — the refreshed page says nothing
  await ann.eval(`(document.querySelector(".admin-ban form").requestSubmit(), hoodAdmin.go(location.href), true)`);
  await ann.waitFor(`!!document.querySelector(".admin-toast-error") && document.documentElement.getAttribute("data-swaps") === "1"`, "said: not saved; the Refresh after it", 10000);
  check((await ann.eval(`(document.querySelector(".admin-toast-error") || {}).textContent`)) === "Couldn't save that — try again", "not saved: said so — still, after the Refresh");
  await ann.eval(`(document.querySelector(".admin-ban summary").click(), document.querySelector('.admin-ban textarea[name="reason"]').value = "Spam in chats <b>x</b>", true)`);
  await notPage.stop();
  const cut = await ann.failRequests(`${BASE}/admin/people/ban`);
  await ann.eval(`(document.querySelector(".admin-ban form").requestSubmit(), true)`);
  await ann.waitFor(`(document.querySelector(".admin-toast-error") || {}).textContent === "Couldn't reach Hood Ride — try again" && !document.querySelector(".admin-ban form").hasAttribute("aria-busy")`, "said: not reached", 10000);
  await cut.stop();
  check((await ann.eval(`window.__banStay === 1 && document.querySelector('.admin-ban textarea[name="reason"]').value`)) === "Spam in chats <b>x</b>", "the page as it was: the reason still there");
  // (review round 1) refused otherwise — signed out of the app in another
  // tab, its session gone (Plug's forgery check: 403): never "try again"
  // for ever — the page as the server has it now
  const gone = await ann.answerRequests([{ urlPattern: `${BASE}/admin/people/ban`, status: 403, headers: { "content-type": "application/json" }, body: "{}" }]);
  const beforeGone = await ann.eval(`performance.timeOrigin`);
  await ann.eval(`(navigation.addEventListener("navigate", (e) => { window.__nav = e.destination.url; }), navigation.addEventListener("navigateerror", (e) => { window.__navErr = String(e.message); }), true)`);
  await ann.eval(`(document.querySelector(".admin-ban form").requestSubmit(), true)`);
  await ann.waitFor(`performance.timeOrigin !== ${beforeGone} && document.readyState !== "loading"`, "the page loaded again", 10000).catch(async (err) => {
    check(false, "the page loaded again", { err: String(err), toast: await ann.eval(`(document.querySelector(".admin-toast") || {}).textContent || null`), busy: await ann.eval(`document.querySelector(".admin-ban form") && document.querySelector(".admin-ban form").getAttribute("aria-busy")`), seen: gone.seen(BASE), nav: await ann.eval(`window.__nav || null`), navErr: await ann.eval(`window.__navErr || null`), at: await ann.eval(`location.href`) });
  });
  await gone.stop();
  check((await ann.eval(`!document.querySelector(".admin-toast-error") && location.pathname === "/admin/people"`)) === true, "no 'try again': the page as it is", await ann.eval(`location.href`));
  await ann.eval(`(document.querySelector(".admin-ban summary").click(), document.querySelector('.admin-ban textarea[name="reason"]').value = "Spam in chats <b>x</b>", window.__banStay = 1, true)`);
  // (round 53) a double-click on Ban: two POSTs — the second answered
  // "Already banned", the page shown. One send per page (web.dev: off while
  // it submits): the second submit stopped. Each submit's fate kept in the
  // tab's sessionStorage (the page goes) — read on the next page
  // (the sends counted by the browser's own record of them — the page
  // stays now: owner, 2026-12-15)
  const bansBefore = await ann.eval(`performance.getEntriesByType("resource").filter((r) => r.name.endsWith("/admin/people/ban")).length`);
  await submitAndWait(ann, `(f => (f.requestSubmit(), f.requestSubmit()))(document.querySelector(".admin-ban form"))`, "banned");
  // (review round 2: a second send would still be on its way — waited for)
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 1500))`);
  const bans = await ann.eval(`performance.getEntriesByType("resource").filter((r) => r.name.endsWith("/admin/people/ban")).length`);
  check(bans - bansBefore === 1, "a double submit: sent once, the second stopped", { bansBefore, bans });
  // (in its corner — owner, 2026-12-15 — the page in place, its address
  // without the one-time "done")
  check((await ann.eval(`(document.querySelector(".admin-toast") || {}).textContent`)) === "Banned", "told: Banned., in its corner", await text(ann));
  check((await ann.eval(`window.__banStay === 1 && !location.search.includes("done=")`)) === true, "in place: not loaded again; the address its own", await ann.eval(`location.href`));
  // (round 6) Bo's row is still on the new page — Lift ban in it: the
  // server's, once; never a greyed "Banned." copy beside it (its forms
  // changed, and so did the hidden fields they carry)
  const boRows = await ann.eval(`[...document.querySelectorAll("ul.admin-people > li")].filter((li) => li.textContent.includes("BT-BanBo")).map((li) => ({ done: li.classList.contains("admin-row-done"), lift: !!li.querySelector('form[action="/admin/people/unban"]') }))`);
  check(JSON.stringify(boRows) === JSON.stringify([{ done: false, lift: true }]), "Bo: one row, the server's, Lift ban in it", boRows);

  step("Bo, in the app: out at once — the sign-in screen");
  await bo.waitFor(`document.getElementById("screen-login").classList.contains("active")`, "signed out", 15000);

  step("Bo signs in again: the banned screen only — the reason as Ann wrote it, as text");
  const ok = await bo.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-BanBo"})}).then((r) => r.ok)`
  );
  check(ok, "signed in");
  await bo.goto(`${BASE}/`);
  await bo.waitFor(`document.getElementById("screen-banned").classList.contains("active")`, "the banned screen", 15000);
  check(!(await active(bo, "screen-map")), "never the map");
  check((await bo.eval(`document.getElementById("banned-reason").textContent`)) === "Spam in chats <b>x</b>", "the reason, as text");
  check((await bo.eval(`document.querySelectorAll("#banned-reason b").length`)) === 0, "never as markup");
  const refused = await bo.eval(`fetch("/api/socket_token").then((r) => r.status)`);
  check(refused === 403, "the server refuses the map's connection", refused);

  step("Bo appeals: sent once — it waits");
  await bo.click("appeal-open");
  await bo.eval(`(document.getElementById("appeal-text").value = "I only asked once.", true)`);
  await bo.click("appeal-send");
  await bo.waitFor(`document.getElementById("appeal-status").textContent.includes("waiting for review")`, "Appeal sent — waiting", 15000);
  check(await bo.eval(`document.getElementById("appeal-open").classList.contains("hidden")`), "no second appeal");

  step("Ann: the menu's badge — one waits; the Appeals page: keep the ban");
  await ann.goto(`${BASE}/admin`);
  const badge = await ann.eval(`(document.querySelector('nav.admin-nav a[href="/admin/reports"] .admin-badge') || {}).textContent`);
  check(badge === "1", "Reports: 1", badge);
  await ann.goto(`${BASE}/admin/appeals`);
  // (owner's example, 2026-12-31) a report comes in as well, the page open:
  // the menu 2, each tab its own 1 — by themselves
  const numbers = `JSON.stringify(['nav.admin-nav a[href="/admin/reports"]', 'nav.admin-tabs a[href="/admin/reports"]', 'nav.admin-tabs a[href="/admin/appeals"]'].map((a) => (document.querySelector(a + " .admin-badge") || {}).textContent || ""))`;
  check((await ann.eval(numbers)) === '["1","","1"]', "one appeal: the menu 1, Appeals 1, Reports none", await ann.eval(numbers));
  const rep = await browser.person("BT-BanRep");
  const two = await browser.person("BT-BanTwo");
  await server(`report ${await rep.id()} ${await two.id()}`);
  await ann.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(`${numbers} === '["2","1","1"]'`, "the menu 2, each tab 1", 10000);
  const seen = await ann.eval(`(() => { const t = document.querySelector('nav.admin-tabs'); const b = t.querySelector(".admin-badge").getBoundingClientRect(); const a = t.querySelector(".admin-badge").closest("a").getBoundingClientRect(); return { inTab: b.left >= a.left && b.right <= a.right && b.top >= a.top && b.bottom <= a.bottom, sideways: document.documentElement.scrollWidth > innerWidth }; })()`);
  check(seen.inTab && !seen.sideways, "the number inside its tab", seen);
  await ann.goto(`${BASE}/admin/reports`);
  await ann.eval(`(document.querySelector('[id^="dismiss-fold-"]').open = true, true)`);
  await submitAndWait(ann, `document.querySelector('form[action="/admin/reports/dismiss"] button').click()`, "the report dismissed");
  check((await ann.eval(numbers)) === '["1","","1"]', "the report handled: the menu 1, Appeals still 1", await ann.eval(numbers));
  await ann.goto(`${BASE}/admin/appeals`);
  check((await text(ann)).includes("I only asked once."), "Bo's appeal", await text(ann));
  // (owner's screenshots, 2026-12-12) on a phone, Lift ban / Keep ban below
  // the appeal — beside it, the words were crushed a few to a line
  await ann.desktop(390, 844);
  const A = await ann.eval(`(() => {
    const li = document.querySelector(".admin-appeal");
    const text = li.querySelector(".admin-person-text").getBoundingClientRect();
    const form = li.querySelector(".admin-decide").getBoundingClientRect();
    return { textW: Math.round(text.width), formTop: Math.round(form.top), textBottom: Math.round(text.bottom) };
  })()`);
  check(A.formTop >= A.textBottom - 1 && A.textW > 250, "phone: the decision below the appeal, the words full width", A);
  await ann.normalView();
  // (round 41) Keep ban, a text button beside Lift ban: on the same line as
  // it — its 24 px top margin (for a button alone under a form) put its
  // words 12 px low
  const line = await ann.eval(`(() => {
    // (owner, 2026-12-19: each behind its fold — the two taps that open them)
    const f = document.querySelector(".admin-appeal .admin-decide");
    const mid = (e) => { const r = e.getBoundingClientRect(); return r.top + r.height / 2; };
    return { lift: Math.round(mid(f.querySelector('[id^="lift-fold-"] > summary'))), keep: Math.round(mid(f.querySelector('[id^="keep-fold-"] > summary'))) };
  })()`);
  check(Math.abs(line.lift - line.keep) <= 2, "Keep ban level with Lift ban", line);
  // (review round 1: a browser that doesn't say which button was tapped —
  // Safari 15.0–15.3, SubmitEvent.submitter — sent Lift / Keep its own way.
  // Round B3: each form now carries its decision itself — a hidden field;
  // a browser that doesn't say which button was tapped sends the right one
  // all the same, in place)
  const decisions = await ann.eval(`[...document.querySelectorAll('form[action="/admin/appeals/decide"]')].map((f) => (f.querySelector('input[type="hidden"][name="decision"]') || {}).value + (f.querySelector('button[name]') ? "+named button" : ""))`);
  check(JSON.stringify(decisions) === JSON.stringify(["lift", "keep"]), "each form its own decision, in a hidden field", decisions);
  await ann.goto(`${BASE}/admin/appeals`);
  // (owner, 2026-12-19) Keep ban opens first, its button naming Bo
  await ann.eval(`(document.querySelector('[id^="keep-fold-"]').open = true, true)`);
  check((await ann.eval(`document.querySelector('.admin-decide [id^="keep-fold-"] button').textContent`)) === "Keep the ban on BT-BanBo", "Keep ban: Bo named", await ann.eval(`document.querySelector('.admin-decide [id^="keep-fold-"] button').textContent`));
  await submitAndWait(ann, `document.querySelector('.admin-decide [id^="keep-fold-"] button').click()`, "kept");

  // (review round 2) a screen from before the decision (another phone)
  // appealing again: told the decision stands — it said "waiting"
  step("Bo's screen from before the decision appeals again: told the decision stands");
  await bo.eval(`(bannedAppeal(null), true)`);
  await bo.click("appeal-open");
  await bo.eval(`(document.getElementById("appeal-text").value = "Again.", true)`);
  // (round 3) the state unreadable just then: "try again", the form kept —
  // never a guess
  await bo.eval(`(window.__gs = gateState, gateState = async () => null, true)`);
  await bo.click("appeal-send");
  await bo.waitFor(`!document.getElementById("appeal-error").classList.contains("hidden") && !document.getElementById("appeal-form").classList.contains("hidden")`, "try again, the form kept", 15000);
  check(!(await bo.eval(`document.getElementById("appeal-status").textContent.includes("waiting")`)), "never 'waiting' guessed");
  // (round 5) said as what happened: not reached — never "couldn't save"
  check((await bo.eval(`document.getElementById("appeal-error").textContent`)).startsWith("Couldn't reach"), "Couldn't reach — the appeal was saved", await bo.eval(`document.getElementById("appeal-error").textContent`));
  await bo.eval(`(gateState = window.__gs, true)`);
  await bo.click("appeal-send");
  await bo.waitFor(`document.getElementById("appeal-status").textContent.includes("decision stands")`, "The decision stands.", 15000);

  // (round 11) writing an appeal on a stale screen while one stands: Cancel
  // shows what the server said — not the Appeal button again
  step("A stale screen opens the appeal form, comes back to the front, Cancel: the decision stands");
  await bo.eval(`(bannedKnownAppeal = null, bannedAppeal(null), true)`);
  await bo.click("appeal-open");
  await bo.eval(`(() => { for (const v of ["hidden", "visible"]) { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => v }); document.dispatchEvent(new Event("visibilitychange")); } delete document.visibilityState; return true; })()`);
  await bo.waitFor(`bannedKnownAppeal === "kept"`, "the screen knows: kept", 10000);
  await bo.click("appeal-cancel");
  check(await bo.eval(`document.getElementById("appeal-status").textContent.includes("decision stands") && document.getElementById("appeal-open").classList.contains("hidden")`), "Cancel: the decision stands, no Appeal button");

  // (round 13) "already one" and the screen still asking the server: Send
  // stays off — a second tap sent the appeal again
  step("Appeal 'exists' while the re-check is slow: Send stays off");
  await bo.eval(`(window.__af = apiFetch, window.__gs = gateState, apiFetch = async () => ({ status: 409, ok: false, json: async () => ({ error: "exists" }) }), gateState = () => new Promise((ok) => (window.__gsDone = ok)), bannedAppeal(null), true)`);
  await bo.click("appeal-open");
  await bo.eval(`(document.getElementById("appeal-text").value = "please", true)`);
  await bo.click("appeal-send");
  await bo.waitFor(`typeof window.__gsDone === "function"`, "re-checking");
  check(await bo.eval(`document.getElementById("appeal-send").disabled`), "Send off while re-checking");
  await bo.eval(`(apiFetch = window.__af, gateState = window.__gs, window.__gsDone(null), true)`);
  await bo.waitFor(`!document.getElementById("appeal-send").disabled`, "Send back once answered");
  await bo.eval(`(bannedAppeal(bannedKnownAppeal), true)`);

  // (round 24) a Google refresh due (Change tapped before the ban): never
  // run from the banned screen — it left mid-appeal, the typing lost
  step("A Google refresh due, the appeal form open: coming back to the app stays on the screen");
  await bo.eval(`(window.__marker = 1, bannedAppeal(null), true)`);
  await bo.click("appeal-open");
  const went = await bo.eval(`(() => {
    const real = state.realUser.provider;
    state.realUser.provider = "google";
    HoodGoogleRefresh.changeTapped(storageOrNull());
    const due = HoodGoogleRefresh.isDue(storageOrNull());
    const wasAway = awayFromApp;
    awayFromApp = true;
    // (round 25: everything else would let it go — only the screen holds it)
    const otherwise = !steppedAside() && HoodGoogleRefresh.shouldRefresh({ due, google: true, away: true, busy: HoodUpdate.isBusy(busyView()) });
    tryGoogleRefresh();
    const r = { due, otherwise, went: googleRefreshing };
    state.realUser.provider = real;
    awayFromApp = wasAway;
    HoodGoogleRefresh.take(storageOrNull());
    return r;
  })()`);
  check(went.due === true && went.otherwise === true, "the refresh was due, and nothing else held it", went);
  check(went.went === false, "no refresh from the banned screen", went);
  check(await bo.eval(`window.__marker === 1 && !document.getElementById("appeal-form").classList.contains("hidden")`), "still here, the form open");
  await bo.click("appeal-cancel");

  // (round 25) the ban lifted while she types in the delete form: never a
  // reload over her typing — once she cancels, the app
  step("Ban lifted while the delete form is open: no reload over it; Cancel — then the page loads again");
  await bo.eval(`(window.__marker = 1, window.__gs2 = gateState, gateState = async () => ({ user: state.realUser, banned: null }), true)`);
  await bo.click("banned-delete-open");
  await bo.eval(`(document.getElementById("banned-delete-typed").value = "DEL", true)`);
  // (the standard: the check awaited to its end — one positive "done" — then
  // looked at once; never a sleep: round 30)
  await bo.eval(`gateCheck().then(() => true)`);
  check(await bo.eval(`window.__marker === 1 && !document.getElementById("banned-delete").classList.contains("hidden") && document.getElementById("banned-delete-typed").value === "DEL"`), "still here, her typing kept");
  await bo.click("banned-delete-cancel");
  await bo.waitFor(`window.__marker === undefined`, "Cancel: the page loaded again", 15000);
  await bo.waitFor(`document.getElementById("screen-banned").classList.contains("active")`, "the banned screen again (the ban stands)", 30000);

  // (round 26) a delete or sign-out under way (or "signed out" said): Cancel
  // looks again only as the timer does — never a reload over its answer
  step("A delete's answer still coming: Cancel doesn't reload over it");
  await bo.eval(`(window.__marker = 1, window.__gs3 = gateState, gateState = async () => ({ user: state.realUser, banned: null }), bannedLeaving = true, true)`);
  await bo.click("banned-delete-open");
  // (the standard: Cancel decides at once whether to look again — counted,
  // never slept on: round 30)
  await bo.eval(`(window.__gcCount = 0, window.__gcReal = gateCheck, gateCheck = (...a) => (window.__gcCount++, window.__gcReal(...a)), true)`);
  await bo.click("banned-delete-cancel");
  check((await bo.eval(`window.__gcCount`)) === 0 && (await bo.eval(`window.__marker === 1`)), "Cancel didn't look again while the delete is under way");
  await bo.eval(`(gateCheck = window.__gcReal, true)`);
  await bo.eval(`(bannedLeaving = false, gateState = window.__gs3, true)`);

  // (round 28) a sign-out that failed with the delete word typed meanwhile:
  // Delete back on — it stayed off until she typed again
  step("Sign-out fails with DELETE typed meanwhile: Delete is on again");
  await bo.eval(`(window.__af28 = apiFetch, apiFetch = async (u, o) => u === "/api/logout" ? new Response('{"error":"busy"}', { status: 503 }) : window.__af28(u, o), true)`);
  await bo.click("banned-delete-open");
  await bo.eval(`(bannedLeaving = true, document.getElementById("banned-delete-typed").value = "DELETE", document.getElementById("banned-delete-typed").dispatchEvent(new Event("input")), bannedLeaving = false, true)`);
  check(await bo.eval(`document.getElementById("banned-delete-yes").disabled`), "off while the sign-out is under way (the case itself)");
  await bo.click("banned-signout");
  await bo.waitFor(`!document.getElementById("banned-error").classList.contains("hidden")`, "the sign-out failed, said");
  check(!(await bo.eval(`document.getElementById("banned-delete-yes").disabled`)), "Delete on again: the word is typed");
  await bo.eval(`(apiFetch = window.__af28, document.getElementById("banned-delete-cancel").click(), true)`);

  // (round 29) an appeal answered "signed out" while a delete is under way:
  // never a reload over the delete's answer
  step("An appeal answered 'signed out' while a delete is under way: no reload over it");
  // (round 30: the appeal is sent FIRST — its answer held — then a delete
  // begins, then the appeal's 401 lands)
  await bo.eval(`(window.__marker = 1, window.__af29 = apiFetch, window.__appealSent = false, apiFetch = (u, o) => { if (u === "/api/appeal") { window.__appealSent = true; return new Promise((ok) => (window.__answerAppeal = () => ok(new Response('{"error":"unauthenticated"}', { status: 401 })))); } return u.startsWith("/api/state") ? Promise.resolve(new Response('{"error":"unauthenticated"}', { status: 401 })) : window.__af29(u, o); }, bannedAppeal(null), true)`);
  await bo.click("appeal-open");
  await bo.eval(`(document.getElementById("appeal-text").value = "please", document.getElementById("appeal-send").click(), true)`);
  await bo.waitFor(`window.__appealSent === true && typeof window.__answerAppeal === "function"`, "the appeal sent, its answer held");
  await bo.eval(`(bannedLeaving = true, window.__answerAppeal(), true)`);
  // (the standard: its answer fully handled — Send on again, the send's
  // finally — then looked at once: round 30)
  await bo.waitFor(`!document.getElementById("appeal-send").disabled`, "the appeal's answer handled");
  check(await bo.eval(`window.__marker === 1`), "its 401 doesn't reload while the delete is under way");
  await bo.eval(`(bannedLeaving = false, apiFetch = window.__af29, document.getElementById("appeal-cancel").click(), true)`);

  // (the standard — WHATWG inert, web.dev: the whole action area locked
  // while a delete, sign-out or appeal is being sent; nothing else can start)
  step("A delete being sent: every other action locked (inert) — a tap on Sign out sends nothing; unlocked when it fails");
  await bo.eval(`(() => {
    window.__afL = apiFetch;
    window.__sent = [];
    apiFetch = (u, o) => {
      window.__sent.push(u);
      if (u === "/api/account/delete") return new Promise((ok) => (window.__answerDelete = () => ok(new Response('{"error":"busy"}', { status: 503 }))));
      return window.__afL(u, o);
    };
    return true;
  })()`);
  await bo.click("banned-delete-open");
  await bo.eval(`(document.getElementById("banned-delete-typed").value = "delete", document.getElementById("banned-delete-typed").dispatchEvent(new Event("input")), document.getElementById("banned-delete-yes").click(), true)`);
  await bo.waitFor(`typeof window.__answerDelete === "function"`, "the delete under way");
  check(await bo.eval(`["appeal-open", "appeal-form", "banned-delete"].every((id) => document.getElementById(id).inert) && document.querySelector(".banned-leave").inert`), "the action area locked");
  // (a script's click() isn't stopped by inert — a finger's is; Sign out
  // sits inside the locked area, and its own flag holds the rest)
  check(await bo.eval(`!!document.getElementById("banned-signout").closest("[inert]") && document.getElementById("banned-delete-open").closest("[inert]") !== null`), "Sign out and Delete account inside the locked area");
  await bo.eval(`(window.__answerDelete(), true)`);
  await bo.waitFor(`!document.getElementById("banned-error").classList.contains("hidden")`, "the delete failed, said");
  check(await bo.eval(`[document.getElementById("appeal-open"), document.getElementById("appeal-form"), document.getElementById("banned-delete"), document.querySelector(".banned-leave")].every((el) => !el.inert && !el.classList.contains("gate-locked"))`), "all four unlocked after it failed, none dimmed");
  await bo.eval(`(apiFetch = window.__afL, document.getElementById("banned-delete-cancel").click(), true)`);

  // (round 30) the delete's answer still being read: the screen stays
  // locked until its reason is known (unlocked first, a check or a second
  // tap slipped in)
  step("A delete's answer slow to read: still locked until its reason is known");
  await bo.eval(`(() => {
    window.__afR = apiFetch;
    apiFetch = (u, o) => {
      if (u !== "/api/account/delete") return window.__afR(u, o);
      // (highWaterMark 0: pull() runs only once the app reads the body — the
      // positive sign the step waits for: round 31)
      const body = new ReadableStream({ start(c) { window.__finishBody = () => { c.enqueue(new TextEncoder().encode('{"error":"busy"}')); c.close(); }; }, pull() { window.__bodyRead = true; } }, { highWaterMark: 0 });
      return Promise.resolve(new Response(body, { status: 503, headers: { "content-type": "application/json" } }));
    };
    return true;
  })()`);
  await bo.click("banned-delete-open");
  await bo.eval(`(document.getElementById("banned-delete-typed").value = "delete", document.getElementById("banned-delete-typed").dispatchEvent(new Event("input")), document.getElementById("banned-delete-yes").click(), true)`);
  await bo.waitFor(`typeof window.__finishBody === "function"`, "the answer arrived, its body not yet read");
  // (the standard: the app is reading the body — then looked at once; never
  // a sleep: round 31)
  await bo.waitFor(`window.__bodyRead === true`, "the app reading its answer");
  check(await bo.eval(`document.querySelector(".banned-leave").inert && bannedLeaving`), "still locked while its reason is read");
  await bo.eval(`(window.__finishBody(), true)`);
  await bo.waitFor(`!document.querySelector(".banned-leave").inert`, "unlocked once read");
  await bo.eval(`(apiFetch = window.__afR, document.getElementById("banned-delete-cancel").click(), true)`);

  // (round 36) a retry clears the last try's error while it runs — never an
  // old "Couldn't…" under the locked screen
  step("Sign out and Delete retried: the last failure's message gone while the new try runs");
  await bo.eval(`(() => {
    window.__af36 = apiFetch;
    window.__n36 = 0;
    apiFetch = (u, o) => {
      if (u !== "/api/logout" && u !== "/api/account/delete") return window.__af36(u, o);
      window.__n36++;
      return window.__n36 % 2 === 1 ? Promise.reject(new TypeError("offline")) : new Promise((ok) => (window.__held36 = () => ok(new Response('{"error":"busy"}', { status: 503 }))));
    };
    return true;
  })()`);
  await bo.eval(`(document.getElementById("banned-signout").click(), true)`);
  await bo.waitFor(`!document.getElementById("banned-error").classList.contains("hidden")`, "the first sign-out failed, said");
  await bo.eval(`(window.__held36 = null, document.getElementById("banned-signout").click(), true)`);
  await bo.waitFor(`typeof window.__held36 === "function"`, "the second sign-out under way");
  check(await bo.eval(`document.getElementById("banned-error").classList.contains("hidden")`), "sign-out retry: the old message gone");
  await bo.eval(`(window.__held36(), true)`);
  await bo.waitFor(`!document.querySelector(".banned-leave").inert`, "the retry answered");
  await bo.click("banned-delete-open");
  await bo.eval(`(document.getElementById("banned-delete-typed").value = "delete", document.getElementById("banned-delete-typed").dispatchEvent(new Event("input")), document.getElementById("banned-delete-yes").click(), true)`);
  await bo.waitFor(`!document.getElementById("banned-error").classList.contains("hidden") && !document.querySelector(".banned-leave").inert`, "the first delete failed, said");
  await bo.eval(`(window.__held36 = null, document.getElementById("banned-delete-yes").click(), true)`);
  await bo.waitFor(`typeof window.__held36 === "function"`, "the second delete under way");
  check(await bo.eval(`document.getElementById("banned-error").classList.contains("hidden")`), "delete retry: the old message gone");
  await bo.eval(`(window.__held36(), true)`);
  await bo.waitFor(`!document.querySelector(".banned-leave").inert`, "the retry answered");
  await bo.eval(`(apiFetch = window.__af36, document.getElementById("banned-delete-cancel").click(), document.getElementById("banned-error").classList.add("hidden"), true)`);

  // (round 5) Delete account: signed out, then the erase failed — said as
  // Settings says it; "try again" was untrue and the next try's 401 read as
  // done (the account still there)
  step("Bo deletes his account; the server signs him out but can't erase: told so, no second try");
  await bo.eval(`(window.__af = apiFetch, apiFetch = (u, o) => u === "/api/account/delete" ? Promise.resolve(new Response(JSON.stringify({error: "failed_signed_out"}), {status: 503, headers: {"content-type": "application/json"}})) : window.__af(u, o), true)`);
  // (round 30: the Appeal button and the waiting screen's lead shown first —
  // so their hiding below is the round-29 code's doing)
  await bo.eval(`(bannedAppeal(null), document.getElementById("gate-lead").textContent = "An admin will look at your account. This screen updates by itself.", document.getElementById("gate-lead").classList.remove("hidden"), true)`);
  check(await bo.eval(`!document.getElementById("appeal-open").classList.contains("hidden") && !document.getElementById("gate-lead").classList.contains("hidden")`), "Appeal and the lead shown before");
  await bo.click("banned-delete-open");
  await bo.eval(`(document.getElementById("banned-delete-typed").value = "delete", document.getElementById("banned-delete-typed").dispatchEvent(new Event("input")), true)`);
  await bo.click("banned-delete-yes");
  await bo.waitFor(`document.getElementById("banned-error").textContent.includes("You've been signed out")`, "signed out, said", 10000);
  check(await bo.eval(`document.getElementById("banned-delete-yes").disabled`), "no second try from here");
  // (round 7) typing again never turns it back on — the next try's 401 read
  // as done, the account still there
  await bo.eval(`(document.getElementById("banned-delete-typed").value = "delete ", document.getElementById("banned-delete-typed").dispatchEvent(new Event("input")), true)`);
  check(await bo.eval(`document.getElementById("banned-delete-yes").disabled`), "still off after typing again");
  // (round 8) the message stays to be read: coming back to the front, the
  // screen's look (signed out: a 401) doesn't reload it away
  await bo.eval(`(window.__gcCount = 0, window.__gcReal = gateCheck, gateCheck = (...a) => (window.__gcCount++, window.__gcReal(...a)), true)`);
  await bo.eval(`(window.__mark = 1, window.__af2 = apiFetch, apiFetch = (u, o) => u.startsWith("/api/state") ? Promise.resolve(new Response(JSON.stringify({error: "unauthenticated"}), {status: 401, headers: {"content-type": "application/json"}})) : window.__af2(u, o), true)`);
  await bo.eval(`(() => { for (const v of ["hidden", "visible"]) { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => v }); document.dispatchEvent(new Event("visibilitychange")); } delete document.visibilityState; return true; })()`);
  check((await bo.eval(`window.__gcCount`)) === 0, "back at the front: no look again while signed out");
  check((await bo.eval(`window.__mark`)) === 1 && (await bo.eval(`document.getElementById("banned-error").textContent.includes("signed out")`)), "the message still there, no reload");
  await bo.eval(`(gateCheck = window.__gcReal, true)`);
  // (round 33, superseding round 28) signed out: Delete account no longer
  // offered — it can't work from here (Delete stayed off, a dead control)
  check(await bo.eval(`document.getElementById("banned-delete-open").classList.contains("hidden") && document.getElementById("banned-delete").classList.contains("hidden")`), "signed out: Delete account not offered");
  // …and Sign out needs no server (it signed her out already): the phone
  // cleared and the sign-in screen — never "Couldn't reach" over the reason
  // (leaving recorded, not followed, so the journey goes on)
  await bo.eval(`(window.__left33 = 0, window.__realLeft = bannedLeft, bannedLeft = () => { window.__left33++; }, window.__af33 = apiFetch, apiFetch = (u, o) => u === "/api/logout" ? Promise.reject(new TypeError("offline")) : window.__af33(u, o), true)`);
  await bo.eval(`(document.getElementById("banned-signout").click(), true)`);
  await bo.waitFor(`window.__left33 === 1`, "Sign out: leaving");
  check(await bo.eval(`document.getElementById("banned-error").textContent.includes("signed out")`), "the reason still said, never 'Couldn't reach'");
  await bo.eval(`(bannedLeft = window.__realLeft, apiFetch = window.__af33, true)`);
  // (round 29) signed out: nothing offered that can't work — no Appeal, no
  // "updates by itself"
  check(await bo.eval(`document.getElementById("appeal-open").classList.contains("hidden") && document.getElementById("appeal-form").classList.contains("hidden") && document.getElementById("gate-lead").classList.contains("hidden")`), "signed out: no Appeal, no 'updates by itself'");
  await bo.eval(`(apiFetch = window.__af2, true)`);
  // (as a fresh screen for the next step: this one stays as it is)
  await bo.eval(`(apiFetch = window.__af, bannedSignedOut = false, document.getElementById("banned-delete").classList.add("hidden"), document.getElementById("banned-delete-open").classList.remove("hidden"), document.getElementById("banned-error").classList.add("hidden"), true)`);

  // (round 6) a delete under way: the screen's own look (coming back to
  // the front) waits — its reload cut the answer off; and retyping never
  // turns the button back on (a second delete)
  step("A slow delete: the screen doesn't reload under it, nor send it twice");
  await bo.eval(`(window.__mark = 1, window.__af = apiFetch, window.__done = null, apiFetch = (u, o) => u === "/api/account/delete" ? new Promise((ok) => (window.__done = () => ok(new Response(JSON.stringify({error: "failed"}), {status: 503, headers: {"content-type": "application/json"}})))) : u.startsWith("/api/state") ? Promise.resolve(new Response(JSON.stringify({error: "unauthenticated"}), {status: 401, headers: {"content-type": "application/json"}})) : window.__af(u, o), true)`);
  await bo.click("banned-delete-open");
  await bo.eval(`(document.getElementById("banned-delete-typed").value = "delete", document.getElementById("banned-delete-typed").dispatchEvent(new Event("input")), true)`);
  await bo.click("banned-delete-yes");
  await bo.eval(`(document.getElementById("banned-delete-typed").value = "delete ", document.getElementById("banned-delete-typed").dispatchEvent(new Event("input")), true)`);
  check(await bo.eval(`document.getElementById("banned-delete-yes").disabled`), "no second delete while one is under way");
  await bo.eval(`(window.__gcCount = 0, window.__gcReal = gateCheck, gateCheck = (...a) => (window.__gcCount++, window.__gcReal(...a)), true)`);
  await bo.eval(`(() => { for (const v of ["hidden", "visible"]) { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => v }); document.dispatchEvent(new Event("visibilitychange")); } delete document.visibilityState; return true; })()`);
  check((await bo.eval(`window.__gcCount`)) === 0, "back at the front: no look again while the delete waits");
  check((await bo.eval(`window.__mark`)) === 1, "no reload while the delete waits");
  await bo.eval(`(gateCheck = window.__gcReal, true)`);
  await bo.eval(`(window.__done(), true)`);
  await bo.waitFor(`!document.getElementById("banned-error").classList.contains("hidden")`, "its answer said", 5000);
  await bo.eval(`(apiFetch = window.__af, document.getElementById("banned-delete").classList.add("hidden"), document.getElementById("banned-error").classList.add("hidden"), true)`);

  // (round 52) deleted, the page reloading — and the reload stopped (the
  // browser's Stop, a weak signal): the page stayed, every control locked
  // for good. The Navigation API's navigateerror (MDN): unlocked again;
  // a second tap reloads again (its 401). (The reload stood in for — the
  // step, bannedLeft, recorded; the event stood in for)
  step("Deleted, the reload stopped: the screen unlocked again");
  await bo.eval(`(window.__left52 = 0, window.__realLeft52 = bannedLeft, bannedLeft = () => { window.__left52++; }, window.__af52 = apiFetch, apiFetch = (u, o) => u === "/api/account/delete" ? Promise.resolve(new Response("{}", {status: 200, headers: {"content-type": "application/json"}})) : window.__af52(u, o), true)`);
  await bo.click("banned-delete-open");
  await bo.eval(`(document.getElementById("banned-delete-typed").value = "delete", document.getElementById("banned-delete-typed").dispatchEvent(new Event("input")), document.getElementById("banned-delete-yes").click(), true)`);
  await bo.waitFor(`window.__left52 === 1`, "the delete done: leaving", 5000);
  check(await bo.eval(`document.querySelector(".banned-leave").inert`), "leaving: locked (the case itself)");
  const stopped52 = await bo.eval(`(() => { navigation.dispatchEvent(new ErrorEvent("navigateerror", { message: "aborted" })); return { locked: document.querySelector(".banned-leave").inert || document.getElementById("banned-delete").inert, del: document.getElementById("banned-delete-yes").disabled }; })()`);
  check(!stopped52.locked && !stopped52.del, "the reload stopped: unlocked, Delete on again (the word still typed)", stopped52);
  // (once only: a later navigateerror — not leaving — changes nothing)
  await bo.eval(`(gateLock(true), navigation.dispatchEvent(new ErrorEvent("navigateerror", { message: "aborted" })), true)`);
  check(await bo.eval(`document.querySelector(".banned-leave").inert`), "a later stopped trip, not leaving: left alone");
  await bo.eval(`(gateLock(false), bannedLeft = window.__realLeft52, apiFetch = window.__af52, document.getElementById("banned-delete").classList.add("hidden"), true)`);

  step("Ann lifts the ban from People");
  await ann.goto(`${BASE}/admin/people?q=${encodeURIComponent("BT-BanBo")}`);
  // (round 40) the reason as written: its own lines, a long word wrapped
  // (as on Appeals) — never run together or wider than the card
  const reasonLook = await ann.eval(`(() => { const r = document.querySelector(".admin-person .admin-reason"); if (!r) return null; const s = getComputedStyle(r); return { text: r.textContent, ws: s.whiteSpace, wrap: s.overflowWrap }; })()`);
  check(reasonLook && reasonLook.text.includes("Spam in chats <b>x</b>") && reasonLook.ws === "pre-wrap" && reasonLook.wrap === "anywhere", "the reason: its own lines, wrapped", reasonLook);
  // (round 41) the "Banned" tag: a small pill by its words — not stretched
  // into a bar across the row (a flex column stretches what's in it)
  const tag = await ann.eval(`(() => { const t = document.querySelector(".admin-person .admin-tag"), row = t.closest(".admin-person-text"), s = getComputedStyle(t); return { tag: Math.round(t.getBoundingClientRect().width), row: Math.round(row.getBoundingClientRect().width), text: t.textContent, color: s.color, bg: s.backgroundColor, size: s.fontSize }; })()`);
  check(tag.text === "Banned" && tag.tag < 100 && tag.tag < tag.row / 2, "the Banned tag: a small pill", tag);
  // (round 63) readable: white on its red — the row's grey text won over it
  // (1.1:1; WCAG 1.4.3 asks 4.5:1)
  check(tag.color === "rgb(255, 255, 255)" && tag.bg === "rgb(179, 38, 30)" && tag.size === "12px", "the Banned tag: white on red, readable", tag);
  // (round 42) Lift ban, a text button in the row: its 24 px top margin
  // (for one alone under a form) put it 12 px low beside the row, and a
  // gap above it on a phone
  const lift = await ann.eval(`(() => { const b = document.querySelector('[id^="unban-fold-"] > summary'), row = b.closest(".admin-person"); const mid = (e) => { const r = e.getBoundingClientRect(); return r.top + r.height / 2; }; const t = row.querySelector(".admin-person-text"); return { lift: Math.round(mid(b)), text: Math.round(mid(t)), margin: getComputedStyle(b).marginTop, wide: innerWidth }; })()`);
  check(lift.margin === "0px", "Lift ban: no gap above it for a form it isn't under", lift);
  await ann.eval(`(document.querySelector('[id^="unban-fold-"]').open = true, true)`);
  await submitAndWait(ann, `document.querySelector('form[action="/admin/people/unban"]').requestSubmit()`, "lifted");
  check((await text(ann)).includes("Ban lifted"), "told", await text(ann));

  // (review round 1: the banned screen never looked again — the app had
  // to be reopened by hand)
  step("Bo comes back to the app (it was in the background): the screen looks again — the map");
  await bo.eval(`(() => { for (const v of ["hidden", "visible"]) { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => v }); document.dispatchEvent(new Event("visibilitychange")); } delete document.visibilityState; return true; })()`);
  await bo.waitFor(`typeof liveNow === "function" && liveNow() && !!state.realUser`, "back in the app, connected", 20000);
  check(!(await active(bo, "screen-banned")), "no banned screen");

  // (round 40: no journey had lifted a ban from Appeals — only "keep")
  step("banned again; Bo appeals; Ann lifts it on the Appeals page — 'Ban lifted.', Bo back on the map");
  // (his app open a while, as at the start: a fresh pass waits before
  // asking "still signed in?")
  await bo.waitFor(`performance.now() - socketTokenAt > 5500`, "Bo's app open a while", 15000);
  await ann.goto(`${BASE}/admin/people?q=${encodeURIComponent("BT-BanBo")}`);
  await ann.eval(`(document.querySelector(".admin-ban summary").click(), document.querySelector('.admin-ban textarea[name="reason"]').value = "Second time", true)`);
  await submitAndWait(ann, `document.querySelector(".admin-ban form").requestSubmit()`, "banned again");
  check((await ann.eval(`(document.querySelector(".admin-toast") || {}).textContent`)) === "Banned", "told: Banned (the row's own tag says it too)");
  await bo.waitFor(`document.getElementById("screen-login").classList.contains("active")`, "Bo signed out", 15000);
  check(await bo.eval(`fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-BanBo"})}).then((r) => r.ok)`), "signed in again");
  await bo.goto(`${BASE}/`);
  await bo.waitFor(`document.getElementById("screen-banned").classList.contains("active") && !document.getElementById("appeal-open").classList.contains("hidden")`, "the banned screen, Appeal offered", 15000);
  await bo.click("appeal-open");
  await bo.eval(`(document.getElementById("appeal-text").value = "Please look again.", true)`);
  await bo.click("appeal-send");
  await bo.waitFor(`document.getElementById("appeal-status").textContent.includes("waiting for review")`, "appeal waiting", 15000);
  await ann.goto(`${BASE}/admin/appeals`);
  check((await text(ann)).includes("Please look again."), "the appeal on Appeals", await text(ann));
  await ann.eval(`(document.querySelector('[id^="lift-fold-"]').open = true, true)`);
  await submitAndWait(ann, `document.querySelector('.admin-decide [id^="lift-fold-"] button').click()`, "lifted");
  // (B: the appeal's row stays where it was, greyed, "Ban lifted.", nothing
  // in it to tap — the last one too, above the empty note; gone at Refresh)
  const lifted = await ann.eval(`(() => {
    const rows = [...document.querySelectorAll("ul.admin-people > li")].filter((li) => li.textContent.includes("Please look again."));
    return rows.map((li) => ({ done: li.classList.contains("admin-row-done"), says: (li.querySelector(".admin-done") || {}).textContent || "", taps: li.querySelectorAll("form, button").length }));
  })()`);
  check(JSON.stringify(lifted) === JSON.stringify([{ done: true, says: "Ban lifted", taps: 0 }]), "told: Ban lifted. — the appeal's row greyed, nothing to tap", { lifted, text: await text(ann) });
  await submitAndWait(ann, `hoodAdmin.go(location.href)`, "refreshed");
  check(!(await text(ann)).includes("Please look again."), "Refresh: the appeal gone from the list", await text(ann));
  await bo.eval(`(() => { for (const v of ["hidden", "visible"]) { Object.defineProperty(document, "visibilityState", { configurable: true, get: () => v }); document.dispatchEvent(new Event("visibilitychange")); } delete document.visibilityState; return true; })()`);
  await bo.waitFor(`typeof liveNow === "function" && liveNow() && !!state.realUser`, "Bo back in the app, connected", 20000);
  check(!(await active(bo, "screen-banned")), "no banned screen");
  check(ann.errors.length === 0 && bo.errors.length === 0, "no page errors", [ann.errors, bo.errors]);

  await server("admin_reset");
});
