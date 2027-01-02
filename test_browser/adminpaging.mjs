// The admin's People and Reports lists a batch at a time (owner, 2026-12-19
// — NN/g's load-more for lookup lists): everyone A→Z, or those by a name;
// the next batch comes as the admin nears the end, or on a tap of "Show
// more"; a save in place keeps every row that was showing; the address
// says how many (a reload draws as many).
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";
// (a page landed: loaded, or put in place after a save — admin.js counts
// those on <html data-swaps>)
const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;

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

const ROWS = `document.querySelectorAll("ul.admin-people[data-paged] > li:not(.admin-row-done)").length`;
const ALL = `document.querySelectorAll("ul.admin-people[data-paged] > li").length`;
const MORE = `!!document.querySelector("p.admin-more a[data-more]")`;
const NAMES = `[...document.querySelectorAll("ul.admin-people[data-paged] > li strong")].map((s) => s.textContent)`;
const KEYS = `[...document.querySelectorAll("ul.admin-people[data-paged] > li:not(.admin-row-done)")].map((li) => (li.querySelector('input[name="user_id"]') || {}).value)`;
const toEnd = `(window.scrollTo(0, document.body.scrollHeight), true)`;
// (round B2) the page's own fetch wrapped: requests whose address contains
// `match` (and of `method`, if given) held until __release(), answered with
// `status`, or let through; every search ask counted (__asks — even ones
// stopped before the network), every stop counted (__aborts);
// `ignoreAbort`: a held one answers even after it was stopped
// (round B6) every form send the page makes, counted the moment it's made
// — beside the network's own count (countPosts): neither a late network
// event nor a fixed wait can hide one
const PAGEPOSTS = (part) => `(() => { const f = window.fetch; window.__posted = 0; window.fetch = function (u, o) { if (o && String(o.method || "").toUpperCase() === "POST" && String(u).includes(${JSON.stringify(part)})) window.__posted++; return f.apply(this, arguments); }; return true; })()`;

const STUB = (opts) => `(() => {
  const real = window.__realFetch || window.fetch;
  window.__realFetch = real;
  window.__asks = []; window.__aborts = 0; window.__held = [];
  const m = ${JSON.stringify(opts)};
  window.fetch = (u, o) => {
    const url = String(u);
    if (url.includes("/admin/people?q=") || url.endsWith("/admin/people")) {
      window.__asks.push(url);
      // (round B5: when each was asked, on the page's own clock — timing
      // checked in the page, never by a reading from outside it)
      (window.__askAt = window.__askAt || []).push(performance.now());
    }
    const hit = m.match && url.includes(m.match) && (!m.method || ((o && o.method) || "GET") === m.method);
    if (!hit) return real(u, o);
    if (m.status) return Promise.resolve(new Response("busy", { status: m.status }));
    // (round B3: the server asked AT ONCE, its answer held — a late answer
    // is the server's state when it was asked, never after a save)
    const answer = real(u, Object.assign({}, o, { signal: undefined }));
    return new Promise((ok, no) => {
      const sig = o && o.signal;
      const entry = { go: () => answer.then(ok, no) };
      const stopped = () => {
        window.__aborts++;
        if (!m.ignoreAbort) {
          const k = window.__held.indexOf(entry);
          if (k >= 0) window.__held.splice(k, 1);
          no(new DOMException("aborted", "AbortError"));
        }
      };
      if (sig && sig.aborted) return stopped();
      if (sig) sig.addEventListener("abort", stopped);
      window.__held.push(entry);
    });
  };
  window.__release = (i) => { const h = i == null ? window.__held.splice(0) : window.__held.splice(i, 1); h.forEach((e) => e.go()); return h.length; };
  return true;
})()`;
const QBOX = `document.querySelector('form.admin-search input[name="q"]')`;
const typeIn = (text) => `(() => { const b = ${QBOX}; b.focus(); b.value = ${JSON.stringify(text)}; b.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`;

await journey("adminpaging: People and Reports a batch at a time — scrolled to, or Show more; a save keeps them all", async (browser) => {
  await server("admin_reset");
  const ann = await browser.person("BT-PageAnn");
  await becomeAdmin(ann, "BT-PageAnn");
  await server("make_people 120 BT-Pg");

  step("People by a name: the first 50, A→Z, and Show more");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  check((await ann.eval(ROWS)) === 50 && (await ann.eval(MORE)), "50 and Show more", await ann.eval(ROWS));
  const first = await ann.eval(NAMES);
  check(JSON.stringify(first) === JSON.stringify([...first].sort()), "A→Z", first.slice(0, 5));

  // (round 29) a person of the first batch renamed meanwhile — now in a
  // later one: shown once, never twice
  await server("rename BT-Pg010 BT-Pg0605");

  step("scrolled to the end, twice: the second and third batches come by themselves — none twice");
  await ann.eval(toEnd);
  await ann.waitFor(`${ROWS} >= 99 && ${MORE}`, "the second batch (one of it already shown) and Show more again", 15000);
  await ann.eval(toEnd);
  await ann.waitFor(`${ROWS} === 120 && !${MORE}`, "all 120, no Show more left", 15000);
  const keys = await ann.eval(KEYS);
  check(new Set(keys).size === keys.length && keys.length === 120, "each person once", keys.length);
  // (round 29) the address says how many — a reload draws as many
  check(new URL(await ann.eval(`location.href`)).searchParams.get("shown") === "120", "the address: shown=120", await ann.eval(`location.href`));
  // (round 29) the added rows' dates in the admin's own — never the server's UTC
  check(!(await ann.eval(`[...document.querySelectorAll("ul.admin-people[data-paged] > li")].slice(-5).some((li) => /UTC/.test((li.querySelector("time") || {}).textContent || ""))`)), "the added rows' dates: local");
  await ann.eval(`(window.__marker = 1, location.reload(), true)`);
  await ann.waitFor(`window.__marker === undefined && document.readyState === "complete" && !!document.querySelector("ul.admin-people")`, "the page again", 15000);
  check((await ann.eval(ROWS)) === 120, "after a reload: still 120", await ann.eval(ROWS));

  step("Show more tapped: the next batch; Ctrl-click: left to the browser (a new tab)");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  const ctrl = await ann.eval(`(() => {
    let prevented = null;
    const look = (e) => { prevented = e.defaultPrevented; e.preventDefault(); };
    window.addEventListener("click", look);
    const a = document.querySelector("p.admin-more a[data-more]");
    const out = [];
    for (const o of [{ ctrlKey: true }, { metaKey: true }, { shiftKey: true }, { altKey: true }, { button: 1 }]) {
      a.dispatchEvent(new MouseEvent("click", Object.assign({ bubbles: true, cancelable: true }, o)));
      out.push(prevented);
    }
    window.removeEventListener("click", look);
    return out;
  })()`);
  check(JSON.stringify(ctrl) === "[false,false,false,false,false]", "Ctrl/Cmd/Shift/Alt/middle click: not taken over", ctrl);
  await ann.eval(`(document.querySelector("p.admin-more a[data-more]").click(), true)`);
  await ann.waitFor(`${ROWS} >= 100`, "100 after the tap", 15000);

  step("a save on a row of the second batch: every row still there");
  const row = `[...document.querySelectorAll("ul.admin-people[data-paged] > li")].find((l) => l.textContent.includes("BT-Pg065"))`;
  const before = await ann.eval(ROWS);
  await submitAndWait(ann, `${row}.querySelector('form[action="/admin/people/reports"] button').click()`, "BT-Pg065's reporting off");
  check((await ann.eval(ROWS)) === before, "as many showing", { before, now: await ann.eval(ROWS) });
  check(await ann.eval(`!!${row}`), "BT-Pg065: still in the list");

  // (round 30) a new tab's Show more (a page that starts after a place):
  // a save there, and a reload after more loaded, keep that place
  step("a page after a place (a new tab's Show more): a save and a reload keep it");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  const tabHref = await ann.eval(`document.querySelector("p.admin-more a[data-more]").href`);
  await ann.goto(tabHref);
  const firstThere = await ann.eval(`${NAMES}[0]`);
  check(firstThere !== "BT-Pg001", "it starts after the first batch", firstThere);
  const there = `[...document.querySelectorAll("ul.admin-people[data-paged] > li")].find((l) => l.textContent.includes(${JSON.stringify(firstThere)}))`;
  await submitAndWait(ann, `${there}.querySelector('form[action="/admin/people/reports"] button').click()`, "a save there");
  check((await ann.eval(`${NAMES}[0]`)) === firstThere, "after the save: the same place", await ann.eval(`${NAMES}[0]`));
  await ann.eval(toEnd);
  await ann.waitFor(`!${MORE}`, "the rest there", 15000);
  await ann.eval(`(window.__marker = 1, location.reload(), true)`);
  await ann.waitFor(`window.__marker === undefined && document.readyState === "complete" && !!document.querySelector("ul.admin-people")`, "the page again", 15000);
  check((await ann.eval(`${NAMES}[0]`)) === firstThere, "after a reload: the same place", await ann.eval(`${NAMES}[0]`));

  // (round 31) a Refresh on a page after a place: that place kept; a batch
  // on its way stopped by it
  step("a Refresh on a page after a place, a batch on its way: the place kept, the batch stopped");
  await ann.goto(tabHref);
  await ann.eval(`(() => {
    const real = window.fetch;
    window.__realFetch = real;
    window.fetch = (u, o) => (String(u).includes("after=") && o && o.headers && o.headers["x-hood-batch"] ? new Promise((ok) => setTimeout(ok, 2000)).then(() => real(u, o)) : real(u, o));
    window.__most = 0;
    new MutationObserver(() => { window.__most = Math.max(window.__most, ${ROWS}); }).observe(document.querySelector("main"), { childList: true, subtree: true });
    return true;
  })()`);
  const tabRows = await ann.eval(ROWS);
  await ann.eval(`(document.querySelector("p.admin-more a[data-more]").click(), true)`);
  await submitAndWait(ann, `hoodAdmin.go(location.href)`, "refreshed");
  check((await ann.eval(`${NAMES}[0]`)) === firstThere, "after the Refresh: the same place", await ann.eval(`${NAMES}[0]`));
  check((await ann.eval(`window.__most`)) <= tabRows, "the batch stopped, never shown", await ann.eval(`window.__most`));
  await ann.eval(`(window.fetch = window.__realFetch, true)`);

  // (round 30) a batch on its way when a save starts: stopped — never shown
  // a moment, then taken away by the save's page (with what was typed in it)
  step("a batch on its way when a save starts: stopped, never shown and taken away");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  await ann.eval(`(() => {
    const real = window.fetch;
    window.__realFetch = real;
    window.fetch = (u, o) => {
      const slow = (ms) => new Promise((ok) => setTimeout(ok, ms));
      if (o && o.method === "POST") return slow(3000).then(() => real(u, o));
      if (String(u).includes("after=")) return slow(1500).then(() => real(u, o));
      return real(u, o);
    };
    window.__most = 0;
    new MutationObserver(() => { window.__most = Math.max(window.__most, ${ROWS}); }).observe(document.querySelector("main"), { childList: true, subtree: true });
    return true;
  })()`);
  const five = `[...document.querySelectorAll("ul.admin-people[data-paged] > li")].find((l) => l.textContent.includes("BT-Pg005"))`;
  await ann.eval(`(document.querySelector("p.admin-more a[data-more]").click(), true)`);
  await submitAndWait(ann, `${five}.querySelector('form[action="/admin/people/reports"] button').click()`, "the save landed");
  const most = await ann.eval(`window.__most`);
  await ann.eval(`(window.fetch = window.__realFetch, true)`);
  check(most <= 50, "never more than 50 before the save landed", most);

  // (round 30) a save that failed while the list's end was in view: the next
  // batch asked for once it's done — never the link left in view, asking
  // nothing
  step("a save that failed with the list's end in view: the next batch comes after it");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  await ann.eval(`(() => {
    const real = window.fetch;
    window.__realFetch = real;
    window.fetch = (u, o) => {
      if (o && o.method === "POST") return new Promise((ok) => setTimeout(() => ok(new Response("busy", { status: 503, headers: { "content-type": "text/plain" } })), 1500));
      return real(u, o);
    };
    return true;
  })()`);
  await ann.eval(`(${five}.querySelector('form[action="/admin/people/reports"] button').click(), true)`);
  await ann.eval(`new Promise((ok) => setTimeout(ok, 200)).then(() => (window.scrollTo(0, document.body.scrollHeight), true))`);
  await ann.waitFor(`${ROWS} >= 99`, "the next batch, after the failed save", 15000);
  await ann.eval(`(window.fetch = window.__realFetch, true)`);

  // (round 31) a batch on its way, stopped by a save that then fails: asked
  // for again once the save is done — never the link left in view, asking
  // nothing
  step("a batch stopped by a save that then failed: asked for again");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  await ann.eval(`(() => {
    const real = window.fetch;
    window.__realFetch = real;
    let first = true;
    window.fetch = (u, o) => {
      if (o && o.method === "POST") return new Promise((ok) => setTimeout(() => ok(new Response("busy", { status: 503, headers: { "content-type": "text/plain" } })), 800));
      if (String(u).includes("after=") && first) {
        first = false;
        // (stopped as a real fetch is: at once)
        const sig = o && o.signal;
        return new Promise((ok, no) => {
          const t = setTimeout(ok, 1500);
          if (sig) sig.addEventListener("abort", () => (clearTimeout(t), no(new DOMException("stopped", "AbortError"))));
        }).then(() => real(u, o));
      }
      return real(u, o);
    };
    return true;
  })()`);
  await ann.eval(toEnd);
  await ann.eval(`new Promise((ok) => setTimeout(ok, 200)).then(() => (${five}.querySelector('form[action="/admin/people/reports"] button').click(), true))`);
  await ann.waitFor(`${ROWS} >= 99`, "the batch, asked again after the failed save", 15000);
  await ann.eval(`(window.fetch = window.__realFetch, true)`);

  // (the standard's failure rule) a batch that fails, the link still in
  // view: never asked again and again against a server that's down — a tap
  // asks again
  step("a batch that fails with the link in view: asked once, not in a loop; a tap asks again");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  await ann.eval(`(() => {
    const real = window.fetch;
    window.__realFetch = real;
    window.__asks = 0;
    window.fetch = (u, o) => {
      if (String(u).includes("after=")) {
        window.__asks++;
        return Promise.resolve(new Response("busy", { status: 503, headers: { "content-type": "text/plain" } }));
      }
      return real(u, o);
    };
    return true;
  })()`);
  await ann.eval(toEnd);
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 3000))`);
  const asks = await ann.eval(`window.__asks`);
  check(asks === 1, "asked once in 3 s", asks);
  await ann.eval(`(window.fetch = window.__realFetch, document.querySelector("p.admin-more a[data-more]").click(), true)`);
  await ann.waitFor(`${ROWS} >= 99`, "a tap: the next batch", 15000);

  // (round 32 test gaps) a stub of the network: `rules` — [match, ms, status]
  // — a batch ask (x-hood-batch), a save (POST), or the list's own page;
  // each stopped at once by its signal, as a real fetch
  const stub = (rules) => ann.eval(`(() => {
    const real = window.__realFetch || window.fetch;
    window.__realFetch = real;
    window.__asks = 0;
    const rules = ${JSON.stringify(rules)};
    window.fetch = (u, o) => {
      const batch = !!(o && o.headers && o.headers["x-hood-batch"]);
      const kind = o && o.method === "POST" ? "post" : batch ? "batch" : "page";
      if (kind === "batch") window.__asks++;
      const rule = rules.find((r) => r.kind === kind && (r.times === undefined || r.times > 0));
      if (!rule) return real(u, o);
      if (rule.times !== undefined) rule.times--;
      const sig = o && o.signal;
      return new Promise((ok, no) => {
        const t = setTimeout(ok, rule.ms || 0);
        if (sig) sig.addEventListener("abort", () => (clearTimeout(t), no(new DOMException("stopped", "AbortError"))));
      }).then(() => (rule.status ? new Response("busy", { status: rule.status, headers: { "content-type": "text/plain" } }) : real(u, o)));
    };
    return true;
  })()`);
  const unstub = () => ann.eval(`(window.__realFetch && (window.fetch = window.__realFetch), window.__realFetch = null, true)`);

  step("a failed batch: the link scrolled away and back asks again — no tap");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  await stub([{ kind: "batch", status: 503, times: 1 }]);
  await ann.eval(toEnd);
  await ann.waitFor(`window.__asks === 1`, "the failed ask", 10000);
  await ann.eval(`new Promise((ok) => setTimeout(ok, 500)).then(() => (window.scrollTo(0, 0), true))`);
  await ann.eval(`new Promise((ok) => setTimeout(ok, 500)).then(() => (window.scrollTo(0, document.body.scrollHeight), true))`);
  await ann.waitFor(`${ROWS} >= 99`, "the next batch, back in reach", 15000);
  await unstub();

  step("a failed batch, then a failed save: the next batch once the save is done");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  await stub([{ kind: "batch", status: 503, times: 1 }, { kind: "post", ms: 800, status: 503 }]);
  await ann.eval(toEnd);
  await ann.waitFor(`window.__asks === 1`, "the failed ask", 10000);
  await ann.eval(`new Promise((ok) => setTimeout(ok, 300)).then(() => (${five}.querySelector('form[action="/admin/people/reports"] button').click(), true))`);
  await ann.waitFor(`${ROWS} >= 99`, "the next batch after the failed save", 15000);
  await unstub();

  step("a Refresh slower than a batch on its way: the batch stopped — never shown");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  await stub([{ kind: "batch", ms: 1000 }, { kind: "page", ms: 3000 }]);
  await ann.eval(`(window.__most = 0, new MutationObserver(() => { window.__most = Math.max(window.__most, ${ROWS}); }).observe(document.querySelector("main"), { childList: true, subtree: true }), true)`);
  await ann.eval(`(document.querySelector("p.admin-more a[data-more]").click(), true)`);
  await submitAndWait(ann, `hoodAdmin.go(location.href)`, "refreshed");
  check((await ann.eval(`window.__most`)) <= 50, "never more than 50 before the Refresh landed", await ann.eval(`window.__most`));
  await unstub();

  step("a tap while a save is on its way: nothing added before it lands; a double tap asks once");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  await stub([{ kind: "post", ms: 2000 }]);
  await ann.eval(`(window.__most = 0, new MutationObserver(() => { window.__most = Math.max(window.__most, ${ROWS}); }).observe(document.querySelector("main"), { childList: true, subtree: true }), true)`);
  const beforeTap = await ann.eval(ROWS);
  await submitAndWait(ann, `(${five}.querySelector('form[action="/admin/people/reports"] button').click(), setTimeout(() => document.querySelector("p.admin-more a[data-more]").click(), 100))`, "the save landed");
  check((await ann.eval(`window.__most`)) <= beforeTap, "nothing added while the save was on its way", await ann.eval(`window.__most`));
  await unstub();
  await stub([{ kind: "batch", ms: 1000 }]);
  await ann.eval(`(() => { const a = document.querySelector("p.admin-more a[data-more]"); a.click(); a.click(); return true; })()`);
  await ann.waitFor(`${ROWS} >= 99`, "the batch", 15000);
  check((await ann.eval(`window.__asks`)) === 1, "a double tap: one ask", await ann.eval(`window.__asks`));
  await unstub();

  step("a tall screen: a tap after a failed batch, the link still in reach — the next comes by itself");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  await stub([{ kind: "batch", status: 503, times: 1 }]);
  await ann.desktop(1200, 16000);
  await ann.waitFor(`window.__asks === 1`, "the failed ask (the link in reach at once)", 10000);
  await ann.eval(`(document.querySelector("p.admin-more a[data-more]").click(), true)`);
  await ann.waitFor(`${ROWS} === 120`, "the tap's batch, then the next by itself", 15000);
  await unstub();
  await ann.normalView();

  // (round 31) the panel's language changed in another tab: the next batch
  // brings this page again, in that language — never Show more stuck
  step("the language changed in another tab: the page again, in it");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  await ann.eval(`(document.cookie = "hoodride_lang=de; path=/", true)`);
  await ann.eval(toEnd);
  await ann.waitFor(`document.documentElement.lang === "de" && !!document.querySelector("ul.admin-people")`, "the page in German", 15000);
  await ann.eval(`(document.cookie = "hoodride_lang=en; path=/", true)`);

  // (round 30) the rest gone meanwhile: Show more goes — never a dead link
  step("the rest of a list gone meanwhile: Show more goes — never a dead link");
  await server("make_people 51 BT-Wq");
  await ann.goto(`${BASE}/admin/people?q=BT-Wq`);
  check((await ann.eval(ROWS)) === 50 && (await ann.eval(MORE)), "50 and Show more", await ann.eval(ROWS));
  await server("delete_named BT-Wq051");
  await ann.eval(`(window.__stay = 1, true)`);
  await ann.eval(toEnd);
  await ann.waitFor(`!${MORE}`, "Show more gone", 15000);
  check((await ann.eval(ROWS)) === 50, "still the 50", await ann.eval(ROWS));
  check((await ann.eval(`window.__stay`)) === 1, "the same page — never loaded again");

  // (owner, 2026-12-19) People's search as the admin types: asked once
  // they pause — one request for a whole name typed, never one a letter;
  // the box keeps its typing and focus; the address keeps the search; a
  // short list never shifts the page sideways (scrollbar-gutter)
  step("search as you type: one ask for the name, the box kept, the page never shifting sideways");
  // (tall enough for the short list to fit — the long one still scrolls)
  await ann.desktop(1280, 2200);
  await ann.goto(`${BASE}/admin/people`);
  // (where the panel sits on the screen — what the admin sees shift)
  const BOX = `(() => { const r = document.querySelector("main.admin-menu").getBoundingClientRect(); return Math.round(r.left) + ":" + Math.round(r.width); })()`;
  const wide = await ann.eval(BOX);
  check((await ann.eval(`document.documentElement.scrollHeight > innerHeight`)), "a long list: the page scrolls");
  // (asks counted at the page's own fetch — one stopped before the network
  // counted too: round B2)
  await ann.eval(STUB({}));
  await ann.eval(`(() => {
    const box = document.querySelector('form.admin-search input[name="q"]');
    box.focus();
    for (const c of "BT-Pg01") { box.value += c; box.dispatchEvent(new Event("input", { bubbles: true })); }
    return true;
  })()`);
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Pg01" && ${NAMES}.length > 0 && ${NAMES}.every((n) => n.startsWith("BT-Pg01"))`, "the list: BT-Pg01…", 15000);
  const typedAsks = await ann.eval(`window.__asks.filter((u) => u.includes("?q="))`);
  check(typedAsks.length === 1, "one ask for the whole name typed", typedAsks);
  // (round B3) one more letter after the list landed: one more ask — the
  // box's listeners never doubled by the page's restart (morphed elements
  // stay: hoodAdmin.listen drops the old ones)
  await ann.eval(`(() => { const b = ${QBOX}; b.value += "1"; b.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Pg011"`, "searched again", 15000);
  await new Promise((r) => setTimeout(r, 800));
  const moreAsks = await ann.eval(`window.__asks.filter((u) => u.includes("?q="))`);
  check(moreAsks.length === 2, "one more ask, never two", moreAsks);
  await ann.eval(typeIn("BT-Pg01"));
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Pg01"`, "back to BT-Pg01", 15000);
  check((await ann.eval(`document.activeElement === document.querySelector('form.admin-search input[name="q"]') && document.activeElement.value === "BT-Pg01" && document.activeElement.selectionStart === 7`)), "the box: focused, its typing and caret kept");
  check((await ann.eval(`document.documentElement.scrollHeight <= innerHeight`)), "a short list: the page doesn't scroll", await ann.eval(`[document.documentElement.scrollHeight, innerHeight]`));
  check((await ann.eval(BOX)) === wide, "the panel where it was — nothing shifted sideways", { wide, now: await ann.eval(BOX) });
  await ann.eval(`(() => { const box = document.querySelector('form.admin-search input[name="q"]'); box.value = ""; box.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  await ann.waitFor(`!new URL(location.href).searchParams.has("q") && ${NAMES}.includes("BT-PageAnn")`, "cleared: everyone again", 15000);
  await ann.normalView();

  // (round B1) an input method composing — Korean ends each syllable's
  // composition, the next begins at once: a search landing meanwhile never
  // takes the box from under it (the box kept, the same element, focused;
  // the syllables as typed — none lost or doubled)
  step("search while a Korean keyboard composes: the box never replaced under it, nothing lost");
  await ann.goto(`${BASE}/admin/people`);
  await ann.eval(STUB({}));
  await ann.eval(`(window.__box = document.querySelector('form.admin-search input[name="q"]'), window.__box.focus(), true)`);
  await ann.compose("ㄱ");
  await ann.compose("기");
  await ann.compose("김");
  await ann.commit("김");
  await ann.compose("ㅁ");
  await ann.compose("미");
  // (the pause mid-syllable: longer than the search's wait — round B2:
  // never asked for half a syllable, "김ㅁ"/"김미" finds no one)
  await new Promise((r) => setTimeout(r, 1500));
  // (an ask for 김 itself — put in before ㅁ began — is the app's due on a
  // slow machine; never one for a half syllable)
  const half = await ann.eval(`window.__asks.filter((u) => u.includes("?q=") && decodeURIComponent(u.split("?q=")[1]) !== "김")`);
  check(half.length === 0, "nothing asked mid-syllable", half);
  await ann.compose("민");
  await ann.commit("민");
  const ime = await ann.eval(`(() => { const b = document.querySelector('form.admin-search input[name="q"]'); return { same: b === window.__box, focused: document.activeElement === b, value: b.value }; })()`);
  check(ime.same && ime.focused && ime.value === "김민", "the same box, focused, 김민 as typed", ime);
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "김민"`, "searched for 김민 once it's typed", 15000);
  const minAsks = await ann.eval(`window.__asks.filter((u) => u.includes("?q=") && decodeURIComponent(u.split("?q=")[1]) === "김민")`);
  check(minAsks.length === 1, "asked once for 김민", await ann.eval(`window.__asks`));
  // (round B1) Android's keyboard composes each English word until a space
  // (Gboard): searched as it's typed all the same — never waiting for one
  await ann.eval(`(() => { const b = document.querySelector('form.admin-search input[name="q"]'); b.value = ""; b.dispatchEvent(new Event("input", { bubbles: true })); window.__box = b; return true; })()`);
  await ann.waitFor(`!new URL(location.href).searchParams.has("q")`, "cleared", 15000);
  await ann.eval(`(document.querySelector('form.admin-search input[name="q"]').focus(), true)`);
  for (const w of ["B", "BT", "BT-", "BT-P", "BT-Pg", "BT-Pg02"]) await ann.compose(w);
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Pg02"`, "searched while the word is still composing", 15000);
  const droid = await ann.eval(`(() => { const b = document.querySelector('form.admin-search input[name="q"]'); return { same: b === window.__box, focused: document.activeElement === b, value: b.value }; })()`);
  check(droid.same && droid.focused && droid.value === "BT-Pg02", "the same box, focused, the word as typed", droid);
  await ann.commit("BT-Pg02");

  // (round B2) a search's list landing under a tap: the tap taken as the
  // old list's — nothing sent (the row under it is another person's now),
  // as a save's landing (rounds 5, 7, 9)
  step("a search's list landing under a tap: nothing sent for whoever is there now");
  // (the list without her own row: that one has no button to tap)
  await ann.goto(`${BASE}/admin/people?q=BT-Pg0`);
  // (a settle long enough that a busy PC's slow tap still falls in it — as
  // adminsave's round 10)
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "3000"), true)`);
  await ann.eval(STUB({}));
  const spot = await ann.eval(`(() => {
    const b = document.querySelector('ul[data-paged] form[action="/admin/people/reports"] button');
    b.scrollIntoView({ block: "center" });
    const r = b.getBoundingClientRect();
    return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), who: b.closest("li").querySelector("strong").textContent };
  })()`);
  const tapBefore = await ann.eval(LANDED);
  await ann.eval(typeIn("BT-Pg05"));
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(tapBefore)}`, "the search's list landed", 15000);
  const underNow = await ann.eval(`(() => { const e = document.elementFromPoint(${spot.x}, ${spot.y}); const f = e && e.closest('form[action="/admin/people/reports"]'); return f ? f.closest("li").querySelector("strong").textContent : null; })()`);
  check(underNow && underNow !== spot.who, "under the finger now: another person's button", { underNow, was: spot.who });
  // (round B5: counted as requests leave — Playwright's request assertions)
  const sent = await ann.countPosts("/admin/people/reports");
  await ann.eval(PAGEPOSTS("/admin/people/reports"));
  await ann.press(spot.x, spot.y);
  await ann.release(spot.x, spot.y);
  await new Promise((r) => setTimeout(r, 600));
  check(sent.count() === 0 && (await ann.eval(`window.__posted`)) === 0, "nothing sent", { underNow, was: spot.who, net: sent.count(), page: await ann.eval(`window.__posted`) });
  // (round B3: the control — the same tap once the list has settled IS sent)
  await new Promise((r) => setTimeout(r, 3200));
  const ctrlBefore = await ann.eval(LANDED);
  await ann.press(spot.x, spot.y);
  await ann.release(spot.x, spot.y);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(ctrlBefore)}`, "the settled tap sent", 15000);
  check(sent.count() === 1, "the settled tap: sent, once", sent.count());
  sent.stop();
  // (round B3) pressed while a search is on its way, lifted once it landed:
  // the old list's tap — nothing sent
  await ann.goto(`${BASE}/admin/people?q=BT-Pg0`);
  await ann.eval(STUB({ match: "/admin/people?q=" }));
  const spot2 = await ann.eval(`(() => { const b = document.querySelector('ul[data-paged] form[action="/admin/people/reports"] button'); b.scrollIntoView({ block: "center" }); const r = b.getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) }; })()`);
  await ann.eval(typeIn("BT-Pg05"));
  await ann.waitFor(`window.__held.length === 1`, "the search on its way", 10000);
  await ann.press(spot2.x, spot2.y);
  const pressLanded = await ann.eval(LANDED);
  await ann.eval(`(window.__release(), true)`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(pressLanded)}`, "landed under the finger", 15000);
  // (a live row's button under the finger now — else the lift could tap
  // nothing and prove nothing)
  check(await ann.eval(`(() => { const e = document.elementFromPoint(${spot2.x}, ${spot2.y}); return !!(e && e.closest('ul[data-paged] > li:not(.admin-row-done) form[action="/admin/people/reports"] button')); })()`), "a live row's button under the finger");
  const lifted = await ann.countPosts("/admin/people/reports");
  await ann.eval(PAGEPOSTS("/admin/people/reports"));
  await ann.release(spot2.x, spot2.y);
  await new Promise((r) => setTimeout(r, 600));
  check(lifted.count() === 0 && (await ann.eval(`window.__posted`)) === 0, "pressed during the search, lifted after: nothing sent", { net: lifted.count(), page: await ann.eval(`window.__posted`) });
  lifted.stop();

  // (round B3) searches morph the card's children — never a second card
  // inside the first; the box keeps focus where the browser can't move an
  // element without blurring it (Safari: no Element.moveBefore)
  step("two searches: one card, the box focused — a browser without moveBefore too");
  await ann.goto(`${BASE}/admin/people`);
  await ann.eval(`(delete Element.prototype.moveBefore, window.__box = ${QBOX}, true)`);
  await ann.eval(typeIn("BT-Pg01"));
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Pg01"`, "first search", 15000);
  await ann.eval(typeIn("BT-Pg02"));
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Pg02"`, "second search", 15000);
  const one = await ann.eval(`({ cards: document.querySelectorAll("section.admin-card section.admin-card").length, focused: document.activeElement === ${QBOX}, same: ${QBOX} === window.__box })`);
  check(one.cards === 0 && one.focused && one.same, "one card, the same box, focused", one);

  // (round B2 — owner: morphing) a save's page landing while a word is
  // still being composed in the search box: the box never replaced under
  // the input method
  step("a save landing while the search box is mid-composition: the same box, the composition carried on");
  await ann.goto(`${BASE}/admin/people`);
  await ann.eval(STUB({ match: "/admin/people/reports", method: "POST" }));
  await ann.eval(`(document.querySelector('ul[data-paged] form[action="/admin/people/reports"]').requestSubmit(), true)`);
  await ann.waitFor(`window.__held.length === 1`, "the save held on its way", 10000);
  await ann.eval(`(() => { const b = ${QBOX}; window.__box = b; b.focus(); return String(b.tagName); })()`);
  await ann.compose("김");
  const midBefore = await ann.eval(LANDED);
  await ann.eval(`(window.__release(), true)`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(midBefore)}`, "the save's page landed", 15000);
  // (round B3) still composing when the save's page lands: nothing asked
  // for half a syllable — the wait kept across the page's restart
  await ann.eval(`(window.__asks = [], true)`);
  await new Promise((r) => setTimeout(r, 1000));
  check((await ann.eval(`window.__asks.filter((u) => u.includes("?q=")).length`)) === 0, "nothing asked mid-syllable after the save landed", await ann.eval(`window.__asks`));
  await ann.compose("김민");
  await ann.commit("김민");
  const mid = await ann.eval(`({ same: ${QBOX} === window.__box, focused: document.activeElement === ${QBOX}, value: ${QBOX}.value })`);
  check(mid.same && mid.focused && mid.value === "김민", "the same box, focused, 김민", mid);

  // (round B2 — owner: morphing) a half-typed Ban reason on a row still in
  // the refined results: kept, its fold open, while the search updates
  step("a search updating the list: a half-typed Ban reason on a row still there kept, its fold open");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg0`);
  await ann.eval(`(() => {
    const li = [...document.querySelectorAll("ul[data-paged] > li")].find((l) => l.querySelector("strong").textContent === "BT-Pg011");
    const d = li.querySelector("details.admin-ban, details");
    d.open = true;
    const t = d.querySelector("textarea");
    t.value = "half typed";
    t.dispatchEvent(new Event("input", { bubbles: true }));
    return true;
  })()`);
  await ann.eval(typeIn("BT-Pg01"));
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Pg01"`, "searched", 15000);
  const kept = await ann.eval(`(() => {
    const li = [...document.querySelectorAll("ul[data-paged] > li")].find((l) => l.querySelector("strong").textContent === "BT-Pg011");
    const d = li && li.querySelector("details.admin-ban, details");
    return { row: !!li, open: !!(d && d.open), text: d ? d.querySelector("textarea").value : null };
  })()`);
  check(kept.row && kept.open && kept.text === "half typed", "the fold open, the reason as typed", kept);

  // (round B1) typed at a person's pace — a letter every 120 ms, less than
  // the wait: still one ask for the whole name
  step("typed at a person's pace: one ask for the name");
  await ann.goto(`${BASE}/admin/people`);
  await ann.eval(STUB({}));
  // (typed in the page, one timer after another — never a round trip
  // between letters: a gap that still reached the wait on a busy machine
  // makes the check inconclusive, not failed — round B2)
  const gap = await ann.eval(`new Promise((done) => {
    const b = ${QBOX}; b.focus();
    const t = "BT-Pg03"; let i = 0, last = 0, max = 0;
    const next = () => {
      const now = performance.now();
      if (i > 0) max = Math.max(max, now - last);
      last = now;
      b.value += t[i++];
      b.dispatchEvent(new Event("input", { bubbles: true }));
      if (i < t.length) setTimeout(next, 120); else done(max);
    };
    next();
  })`);
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Pg03" && ${NAMES}.length > 0 && ${NAMES}.every((n) => n.startsWith("BT-Pg03"))`, "the list: BT-Pg03…", 15000);
  const paced = await ann.eval(`window.__asks.filter((u) => u.includes("?q=")).length`);
  if (gap < 280) check(paced === 1, "one ask", { paced, gap });
  else console.log(`(inconclusive: a gap of ${Math.round(gap)} ms between letters — the machine busy)`);

  // (round B1) a search begun on a page after a place (a new tab's Show
  // more): its list from the start — never after the old list's place
  step("a search from a page after a place: its list from the start, the place gone from the address");
  await ann.goto(`${BASE}/admin/people`);
  const placeHref = await ann.eval(`document.querySelector("p.admin-more a[data-more]").href`);
  await ann.goto(placeHref + "&shown=60");
  await ann.eval(`(() => { const b = document.querySelector('form.admin-search input[name="q"]'); b.focus(); b.value = "BT-Pg01"; b.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Pg01" && ${NAMES}.length > 0`, "searched", 15000);
  const fromPlace = await ann.eval(`({ names: ${NAMES}, href: location.href })`);
  check(fromPlace.names[0] === "BT-Pg011" && !/[?&](after|shown)=/.test(fromPlace.href), "from the start: BT-Pg011 first, no after or shown", fromPlace);

  // (round B2) a search on its way when a save goes: the save's page lands
  // first, the search's answer after — never drawn into the card that's
  // gone (its list the old search's under the new words); the search made
  // again for the box as it is
  step("a search on its way when a save lands: the list follows the box, never the card that's gone");
  await ann.goto(`${BASE}/admin/people`);
  await ann.eval(`(() => {
    const real = window.fetch;
    window.__held = [];
    window.fetch = (u, o) => {
      if (!String(u).includes("/admin/people?q=")) return real(u, o);
      return new Promise((ok, no) => {
        const sig = o && o.signal;
        if (sig) sig.addEventListener("abort", () => no(new DOMException("aborted", "AbortError")));
        window.__held.push(() => real(u, Object.assign({}, o, { signal: undefined })).then(ok, no));
      });
    };
    window.__release = () => { const h = window.__held.splice(0); h.forEach((f) => f()); return h.length; };
    const b = document.querySelector('form.admin-search input[name="q"]');
    b.focus(); b.value = "BT-Pg06"; b.dispatchEvent(new Event("input", { bubbles: true }));
    return true;
  })()`);
  await ann.waitFor(`window.__held.length === 1`, "the search held on its way", 10000);
  const saveBefore = await ann.eval(LANDED);
  await ann.eval(`(document.querySelector('ul[data-paged] form[action="/admin/people/reports"]').requestSubmit(), true)`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(saveBefore)}`, "the save's page landed", 15000);
  // (the first answer now — then any asked since, until the list follows)
  await ann.eval(`(window.__release(), true)`);
  await ann.waitFor(`(window.__release(), new URL(location.href).searchParams.get("q") === "BT-Pg06" && ${NAMES}.length > 0 && ${NAMES}.every((n) => n.startsWith("BT-Pg06")))`, "the list: BT-Pg06…, the box's", 15000);
  check((await ann.eval(`document.querySelector('form.admin-search input[name="q"]').value`)) === "BT-Pg06", "the box as typed");

  // (round B1/B2) typed on while a search is on its way: the newest wins —
  // the earlier one stopped (asked to), and its answer never shown even if
  // it comes anyway, after the newer one's
  step("typed on while a search is on its way: the earlier stopped, its late answer never shown");
  await ann.goto(`${BASE}/admin/people`);
  await ann.eval(STUB({ match: "/admin/people?q=", ignoreAbort: true }));
  await ann.eval(`(window.__box = ${QBOX}, true)`);
  await ann.eval(typeIn("BT-Pg0"));
  await ann.waitFor(`window.__held.length === 1`, "BT-Pg0 asked, held", 10000);
  await ann.eval(typeIn("BT-Pg04"));
  await ann.waitFor(`window.__held.length === 2`, "BT-Pg04 asked, held", 10000);
  check((await ann.eval(`window.__aborts`)) === 1, "the earlier one stopped", await ann.eval(`window.__aborts`));
  await ann.eval(`(window.__release(1), true)`);
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Pg04" && ${NAMES}.length > 0 && ${NAMES}.every((n) => n.startsWith("BT-Pg04"))`, "the list: BT-Pg04…", 15000);
  await ann.eval(`(window.__release(), true)`);
  await new Promise((r) => setTimeout(r, 1500));
  const newest = await ann.eval(`(() => { const b = ${QBOX}; return { same: b === window.__box, value: b.value, q: new URL(location.href).searchParams.get("q"), names: ${NAMES} }; })()`);
  check(newest.same && newest.value === "BT-Pg04" && newest.q === "BT-Pg04" && newest.names.every((n) => n.startsWith("BT-Pg04")), "BT-Pg04's list still — BT-Pg0's late answer never shown", newest);

  // (round B2) back to what's shown while a search is on its way: that
  // search stopped, its list never drawn
  step("back to what's shown while a search is on its way: it's stopped, never drawn");
  await ann.goto(`${BASE}/admin/people`);
  await ann.eval(STUB({ match: "/admin/people?q=", ignoreAbort: true }));
  await ann.eval(typeIn("a"));
  await ann.waitFor(`window.__held.length === 1`, "a asked, held", 10000);
  await ann.eval(typeIn(""));
  await ann.waitFor(`window.__aborts === 1`, "stopped", 10000);
  const backBefore = await ann.eval(LANDED);
  await ann.eval(`(window.__release(), true)`);
  await new Promise((r) => setTimeout(r, 1500));
  check((await ann.eval(LANDED)) === backBefore && !(await ann.eval(`new URL(location.href).searchParams.has("q")`)), "its list never drawn", await ann.eval(`location.href`));

  // (round B2) a save on its way: the search waits for it, then goes; the
  // box keeps what was typed meanwhile
  step("typed while a save is on its way: the search after it, the typing kept");
  await ann.goto(`${BASE}/admin/people`);
  await ann.eval(STUB({ match: "/admin/people/reports", method: "POST" }));
  await ann.eval(`(document.querySelector('ul[data-paged] form[action="/admin/people/reports"]').requestSubmit(), true)`);
  await ann.waitFor(`window.__held.length === 1`, "the save held", 10000);
  await ann.eval(typeIn("BT-Pg02"));
  await new Promise((r) => setTimeout(r, 900));
  check((await ann.eval(`window.__asks.filter((u) => u.includes("?q=")).length`)) === 0, "no search while the save is on its way", await ann.eval(`window.__asks`));
  await ann.eval(`(window.__release(), true)`);
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Pg02" && ${NAMES}.length > 0 && ${NAMES}.every((n) => n.startsWith("BT-Pg02"))`, "then the search: BT-Pg02…", 15000);
  check((await ann.eval(`${QBOX}.value`)) === "BT-Pg02", "the typing kept");

  // (round B2) a search's list: the page's parts started on it — its Show
  // more loads the next batch
  step("a search's list: Show more and the next batch work on it");
  await ann.goto(`${BASE}/admin/people`);
  await ann.eval(typeIn("BT-Pg"));
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "BT-Pg" && ${ROWS} === 50 && ${MORE}`, "BT-Pg: 50 and Show more", 15000);
  await ann.eval(toEnd);
  await ann.waitFor(`${ROWS} > 50`, "the next batch by itself", 15000);

  // (round B2) busy or too many at once while typing: the page and the
  // typing kept — never the busy page
  step("a busy answer while typing: the page and the typing kept");
  await ann.goto(`${BASE}/admin/people`);
  await ann.eval(STUB({ match: "/admin/people?q=", status: 503 }));
  await ann.eval(typeIn("BT-Pg07"));
  await ann.waitFor(`window.__asks.some((u) => u.includes("q=BT-Pg07"))`, "asked, answered busy", 10000);
  await new Promise((r) => setTimeout(r, 800));
  const busyStay = await ann.eval(`({ path: location.pathname, value: ${QBOX} && ${QBOX}.value, q: new URL(location.href).searchParams.get("q") })`);
  check(busyStay.path === "/admin/people" && busyStay.value === "BT-Pg07" && busyStay.q === null, "still People, the typing there", busyStay);

  // (round B2) the language changed in another tab meanwhile: the page
  // again, in it
  step("a search answered in another language: the page again, in it");
  await ann.goto(`${BASE}/admin/people`);
  await ann.eval(`(document.cookie = "hoodride_lang=de; path=/", true)`);
  await ann.eval(typeIn("BT-Pg08"));
  await ann.waitFor(`document.documentElement.lang === "de" && !!document.querySelector("ul.admin-people")`, "the page in German", 15000);
  await ann.eval(`(document.cookie = "hoodride_lang=en; path=/", true)`);

  // (round 29) Reports a batch at a time too; each Dismiss: as many live
  // rows as before less the one dismissed — never more drawn each time
  step("Reports: scrolled to, all of them; two Dismisses in the second batch — never more rows than there were");
  await server("make_reports 60 BT-Rq");
  await ann.goto(`${BASE}/admin/reports`);
  check((await ann.eval(ROWS)) === 50 && (await ann.eval(MORE)), "50 and Show more", await ann.eval(ROWS));
  const dismiss = async (who) => {
    const r = `[...document.querySelectorAll("ul.admin-people[data-paged] > li:not(.admin-row-done)")].find((l) => l.textContent.includes(${JSON.stringify(who)}))`;
    await submitAndWait(ann, `${r}.querySelector('form[action="/admin/reports/dismiss"] button').click()`, `${who} dismissed`);
  };
  // (round 29) two Dismisses in the first batch, more waiting below: still
  // 50 live — the greyed ones counted, each drew more than were showing
  await dismiss("BT-Rq005");
  await dismiss("BT-Rq006");
  check((await ann.eval(ROWS)) === 50 && (await ann.eval(ALL)) === 52, "50 live, the two greyed — no more", { live: await ann.eval(ROWS), all: await ann.eval(ALL) });
  await ann.eval(toEnd);
  await ann.waitFor(`${ROWS} === 58 && !${MORE}`, "all the rest", 15000);
  await dismiss("BT-Rq055");
  await dismiss("BT-Rq056");
  check((await ann.eval(ROWS)) === 56, "56 live", { live: await ann.eval(ROWS), all: await ann.eval(ALL) });

  // (round 29) Refresh after "This list has changed.": as many showing
  step("Refresh after the list changed: as many showing");
  // (round B7: hidden before — else a bar already showing proves nothing)
  check(await ann.eval(`document.querySelector(".admin-changed").hidden`), "no bar before the list changed");
  await server("make_reports 1 BT-Rz");
  // (round B6: asked at once, as when the tab is looked at again — the
  // page's own visibilitychange path — never a wait for the 60 s check,
  // which pushed this journey past its time limit)
  await ann.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(`!document.querySelector(".admin-changed").hidden`, "the bar", 15000);
  await submitAndWait(ann, `document.querySelector(".admin-changed button").click()`, "refreshed");
  check((await ann.eval(ROWS)) >= 56, "still 56 or more", await ann.eval(ROWS));

  // (round B4) a Japanese page: kana composed — asked once put in; Latin
  // composed (Android's keyboard, every word; romaji) — asked after a
  // longer pause, never waiting for a space for good
  step("a Japanese page: kana waits for its word; Latin letters searched after a longer pause");
  await ann.eval(`(document.cookie = "hoodride_lang=ja; path=/", true)`);
  await ann.goto(`${BASE}/admin/people`);
  await ann.waitFor(`document.documentElement.lang === "ja"`, "the page in Japanese", 10000);
  await ann.eval(STUB({}));
  await ann.eval(`(${QBOX}.focus(), true)`);
  await ann.compose("た");
  await ann.compose("たな");
  await new Promise((r) => setTimeout(r, 1500));
  check((await ann.eval(`window.__asks.filter((u) => u.includes("?q=")).length`)) === 0, "kana composing: nothing asked", await ann.eval(`window.__asks`));
  await ann.commit("たな");
  await ann.waitFor(`window.__asks.some((u) => decodeURIComponent(u).includes("q=たな"))`, "asked once put in", 10000);
  await new Promise((r) => setTimeout(r, 600));
  check((await ann.eval(`window.__asks.filter((u) => decodeURIComponent(u).includes("q=たな")).length`)) === 1, "asked once — not again", await ann.eval(`window.__asks`));
  await ann.eval(`(() => { const b = ${QBOX}; b.value = ""; b.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  // (round B5: the cleared box's own search landed — waited for, never a
  // fixed sleep that a busy PC outruns)
  await ann.waitFor(`!new URL(location.href).searchParams.has("q")`, "the cleared box's list", 15000);
  await ann.eval(`(() => { window.__asks = []; window.__askAt = []; window.__ins = []; ${QBOX}.addEventListener("input", () => { window.__ins.push(performance.now()); }); return true; })()`);
  await ann.compose("B");
  await ann.compose("BT");
  // (round B6: the page's parts started again mid-word, as a save landing
  // does — the longer pause kept across it, never back to the usual one)
  await ann.eval(`(hoodAdmin.start(), true)`);
  // (a pause after it, as an admin thinking: a search for "BT" may rightly
  // go — after the LONGER pause, never the usual one)
  await new Promise((r) => setTimeout(r, 1500));
  await ann.compose("BT-Pg03");
  await ann.waitFor(`window.__asks.some((u) => u.includes("q=BT-Pg03"))`, "…asked after a longer pause, no space typed", 10000);
  // (each ask measured from the last letter BEFORE it — a busy PC's slow
  // letters may rightly let a search go between them — at least the longer
  // pause, 3× the page's wait, on the page's own clock)
  const latin = await ann.eval(`(() => { const wait = Number(document.getElementById("people-search").getAttribute("data-wait-ms")); return { wait, gaps: window.__askAt.map((t) => Math.round(t - Math.max(...window.__ins.filter((i) => i <= t)))), asks: window.__asks }; })()`);
  // (round B7: every ask with a letter before it — else its gap is
  // Infinity and passes vacuously)
  check(latin.wait > 0 && latin.gaps.length >= 1 && latin.gaps.every((g) => Number.isFinite(g) && g >= latin.wait * 3 - 50), "Latin composing: not at the usual pause — after the longer one", latin);
  await ann.commit("BT-Pg03");
  await ann.eval(`(document.cookie = "hoodride_lang=en; path=/", true)`);

  // (round B4) a very long name: "Ban {name}" wraps — nothing pushed
  // sideways on a phone
  step("a very long name on a phone: the Ban button wraps, the page never wider than the screen");
  await server("rename BT-Pg099 BT-Pg099-Aleksandrapetrovnakuznetsovavasilyevnaivanovna");
  await ann.phone(360, 740);
  await ann.goto(`${BASE}/admin/people?q=Aleksandra`);
  await ann.eval(`(document.querySelector('[id^="ban-fold-"]').open = true, true)`);
  const longName = await ann.eval(`({ page: document.documentElement.scrollWidth, screen: innerWidth, button: (() => { const b = document.querySelector('[id^="ban-fold-"] button[type="submit"]'); return { sw: b.scrollWidth, cw: b.clientWidth }; })() })`);
  check(longName.page <= longName.screen && longName.button.sw <= longName.button.cw + 1, "nothing wider than the screen", longName);
  await ann.normalView();

  // (owner, 2026-12-19) Approvals and Appeals — oldest first — a batch at
  // a time too; a save there keeps every row that showed
  step("Approvals: 50, scrolled to the rest — oldest first; Approve in the second batch keeps them all");
  await server("make_waiting 55 BT-Aq");
  await ann.goto(`${BASE}/admin/approvals`);
  check((await ann.eval(ROWS)) === 50 && (await ann.eval(MORE)), "50 and Show more", await ann.eval(ROWS));
  check((await ann.eval(NAMES))[0] === "BT-Aq001", "the longest waiting first", (await ann.eval(NAMES)).slice(0, 3));
  await ann.eval(toEnd);
  await ann.waitFor(`${ROWS} === 55 && !${MORE}`, "all 55, no Show more left", 15000);
  const approveRow = `[...document.querySelectorAll("ul.admin-people[data-paged] > li:not(.admin-row-done)")].find((l) => l.textContent.includes("BT-Aq053"))`;
  await submitAndWait(ann, `${approveRow}.querySelector('form[action="/admin/approvals/approve"] button').click()`, "BT-Aq053 approved");
  check((await ann.eval(ROWS)) === 54, "54 live — the rest still showing", { live: await ann.eval(ROWS), all: await ann.eval(ALL) });
  // (owner, 2026-12-19 — NN/g/Gmail: Approve is one tap, so its greyed row
  // has an Undo: BT-Aq053 waiting again, her live row back)
  const greyedAq = `[...document.querySelectorAll("ul.admin-people[data-paged] > li.admin-row-done")].find((l) => l.textContent.includes("BT-Aq053"))`;
  check((await ann.eval(`(${greyedAq}.querySelector('form[action="/admin/approvals/take-back"] button') || {}).textContent`)) === "Undo", "the greyed row: Approved. — Undo");
  await submitAndWait(ann, `${greyedAq}.querySelector('form[action="/admin/approvals/take-back"] button').click()`, "approval taken back");
  // (the page drawn again with as many as were showing — her row back in
  // its place, the last one past the end now, under Show more)
  const liveAq = `[...document.querySelectorAll("ul.admin-people[data-paged] > li:not(.admin-row-done)")].some((l) => l.textContent.includes("BT-Aq053"))`;
  check((await ann.eval(liveAq)) && (await ann.eval(`!${greyedAq}`)) && (await ann.eval(`document.body.innerText.includes("Approval taken back")`)), "BT-Aq053 waiting again — her live row back, told", { live: await ann.eval(ROWS), liveAq: await ann.eval(liveAq), greyed: await ann.eval(`!!${greyedAq}`), told: await ann.eval(`document.body.innerText.includes("Approval taken back")`), toasts: await ann.eval(`[...document.querySelectorAll(".admin-toast, .admin-ok, [data-result]")].map((t) => t.textContent)`), href: await ann.eval(`location.href`) });
  // (round B4) Undo only for an Approve — a Reject's greyed row has none
  const rejRow = `[...document.querySelectorAll("ul.admin-people[data-paged] > li:not(.admin-row-done)")].find((l) => l.textContent.includes("BT-Aq051"))`;
  await ann.eval(`(${rejRow}.querySelector('[id^="reject-fold-"]').open = true, true)`);
  await submitAndWait(ann, `${rejRow}.querySelector('form[action="/admin/approvals/reject"] button').click()`, "BT-Aq051 rejected");
  check((await ann.eval(`[...document.querySelectorAll("ul.admin-people[data-paged] > li.admin-row-done")].find((l) => l.textContent.includes("BT-Aq051")).querySelectorAll("form").length`)) === 0, "a Reject's greyed row: no Undo");
  // (round B6 — Flutter/Material 3: a message with an action stays until
  // acted on) the Undo has no clock: still there long after the old 10 s;
  // a send that fails leaves it to tap again; it goes at the next save
  const rowOf = (who) => `[...document.querySelectorAll("ul.admin-people[data-paged] > li")].find((l) => l.textContent.includes("${who}"))`;
  const greyOf = (who) => `[...document.querySelectorAll("ul.admin-people[data-paged] > li.admin-row-done")].find((l) => l.textContent.includes("${who}"))`;
  await submitAndWait(ann, `${rowOf("BT-Aq052")}.querySelector('form[action="/admin/approvals/approve"] button').click()`, "BT-Aq052 approved");
  check((await ann.eval(`${greyOf("BT-Aq052")}.querySelectorAll(".admin-undo-form").length`)) === 1, "BT-Aq052: Undo");
  // (round B7 — WCAG 1.4.3; Material 3: the action at full strength) the
  // row faded, its Undo not: nothing between it and the page see-through
  const undoFade = await ann.eval(`(() => { let o = 1; for (let e = ${greyOf("BT-Aq052")}.querySelector(".admin-undo-form button"); e; e = e.parentElement) o *= Number(getComputedStyle(e).opacity); return o; })()`);
  // (round B8 — WCAG 1.4.3: only an inactive control's text is exempt; a
  // done row is text, read at 4.5:1 — greyed by the panel's muted colour,
  // never see-through; its note at full strength, as Material 3's message)
  const doneLook = await ann.eval(`(() => { const row = ${greyOf("BT-Aq052")}; const chain = (e) => { let o = 1; for (; e; e = e.parentElement) o *= Number(getComputedStyle(e).opacity); return o; }; const muted = getComputedStyle(document.documentElement).getPropertyValue("--muted").trim(); const probe = document.createElement("span"); probe.style.color = muted; document.body.append(probe); const mutedRgb = getComputedStyle(probe).color; probe.remove(); const name = row.querySelector("strong"); const note = row.querySelector(".admin-done"); return { name: chain(name), note: chain(note), nameColor: getComputedStyle(name).color, mutedRgb }; })()`);
  check(undoFade === 1 && doneLook.name === 1 && doneLook.note === 1 && doneLook.nameColor === doneLook.mutedRgb, "the row greyed by its colour, readable — the note and Undo at full strength", { undoFade, ...doneLook });
  // (no clock to wait out: admin.js has no timer that could take it —
  // test_js/timers.test.mjs fails on any new one; a moment's check here)
  await new Promise((r) => setTimeout(r, 1500));
  check((await ann.eval(`${greyOf("BT-Aq052")}.querySelectorAll(".admin-undo-form").length`)) === 1, "Undo still there — no clock");
  const cut = await ann.failRequests("*/admin/approvals/take-back*", 1);
  await ann.eval(`(${greyOf("BT-Aq052")}.querySelector(".admin-undo-form button").click(), true)`);
  await ann.waitFor(`!!document.querySelector('.admin-undo-form[aria-busy="true"]')`, "the send on its way", 5000).catch(() => {});
  await ann.waitFor(`!document.querySelector('.admin-undo-form[aria-busy="true"]')`, "the failed send settled", 15000);
  await cut.stop();
  check(cut.count() === 1 && (await ann.eval(`${greyOf("BT-Aq052")}.querySelectorAll(".admin-undo-form").length`)) === 1, "a failed send: Undo still there to tap again", cut.count());
  await submitAndWait(ann, `${greyOf("BT-Aq052")}.querySelector(".admin-undo-form button").click()`, "taken back on the second try");
  check((await ann.eval(`[...document.querySelectorAll("ul.admin-people[data-paged] > li:not(.admin-row-done)")].some((l) => l.textContent.includes("BT-Aq052"))`)), "BT-Aq052 waiting again");
  await submitAndWait(ann, `${rowOf("BT-Aq050")}.querySelector('form[action="/admin/approvals/approve"] button').click()`, "BT-Aq050 approved");
  check((await ann.eval(`${greyOf("BT-Aq050")}.querySelectorAll(".admin-undo-form").length`)) === 1, "BT-Aq050: Undo");
  await submitAndWait(ann, `${rowOf("BT-Aq049")}.querySelector('form[action="/admin/approvals/approve"] button').click()`, "BT-Aq049 approved");
  check((await ann.eval(`${greyOf("BT-Aq050")}.querySelectorAll(".admin-undo-form").length`)) === 0, "BT-Aq050's Undo gone at the next save");
  // (round B7: one Undo on the page — the newest Approve's, for that very
  // person: its user_id is the one its row was approved for)
  const undoNow = await ann.eval(`(() => { const fs = [...document.querySelectorAll(".admin-undo-form")]; const row = ${greyOf("BT-Aq049")}; const mine = row && row.querySelector(".admin-undo-form"); const approved = row && row.getAttribute("data-row"); return { count: fs.length, inRow: !!mine, who: mine && mine.querySelector('input[name="user_id"]').value, row: approved }; })()`);
  check(undoNow.count === 1 && undoNow.inRow && undoNow.row && undoNow.row.split("&").includes("user_id=" + undoNow.who), "one Undo on the page — BT-Aq049's own", undoNow);

  // (round B7 — Chromium's InputEventActivationProtector: input just after
  // the UI changed under the pointer is ignored) at the very bottom, an
  // open fold shut: the page shorter, everything moves down — the next tap
  // lands on another row's button, and must send nothing
  step("the last row's open fold shut at the bottom of the page: the next tap, on whatever moved under it, sends nothing");
  await ann.goto(`${BASE}/admin/approvals?shown=60`);
  const settleB = await ann.eval(`document.querySelector("nav.admin-nav").getAttribute("data-settle-ms")`);
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", "3000"), true)`);
  const lastFold = `[...document.querySelectorAll('ul.admin-people[data-paged] > li:not(.admin-row-done) [id^="reject-fold-"]')].pop()`;
  await ann.eval(`(${lastFold}.open = true, window.scrollTo(0, document.documentElement.scrollHeight), true)`);
  await new Promise((r) => setTimeout(r, 400));
  const sumAt = await ann.eval(`(() => { const r = ${lastFold}.querySelector("summary").getBoundingClientRect(); return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) }; })()`);
  const approvesB = await ann.countPosts("/admin/approvals/");
  await ann.eval(PAGEPOSTS("/admin/approvals/"));
  // (round B8: when it shut and when Approve was pressed, on the page's own
  // clock — inside the settle time, else this proves nothing)
  await ann.eval(`(() => { window.__shutAt = 0; window.__apAt = 0; document.addEventListener("click", (e) => { if (e.target.closest("summary")) window.__shutAt = performance.now(); }, true); document.addEventListener("pointerdown", (e) => { if (e.target.closest('form[action="/admin/approvals/approve"] button')) window.__apAt = performance.now(); }, true); return true; })()`);
  await ann.press(sumAt.x, sumAt.y);
  await ann.release(sumAt.x, sumAt.y);
  check(await ann.eval(`!${lastFold}.open`), "shut");
  // (the guard asks not where the next press lands, only when: any press
  // within the settle time after the page moved is the old layout's — so
  // the nearest Approve still in view, pressed at once, must send nothing;
  // it really under the finger, else this proves nothing)
  const ap = await ann.eval(`(() => { const bs = [...document.querySelectorAll('ul.admin-people[data-paged] > li:not(.admin-row-done) form[action="/admin/approvals/approve"] button')].filter((b) => { const r = b.getBoundingClientRect(); return r.top > 0 && r.bottom < innerHeight; }); const b = bs.pop(); const r = b.getBoundingClientRect(); const x = Math.round(r.left + r.width / 2), y = Math.round(r.top + r.height / 2); const e = document.elementFromPoint(x, y); return { x, y, hit: !!(e && e.closest("button") === b) }; })()`);
  check(ap.hit, "an Approve button under the finger", ap);
  await ann.press(ap.x, ap.y);
  await ann.release(ap.x, ap.y);
  await new Promise((r) => setTimeout(r, 600));
  const shutGap = await ann.eval(`Math.round(window.__apAt - window.__shutAt)`);
  check(shutGap > 0 && shutGap < 3000, "the press inside the settle time (else this proves nothing)", shutGap);
  check(approvesB.count() === 0 && (await ann.eval(`window.__posted`)) === 0, "pressed right after the fold shut: nothing sent", { net: approvesB.count(), page: await ann.eval(`window.__posted`) });
  approvesB.stop();
  await ann.eval(`(document.querySelector("nav.admin-nav").setAttribute("data-settle-ms", ${JSON.stringify(settleB)}), true)`);

  // (round B7 — Material 3 / NN/g: an undo puts things back as they were,
  // in place) Undo on the LAST row shown: the person waiting again, their
  // live row back — never a greyed "Approved." left for someone waiting,
  // nor them twice
  step("Undo on the last row shown: their live row back, no greyed row left — once");
  await ann.goto(`${BASE}/admin/approvals?shown=60`);
  await ann.eval(toEnd);
  await ann.waitFor(`!${MORE}`, "all of them shown", 15000);
  const lastWho = await ann.eval(`[...document.querySelectorAll("ul.admin-people[data-paged] > li:not(.admin-row-done) strong")].pop().textContent`);
  check((await ann.eval(ROWS)) > 50, "more than a batch waiting", await ann.eval(ROWS));
  const liveOf = (who) => `[...document.querySelectorAll("ul.admin-people[data-paged] > li:not(.admin-row-done)")].filter((l) => l.querySelector("strong") && l.querySelector("strong").textContent === ${JSON.stringify(who)}).length`;
  const greyLast = `[...document.querySelectorAll("ul.admin-people[data-paged] > li.admin-row-done")].find((l) => l.querySelector("strong") && l.querySelector("strong").textContent === ${JSON.stringify(lastWho)})`;
  await submitAndWait(ann, `[...document.querySelectorAll("ul.admin-people[data-paged] > li:not(.admin-row-done)")].pop().querySelector('form[action="/admin/approvals/approve"] button').click()`, `${lastWho} approved`);
  await new Promise((r) => setTimeout(r, 600));
  const beforeUndo = await ann.eval(ROWS);
  await submitAndWait(ann, `${greyLast}.querySelector(".admin-undo-form button").click()`, `${lastWho}: undone`);
  // (at once, before anything else loads: the page the Undo's answer drew)
  const atOnce = await ann.eval(`({ live: ${liveOf(lastWho)}, grey: !!${greyLast}, rows: ${ROWS} })`);
  check(!atOnce.grey && atOnce.live === 1, "at once: their live row back — no greyed \"Approved\" left", { who: lastWho, beforeUndo, ...atOnce });
  await ann.eval(toEnd);
  await new Promise((r) => setTimeout(r, 1500));
  const after = await ann.eval(`({ live: ${liveOf(lastWho)}, grey: !!${greyLast}, more: ${MORE} })`);
  check(after.live === 1 && !after.grey, "their live row back, once — no greyed row left", { who: lastWho, ...after });

  step("Appeals: 50, Show more tapped for the rest; Keep ban in the second batch keeps them all");
  await server("make_appeals 55 BT-Al");
  await ann.goto(`${BASE}/admin/appeals`);
  check((await ann.eval(ROWS)) === 50 && (await ann.eval(MORE)), "50 and Show more", await ann.eval(ROWS));
  check((await ann.eval(NAMES))[0] === "BT-Al001", "the longest waiting first", (await ann.eval(NAMES)).slice(0, 3));
  await ann.eval(`(document.querySelector("p.admin-more a[data-more]").click(), true)`);
  await ann.waitFor(`${ROWS} === 55 && !${MORE}`, "all 55, no Show more left", 15000);
  const keepRow = `[...document.querySelectorAll("ul.admin-people[data-paged] > li:not(.admin-row-done)")].find((l) => l.textContent.includes("BT-Al054"))`;
  // (round B3) Lift ban opened on another appeal: still Lift, open — never
  // turned into an open Keep ban when this save lands (the two forms told
  // apart by their decision)
  await ann.eval(`(() => { const li = [...document.querySelectorAll("ul.admin-people[data-paged] > li")].find((l) => l.textContent.includes("BT-Al002")); li.querySelector('[id^="lift-fold-"]').open = true; return true; })()`);
  await submitAndWait(ann, `${keepRow}.querySelector('[id^="keep-fold-"] button').click()`, "BT-Al054 kept");
  const folds = await ann.eval(`(() => { const li = [...document.querySelectorAll("ul.admin-people[data-paged] > li")].find((l) => l.textContent.includes("BT-Al002")); return { lift: li.querySelector('[id^="lift-fold-"]').open, keep: li.querySelector('[id^="keep-fold-"]').open }; })()`);
  check(folds.lift && !folds.keep, "BT-Al002: Lift ban still open, Keep ban closed", folds);
  check((await ann.eval(ROWS)) === 54, "54 live — the rest still showing", { live: await ann.eval(ROWS), all: await ann.eval(ALL) });

  // (round B5 — MDN <details name>) Lift and Keep of one appeal: one open at
  // a time, by the browser
  step("an appeal's Lift and Keep: opening one shuts the other");
  const pair = `[...document.querySelectorAll("ul.admin-people[data-paged] > li:not(.admin-row-done)")].find((l) => l.textContent.includes("BT-Al010"))`;
  await ann.eval(`(${pair}.querySelector('[id^="lift-fold-"] > summary').click(), true)`);
  await new Promise((r) => setTimeout(r, 700));
  await ann.eval(`(${pair}.querySelector('[id^="keep-fold-"] > summary').click(), true)`);
  await new Promise((r) => setTimeout(r, 200));
  const shut = await ann.eval(`({ lift: ${pair}.querySelector('[id^="lift-fold-"]').open, keep: ${pair}.querySelector('[id^="keep-fold-"]').open })`);
  check(!shut.lift && shut.keep, "Keep open, Lift shut", shut);

  // (round B5) every confirm step's button with a 60-letter name, unbroken,
  // on a phone: it wraps — nothing pushed past the screen
  step("every confirm button with a very long name on a phone: wrapped, never wider than the screen");
  const long60 = (tag) => (tag + "-" + "Aleksandrapetrovnakuznetsovavasilyevnaivanovnaolegovich").slice(0, 60);
  await server(`rename BT-Al011 ${long60("BT-Al011")}`);
  await server(`rename BT-Aq047 ${long60("BT-Aq047")}`);
  await server(`rename BT-Rq020 ${long60("BT-Rq020")}`);
  await server(`rename BT-Aq049 ${long60("BT-Aq049")}`);
  await server("approvals_mode drivers");
  await ann.phone(360, 740);
  const measure = async (url, tag, folds) => {
    await ann.goto(`${BASE}${url}`);
    return ann.eval(`(() => {
      const li = [...document.querySelectorAll("ul.admin-people > li:not(.admin-row-done)")].find((l) => l.textContent.includes(${JSON.stringify(tag)}));
      if (!li) return { missing: ${JSON.stringify(tag)} };
      const out = { page: document.documentElement.scrollWidth, screen: innerWidth, folds: {} };
      for (const sel of ${JSON.stringify(folds)}) {
        const d = li.querySelector(sel);
        if (!d) { out.folds[sel] = "missing"; continue; }
        d.open = true;
        const b = d.querySelector('button[type="submit"]');
        const r = b.getBoundingClientRect();
        out.folds[sel] = { sw: b.scrollWidth, cw: b.clientWidth, right: Math.round(r.right), named: b.textContent.includes(${JSON.stringify(tag)}) };
        d.open = false;
      }
      out.page = Math.max(out.page, document.documentElement.scrollWidth);
      return out;
    })()`);
  };
  const fits = (m) => !m.missing && m.page <= m.screen && Object.values(m.folds).every((f) => f !== "missing" && f.named && f.sw <= f.cw + 1 && f.right <= m.screen);
  for (const [url, tag, folds] of [
    ["/admin/appeals?shown=60", "BT-Al011", ['[id^="lift-fold-"]', '[id^="keep-fold-"]']],
    ["/admin/approvals?shown=60", "BT-Aq047", ['[id^="reject-fold-"]']],
    ["/admin/reports?shown=60", "BT-Rq020", ['[id^="dismiss-fold-"]', '[id^="ban-fold-"]']],
    ["/admin/people?q=BT-Aq049", "BT-Aq049", ['[id^="takeback-fold-"]', '[id^="ban-fold-"]']],
  ]) {
    const m = await measure(url, tag, folds);
    check(fits(m), `${url}: every confirm button wrapped, the name in it`, m);
  }
  await server("approvals_mode off");
  await ann.normalView();

  // (owner, 2026-12-19) Activity — newest first — every entry reachable
  step("Activity: the newest 50, scrolled to the rest — newest first, dates in the admin's own");
  await server("make_activity 130 BT-Ac");
  await ann.goto(`${BASE}/admin/activity`);
  const AROWS = `document.querySelectorAll("ul.admin-activity[data-paged] > li").length`;
  const ATEXT = `document.querySelector("ul.admin-activity[data-paged]").textContent`;
  check((await ann.eval(AROWS)) === 50 && (await ann.eval(MORE)), "50 and Show more", await ann.eval(AROWS));
  check((await ann.eval(ATEXT)).includes("BT-Ac130") && !(await ann.eval(ATEXT)).includes("BT-Ac080"), "the newest first");
  await ann.eval(toEnd);
  await ann.waitFor(`${AROWS} >= 100`, "the second batch", 15000);
  // (scrolled to the end again and again, as the admin would)
  await ann.waitFor(`(window.scrollTo(0, document.body.scrollHeight), ${ATEXT}.includes("BT-Ac001"))`, "the oldest reached", 30000);
  const seen = await ann.eval(`[...document.querySelectorAll("ul.admin-activity[data-paged] > li")].map((li) => li.textContent).filter((t) => t.includes("BT-Ac"))`);
  check(seen.length === 130 && new Set(seen.map((t) => t.match(/BT-Ac\d+/)[0])).size === 130, "each entry once", seen.length);
  check(!(await ann.eval(`[...document.querySelectorAll("ul.admin-activity[data-paged] > li")].slice(-5).some((li) => /UTC/.test((li.querySelector("time") || {}).textContent || ""))`)), "the added rows' dates: local");

  // (round 29) signed out while paging: that page — never a list that only
  // looks complete
  step("signed out meanwhile, then near the end: the sign-in page, not a list that looks complete");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  await server("admin_reset");
  await ann.eval(toEnd);
  await ann.waitFor(`location.pathname === "/admin" || !document.querySelector("ul.admin-people")`, "left the list", 15000);

  // (round B2) signed out while typing a search: that page — never a list
  // that looks like People's
  step("signed out meanwhile, then a search: the sign-in page");
  await becomeAdmin(ann, "BT-PageAnn");
  await ann.goto(`${BASE}/admin/people`);
  await server("admin_reset");
  await ann.eval(typeIn("BT-Pg09"));
  await ann.waitFor(`location.pathname !== "/admin/people"`, "left People", 15000);

  check([ann].every((p) => p.errors.length === 0), "no page errors", ann.errors);
  await server("admin_reset");
});
