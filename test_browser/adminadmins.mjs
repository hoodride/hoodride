// Admin batch 2, part 1 (owner, 2026-12-11): the panel's page menu (a bar
// at the bottom on a phone, a rail at the side on a desktop — Google's
// adaptive navigation) and the Admins page — who the admins are, removing
// one in two steps, never the last one; a removed admin is out of the
// panel at their next page. The confirming Google round trip is the dev
// sign-in's `admin: true` here (no Google in tests), fresh — within the
// 10 minutes removing needs (Phoenix's sudo mode; AdminAdminsTest covers
// the "older than 10 minutes" way).
import { readdirSync } from "node:fs";
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";
// (a page landed: loaded, or put in place after a save — admin.js
// counts those on <html data-swaps>: owner, 2026-12-15)
const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;

const text = (p) => p.eval(`document.body.innerText`);
const where = (p) => p.eval(`location.pathname + location.search`);

// signed in, an admin link used, the confirming sign-in: an admin
async function becomeAdmin(p, name) {
  const code = await serverAsk("admin_link");
  await p.goto(`${BASE}/admin/claim?code=${code}`);
  const r = await p.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}, admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, `${name}: made admin`, r);
}

// a form submit, and the next page loaded
async function submitAndWait(p, js, what) {
  const before = await p.eval(LANDED);
  await p.eval(`(${js}, true)`);
  await p.waitFor(`${LANDED} !== ${JSON.stringify(before)} && document.readyState !== "loading"`, what, 15000);
}

await journey("adminadmins: the page menu (bar / rail); the Admins page — remove another admin in two steps, never the last", async (browser) => {
  await server("admin_reset");

  step("Ann and Cleo become admins");
  const ann = await browser.person("BT-AdmAnn");
  const cleo = await browser.person("BT-AdmCleo");
  await becomeAdmin(ann, "BT-AdmAnn");
  await becomeAdmin(cleo, "BT-AdmCleo");

  step("the menu: Home, People, Reports, Admins — a bar at the bottom on a phone, a rail at the side on a desktop");
  await ann.goto(`${BASE}/admin`);
  const nav = `(() => {
    const n = document.querySelector("nav.admin-nav"); if (!n) return null;
    const b = n.getBoundingClientRect();
    return { links: [...n.querySelectorAll("a")].map((a) => [a.getAttribute("href"), a.getAttribute("aria-current")]),
             top: Math.round(b.top), bottom: Math.round(b.bottom), left: Math.round(b.left), width: Math.round(b.width), height: Math.round(b.height),
             // (the visible width: a scrollbar takes its own)
             w: document.documentElement.clientWidth, h: innerHeight, sideways: document.documentElement.scrollWidth > document.documentElement.clientWidth };
  })()`;
  await ann.desktop(390, 844);
  let N = await ann.eval(nav);
  check(N && JSON.stringify(N.links) === JSON.stringify([["/admin", "page"], ["/admin/people", null], ["/admin/reports", null], ["/admin/admins", null]]), "Home (this page), People, Reports, Admins", N);
  check(N.bottom === N.h && N.width === N.w && N.height < 100, "phone: a bar across the bottom", N);
  check(!N.sideways, "phone: nothing sideways", N);
  await ann.desktop(1280, 800);
  N = await ann.eval(nav);
  check(N.left === 0 && N.top === 0 && N.height === N.h && N.width <= 200, "desktop: a rail down the left side (narrow: at most 200 px)", N);
  const firstCard = await ann.eval(`Math.round(document.querySelector(".admin-card").getBoundingClientRect().left)`);
  check(firstCard > N.width, "desktop: the cards beside the rail, not under it", { firstCard, rail: N.width });

  // (round 38) in EVERY language: each label inside its link and the menu
  // on screen — a phone's bar (360 px) and the rail (900 px); Hungarian's
  // "Adminisztrátorok" spilled out of both. Right-to-left languages: the
  // rail on the right, the cards on its left (mirrored, as Material's rail)
  step("the menu in every language: labels inside their links, on screen; right-to-left: the rail on the right");
  const langs = readdirSync("priv/gettext").filter((d) => d !== "default.pot").map((d) => d.replace("_", "-"));
  check(langs.length === 50, "50 languages", langs.length);
  const fits = `(() => {
    const n = document.querySelector("nav.admin-nav"), b = n.getBoundingClientRect(), w = document.documentElement.clientWidth;
    const out = [...n.querySelectorAll("a")].map((a) => ({ a: a.getAttribute("href"), text: a.textContent, over: Math.max(a.scrollWidth - a.clientWidth, Math.round(a.getBoundingClientRect().right - w), Math.round(-a.getBoundingClientRect().left)) })).filter((x) => x.over > 1);
    if (Math.round(b.right) > w || b.left < 0) out.push({ nav: [Math.round(b.left), Math.round(b.right), w] });
    if (document.documentElement.scrollWidth > w) out.push({ sideways: document.documentElement.scrollWidth - w });
    return { lang: document.documentElement.lang, rtl: getComputedStyle(document.documentElement).direction === "rtl", left: Math.round(b.left), right: Math.round(b.right), w, card: Math.round(document.querySelector(".admin-card").getBoundingClientRect().right), out };
  })()`;
  const spilled = [];
  for (const lang of langs) {
    await ann.eval(`(document.cookie = "hoodride_lang=${lang}; path=/; SameSite=Lax", true)`);
    await ann.desktop(360, 800);
    await ann.goto(`${BASE}/admin`);
    const phone = await ann.eval(fits);
    if (phone.lang !== lang) spilled.push({ lang, served: phone.lang });
    if (phone.out.length) spilled.push({ lang, at: 360, out: phone.out });
    await ann.desktop(900, 800);
    const rail = await ann.eval(fits);
    if (rail.out.length) spilled.push({ lang, at: 900, out: rail.out });
    if (rail.rtl && !(rail.right === rail.w && rail.card < rail.left)) spilled.push({ lang, at: 900, rtl: "the rail not on the right, the cards not on its left", rail });
    if (!rail.rtl && !(rail.left === 0)) spilled.push({ lang, at: 900, ltr: "the rail not on the left", rail });
  }
  check(spilled.length === 0, "every language fits; right-to-left mirrored", spilled);
  await ann.eval(`(document.cookie = "hoodride_lang=en; path=/; SameSite=Lax", true)`);
  await ann.desktop(1280, 800);
  await ann.goto(`${BASE}/admin`);

  step("Admins: both, with names and the date in her language; Remove → 'Remove as admin: Cleo' → Cleo removed");
  await submitAndWait(ann, `document.querySelector('nav.admin-nav a[href="/admin/admins"]').click()`, "the Admins page");
  check((await where(ann)) === "/admin/admins", "on the Admins page", await where(ann));
  const list = await ann.eval(`[...document.querySelectorAll(".admin-person")].map((li) => ({ name: li.querySelector("strong").textContent, date: li.querySelector("time").textContent, iso: li.querySelector("time").getAttribute("datetime") }))`);
  check(list.length === 2 && list[0].name === "BT-AdmAnn" && list[1].name === "BT-AdmCleo", "both, oldest first", list);
  // (round 43) Remove, a text button in an admin's row: no top margin (it's
  // for one alone under a form) — it sat 12 px low beside the name
  const removeMargin = await ann.eval(`[...document.querySelectorAll(".admin-person .admin-link")].map((b) => getComputedStyle(b).marginTop)`);
  check(removeMargin.length > 0 && removeMargin.every((m) => m === "0px"), "Remove: level in its row", removeMargin);
  check(list.every((x) => x.date !== x.iso && /\d{4}/.test(x.date)), "the date written out by the browser (Intl), not 2026-12-11", list);
  // (owner, 2026-12-29) never on your own row — another admin removes you
  check((await ann.eval(`document.querySelectorAll(".admin-person")[0].querySelectorAll("summary, form").length`)) === 0, "Ann's own row: no Remove");
  // (review of 2026.12.6 — reproduced: at some widths the open confirm just
  // fitted beside the photo, the name squeezed to a letter a line) short
  // names whole on one line at every width, the confirm open
  const squeezed = await ann.eval(`(() => {
    const ul = document.querySelector("ul.admin-people"), li = document.querySelectorAll(".admin-person")[1];
    const strong = li.querySelector(".admin-person-text strong"), was = strong.textContent;
    li.querySelector("details.admin-confirm").open = true;
    const bad = [];
    for (const name of ["Maria", "Maria Lopez", "김민서"]) {
      strong.textContent = name;
      for (const b of li.querySelectorAll("details bdi")) b.textContent = name;
      for (let w = 300; w <= 760; w += 5) {
        ul.style.width = w + "px";
        const line = parseFloat(getComputedStyle(strong).lineHeight) || parseFloat(getComputedStyle(strong).fontSize) * 1.5;
        const r = strong.getBoundingClientRect();
        if (r.height > line * 1.6) bad.push(name + " at " + w + " px: " + Math.round(r.width) + " wide, " + Math.round(r.height) + " tall");
      }
    }
    ul.style.width = ""; strong.textContent = was;
    for (const b of li.querySelectorAll("details bdi")) b.textContent = was;
    li.querySelector("details.admin-confirm").open = false;
    return bad;
  })()`);
  check(squeezed.length === 0, "a short name on one line at every width, Remove open", squeezed.slice(0, 6));
  // two steps: the first only opens the second
  await ann.eval(`(document.querySelectorAll(".admin-person")[1].querySelector("summary").click(), true)`);
  check((await ann.eval(`document.querySelectorAll(".admin-person").length`)) === 2, "the first tap removes nothing");
  // (owner, 2026-12-29) its button red, naming whom — as Ban, Reject
  const confirmBtn = await ann.eval(`(() => { const b = document.querySelectorAll(".admin-person")[1].querySelector('form button[type="submit"]'); return { text: b.textContent, bg: getComputedStyle(b).backgroundColor }; })()`);
  check(confirmBtn.text === "Remove as admin: BT-AdmCleo" && confirmBtn.bg === "rgb(179, 38, 30)", "the confirm: red, naming Cleo", confirmBtn);
  await submitAndWait(ann, `document.querySelectorAll(".admin-person")[1].querySelector("form button").click()`, "removed");
  check((await text(ann)).includes("Removed."), "told: Removed.", await text(ann));
  const names = await ann.eval(`[...document.querySelectorAll(".admin-person:not(.admin-row-done) strong")].map((s) => s.textContent)`);
  check(JSON.stringify(names) === JSON.stringify(["BT-AdmAnn"]), "only Ann left", names);
  // (owner, 2026-12-16) Cleo's row kept where it was, greyed, "Removed." —
  // nothing to tap in it; the page again: gone
  const cleoRow = await ann.eval(`(() => { const li = document.querySelector(".admin-person.admin-row-done"); return li && { who: li.querySelector("strong").textContent, says: li.querySelector(".admin-done").textContent, taps: li.querySelectorAll("form, button").length }; })()`);
  check(cleoRow && cleoRow.who === "BT-AdmCleo" && cleoRow.says === "Removed." && cleoRow.taps === 0, "Cleo's row: in place, greyed, 'Removed.'", cleoRow);

  step("Cleo, removed: her next admin page sends her to /admin — no panel");
  await cleo.goto(`${BASE}/admin/admins`);
  check((await where(cleo)) === "/admin", "to /admin", await where(cleo));
  check(!(await text(cleo)).includes("Server dashboard"), "no panel", await text(cleo));
  // (round 39) a page without the menu keeps no room for it — no empty
  // strip where the rail would be, no bar's space at the bottom
  await cleo.desktop(1000, 800);
  const room = await cleo.eval(`(() => { const m = getComputedStyle(document.querySelector("main.admin")); return { menu: !!document.querySelector("nav.admin-nav"), start: m.paddingInlineStart, bottom: m.paddingBottom }; })()`);
  check(!room.menu && room.start === "16px" && room.bottom === "64px", "no menu: no room kept for it", room);
  await cleo.normalView();

  // (owner, 2026-12-29) the only admin left: nothing to remove — her own
  // row never offers it (the server refuses it too: AdminAdminsTest)
  step("Ann, the only admin left: no Remove anywhere — still an admin");
  await ann.goto(`${BASE}/admin/admins`);
  check((await ann.eval(`document.querySelectorAll(".admin-person summary, .admin-person form").length`)) === 0, "no Remove on the page");
  check((await ann.eval(`document.querySelectorAll(".admin-person").length`)) === 1, "still listed");
  // (round 40) a tab's focus ring whole: the tabs' row scrolls sideways
  // (overflow-x: auto clips both ways), and the links sat flush with its
  // edges — tabbing to one showed slivers of its ring
  step("the tabs: each one's focus ring whole, inside the row");
  await ann.key("Shift", "ShiftLeft", 16);
  const rings = await ann.eval(`[...document.querySelectorAll("nav.admin-tabs a")].map((a) => {
    a.focus();
    const s = getComputedStyle(a), r = a.getBoundingClientRect(), nav = a.parentElement, n = nav.getBoundingClientRect();
    const out = s.outlineStyle === "none" ? 0 : Math.max(parseFloat(s.outlineWidth) + parseFloat(s.outlineOffset), 0);
    const box = { left: n.left + nav.clientLeft, top: n.top + nav.clientTop, right: n.left + nav.clientLeft + nav.clientWidth, bottom: n.top + nav.clientTop + nav.clientHeight };
    const whole = r.left - out >= box.left - 0.5 && r.top - out >= box.top - 0.5 && r.right + out <= box.right + 0.5 && r.bottom + out <= box.bottom + 0.5;
    return { tab: a.getAttribute("href"), visible: a.matches(":focus-visible"), ring: s.outlineStyle, out, whole };
  })`);
  check(rings.length >= 2 && rings.every((x) => x.visible && x.ring !== "none" && x.whole), "every tab's ring shown whole", rings);
  await ann.eval(`(document.activeElement.blur(), true)`);
  step("the Activity tab: Ann removing Cleo, recorded with both names");
  await submitAndWait(ann, `document.querySelector('nav.admin-tabs a[href="/admin/activity"]').click()`, "Activity");
  const log = await ann.eval(`(document.querySelector(".admin-activity") || document.querySelector("main")).innerText`);
  check(/BT-AdmAnn.*Removed as admin.*BT-AdmCleo/.test(log), "who removed whom", log);
  // (owner, 2026-12-12) the dates in the admin's own time zone: they were
  // the UTC day, unlabeled — an evening in California showed tomorrow. The
  // exact moment from the server, the day where the reader is
  // (round 62) at a fixed moment — 02:30 UTC on Dec 12, the evening of
  // Dec 11 in Los Angeles — so the check holds at any hour it runs
  await server("admin_fixed_moment");
  await ann.timeZone("America/Los_Angeles");
  await ann.goto(`${BASE}/admin/activity`);
  const day = await ann.eval(`(() => {
    // (the pinned entry, wherever it sorts: older now than the rest)
    const t = document.querySelector('main time[datetime="2026-12-12T02:30:00Z"]');
    // (round 62) a language the browser can't write dates in: the local
    // day in numbers — never English month names, never "2026 M12 11"
    const at = new Date("2026-12-12T02:30:00Z");
    return { dt: t.getAttribute("datetime"), text: t.textContent, zone: Intl.DateTimeFormat().resolvedOptions().timeZone,
      pa: hoodAdminDay("pa", at), so: hoodAdminDay("so", at), hmn: hoodAdminDay("hmn", at), en: hoodAdminDay("en", at) };
  })()`);
  await ann.timeZone("");
  check(day.zone === "America/Los_Angeles" && day.dt === "2026-12-12T02:30:00Z" && day.text === "Dec 11, 2026", "the date where the reader is, from the exact moment", day);
  check(day.pa === "2026-12-11" && day.so === "2026-12-11" && day.hmn === "2026-12-11" && day.en === "Dec 11, 2026", "a language without the browser's dates: the local day in numbers", day);

  step("Home: the Today card first — the numbers");
  await ann.goto(`${BASE}/admin`);
  check((await ann.eval(`document.querySelector(".admin-card h2").textContent`)) === "Today (\u2068UTC\u2069)", "Today first");
  check((await ann.eval(`document.querySelectorAll(".admin-stat").length`)) === 5, "five numbers");

  // (round 38: a form POST that redirects on to Google is blocked by the
  // page's CSP `form-action 'self'` in Chrome and Safari — redirects after a
  // submit count; MDN form-action, w3c/webappsec-csp#8 — so the form lands
  // on our own page and Google is a plain link from there)
  step("her Google confirmation older than 10 minutes: Remove → our page, 'Continue with Google' a link — not a blocked form");
  // (round 39) Cleo an admin again: Ann removes HER — the one a fresh
  // confirmation would remove — so "nothing removed" means something
  await becomeAdmin(cleo, "BT-AdmCleo");
  await server("admin_stale");
  // (no Google in tests: our /auth/google answered as production's — a
  // redirect to Google's address — and that address as a plain page)
  const GOOGLE = "https://accounts.google.com/o/oauth2/v2/auth?client_id=journey";
  const answers = await ann.answerRequests([
    { urlPattern: `${BASE}/auth/google*`, status: 302, headers: { location: GOOGLE } },
    { urlPattern: "https://accounts.google.com/*", status: 200, headers: { "content-type": "text/html" }, body: "<title>Google</title>Google" },
  ]);
  await submitAndWait(ann, `document.querySelector('nav.admin-nav a[href="/admin/admins"]').click()`, "the Admins page");
  check((await ann.eval(`document.querySelectorAll(".admin-person").length`)) === 2, "Ann and Cleo, both admins");
  // (round 8) on a phone, scrolled down to Cleo's row: the page stays
  // where she was now — what to do about the refusal brought into view,
  // never only a toast with its button off screen above
  await ann.phone(360, 240);
  await ann.eval(`(document.querySelectorAll(".admin-person")[1].querySelector("summary").click(), document.querySelectorAll(".admin-person")[1].scrollIntoView({ block: "end" }), true)`);
  // (a blocked submit leaves the page as it was: what the browser refused, said)
  await ann.eval(`(document.addEventListener("securitypolicyviolation", (e) => { window.__refused = e.effectiveDirective + " " + e.blockedURI; }), true)`);
  await submitAndWait(ann, `document.querySelectorAll(".admin-person")[1].querySelector("form button").click()`, "asked to confirm").catch(async (err) => {
    check(false, "the form went somewhere", { refused: await ann.eval(`window.__refused || null`), at: await ann.eval(`location.href`), err: String(err) });
  });
  const asked = await ann.eval(`({ at: location.href, link: (document.querySelector('a[href="/auth/google?admin=1"]') || {}).textContent || null, text: document.body ? document.body.innerText : "" })`);
  // (all of it: the language list is before the message)
  // (owner, 2026-12-15: in place — the address the page's own, its
  // one-time "confirm" gone)
  check(asked.at === `${BASE}/admin/admins`, "on our own page", { asked, google: answers.seen("https://accounts.google.com") });
  check(asked.link === "Continue with Google", "a link to Google", asked);
  check(asked.text.includes("Confirm it's you with Google, then tap Remove again."), "told what to do", asked);
  const linkAt = await ann.eval(`(() => { const r = document.querySelector('a[href="/auth/google?admin=1"]').getBoundingClientRect(); return { top: Math.round(r.top), bottom: Math.round(r.bottom), h: innerHeight, scrolled: Math.round(scrollY), page: document.documentElement.scrollHeight }; })()`);
  check(linkAt.top >= 0 && linkAt.bottom <= linkAt.h, "Continue with Google: on screen", linkAt);
  await ann.normalView();
  check(JSON.stringify(await ann.eval(`[...document.querySelectorAll(".admin-person strong")].map((s) => s.textContent)`)) === JSON.stringify(["BT-AdmAnn", "BT-AdmCleo"]), "nothing removed: Cleo still an admin");
  await submitAndWait(ann, `document.querySelector('a[href="/auth/google?admin=1"]').click()`, "Google");
  check((await ann.eval(`location.href`)) === GOOGLE && answers.seen(GOOGLE) === 1, "the link reaches Google", { at: await ann.eval(`location.href`), seen: answers.seen(GOOGLE), all: answers.seen("https://accounts.google.com") });
  await answers.stop();
  await ann.normalView();
  check(ann.errors.length === 0 && cleo.errors.length === 0, "no page errors", [ann.errors, cleo.errors]);

  await server("admin_reset");
});
