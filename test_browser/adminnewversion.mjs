// The app updated while an admin page stays open (owner, 2026-12-31): the
// old page says so — "Update available — tap to reload", as the app's own —
// and never reloads by itself where something may be typed (Google's "offer
// a page reload"); a save there is made once, then the new page loaded
// whole; what's typed elsewhere, or refused, is never lost. The Updates
// page, its run ended: by itself, once.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";
const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;
const look = (p) => p.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
const SHOWN = `(() => { const b = document.getElementById("admin-new"); return !!b && !b.hidden && b.getClientRects().length > 0; })()`;
const VERSION = `document.querySelector("nav.admin-nav").dataset.version`;
const FRESH = `window.__stay !== 1 && document.readyState === "complete" && !!document.querySelector("nav.admin-nav")`;
const stay = (p) => p.eval(`(window.__stay = 1, true)`);
const stayed = (p) => p.eval(`window.__stay === 1`);
const saves = async () => Number(await serverAsk("currency_saves"));

async function becomeAdmin(p, name) {
  const code = await serverAsk("admin_link");
  await p.goto(`${BASE}/admin/claim?code=${code}`);
  const r = await p.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}, admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, `${name}: made admin`, r);
}

const currency = (code, twice) =>
  `(() => { const f = document.querySelector('form[action="/admin/currency"]'); f.querySelector('[name="currency"]').value = ${JSON.stringify(code)}; const b = f.querySelector('button[type="submit"]'); b.click(); ${twice ? "b.click();" : ""} return true; })()`;

await journey("adminnewversion: the app updated under an open admin page — said, never forced; a save made once, nothing typed lost", async (browser) => {
  await server("admin_reset");
  await server("admin_build one");
  const ann = await browser.person("BT-NvAnn");
  await becomeAdmin(ann, "BT-NvAnn");
  const cleo = await browser.person("BT-NvCleo");
  await becomeAdmin(cleo, "BT-NvCleo");

  step("the same version: nothing said, however often it asks");
  await ann.goto(`${BASE}/admin`);
  await cleo.goto(`${BASE}/admin/people`);
  for (let i = 0; i < 3; i++) await look(ann);
  await new Promise((r) => setTimeout(r, 800));
  check((await ann.eval(VERSION)) === "one" && !(await ann.eval(SHOWN)), "no bar");

  step("updated while both have a page open, something typed: both told, nothing reloaded, the typing there");
  const brand = `document.querySelector('form[action="/admin/look/name"] [name="name"]')`;
  check(await ann.eval(`!!${brand}`), "the name's box found");
  await stay(ann);
  await stay(cleo);
  await ann.eval(`(${brand}.value = "Half typed", true)`);
  await server("admin_build two");
  await look(ann);
  await look(cleo);
  await ann.waitFor(SHOWN, "Ann: told", 10000);
  await cleo.waitFor(SHOWN, "Cleo: told", 10000);
  check((await ann.eval(`document.getElementById("admin-new").textContent`)) === "Update available — tap to reload", "its words");
  await server("admin_build three");
  await look(ann);
  await new Promise((r) => setTimeout(r, 600));
  check((await stayed(ann)) && (await stayed(cleo)), "neither reloaded by itself — a second update either");
  check((await ann.eval(`${brand}.value`)) === "Half typed", "what she typed still there");
  check((await ann.eval(`document.querySelectorAll("#admin-new").length`)) === 1, "one bar");
  // each kind of field, changed: counts as typed; put back: doesn't
  const kinds = await ann.eval(`(() => {
    const was = ${brand}.value, out = [];
    ${brand}.value = ${brand}.defaultValue;
    out.push(["nothing", hoodAdmin.unsaved()]);
    const c = document.querySelector('select[name="currency"]'), cw = c.value;
    c.value = [...c.options].find((o) => o.value !== cw).value; out.push(["a list", hoodAdmin.unsaved()]); c.value = cw;
    const r = document.querySelectorAll('form[action="/admin/approval"] input[type="radio"]'), on = [...r].find((x) => x.checked);
    [...r].find((x) => !x.checked).checked = true; out.push(["a choice", hoodAdmin.unsaved()]); on.checked = true;
    const z = document.querySelector('select[name="zone"]'), zw = z.value;
    z.value = [...z.options].find((o) => o.value !== zw && !o.defaultSelected).value; out.push(["a time zone", hoodAdmin.unsaved()]); z.value = zw;
    if (z.dataset.suggested && z.dataset.suggested !== "UTC") { z.value = "UTC"; if (!hoodAdmin.unsaved()) out.push(["UTC itself", false]); z.value = zw; }
    out.push(["all put back", hoodAdmin.unsaved()]);
    ${brand}.value = was; out.push(["a word", hoodAdmin.unsaved()]);
    return out;
  })()`);
  check(JSON.stringify(kinds.map((k) => k[1])) === "[false,true,true,true,false,true]", "what counts as unsaved", kinds);

  step("on a phone and a computer, in every language's words: on screen, over nothing of the page's end, a toast or the menu");
  const texts = await ann.eval(`(async () => {
    const was = document.documentElement.lang, out = [];
    for (const b of document.querySelectorAll("button[data-tag]")) {
      document.cookie = HoodLang.cookie(b.dataset.tag, false);
      const d = new DOMParser().parseFromString(await (await fetch("/admin")).text(), "text/html");
      out.push(d.getElementById("admin-new").textContent);
    }
    document.cookie = HoodLang.cookie(was, false);
    return out;
  })()`);
  check(new Set(texts).size >= 48, "in every language, its own words", new Set(texts).size);
  for (const [w, h] of [[320, 640], [390, 844], [844, 390], [1280, 800]]) {
    await ann.desktop(w, h);
    const bad = await ann.eval(`(() => {
      const b = document.getElementById("admin-new"), was = b.textContent, out = [];
      const nav = document.querySelector("nav.admin-nav").getBoundingClientRect();
      const box = document.createElement("div"); box.className = "admin-toasts"; box.innerHTML = '<p class="admin-toast">Saved</p>';
      document.body.appendChild(box);
      for (const words of [...new Set(${JSON.stringify(texts)})]) for (const dir of ["ltr", "rtl"]) {
        document.documentElement.dir = dir; b.textContent = words;
        const r = b.getBoundingClientRect(), t = box.firstChild.getBoundingClientRect();
        const over = (a, c) => a.left < c.right - 1 && c.left < a.right - 1 && a.top < c.bottom - 1 && c.top < a.bottom - 1;
        if (r.left < 0 || r.right > innerWidth || r.top < 0 || r.bottom > innerHeight) out.push("off screen: " + words);
        if (b.scrollWidth > b.clientWidth + 1) out.push("cut: " + words);
        if (over(r, t)) out.push("toast: " + words);
        if (over(r, document.querySelector("nav.admin-nav").getBoundingClientRect())) out.push("menu: " + words);
        if (r.height < 44) out.push("small: " + words);
      }
      document.documentElement.dir = "ltr"; box.remove();
      // (the longest words, two lines on a phone)
      b.textContent = ${JSON.stringify(texts)}.sort((x, y) => y.length - x.length)[0];
      // scrolled to the very end: the last card clear of it
      const y = scrollY; scrollTo(0, document.documentElement.scrollHeight);
      const cards = [...document.querySelectorAll(".admin-card")].map((c) => c.getBoundingClientRect().bottom);
      if (Math.max(...cards) > b.getBoundingClientRect().top) out.push("the page's end under it");
      if (document.documentElement.scrollWidth > innerWidth) out.push("sideways");
      scrollTo(0, y); b.textContent = was;
      return out.slice(0, 8);
    })()`);
    check(bad.length === 0, `${w}x${h}: the bar clear of everything`, bad);
  }
  await ann.normalView();

  step("Save in another card with that half typed: saved once, the page kept — the typing not lost, the bar still up");
  let before = await ann.eval(LANDED);
  const first = await saves();
  await ann.eval(currency("EUR"));
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(before)}`, "saved", 15000);
  check((await stayed(ann)) && (await ann.eval(`${brand}.value`)) === "Half typed", "the same page, the typing there");
  await ann.waitFor(SHOWN, "the bar still up", 5000);
  check((await ann.eval(VERSION)) === "one", "still this page's own version");
  check((await saves()) === first + 1, "saved once", [first, await saves()]);

  step("nothing else typed: Save, double-tapped — made once, then the new page, whole");
  await ann.eval(`(${brand}.value = ${brand}.defaultValue, true)`);
  check((await ann.eval(`hoodAdmin.unsaved()`)) === false, "nothing counts as unsaved (the time zone the page suggests itself neither)");
  before = await ann.eval(LANDED);
  const second = await saves();
  await ann.eval(currency("GBP", true));
  await ann.waitFor(`window.__stay !== 1 && document.readyState === "complete" && !!document.querySelector("nav.admin-nav")`, "the new page loaded", 15000);
  check((await ann.eval(VERSION)) === "three" && !(await ann.eval(SHOWN)), "the version running; no bar", await ann.eval(VERSION));
  check((await ann.eval(`document.querySelector('[name="currency"]').value`)) === "GBP", "saved");
  check((await ann.eval(`document.body.innerText.includes("Saved")`)), "and said");
  check((await saves()) === second + 1, "once", [second, await saves()]);

  step("a save refused on an old page: said, the page and its words kept, the bar up");
  await stay(ann);
  await server("admin_build four");
  before = await ann.eval(LANDED);
  await ann.eval(currency("ZZZ"));
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(before)}`, "answered", 15000);
  check((await stayed(ann)) && (await ann.eval(`document.body.innerText`)).includes("Not a currency code"), "refused, said, not reloaded");
  await ann.waitFor(SHOWN, "the bar", 5000);

  step("a save as the server goes away: said, the page kept; again once it's back: saved, the new page");
  await ann.offline(true);
  await ann.eval(currency("CAD"));
  await ann.waitFor(`!!document.querySelector(".admin-toast-error")`, "couldn't reach", 15000);
  check((await stayed(ann)) && (await ann.eval(`document.querySelector('[name="currency"]').value`)) === "CAD", "what she picked still there");
  await ann.offline(false);
  await ann.eval(currency("CAD"));
  await ann.waitFor(`window.__stay !== 1 && document.readyState === "complete" && !!document.querySelector("nav.admin-nav")`, "the new page", 15000);
  check((await ann.eval(VERSION)) === "four" && (await ann.eval(`document.querySelector('[name="currency"]').value`)) === "CAD", "saved, the new version");

  step("the tap reloads — without the address's one-time words; the server away or an error meanwhile: no false bar");
  const away = await ann.answerRequests([{ urlPattern: "*/admin/waiting", status: 502, headers: { "content-type": "text/html" }, body: "<html>Bad gateway</html>" }]);
  await look(ann);
  const t0 = Date.now();
  while (away.seen() < 1 && Date.now() - t0 < 10000) await new Promise((r) => setTimeout(r, 100));
  await new Promise((r) => setTimeout(r, 500));
  check(away.seen() >= 1 && !(await ann.eval(SHOWN)), "an error page isn't a version");
  await away.stop();
  await ann.goto(`${BASE}/admin?saved=currency`);
  await stay(ann);
  await server("admin_build five");
  await look(ann);
  await ann.waitFor(SHOWN, "told", 10000);
  await ann.eval(`(document.getElementById("admin-new").click(), true)`);
  await ann.waitFor(`window.__stay !== 1 && document.readyState === "complete" && !!document.querySelector("nav.admin-nav")`, "reloaded", 15000);
  check((await ann.eval(VERSION)) === "five" && !(await ann.eval(`location.search`)).includes("saved"), "the new page; 'Saved' not said again", await ann.eval(`location.search`));

  step("switched back before she reloads: her page is the running one again — the bar gone");
  await server("admin_build six");
  await look(ann);
  await ann.waitFor(SHOWN, "told", 10000);
  await server("admin_build five");
  await look(ann);
  await ann.waitFor(`!${SHOWN}`, "gone", 10000);

  step("…and switched back, then a save before the next ask: no bar, nor its room left");
  await server("admin_build six");
  await look(ann);
  await ann.waitFor(SHOWN, "told", 10000);
  await server("admin_build five");
  before = await ann.eval(LANDED);
  await ann.eval(currency("USD"));
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(before)}`, "saved", 15000);
  check(!(await ann.eval(SHOWN)) && !(await ann.eval(`document.documentElement.classList.contains("admin-newer")`)), "no bar, no room for one");

  step("a new server's time zone: UTC picked over the one suggested, kept by other cards' saves — twice");
  await ann.timeZone("Asia/Kolkata");
  await ann.goto(`${BASE}/admin`);
  const zone = `(() => { const z = document.querySelector('select[name="zone"]'); return z && { value: z.value, suggested: z.dataset.suggested, unsaved: hoodAdmin.unsaved() }; })()`;
  let Z = await ann.eval(zone);
  check(Z && Z.value === Z.suggested && Z.unsaved === false, "the computer's own suggested, not a change", Z);
  const suggested = Z.suggested;
  await ann.eval(`(document.querySelector('select[name="zone"]').value = "UTC", true)`);
  for (const code of ["EUR", "GBP"]) {
    before = await ann.eval(LANDED);
    await ann.eval(currency(code));
    await ann.waitFor(`${LANDED} !== ${JSON.stringify(before)}`, "saved", 15000);
    Z = await ann.eval(zone);
    check(Z.value === "UTC" && Z.suggested === suggested && Z.unsaved === true, `after ${code}: UTC still picked, still unsaved`, Z);
  }
  await ann.timeZone("");

  step("the Updates page, its run ended: reloaded by itself, once — and not while the run goes on");
  await server("update_setup");
  await server("update_status 1766620100-1 running health");
  await cleo.goto(`${BASE}/admin/update`);
  await cleo.waitFor(`document.getElementById("update").hasAttribute("data-watch")`, "watching", 10000);
  await stay(cleo);
  await server("admin_build seven");
  await look(cleo);
  await cleo.waitFor(SHOWN, "told", 10000);
  check(await stayed(cleo), "the run still going: not reloaded");
  await server("update_status 1766620100-1 done health");
  await cleo.waitFor(`window.__stay !== 1 && document.readyState === "complete" && !!document.querySelector("nav.admin-nav")`, "reloaded by itself", 20000);
  check((await cleo.eval(VERSION)) === "seven" && !(await cleo.eval(SHOWN)), "the new page, no bar");
  check((await cleo.eval(`document.getElementById("update-result").textContent`)).startsWith("Updated to"), "how it ended still said");
  await stay(cleo);
  await look(cleo);
  await new Promise((r) => setTimeout(r, 1000));
  check(await stayed(cleo), "and never again: no loop");

  step("its guard: a page still older than the poll says (two servers, a cache) — reloaded once for that version, then only the bar");
  const cached = await cleo.answerRequests([{ urlPattern: "*/admin/waiting", status: 200, headers: { "content-type": "application/json" }, body: JSON.stringify({ badges: {}, tabs: {}, markers: {}, version: "elsewhere" }) }]);
  await look(cleo);
  await cleo.waitFor(FRESH, "reloaded once", 15000);
  await stay(cleo);
  const asked = cached.seen();
  await look(cleo);
  const t5 = Date.now();
  while (cached.seen() <= asked && Date.now() - t5 < 10000) await new Promise((r) => setTimeout(r, 100));
  await cleo.waitFor(SHOWN, "the bar", 10000);
  await new Promise((r) => setTimeout(r, 800));
  check(await stayed(cleo), "not a second time: no loop");
  await cached.stop();

  step("something just said there — refused — isn't wiped by it");
  await cleo.goto(`${BASE}/admin/update?error=check`);
  check(await cleo.eval(`!!document.querySelector("main [data-result]")`), "said");
  await stay(cleo);
  await cleo.eval(`(hoodAdmin.newer("nine"), true)`);
  await new Promise((r) => setTimeout(r, 600));
  check((await stayed(cleo)) && (await cleo.eval(`!!document.querySelector("main [data-result]")`)), "still there, the bar beside it");

  step("signed out of admin meanwhile: the tap shows the sign-in, no loop");
  await cleo.goto(`${BASE}/admin/people`);
  await cleo.eval(`(hoodAdmin.newer("ten"), true)`);
  await cleo.eval(`fetch("/admin/sign-out", { method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" }, body: "_csrf_token=" + encodeURIComponent(document.querySelector('[name="_csrf_token"]').value) }).then(() => true)`);
  await cleo.eval(`(document.getElementById("admin-new").click(), true)`);
  await cleo.waitFor(`!document.querySelector("nav.admin-nav") && document.readyState === "complete"`, "the tap: out of the panel, the sign-in", 15000);
  await cleo.goto(`${BASE}/privacy`);
  await cleo.goto(`${BASE}/admin`);
  check(await cleo.eval(`!!document.getElementById("admin-google")`), "the sign-in, no bar", await cleo.eval(`location.href`));
  await stay(cleo);
  await new Promise((r) => setTimeout(r, 800));
  check(await stayed(cleo), "no loop there");
  check(ann.errors.length === 0 && cleo.errors.length === 0, "no page errors", [ann.errors, cleo.errors]);
  await server("admin_reset");
});
