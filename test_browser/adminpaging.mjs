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
  await server("make_reports 1 BT-Rz");
  await ann.waitFor(`!document.querySelector(".admin-changed").hidden`, "the bar", 90000);
  await submitAndWait(ann, `document.querySelector(".admin-changed button").click()`, "refreshed");
  check((await ann.eval(ROWS)) >= 56, "still 56 or more", await ann.eval(ROWS));

  // (round 29) signed out while paging: that page — never a list that only
  // looks complete
  step("signed out meanwhile, then near the end: the sign-in page, not a list that looks complete");
  await ann.goto(`${BASE}/admin/people?q=BT-Pg`);
  await server("admin_reset");
  await ann.eval(toEnd);
  await ann.waitFor(`location.pathname === "/admin" || !document.querySelector("ul.admin-people")`, "left the list", 15000);

  check([ann].every((p) => p.errors.length === 0), "no page errors", ann.errors);
  await server("admin_reset");
});
