// Wizard part 2 (owner, 2026-12-25) — the Updates tab's waiting, in a real
// browser (split from adminupdate, round P3: one journey stays well inside
// its time limit): a "busy" answer (429, 503) waited out exactly as its
// Retry-After says, never "No answer — still asking"; a stalled ask given up on and
// asked again; signed out mid-run (an update's restart ends every admin
// session) — while the steps are asked, or while the card is drawn again —
// said, and nothing more asked. The original journey's header follows.
//
// Wizard part 2 (owner, 2026-12-25): the admin panel's Updates tab, in a
// real browser — Check for updates, Update (the newest only; it only ASKS:
// a request file the root-owned updater's path unit watches), then the
// updater's steps live for every admin, from its status file: each new
// step shown without a tap; the app restarting part way (the status
// address answering an error page, or a page that isn't JSON) said as
// "No answer — still asking", never taken for the result; the end said as a fact; an
// update that never begins said after the wait. The updater never runs
// here — the journey writes its status file as it would (server
// "update_status"; the updater itself: test/deploy/update_cases.sh).
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";

// (a page landed: loaded, or put in place after a save — admin.js counts
// those on <html data-swaps>)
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

// each step's mark on the page: {check: "done", download: "now", …}
const marks = `Object.fromEntries([...document.querySelectorAll("#update-steps li")].map((li) => [li.dataset.step, li.className.replace("update-", "")]))`;

await journey("adminupdatewait: Updates — busy answers waited out, a stalled ask given up on, signed out mid-run said", async (browser) => {
  await server("admin_reset");
  await server("update_setup");

  step("Ann becomes an admin; an update runs (copying the database)");
  const ann = await browser.person("BT-UpdWaitAnn");
  await becomeAdmin(ann, "BT-UpdWaitAnn");
  await server("update_status 1766620000-7 running copy");
  await ann.goto(`${BASE}/admin/update`);
  check(await ann.eval(`document.getElementById("update").hasAttribute("data-watch")`), "watching the run");

  step("(round P1) a 'busy' answer (429): waited out as its Retry-After says — never 'No answer — still asking'");
    // (round P2) a long Retry-After (8 s): no ask before it's over
  const busy = await ann.answerRequests([{ urlPattern: "*/admin/update/status", status: 429, headers: { "content-type": "application/json", "retry-after": "8" }, body: '{"error":"rate_limited"}' }]);
  const t0 = Date.now();
  while (busy.seen() < 1 && Date.now() - t0 < 10000) await new Promise((r) => setTimeout(r, 100));
  const firstAt = Date.now();
  while (busy.seen() < 2 && Date.now() - firstAt < 12000) await new Promise((r) => setTimeout(r, 100));
  const gap = Date.now() - firstAt;
  check(busy.seen() >= 2 && gap >= 7500, "asked again only after the 8 s it was told", { seen: busy.seen(), gap });
  check(await ann.eval(`document.getElementById("update-restarting").hidden`), "no 'No answer — still asking' for a busy answer");
  await busy.stop();
  // (round P3) a 503 "busy" the same: waited out as told
  const busy503 = await ann.answerRequests([{ urlPattern: "*/admin/update/status", status: 503, headers: { "content-type": "text/html", "retry-after": "6" }, body: "<html>busy</html>" }]);
  const t5 = Date.now();
  while (busy503.seen() < 1 && Date.now() - t5 < 15000) await new Promise((r) => setTimeout(r, 100));
  const first503 = Date.now();
  while (busy503.seen() < 2 && Date.now() - first503 < 10000) await new Promise((r) => setTimeout(r, 100));
  const gap503 = Date.now() - first503;
  check(busy503.seen() >= 2 && gap503 >= 5500, "a 503 waited out as its Retry-After says", { seen: busy503.seen(), gap503 });
  check(await ann.eval(`document.getElementById("update-restarting").hidden`), "no 'No answer — still asking' for a 503 busy");
  await busy503.stop();

  // (round P3) an ask that never answers (a stalled connection): given up
  // on — "No answer — still asking" said — and asked again
  const stalled = await ann.holdRequests("*/admin/update/status");
  const t6 = Date.now();
  while (stalled.count() < 2 && Date.now() - t6 < 25000) await new Promise((r) => setTimeout(r, 200));
  check(stalled.count() >= 2, "a stalled ask given up on, then asked again", stalled.count());
  await ann.waitFor(`!document.getElementById("update-restarting").hidden`, "'No answer — still asking' for the stalled ask", 5000);
  await stalled.release();
  await ann.waitFor(`document.getElementById("update-restarting").hidden`, "answered again", 15000);

  // (round P12 — RFC 9110: a Retry-After is the server answering) "No
  // answer" up (a 502), then a busy answer: taken down
  const bad = await ann.answerRequests([{ urlPattern: "*/admin/update/status", status: 502, headers: { "content-type": "text/html" }, body: "<html>bad gateway</html>" }]);
  await ann.waitFor(`!document.getElementById("update-restarting").hidden`, "'No answer' for a 502", 15000);
  await bad.stop();
  const busyAgain = await ann.answerRequests([{ urlPattern: "*/admin/update/status", status: 429, headers: { "content-type": "application/json", "retry-after": "2" }, body: '{"error":"rate_limited"}' }]);
  await ann.waitFor(`document.getElementById("update-restarting").hidden`, "a busy answer takes 'No answer' down", 15000);
  // (round P13: by the busy answer — never a normal one slipped in between)
  check(busyAgain.seen() >= 1, "the busy answer seen", busyAgain.seen());
  await busyAgain.stop();

  // (the 80-item check, C9 — reproduced: the app's own error, a 500, said as
  // "No answer from the server" — RFC 9110: a 500 is the server answering,
  // its own failure; a gateway's 502 relays none) said as an error, still
  // asked; a normal answer takes it down
  const failing = await ann.answerRequests([{ urlPattern: "*/admin/update/status", status: 500, headers: { "content-type": "text/html" }, body: "<html>Internal Server Error</html>" }]);
  await ann.waitFor(`!document.getElementById("update-error").hidden`, "'answered with an error' for a 500", 15000);
  check(await ann.eval(`document.getElementById("update-restarting").hidden`), "not 'No answer' for the app's own 500");
  check(await ann.eval(`document.getElementById("update-error").textContent`).then((t) => t.includes("The server answered with an error — still asking.")), "its words");
  // (asked on at its usual pace — up to the card's data-max-ms apart)
  const before500 = failing.seen();
  const t500 = Date.now();
  while (failing.seen() <= before500 && Date.now() - t500 < 15000) await new Promise((r) => setTimeout(r, 200));
  check(failing.seen() > before500, "still asked after the 500", { before500, seen: failing.seen() });
  check(await ann.eval(`!document.getElementById("update-error").hidden`), "still said after the next 500");
  await failing.stop();
  await ann.waitFor(`document.getElementById("update-error").hidden`, "a normal answer takes 'an error' down", 15000);

  // (test-gap review, 2026-12-29 — C9's other half) the run over, the card
  // asked for again and the app answers it with its own error: said as an
  // error there too — never "No answer" — asked on, then the card as it is
  step("the run over, the card answered with an error: said as that, asked on, then shown");
  const badCard = await ann.answerRequests([{ urlPattern: "*/admin/update/card*", status: 500, headers: { "content-type": "text/html" }, body: "<html>Internal Server Error</html>" }]);
  await server("update_status 1766620002-9 done health");
  await ann.waitFor(`!document.getElementById("update-error").hidden`, "'answered with an error' for the card's 500", 20000);
  check(badCard.seen("http") >= 1, "the card's 500 seen", badCard.seen("http"));
  check(await ann.eval(`document.getElementById("update-restarting").hidden`), "not 'No answer' for the card's 500");
  await badCard.stop();
  await ann.waitFor(`!document.getElementById("update").hasAttribute("data-watch")`, "the card as it is: nothing watched any more", 20000);

  step("(round P2) signed out mid-run (idle or over its time, as in a long update): said, the page stops asking — never 'No answer — still asking' for good");
  await ann.goto(`${BASE}/admin/update`);
  await server("update_status 1766620002-9 running copy");
  await ann.goto(`${BASE}/admin/update`);
  check(await ann.eval(`document.getElementById("update").hasAttribute("data-watch")`), "watching the run");
  // (round P13) its status unreadable when the sign-out comes: that note
  // ("still asking") taken down too — nothing more is asked
  await server("update_status 1766620002-9 unknownword copy");
  await ann.waitFor(`!document.getElementById("update-unreadable").hidden`, "'can't be read' said", 15000);
  await server("admin_signout_all");
  await ann.waitFor(`!document.getElementById("update-signedout").hidden`, "'Signed out' said", 15000);
  // (review of 2026.12.7 — the first fix undone by the browser itself:
  // sent to /admin, it went there, and that page put the old cookie back)
  // each background ask, followed to its end as the browser does: a 401,
  // no other page asked for
  const asks = await ann.eval(`(async () => { performance.clearResourceTimings(); const out = []; for (const u of ["/admin/waiting", "/admin/stats", "/admin/update/status", "/admin/update/card"]) { const r = await fetch(u, { credentials: "same-origin" }); out.push([u, r.status, r.redirected, new URL(r.url).pathname]); } return out; })()`);
  check(asks.every(([u, code, moved, at]) => code === 401 && !moved && at === u), "a background ask, signed out: a 401 — the browser taken nowhere", asks);
  check(await ann.eval(`document.getElementById("update-restarting").hidden`), "not 'No answer — still asking'");
  check(await ann.eval(`document.getElementById("update-unreadable").hidden`), "not 'can't be read — still asking'");
  const asksAfter = await ann.holdRequests(["*/admin/update/status", "*/admin/update/card"]);
  await new Promise((r) => setTimeout(r, 7000));
  check(asksAfter.count() === 0, "nothing more asked", asksAfter.count());
  await asksAfter.release();
  await becomeAdmin(ann, "BT-UpdWaitAnn");
  await server("update_status 1766620002-9 done health");

  step("(round P3) signed out while the card is drawn again: said, nothing more asked");
  await server("update_status 1766620003-10 running copy");
  await ann.goto(`${BASE}/admin/update`);
  // (the status answers a new step; the card itself sent to sign in)
  const cardOut = await ann.answerRequests([{ urlPattern: "*/admin/update/card", status: 302, headers: { location: "/admin" }, body: "" }]);
  await server("update_status 1766620003-10 running changes");
  await ann.waitFor(`!document.getElementById("update-signedout").hidden`, "'Signed out' said for the card", 15000);
  await cardOut.stop();
  const after = await ann.holdRequests(["*/admin/update/status", "*/admin/update/card"]);
  await new Promise((r) => setTimeout(r, 7000));
  check(after.count() === 0, "nothing more asked", after.count());
  await after.release();
  await server("update_status 1766620003-10 done health");

});
