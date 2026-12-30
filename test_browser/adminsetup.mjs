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
const ready = (cond) => `document.readyState === "complete" && (${cond})`;

await journey("adminsetup: a new server's setup page, from the link to the first admin", async (browser) => {
  await server("admin_reset");
  await server("setup_open");
  const ann = await browser.person("BT-SetupAnn");
  await ann.phone(360, 740);

  step("the installer's link: the setup page, the code gone from the address");
  await ann.goto(`${BASE}/admin/claim?code=${await serverAsk("admin_link")}`);
  await ann.waitFor(ready(`location.pathname === "/admin/setup" && !!document.querySelector(".setup-steps")`), "the setup page", 15000);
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
  await shot(ann, "setup-phone-keys");

  step("the language picked: the page again in Spanish, and kept");
  await ann.eval(`(() => { const s = document.getElementById("admin-lang"); s.value = "es"; s.dispatchEvent(new Event("change", { bubbles: true })); return true; })()`);
  await ann.waitFor(ready(`document.documentElement.lang === "es" && document.getElementById("admin-lang")?.value === "es"`), "Spanish", 15000);
  const names = await ann.eval(`Array.from(document.getElementById("admin-lang").options).map((o) => o.text)`);
  check(names.indexOf("Deutsch") < names.indexOf("Español") && names.indexOf("Español") < names.indexOf("日本語"), "the list by each language's own name", names);
  await ann.goto(`${BASE}/admin/setup`);
  check((await ann.eval(`document.documentElement.lang`)) === "es", "still Spanish");
  await ann.eval(`(() => { const s = document.getElementById("admin-lang"); s.value = "ar"; s.dispatchEvent(new Event("change", { bubbles: true })); return true; })()`);
  await ann.waitFor(ready(`document.documentElement.lang === "ar"`), "Arabic", 15000);
  check((await ann.eval(`document.documentElement.dir`)) === "rtl", "right to left");
  check((await wide(ann)) <= 0, "nothing wider than the phone in Arabic", await wide(ann));
  await shot(ann, "setup-phone-arabic");
  await ann.eval(`(() => { const s = document.getElementById("admin-lang"); s.value = "en"; s.dispatchEvent(new Event("change", { bubbles: true })); return true; })()`);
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
