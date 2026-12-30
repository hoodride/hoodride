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

await journey("adminupdate: Updates — check, Update (asks only), the steps live for every admin through the app's restart, the end said", async (browser) => {
  await server("admin_reset");
  await server("update_setup");

  step("Ann and Cleo become admins; Updates is a tab under Admins");
  const ann = await browser.person("BT-UpdAnn");
  const cleo = await browser.person("BT-UpdCleo");
  await becomeAdmin(ann, "BT-UpdAnn");
  await becomeAdmin(cleo, "BT-UpdCleo");
  await ann.goto(`${BASE}/admin/admins`);
  const tabs = await ann.eval(`[...document.querySelectorAll("nav.admin-tabs a")].map((a) => a.getAttribute("href"))`);
  check(JSON.stringify(tabs) === JSON.stringify(["/admin/admins", "/admin/activity", "/admin/update"]), "Admins · Activity · Updates", tabs);

  step("the Updates tab: the running version, Check for updates — no Update before a check");
  await ann.goto(`${BASE}/admin/update`);
  const running = await ann.eval(`document.getElementById("update-running").textContent`);
  check(/^20\d\d\.\d+\.\d+$/.test(running), "the running version shown", running);
  check(await ann.eval(`!!document.getElementById("update-check") && !document.getElementById("update-start")`), "Check for updates, no Update yet");

  step("Check for updates: GitHub's newest, 2099.1.0 — Update to it offered");
  await submitAndWait(ann, `document.getElementById("update-check").click()`, "the checked page");
  let t = await text(ann);
  check(t.includes("Newest release: 2099.1.0"), "the newest release named", t.slice(0, 400));
  check(await ann.eval(`document.getElementById("update-start").textContent.trim()`) === "Update to 2099.1.0", "Update to 2099.1.0");

  // (owner, 2026-12-29: pressed at 9:05, it still said "Last checked 9:03")
  step("Check pressed again a minute and a half later: GitHub asked again — this tap's time, and a version released since");
  await server("update_checked_ago 90 2099.2.0");
  await ann.goto(`${BASE}/admin/update`);
  const LAST = `(() => { const t = document.querySelector("#update-checked time"); return { at: Date.parse(t.getAttribute("datetime")), said: t.textContent }; })()`;
  const before = await ann.eval(LAST);
  await submitAndWait(ann, `document.getElementById("update-check").click()`, "the page checked again");
  const after = await ann.eval(LAST);
  check(after.at - before.at >= 85000 && after.said !== before.said, "'Last checked' moved to this tap", { before, after });
  check((await text(ann)).includes("Newest release: 2099.2.0"), "the version released since");
  await server("update_checked_ago 0 2099.1.0");
  await ann.goto(`${BASE}/admin/update`);

  step("Update: it asks the server (the request file) — recorded — and waits for the updater to begin");
  await submitAndWait(ann, `document.getElementById("update-start").click()`, "the started page");
  check((await serverAsk("update_requested")) === "yes", "the request made (the file the updater's path unit watches)");
  check(await ann.eval(`!document.getElementById("update-waiting").hidden`), "'Starting the update…' shown");
  check(await ann.eval(`!document.getElementById("update-start") && !document.getElementById("update-check")`), "no second Update, no Check, while it starts");

  step("the updater begins (downloading): shown by itself — no tap");
  await server("update_status 1766620000-7 running download");
  await ann.waitFor(`document.querySelector("#update-steps li.update-now")?.dataset.step === "download"`, "downloading shown", 10000);
  let M = await ann.eval(marks);
  check(M.check === "done" && M.download === "now" && M.health === "todo", "found ✓, downloading …, the rest still to come", M);

  step("Cleo, another admin, sees the same run live");
  await cleo.goto(`${BASE}/admin/update`);
  M = await cleo.eval(marks);
  check(M.download === "now", "Cleo: downloading", M);

  step("it moves on (copying the database): both pages follow");
  await server("update_status 1766620000-7 running copy");
  await ann.waitFor(`document.querySelector("#update-steps li.update-now")?.dataset.step === "copy"`, "Ann: copying", 10000);
  await cleo.waitFor(`document.querySelector("#update-steps li.update-now")?.dataset.step === "copy"`, "Cleo: copying", 10000);
  M = await ann.eval(marks);
  check(["check", "download", "verify", "settings", "install"].every((s) => M[s] === "done"), "every step before it ✓", M);

  step("(round P1) a new step, but the page itself an error page: the card kept, 'No answer — still asking' — never left for the error page");
  const pageDown = await ann.answerRequests([{ urlPattern: "*/admin/update/card", status: 502, headers: { "content-type": "text/html" }, body: "<html>Bad gateway</html>" }]);
  await server("update_status 1766620000-7 running changes");
  const t1 = Date.now();
  while (pageDown.seen() < 1 && Date.now() - t1 < 15000) await new Promise((r) => setTimeout(r, 200));
  check(pageDown.seen() >= 1, "the page asked for", pageDown.seen());
  await ann.waitFor(`!document.getElementById("update-restarting").hidden`, "'No answer — still asking' shown", 10000);
  check(await ann.eval(`location.pathname === "/admin/update" && !!document.getElementById("update-steps") && !document.body.innerText.includes("Bad gateway")`), "still the Updates card, not the error page");
  await pageDown.stop();
  await ann.waitFor(`document.querySelector("#update-steps li.update-now")?.dataset.step === "changes"`, "the card drawn again once the page answers", 15000);

  step("the app restarts: its answer an error page, then a page that isn't JSON — 'No answer — still asking', the steps kept, never taken for the end");
  const down = await ann.answerRequests([{ urlPattern: "*/admin/update/status", status: 502, headers: { "content-type": "text/html" }, body: "<html>Bad gateway</html>" }]);
  await ann.waitFor(`!document.getElementById("update-restarting").hidden`, "'No answer — still asking' shown", 10000);
  check((await ann.eval(marks)).changes === "now", "the steps as they were");
  await down.stop();
  const notJson = await ann.answerRequests([{ urlPattern: "*/admin/update/status", status: 200, headers: { "content-type": "text/html" }, body: "<html>Just a moment…</html>" }]);
  // (round P2: one such answer really served before looking)
  const t2 = Date.now();
  while (notJson.seen() < 1 && Date.now() - t2 < 15000) await new Promise((r) => setTimeout(r, 200));
  check(notJson.seen() >= 1, "a page that isn't JSON answered", notJson.seen());
  check(await ann.eval(`!document.getElementById("update-restarting").hidden`), "still 'No answer — still asking'");
  check(!(await text(ann)).includes("Updated to"), "no end said");
  await server("update_status 1766620000-7 running health");
  await notJson.stop();

  step("the app back: the page carries on by itself — checking it answers");
  await ann.waitFor(`document.querySelector("#update-steps li.update-now")?.dataset.step === "health"`, "checking it answers", 10000);
  check(await ann.eval(`document.getElementById("update-restarting").hidden`), "'No answer — still asking' gone");

  step("done: 'Updated to 2099.1.0.' — every step ✓, the page stops asking, Check back");
  await server("update_status 1766620000-7 done health");
  await ann.waitFor(`document.getElementById("update-result") && !document.getElementById("update-result").hidden`, "the end shown", 10000);
  t = await ann.eval(`document.getElementById("update-result").textContent`);
  check(t === "Updated to 2099.1.0.", "said as a fact", t);
  M = await ann.eval(marks);
  check(Object.values(M).length === 9 && Object.values(M).every((m) => m === "done"), "all nine steps ✓", M);
  check(await ann.eval(`!document.getElementById("update").hasAttribute("data-watch") && !!document.getElementById("update-check")`), "no longer asking; Check for updates back");
  await cleo.waitFor(`document.getElementById("update-result")?.textContent === "Updated to 2099.1.0."`, "Cleo: the same end", 10000);

  step("Activity: Ann started an update — to 2099.1.0");
  await ann.goto(`${BASE}/admin/activity`);
  t = await text(ann);
  check(/BT-UpdAnn[^\n]*Update asked for[^\n]*2099\.1\.0/.test(t), "who, what, which version", t.slice(0, 600));

  step("another run that switched back: said as it happened, the step it stopped at ✕");
  await server("update_status 1766620001-8 switched_back health");
  await ann.goto(`${BASE}/admin/update`);
  t = await ann.eval(`document.getElementById("update-result").textContent`);
  // (round P5: what became of it, then what was done — two whole sentences)
  check(t === `2099.1.0 didn't answer. Switched back to ${running}.`, "switched back, said", t);
  check((await ann.eval(marks)).health === "stopped", "checking it answers ✕");

  // (round P9) a run being watched whose status can't be read meanwhile (a
  // word this app doesn't know — say, an updater newer than the app): the
  // card drawn again from what the server says — never "didn't start"
  // guessed beside a run that did start
  // (round P10 — an unreadable status is not an ending: asked on, the page
  // left as it is; only a known state moves it)
  step("a watched run whose status can't be read: the page stays — asked on, nothing guessed");
  await server("update_status 1766620005-12 running copy");
  await ann.goto(`${BASE}/admin/update`);
  await ann.waitFor(`document.getElementById("update").hasAttribute("data-watch")`, "watching the run", 10000);
  await server("update_status 1766620005-12 unknownword copy");
  await ann.eval(`document.getElementById("update").setAttribute("data-start-ms", "300"), hoodAdmin.start()`);
  // (round P12) said as it happens — never only after a reload
  await ann.waitFor(`!document.getElementById("update-unreadable").hidden`, "'can't be read' said", 10000);
  await new Promise((r) => setTimeout(r, 2500));
  check(await ann.eval(`document.getElementById("update").hasAttribute("data-watch")`), "still watching");
  check(await ann.eval(`!!document.getElementById("update-steps")`), "its steps kept");
  check(await ann.eval(`document.getElementById("update-nostart").hidden`), "no 'didn't start' guessed");
  // (round P13) readable again, the very run shown: the note taken down by
  // the script itself — the card never drawn again (a mark on it survives)
  await ann.eval(`document.getElementById("update").dataset.p13 = "1"`);
  await server("update_status 1766620005-12 running copy");
  await ann.waitFor(`document.getElementById("update-unreadable").hidden`, "'can't be read' taken down", 10000);
  check(await ann.eval(`document.getElementById("update").dataset.p13 === "1"`), "by the script — not a card drawn again");
  // readable again — that run ended: the page follows
  await server("update_status 1766620005-12 switched_back health");
  await ann.waitFor(`!document.getElementById("update").hasAttribute("data-watch")`, "the ending followed", 10000);

  step("an update asked for, its status unreadable meanwhile: 'Starting…' stays — never the run before's ending, never Update again");
  await server("update_status 1766620006-13 done health");
  // (C3) the tap time with it — the wait counted from the tap
  await ann.goto(`${BASE}/admin/update?started=1766620006-13&at=${Date.now()}`);
  await ann.waitFor(`!document.getElementById("update-waiting").hidden`, "'Starting…'", 10000);
  await server("update_status 1766620006-13 unknownword health");
  await ann.eval(`document.getElementById("update").setAttribute("data-start-ms", "300"), hoodAdmin.start()`);
  await new Promise((r) => setTimeout(r, 2500));
  check(await ann.eval(`!document.getElementById("update-waiting").hidden`), "'Starting…' kept");
  check(await ann.eval(`document.getElementById("update").hasAttribute("data-watch")`), "still watching");
  check(await ann.eval(`!document.getElementById("update-result") && !document.getElementById("update-start")`), "no old ending, no Update button");
  check(await ann.eval(`document.getElementById("update-nostart").hidden`), "no 'didn't start' guessed");
  // (readable again — that run ended: the next step asks for a NEW run)
  await server("update_status 1766620006-13 switched_back health");

  // (round P12) the page OPENED while the status can't be read (nothing
  // shown, nothing asked for before): watched — asked on, never "didn't
  // start"; the fact said, and taken down once the status reads again
  step("Updates opened while the status can't be read: asked on, the fact said — never 'didn't start'");
  await server("update_status 1766620007-14 unknownword copy");
  await ann.goto(`${BASE}/admin/update`);
  check(await ann.eval(`(() => { const u = document.getElementById("update"); return u.hasAttribute("data-watch") && u.getAttribute("data-before") === "" && u.getAttribute("data-shown") === ""; })()`), "watched, nothing shown before");
  check(await ann.eval(`!document.getElementById("update-unreadable").hidden`), "'can't be read' said");
  await ann.eval(`document.getElementById("update").setAttribute("data-start-ms", "300"), hoodAdmin.start()`);
  await new Promise((r) => setTimeout(r, 2500));
  check(await ann.eval(`document.getElementById("update-nostart").hidden`), "no 'didn't start' guessed");
  check(await ann.eval(`document.getElementById("update").hasAttribute("data-watch")`), "still watching");
  // readable again (that run now shown: the card drawn again — its note hidden)
  await server("update_status 1766620007-14 running copy");
  await ann.waitFor(`document.getElementById("update-unreadable").hidden`, "'can't be read' taken down", 10000);
  await server("update_status 1766620007-14 switched_back health");

  step("an update that never begins: said after the wait (shortened here — Limits.admin_update_start_ms)");
  await ann.goto(`${BASE}/admin/update?checked=1`);
  await submitAndWait(ann, `document.getElementById("update-check").click()`, "checked again");
  await submitAndWait(ann, `document.getElementById("update-start").click()`, "started again");
  check((await serverAsk("update_requested")) === "yes", "asked again");
  await ann.eval(`document.getElementById("update").setAttribute("data-start-ms", "1500"), hoodAdmin.start()`);
  await ann.waitFor(`!document.getElementById("update-nostart").hidden`, "'didn't start' said", 10000);
  check(await ann.eval(`document.getElementById("update-waiting").hidden`), "'Starting…' gone");
  check((await text(ann)).includes("systemctl status hoodride-update"), "where to look, said");

  // (round P11) the first update ever (no status file at all): one that
  // never begins said after the wait, the same
  step("the first update ever, never begun: said after the wait");
  await server("update_status_none");
  await ann.goto(`${BASE}/admin/update?checked=1`);
  await submitAndWait(ann, `document.getElementById("update-check").click()`, "checked again");
  await submitAndWait(ann, `document.getElementById("update-start").click()`, "started, no run before");
  // (saved in place: the page itself says what it waits for)
  check(await ann.eval(`(() => { const u = document.getElementById("update"); return u.hasAttribute("data-watch") && u.getAttribute("data-before") === "" && u.getAttribute("data-shown") === ""; })()`), "waiting for any run");
  await ann.eval(`document.getElementById("update").setAttribute("data-start-ms", "1500"), hoodAdmin.start()`);
  await ann.waitFor(`!document.getElementById("update-nostart").hidden`, "'didn't start' said", 10000);
});
