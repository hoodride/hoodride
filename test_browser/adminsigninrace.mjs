// (reviews of 2026.12.7) A request sent BEFORE a new Google confirmation and
// answered AFTER it, in a real browser: the whole session is in the cookie,
// so a late answer that sends the cookie again puts the OLD one back over
// the new sign-in — signed out of the panel. The answer finished on the
// server, its cookie decided, and held there (server "hold_answer") while the
// admin signs in again; then let through and followed to its end. The panel's
// own asks (typing in the search, "Show more"), and /admin itself (where
// the server dashboard goes by itself once signed out).
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";

async function becomeAdmin(p, name) {
  const code = await serverAsk("admin_link");
  await p.goto(`${BASE}/admin/claim?code=${code}`);
  await confirm(p, name);
}
async function confirm(p, name) {
  const r = await p.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}, admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, `${name}: an admin session`, r);
}
const open = (p) => p.eval(`fetch("/admin/stats", { credentials: "same-origin" }).then((r) => r.status)`);
// (the late answer, signed out, sends the browser to a page: that one there)
const LEFT = `document.readyState === "complete" && !window.__before`;
const held = async () => {
  const t0 = Date.now();
  while ((await serverAsk("answer_held")) !== "yes") {
    if (Date.now() - t0 > 15000) throw new Error("no answer held");
    await new Promise((r) => setTimeout(r, 50));
  }
};

await journey("adminsigninrace: a panel answer from before a new sign-in never signs the admin out", async (browser) => {
  await server("admin_reset");
  const ann = await browser.person("BT-RaceAnn");
  await becomeAdmin(ann, "BT-RaceAnn");
  await server("make_people 60 BT-Rc");

  // each: a page open in the background, its admin time over, its own ask
  // on its way — and the admin confirms with Google in another tab
  const after = [];
  const race = async (what, setUp, ask) => {
    step(what);
    await ann.goto(`${BASE}/privacy`);
    await confirm(ann, "BT-RaceAnn");
    await setUp();
    await server("admin_signout_all");
    await server(`hold_answer ${ask.path}`);
    await ask.go();
    await held();
    const tab = await ann.openSameProfileTab();
    await tab.goto(`${BASE}/privacy`);
    await confirm(tab, "BT-RaceAnn");
    check((await open(tab)) === 200, "signed in again");
    await server("let_answer_go");
    await ask.ended();
    after.push([what, await open(tab)]);
    await tab.close();
  };

  await race("typing in People's search", () => ann.goto(`${BASE}/admin/people?q=BT-Rc`), {
    path: "/admin/people",
    go: () => ann.eval(`(window.__before = 1, (() => { const b = document.querySelector('form.admin-search input[name="q"]'); b.focus(); b.value = "BT-Rc0"; b.dispatchEvent(new Event("input", { bubbles: true })); })(), true)`),
    ended: () => ann.waitFor(LEFT, "the page gone to after the search", 15000),
  });

  await race("Show more", () => ann.goto(`${BASE}/admin/people?q=BT-Rc`), {
    path: "/admin/people",
    go: () => ann.eval(`(window.__before = 1, document.querySelector("p.admin-more a[data-more]").click(), true)`),
    ended: () => ann.waitFor(LEFT, "the page gone to after Show more", 15000),
  });

  // (LiveDashboard's minute check, signed out: it goes to /admin by itself)
  await race("a page going to /admin by itself", () => ann.goto(`${BASE}/admin/people`), {
    path: "/admin",
    go: () => ann.eval(`(window.__before = 1, setTimeout(() => location.assign("/admin"), 0), true)`),
    ended: () => ann.waitFor(LEFT, "/admin", 15000),
  });

  check(after.length === 3 && after.every(([, code]) => code === 200), "still signed in after each late answer", after);
});
