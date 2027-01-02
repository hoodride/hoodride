// The admin panel's tabs with their red numbers (owner, 2026-12-31), on a
// phone in every language: the one open always in sight, nothing cut, the
// page itself never sideways.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";

await journey("admintabs: the tabs and their red numbers on a phone, in every language", async (browser) => {
  await server("admin_reset");
  const ann = await browser.person("BT-TabAnn");
  const code = await serverAsk("admin_link");
  await ann.goto(`${BASE}/admin/claim?code=${code}`);
  await ann.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: "BT-TabAnn", admin: true})}).then((r) => r.json())`
  );
  let longest = 0;
  for (const path of ["/admin/people", "/admin/approvals", "/admin/reports", "/admin/appeals"]) {
    await ann.goto(`${BASE}${path}`);
    const navs = await ann.eval(`(async () => {
      const was = document.documentElement.lang, out = [];
      for (const b of document.querySelectorAll("button[data-tag]")) {
        document.cookie = HoodLang.cookie(b.dataset.tag, false);
        const d = new DOMParser().parseFromString(await (await fetch(location.pathname)).text(), "text/html");
        out.push({ lang: b.dataset.tag, dir: d.documentElement.dir || "ltr", html: d.querySelector("nav.admin-tabs").innerHTML });
      }
      document.cookie = HoodLang.cookie(was, false);
      return out;
    })()`);
    check(navs.length >= 50, "every language", navs.length);
    for (const [w, h] of [[320, 640], [390, 844]]) {
      step(`${path}, ${w} wide: each tab with a big number`);
      await ann.phone(w, h);
      const got = await ann.eval(`(() => {
        const nav = document.querySelector("nav.admin-tabs"), was = nav.innerHTML, bad = [], long = [];
        for (const n of ${JSON.stringify(navs)}) {
          document.documentElement.dir = n.dir;
          nav.innerHTML = n.html;
          nav.querySelectorAll(".admin-badge").forEach((b) => b.remove());
          nav.querySelectorAll("a").forEach((a) => a.insertAdjacentHTML("beforeend", ' <span class="admin-badge">128</span>'));
          nav.scrollLeft = 0;
          hoodAdmin.start();
          const box = nav.getBoundingClientRect();
          if (nav.scrollWidth > nav.clientWidth + 1) long.push(n.lang);
          const open = nav.querySelector('[aria-current="page"]').getBoundingClientRect();
          if (open.left < box.left - 1 || open.right > box.right + 1) bad.push(n.lang + ": the open tab out of sight");
          for (const a of nav.querySelectorAll("a")) {
            const r = a.getBoundingClientRect(), b = a.querySelector(".admin-badge").getBoundingClientRect();
            if (b.left < r.left - 1 || b.right > r.right + 1 || b.bottom > r.bottom + 1 || b.top < r.top - 1) bad.push(n.lang + ": number out of its tab");
            if (r.bottom > box.bottom + 1) bad.push(n.lang + ": cut");
          }
          if (document.documentElement.scrollWidth > innerWidth) bad.push(n.lang + ": page sideways");
        }
        document.documentElement.dir = "ltr"; nav.innerHTML = was;
        return { bad: bad.slice(0, 20), long };
      })()`);
      console.log(`${path} ${w}: longer than the screen in ${got.long.length}: ${got.long.join(" ")}`);
      longest = Math.max(longest, got.long.length);
      check(got.bad.length === 0, "all in order", got.bad);
    }
  }
  check(longest > 0, "some languages' tabs longer than 320 px: the check had something to scroll", longest);

  step("People's filters, a row of their own: the last one open, in sight, in every language at 320 px");
  await ann.phone(320, 640);
  await ann.goto(`${BASE}/admin/people`);
  const last = await ann.eval(`[...document.querySelectorAll("nav.admin-views a")].pop().getAttribute("href")`);
  const langs = await ann.eval(`[...document.querySelectorAll("button[data-tag]")].map((b) => b.dataset.tag)`);
  let long = 0;
  for (const lang of ["en", "ta", "ml", "de", "fr", "hu", "ar", "ur"].filter((l) => langs.includes(l))) {
    await ann.eval(`(document.cookie = HoodLang.cookie(${JSON.stringify(lang)}, false), true)`);
    await ann.goto(`${BASE}${last}`);
    const at = await ann.eval(`(() => { const n = document.querySelector("nav.admin-views"), b = n.getBoundingClientRect(), r = n.querySelector('[aria-current="page"]').getBoundingClientRect(); return { lang: document.documentElement.lang, long: n.scrollWidth > n.clientWidth + 1, ok: r.left >= b.left - 1 && r.right <= b.right + 1 }; })()`);
    check(at.lang === lang && at.ok, "the open filter in sight", at);
    if (at.long) long++;
  }
  check(long > 0, "one of them longer than the screen", long);

  step("a number come while the page is open: the open tab pushed along, still in sight");
  let moved = 0;
  for (const lang of ["ta", "ml", "de", "fr", "hu", "nl"]) {
    await ann.eval(`(document.cookie = HoodLang.cookie(${JSON.stringify(lang)}, false), true)`);
    await ann.goto(`${BASE}/admin/appeals`);
    const was = await ann.eval(`document.querySelector("nav.admin-tabs").scrollWidth`);
    const poll = await ann.answerRequests([{ urlPattern: "*/admin/waiting", status: 200, headers: { "content-type": "application/json" }, body: JSON.stringify({ badges: {}, tabs: { "/admin/reports": 128, "/admin/appeals": 128 }, markers: {} }) }]);
    await ann.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
    await ann.waitFor(`document.querySelectorAll("nav.admin-tabs .admin-badge").length === 2`, "the numbers", 10000);
    await poll.stop();
    const at = await ann.eval(`(() => { const n = document.querySelector("nav.admin-tabs"), b = n.getBoundingClientRect(), r = n.querySelector('[aria-current="page"]').getBoundingClientRect(); return { w: n.scrollWidth, c: n.clientWidth, ok: r.left >= b.left - 1 && r.right <= b.right + 1 }; })()`);
    check(at.ok, `${lang}: still in sight`, at);
    if (at.w > at.c + 1 && at.w > was) moved++;
  }
  check(moved > 0, "in some it was pushed past the edge", moved);

  step("an answer asked before a save and come after it: its old number never put back");
  await ann.eval(`(document.cookie = HoodLang.cookie("en", false), true)`);
  await ann.goto(`${BASE}/admin/reports`);
  await ann.eval(`(() => {
    const real = window.fetch;
    window.fetch = (u, o) => String(u) === "/admin/waiting" && !window.__held ? new Promise((done) => { window.__held = () => done(new Response(JSON.stringify({ badges: { "/admin/reports": 9 }, tabs: { "/admin/reports": 9 }, markers: {} }), { headers: { "content-type": "application/json" } })); }) : real(u, o);
    document.dispatchEvent(new Event("visibilitychange"));
    return true;
  })()`);
  await ann.waitFor(`typeof window.__held === "function"`, "asked", 5000);
  const swaps = await ann.eval(`document.documentElement.getAttribute("data-swaps")`);
  await ann.eval(`(hoodAdmin.go(location.href), true)`);
  await ann.waitFor(`document.documentElement.getAttribute("data-swaps") !== ${JSON.stringify(swaps)}`, "the page put again", 15000);
  await ann.eval(`(window.__held(), true)`);
  await new Promise((r) => setTimeout(r, 500));
  check((await ann.eval(`document.querySelectorAll(".admin-badge").length`)) === 0, "no old number");

  step("…but a search landing meanwhile changes only the list: the number shown");
  await ann.goto(`${BASE}/admin/people`);
  await ann.eval(`(() => {
    const real = window.fetch;
    window.fetch = (u, o) => String(u) === "/admin/waiting" && !window.__held ? new Promise((done) => { window.__held = () => done(new Response(JSON.stringify({ badges: { "/admin/reports": 9 }, tabs: {}, markers: {} }), { headers: { "content-type": "application/json" } })); }) : real(u, o);
    document.dispatchEvent(new Event("visibilitychange"));
    const q = document.querySelector('form.admin-search [name="q"]'); q.focus(); q.value = "BT-Tab"; q.dispatchEvent(new Event("input", { bubbles: true }));
    return true;
  })()`);
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Tab"`, "the search landed", 15000);
  await ann.eval(`(window.__held(), true)`);
  await ann.waitFor(`(document.querySelector("nav.admin-nav .admin-badge") || {}).textContent === "9"`, "the number", 5000);

  step("an answer from the version before (a rollback): no tabs, no version — nothing breaks, no bar");
  const old = await ann.answerRequests([{ urlPattern: "*/admin/waiting", status: 200, headers: { "content-type": "application/json" }, body: JSON.stringify({ badges: { "/admin/reports": 3 }, markers: {} }) }]);
  await ann.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(`(document.querySelector("nav.admin-nav .admin-badge") || {}).textContent === "3"`, "its number", 10000);
  check(await ann.eval(`document.getElementById("admin-new").hidden`), "no bar");
  await old.stop();
  check(ann.errors.length === 0, "no page errors", ann.errors);

  step("another account's trips, numbers and chats left in this browser: gone as an admin page opens; hers and the device's kept");
  const id = await ann.eval(`document.body.dataset.user`);
  const seed = `(() => { for (const k of ["trips_77", "places_77", "myphone_77", "chat_77_5", "spot_77", "trips_${id}"]) localStorage.setItem("hoodride_" + k, "[]"); return true; })()`;
  const left = `Object.keys(localStorage).filter((k) => /_77(_|$)/.test(k)).length`;
  await ann.eval(seed);
  await ann.goto(`${BASE}/admin`);
  check((await ann.eval(left)) === 0 && (await ann.eval(`localStorage.getItem("hoodride_trips_${id}")`)) !== null, "the other's gone, hers there");
  step("…and as the app opens");
  await ann.eval(seed);
  await ann.normalView();
  await ann.goto(`${BASE}/`);
  await ann.waitFor(`typeof state !== "undefined" && !!state.realUser`, "the app, signed in", 20000);
  check((await ann.eval(left)) === 0 && (await ann.eval(`localStorage.getItem("hoodride_trips_${id}")`)) !== null, "the other's gone, hers there");
  await server("admin_reset");
});
