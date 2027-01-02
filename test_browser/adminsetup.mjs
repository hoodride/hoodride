// A new server's setup page (wizard part 3), in a real browser, from the
// installer's link to the end: the language picked, Google's steps on a phone
// and a computer (nothing wider than the screen), the address copied, a wrong
// key said, the right ones waited for across the app's restart, then the first
// admin's sign-in — and the page locked. (The root helper's part — the keys
// saved, the app restarted — is the test server's: test/deploy/setup_keys_cases.sh
// has the real one.) SHOTS=folder keeps pictures of it.
import { writeFileSync } from "node:fs";
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";

const ID = "123456789-abc123def.apps.googleusercontent.com";
const SECRET = "GOCSPX-abcdef_ghijklmnop";
const shot = async (p, name) => {
  if (process.env.SHOTS) writeFileSync(`${process.env.SHOTS}/${name}.png`, await p.screenshot());
};
const wide = (p) => p.eval(`document.documentElement.scrollWidth - document.documentElement.clientWidth`);
const send = (p, id, secret) =>
  p.eval(`(() => { const f = document.querySelector('form[action="/admin/setup/keys"]'); f.id.value = ${JSON.stringify(id)}; f.secret.value = ${JSON.stringify(secret)}; f.requestSubmit(); return true; })()`);
// the bar's sheet of languages: those showing, its search, a pick
const listed = (p) => p.eval(`Array.from(document.getElementById("lang-list").children).filter((r) => r.getBoundingClientRect().height > 0).map((r) => r.textContent.trim())`);
const search = (p, words) =>
  p.eval(`(() => { const s = document.getElementById("lang-search"); s.value = ${JSON.stringify(words)}; s.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
const pick = async (p, tag) => {
  await p.click("admin-lang");
  await p.eval(`(document.querySelector('#lang-list [data-tag="${tag}"]').click(), true)`);
};
const ready = (cond) => `document.readyState === "complete" && (${cond})`;

await journey("adminsetup: a new server's setup page, from the link to the first admin", async (browser) => {
  await server("admin_reset");
  await server("setup_open");
  const ann = await browser.person("BT-SetupAnn");
  await ann.phone(360, 740);

  // (a browser that doesn't know CSS's :has() — Firefox before 121, Safari
  // before 15.4 — throws at it: the picker never opened there)
  await ann.onEveryPage(`(() => { for (const C of [Document, Element]) for (const m of ["querySelector", "querySelectorAll"]) { const f = C.prototype[m]; C.prototype[m] = function (s) { if (String(s).includes(":has(")) throw new SyntaxError(s + " is not a valid selector"); return f.call(this, s); }; } })()`);
  step("the installer's link: the setup page, the code gone from the address");
  await ann.goto(`${BASE}/admin/claim?code=${await serverAsk("admin_link")}`);
  // (owner, 2026-12-31) the language first: the browser's own ticked, a search
  await ann.waitFor(ready(`location.pathname === "/admin/setup" && !!document.querySelector(".setup-lang")`), "the language asked first", 15000);
  check((await wide(ann)) <= 0, "nothing wider than the phone", await wide(ann));
  check((await ann.eval(`document.querySelector("#lang-list input:checked").value`)) === "en", "the browser's own ticked");
  check((await ann.eval(`(() => { const b = document.querySelector(".setup-lang button").getBoundingClientRect(); return b.bottom <= innerHeight; })()`)), "Continue in view without scrolling");
  check((await ann.eval(`Array.from(document.querySelectorAll("#lang-list label")).every((l) => { const a = l.querySelector("input").getBoundingClientRect(), b = l.querySelector("span").getBoundingClientRect(); return a.right <= b.left && Math.abs(a.top + a.height / 2 - b.top - b.height / 2) < 4; })`)), "each circle beside its name");
  check((await ann.eval(`!document.getElementById("admin-lang")`)), "one list of languages, not two");
  await shot(ann, "setup-language");
  await search(ann, "bahasa");
  check((await listed(ann)).join() === "Bahasa Indonesia,Bahasa Melayu", "the search finds both", await listed(ann));
  // (a hunter, 2026-12-31: Español searched for, alone on the list, then
  // Continue — and English kept, ticked where nobody saw it)
  const chosen = () =>
    ann.eval(`(() => { const i = document.querySelector("#lang-list input:checked"); return { tag: i && i.value, shown: !!i && i.getBoundingClientRect().height > 0, off: document.querySelector(".setup-lang button").disabled, dim: +getComputedStyle(document.querySelector(".setup-lang button")).opacity < 0.9 }; })()`);
  let now = await chosen();
  check(now.tag === null && now.off && now.dim, "two found, neither ticked: Continue waits for a pick", now);
  await search(ann, "espanol");
  now = await chosen();
  check(now.tag === "es" && now.shown && !now.off && !now.dim, "the only one found: ticked", now);
  await search(ann, "zzzz");
  check((await listed(ann)).length === 0 && (await ann.eval(`!document.getElementById("lang-none").hidden`)), "none found: said");
  // (the spare-server test, 2026-12-31: off, but drawn as bright as ever)
  now = await chosen();
  check(now.off && now.dim, "none found: Continue off, and looks it", now);
  await search(ann, "");
  now = await chosen();
  check(now.tag === "en" && !now.off, "the search emptied: the browser's own again", now);
  // (hunt 2) the one the search ticked, tapped as well — already ticked, it
  // says nothing of a change: emptied, the search went back to English
  const middle = (sel) =>
    ann.eval(`(() => { const r = document.querySelector(${JSON.stringify(sel)}).getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
  const go0 = await middle(".setup-lang button");
  await search(ann, "espanol");
  const row = await middle('#lang-list [data-tag="es"]');
  await ann.tapAt(row.x, row.y);
  const go1 = await middle(".setup-lang button");
  await search(ann, "zzzz");
  const go2 = await middle(".setup-lang button");
  check(go1.y === go0.y && go2.y === go0.y, "Continue never moves as the list grows shorter: a press right after typing counts", { go0, go1, go2 });
  await search(ann, "");
  now = await chosen();
  check(now.tag === "es" && !now.off, "the one tapped kept once the search is emptied", now);
  check((await ann.eval(`(() => { const l = document.getElementById("lang-list").getBoundingClientRect(), n = document.querySelector("#lang-list input:checked").getBoundingClientRect(); return n.top >= l.top && n.bottom <= l.bottom; })()`)), "and in view");

  step("the same question on a computer, and in Arabic: right to left, its own language ticked");
  const fits = async (p, how, rtl) => {
    check((await wide(p)) <= 0, `${how}: nothing wider than the window`, await wide(p));
    check((await p.eval(`document.querySelector(".setup-lang button").getBoundingClientRect().bottom <= innerHeight`)), `${how}: Continue in view`);
    const seen = await p.eval(`(() => { const l = document.getElementById("lang-list").getBoundingClientRect(), i = document.querySelector("#lang-list input:checked"), n = i.parentNode.getBoundingClientRect(), a = i.getBoundingClientRect(), b = i.nextElementSibling.getBoundingClientRect(); return { tag: i.value, inView: n.top >= l.top && n.bottom <= l.bottom, circleRight: a.left >= b.right, circleLeft: a.right <= b.left }; })()`);
    check(seen.tag === (rtl ? "ar" : "en") && seen.inView && (rtl ? seen.circleRight : seen.circleLeft), `${how}: its language ticked, in view, the circle before the name`, seen);
  };
  await ann.desktop(1280, 900);
  // (asked afresh: nothing was sent, so nothing is kept)
  await ann.goto(`${BASE}/admin/setup`);
  await ann.waitFor(ready(`innerWidth === 1280 && !!document.querySelector(".setup-lang")`), "a computer's window", 15000);
  await fits(ann, "a computer", false);
  await shot(ann, "setup-language-computer");
  await ann.speaks("ar-EG,ar;q=0.9,en;q=0.5");
  await ann.phone(360, 740);
  await ann.goto(`${BASE}/admin/setup`);
  await ann.waitFor(ready(`document.documentElement.dir === "rtl" && !!document.querySelector(".setup-lang")`), "asked in Arabic", 15000);
  check((await ann.eval(`document.querySelector("h2").textContent`)) === "اختر لغتك", "the question in Arabic", await ann.eval(`document.querySelector("h2").textContent`));
  await fits(ann, "Arabic on a phone", true);
  await shot(ann, "setup-language-arabic");
  await ann.speaks("en-US,en;q=0.9");
  await ann.goto(`${BASE}/admin/setup`);
  await ann.waitFor(ready(`document.documentElement.lang === "en" && !!document.querySelector(".setup-lang")`), "asked again in English: nothing was picked", 15000);
  await ann.eval(`(document.querySelector('#lang-list input[value="de"]').click(), document.querySelector(".setup-lang button").click(), true)`);
  await ann.waitFor(ready(`document.documentElement.lang === "de" && !!document.querySelector(".setup-steps")`), "the steps, in German", 15000);
  await pick(ann, "en");
  await ann.waitFor(ready(`document.documentElement.lang === "en" && !!document.querySelector(".setup-steps")`), "the setup page", 15000);
  check(!(await ann.eval(`location.href`)).includes("code="), "no code in the address");
  check((await ann.eval(`document.querySelectorAll(".setup-steps > li").length`)) === 13, "13 steps");
  check((await wide(ann)) <= 0, "nothing wider than the phone", await wide(ann));
  await shot(ann, "setup-phone");
  await ann.eval(`(document.querySelectorAll(".setup-steps > li")[10].scrollIntoView(), true)`);
  await shot(ann, "setup-phone-add-uri");
  // the address has the line to itself: Copy below it, never squeezing it
  const copy = await ann.eval(`(() => { const a = document.getElementById("setup-address").getBoundingClientRect(), b = document.getElementById("setup-copy").getBoundingClientRect(); return { address: a.bottom, button: b.top }; })()`);
  check(copy.button >= copy.address, "Copy is below the address", copy);
  await ann.eval(`(document.querySelector(".admin-form").scrollIntoView({ block: "end" }), true)`);
  // a drawn button never looks like one of ours to press (2026-12-31)
  const colors = await ann.eval(`(() => { const c = (s) => getComputedStyle(document.querySelector(s)).backgroundColor; return { drawn: c(".setup-pic .hot"), ours: c("#setup-copy") }; })()`);
  check(colors.drawn !== colors.ours, "a drawing's button isn't the color of a real one", colors);
  await shot(ann, "setup-phone-keys");

  step("on a computer: nothing wider than the window, every step's drawing inside it");
  await ann.desktop(1280, 900);
  await ann.waitFor(`innerWidth === 1280`, "a computer's window", 5000);
  check((await wide(ann)) <= 0, "nothing wider than the window", await wide(ann));
  const out = await ann.eval(`Array.from(document.querySelectorAll(".setup-steps > li")).filter((li) => { const b = li.getBoundingClientRect(); return Array.from(li.querySelectorAll("*")).some((e) => { const r = e.getBoundingClientRect(); return r.width > 0 && (r.right > b.right + 1 || r.left < b.left - 1); }); }).length`);
  check(out === 0, "nothing sticks out of its step", out);
  for (const [name, n] of [["top", 0], ["step3", 2], ["step6", 5], ["step9", 8], ["step12", 11]]) {
    await ann.eval(`(${n} ? document.querySelectorAll(".setup-steps > li")[${n}].scrollIntoView() : scrollTo(0, 0), true)`);
    await shot(ann, `setup-computer-${name}`);
  }
  await ann.phone(360, 740);

  step("the language picked: the page again in Spanish, and kept");
  // (hunt 2) a double tap opens it; its second press isn't one beside it
  const bar = await ann.eval(`(() => { const b = document.getElementById("admin-lang"); b.scrollIntoView({ block: "center" }); const r = b.getBoundingClientRect(); const x = r.left + r.width / 2, y = r.top + r.height / 2; window.__hits = []; addEventListener("click", (e) => window.__hits.push(e.target.id || e.target.tagName), true); return { x, y, on: b.contains(document.elementFromPoint(x, y)), w: innerWidth, h: innerHeight, scroll: scrollY }; })()`);
  check(bar.on, "the language button can be pressed", bar);
  await ann.doubleClick(bar.x, bar.y);
  const two = await ann.eval(`({ open: document.getElementById("lang-sheet").open, hits: window.__hits })`);
  check(two.open && two.hits.length === 2, "a double tap: open, not shut again", { two, bar });
  await ann.click("lang-cancel");
  // the sheet: a search as the app's — no accents needed, the closest first
  await ann.click("admin-lang");
  await ann.waitFor(`document.getElementById("lang-sheet").open`, "the languages", 5000);
  // (its margins kept on every side: the smallest phone, one on its side)
  for (const [w, h] of [[320, 568], [568, 320], [360, 740]]) {
    await ann.phone(w, h);
    await ann.waitFor(`innerWidth === ${w}`, "turned", 5000);
    const b = await ann.eval(`(() => { const s = document.getElementById("lang-sheet").getBoundingClientRect(); return { left: s.left, right: innerWidth - s.right, top: s.top, bottom: innerHeight - s.bottom, list: document.getElementById("lang-list").getBoundingClientRect().height }; })()`);
    check(Math.min(b.left, b.right, b.top, b.bottom) >= 8 && b.list >= 80, `${w}×${h}: room around the sheet, its list usable`, b);
  }
  // a press between its parts isn't one beside it
  const gap = await ann.eval(`(() => { const s = document.getElementById("lang-search").getBoundingClientRect(), l = document.getElementById("lang-list").getBoundingClientRect(); return { x: s.left + s.width / 2, y: (s.bottom + l.top) / 2, room: l.top - s.bottom }; })()`);
  check(gap.room > 4, "a gap to press", gap);
  await ann.tapAt(gap.x, gap.y);
  check(await ann.eval(`document.getElementById("lang-sheet").open`), "a press inside it, between its parts: still open");
  // (the words typed selected with the mouse, let go outside the sheet)
  await ann.drag(gap.x, gap.y - gap.room / 2 - 20, 3, 3);
  check(await ann.eval(`document.getElementById("lang-sheet").open`), "a drag begun in the search, let go beside it: still open");
  check((await wide(ann)) <= 0, "the sheet fits the phone", await wide(ann));
  const inside = await ann.eval(`(() => { const s = document.getElementById("lang-sheet").getBoundingClientRect(); return { left: s.left, right: s.right, top: s.top, bottom: s.bottom, w: innerWidth, h: innerHeight }; })()`);
  check(inside.left >= 0 && inside.right <= inside.w && inside.top >= 0 && inside.bottom <= inside.h, "all of the sheet on the screen", inside);
  check((await ann.eval(`(() => { const l = document.getElementById("lang-list").getBoundingClientRect(), n = document.querySelector('#lang-list [aria-current="true"]').getBoundingClientRect(); return n.top >= l.top && n.bottom <= l.bottom; })()`)), "the one in use in view");
  const names = await listed(ann);
  check(names.indexOf("Deutsch") < names.indexOf("Español") && names.indexOf("Español") < names.indexOf("日本語"), "the list by each language's own name", names);
  await shot(ann, "lang-sheet");
  await search(ann, "espanol");
  check((await listed(ann)).join() === "Español", "espanol finds Español", await listed(ann));
  await search(ann, "japanese");
  check((await listed(ann)).join() === "日本語", "an English name finds it", await listed(ann));
  await search(ann, "zzzz");
  check((await listed(ann)).length === 0 && (await ann.eval(`!document.getElementById("lang-none").hidden`)), "none found: said");
  await ann.click("lang-cancel");
  check(!(await ann.eval(`document.getElementById("lang-sheet").open`)), "Cancel closes it");
  await ann.click("admin-lang");
  check((await listed(ann)).length === names.length, "opened again: every language back");
  await ann.click("lang-cancel");
  await pick(ann, "es");
  await ann.waitFor(ready(`document.documentElement.lang === "es" && document.getElementById("admin-lang")?.textContent === "Español"`), "Spanish", 15000);
  await ann.goto(`${BASE}/admin/setup`);
  check((await ann.eval(`document.documentElement.lang`)) === "es", "still Spanish");
  await pick(ann, "ar");
  await ann.waitFor(ready(`document.documentElement.lang === "ar"`), "Arabic", 15000);
  check((await ann.eval(`document.documentElement.dir`)) === "rtl", "right to left");
  check((await wide(ann)) <= 0, "nothing wider than the phone in Arabic", await wide(ann));
  await shot(ann, "setup-phone-arabic");
  await pick(ann, "en");
  await ann.waitFor(ready(`document.documentElement.lang === "en"`), "English again", 15000);

  step("Copy: the exact address Google must have");
  await ann.eval(`(() => { window.__copied = null; Object.defineProperty(navigator, "clipboard", { configurable: true, value: { writeText: (t) => { window.__copied = t; return Promise.resolve(); } } }); document.getElementById("setup-copy").click(); return true; })()`);
  await ann.waitFor(`document.getElementById("setup-copy").textContent.includes("Copied")`, "Copied", 5000);
  check((await ann.eval(`window.__copied`)) === (await ann.eval(`document.getElementById("setup-address").textContent`)) && /\/auth\/google\/callback$/.test(await ann.eval(`window.__copied`)), "the address copied", await ann.eval(`window.__copied`));

  step("a wrong key: said, nothing sent on");
  await send(ann, "me@example.com", SECRET);
  await ann.waitFor(ready(`location.search.includes("wrong=id") && !!document.querySelector("[role=alert], .admin-note")`), "the wrong key said", 15000);
  check((await serverAsk("setup_request")) === "none", "nothing asked of the helper");

  step("the right keys: waited for, through a restart, then Sign in with Google");
  await send(ann, ID, SECRET);
  await ann.waitFor(ready(`!!document.getElementById("setup-wait")`), "the waiting page", 15000);
  check((await serverAsk("setup_request")) === "keys", "the keys asked for");
  await shot(ann, "setup-waiting");
  // the app away for two asks: no answer, then a proxy's error page
  await ann.eval(`(() => { const real = window.fetch; let n = 0; window.__away = 0; window.fetch = (...a) => { n++; window.__away = n; if (n === 1) return Promise.reject(new TypeError("away")); if (n === 2) return Promise.resolve(new Response("<html>502</html>", { status: 502 })); return real(...a); }; return true; })()`);
  await ann.waitFor(`window.__away >= 2 && !!document.getElementById("setup-wait")`, "still waiting while the app is away", 15000);
  await server("setup_saved");
  await ann.waitFor(ready(`location.pathname === "/admin/setup" && location.search === "" && !!document.querySelector('a[href="/auth/google?admin=1"]')`), "Sign in with Google", 15000);
  check(!(await ann.eval(`document.documentElement.outerHTML`)).includes(SECRET), "the secret never shown again");
  await shot(ann, "setup-saved");

  // (2026-12-31) the installer turns Cloudflare's bot check on from the
  // start: this page's button was a plain link, refused without the check —
  // nobody could have finished an install. Followed through to Google
  step("the bot check on: the first admin, not signed in, passes it here and goes on to Google");
  await server("turnstile_on");
  const zoe = await browser.visitor("BT-SetupZoe");
  await zoe.phone(360, 740);
  const held = await zoe.holdRequests(["https://accounts.google.com/*", "https://challenges.cloudflare.com/*"]);
  await zoe.onEveryPage(`(() => { window.turnstile = { render: (el, opts) => { setTimeout(() => { window.__answered = true; opts.callback("XXXX.DUMMY.TOKEN.XXXX"); }, 200); return "w1"; }, execute: () => {}, reset: () => {}, remove: () => {} }; })()`);
  await zoe.goto(`${BASE}/admin/claim?code=${await serverAsk("admin_link")}`);
  // (the keys are in: only the sign-in is left, no language asked first)
  await zoe.waitFor(ready(`location.pathname === "/admin/setup" && !!document.getElementById("admin-google")`), "Sign in with Google on the setup page", 15000);
  check((await wide(zoe)) <= 0, "nothing wider than the phone, the check's place included", await wide(zoe));
  await zoe.waitFor(`window.__answered === true`, "the check done as the page opens", 10000);
  const t0 = Date.now();
  await zoe.click("admin-google");
  while (held.count("https://accounts.google.com/") < 1 && Date.now() - t0 < 10000) await new Promise((r) => setTimeout(r, 50));
  check(held.count("https://accounts.google.com/") >= 1, "on to Google (the server allowed the start)");
  // (the page is on its way out: asked anything, it never answers)
  await zoe.close();
  await server("turnstile_off");
  // (only the newest link counts: a new one for Ann)
  await ann.goto(`${BASE}/admin/claim?code=${await serverAsk("admin_link")}`);
  await ann.waitFor(ready(`location.pathname === "/admin/setup"`), "the setup page again", 15000);

  step("the first admin signed in: setup over, its page locked, the picker in the panel");
  const r = await ann.eval(`fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-SetupAnn", admin: true})}).then((r) => r.json())`);
  check(r.admin === true, "an admin", r);
  check((await serverAsk("setup_request")) === "done", "the helper told it's done");
  await ann.goto(`${BASE}/admin/setup`);
  check((await ann.eval(`location.pathname`)) === "/admin", "the setup page closed");
  check(await ann.eval(`!!document.querySelector(".admin-nav") && !!document.getElementById("admin-lang")`), "the panel, with its language picker");
  check((await wide(ann)) <= 0, "the panel's bar fits the phone", await wide(ann));
  await shot(ann, "panel-phone");
  check(ann.errors.length === 0, "no page errors", ann.errors);
  await server("admin_reset");
});
