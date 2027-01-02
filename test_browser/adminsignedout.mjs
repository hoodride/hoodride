// (2026-12-29) The admin time over with the panel open, in a real browser:
// a save in place and a tap on the menu — sent by admin.js, answered by a
// plain 401 (HoodrideWeb.AdminAuth) — take the admin to the sign-in page:
// never "Saved.", nothing changed, never a blank or a broken page. Signed in
// again, the panel is as it was. (The search and Show more: adminpaging; a
// picture: adminlook; the background asks: adminupdatewait.)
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
const currency = (p) => p.eval(`document.querySelector('form[action="/admin/currency"] [name="currency"]').value`);
const SIGNIN = `document.readyState === "complete" && location.pathname === "/admin" && !document.querySelector('form[action="/admin/currency"]') && !!document.querySelector('a[href*="/auth/google?admin=1"]')`;

await journey("adminsignedout: the admin time over — a save or a menu tap goes to the sign-in page, nothing saved", async (browser) => {
  await server("admin_reset");
  const ann = await browser.person("BT-OutAnn");
  await becomeAdmin(ann, "BT-OutAnn");

  step("a save, the admin time over: the sign-in page, never 'Saved.'");
  await ann.goto(`${BASE}/admin`);
  const was = await currency(ann);
  const other = was === "EUR" ? "GBP" : "EUR";
  await server("admin_signout_all");
  await ann.eval(`(() => { const f = document.querySelector('form[action="/admin/currency"]'); f.querySelector('[name="currency"]').value = ${JSON.stringify(other)}; f.requestSubmit(f.querySelector('button[type="submit"]')); return true; })()`);
  await ann.waitFor(SIGNIN, "the sign-in page after the save", 15000);
  check(!(await ann.eval(`/saved/i.test(location.search) || !!document.querySelector(".admin-toast:not(.admin-toast-error)")`)), "never 'Saved.'", await ann.eval(`location.href`));

  step("signed in again: the setting as it was");
  await confirm(ann, "BT-OutAnn");
  await ann.goto(`${BASE}/admin`);
  check((await currency(ann)) === was, "nothing saved", { was, now: await currency(ann) });

  // (review, 2026-12-31) the note's button puts #legal-card in the address:
  // going to that same address again only jumps within the page — the
  // sign-in page never came, and every Save stayed greyed
  step("the same after the 'Legal pages' button (a # in the address)");
  await ann.eval(`document.querySelector("#legal-unset a").click()`);
  await ann.waitFor(`location.hash === "#legal-card"`, "the # in the address");
  await server("admin_signout_all");
  await ann.eval(`(() => { const f = document.querySelector('form[action="/admin/currency"]'); f.querySelector('[name="currency"]').value = ${JSON.stringify(other)}; f.requestSubmit(f.querySelector('button[type="submit"]')); return true; })()`);
  await ann.waitFor(SIGNIN, "the sign-in page after the save, a # in the address", 15000);
  await confirm(ann, "BT-OutAnn");
  await ann.goto(`${BASE}/admin`);
  check((await currency(ann)) === was, "nothing saved", { was, now: await currency(ann) });

  for (const path of ["/admin/people", "/admin/reports", "/admin/admins"]) {
    step(`the menu's ${path}, the admin time over: the sign-in page`);
    await ann.goto(`${BASE}/admin`);
    await server("admin_signout_all");
    const link = await ann.eval(`(() => { const a = document.querySelector('a[href="${path}"]'); if (!a) return false; a.click(); return true; })()`);
    check(link, `${path} in the menu`);
    await ann.waitFor(SIGNIN, `the sign-in page after ${path}`, 15000);
    await confirm(ann, "BT-OutAnn");
  }

  check(ann.errors.length === 0, "no page errors", ann.errors);
  await server("admin_reset");
});
