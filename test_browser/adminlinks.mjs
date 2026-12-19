// Community links (admin batch 2, part 7 — owner, 2026-12-11;
// Hoodride.Links): the admin swaps Hood Ride's Discord for the community's
// Telegram; a visitor's sign-in screen shows it at once — GitHub's mark
// still first (powered by Hood Ride), the new mark drawn white, in a new tab.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";
// (a page landed: loaded, or put in place after a save — admin.js
// counts those on <html data-swaps>: owner, 2026-12-15)
const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;

async function becomeAdmin(p, name) {
  const code = await serverAsk("admin_link");
  await p.goto(`${BASE}/admin/claim?code=${code}`);
  const r = await p.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}, admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, `${name}: made admin`, r);
}

await journey("adminlinks: the admin's community links — the sign-in screen shows them at once", async (browser) => {
  await server("admin_reset");

  step("Ann swaps Discord for Telegram on Home");
  const ann = await browser.person("BT-LinkAnn");
  await becomeAdmin(ann, "BT-LinkAnn");
  await ann.goto(`${BASE}/admin`);
  const before = await ann.eval(LANDED);
  await ann.eval(`(() => {
    const f = document.querySelector('form[action="/admin/links"]');
    f.querySelector('input[name="discord"]').value = "";
    f.querySelector('input[name="telegram"]').value = "https://t.me/ourhood";
    f.requestSubmit();
    return true;
  })()`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(before)} && document.body.innerText.includes("Saved.")`, "saved", 15000);

  step("a visitor's sign-in screen: GitHub, then Telegram — white, a new tab; no Discord");
  const vic = await browser.visitor("BT-LinkVic");
  await vic.goto(`${BASE}/`);
  await vic.waitFor(`!!document.querySelector(".source-login")`, "the sign-in screen");
  const marks = await vic.eval(`(async () => {
    const as = [...document.querySelectorAll(".source-login a.source-link")];
    const t = as[1], i = t && t.querySelector("img");
    if (!i) return { n: as.length };
    await i.decode();
    const c = document.createElement("canvas"); c.width = 40; c.height = 40;
    const x = c.getContext("2d"); x.drawImage(i, 0, 0, 40, 40);
    const d = x.getImageData(0, 0, 40, 40).data; let white = 0;
    for (let k = 0; k < d.length; k += 4) if (d[k + 3] > 200) white = Math.max(white, Math.min(d[k], d[k + 1], d[k + 2]));
    return { n: as.length, first: as[0].href, href: t.href, target: t.target, label: t.title, white };
  })()`);
  check(
    JSON.stringify(marks) ===
      JSON.stringify({ n: 2, first: "https://github.com/hoodride/hoodride", href: "https://t.me/ourhood", target: "_blank", label: "Telegram", white: 255 }),
    "GitHub, then Telegram drawn white",
    marks
  );
  // (round 41) all ten set: on a small phone the row is wider than the
  // screen — one line, centered, fixed: its ends off both sides, never
  // tappable. Each mark on the screen and tappable, on the sign-in screen
  // and in the menu (the menu never scrolled sideways)
  step("all ten links set: on a 320 and a 360 px phone every mark on the screen and tappable — sign-in screen and menu");
  const all = {
    discord: "https://discord.gg/ourhood", whatsapp: "https://wa.me/15550100", telegram: "https://t.me/ourhood",
    facebook: "https://facebook.com/ourhood", instagram: "https://instagram.com/ourhood", x: "https://x.com/ourhood",
    tiktok: "https://tiktok.com/@ourhood", youtube: "https://youtube.com/@ourhood", reddit: "https://reddit.com/r/ourhood",
    website: "https://ourhood.example.org",
  };
  await ann.goto(`${BASE}/admin`);
  const beforeAll = await ann.eval(LANDED);
  await ann.eval(`(() => {
    const f = document.querySelector('form[action="/admin/links"]');
    for (const [k, v] of Object.entries(${JSON.stringify(all)})) f.querySelector('input[name="' + k + '"]').value = v;
    f.requestSubmit();
    return true;
  })()`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(beforeAll)} && document.body.innerText.includes("Saved.")`, "all ten saved", 15000);
  const reachable = (sel) => `(async () => {
    const as = [...document.querySelectorAll(${JSON.stringify(sel)} + " a.source-link")];
    await Promise.all(as.map((a) => a.querySelector("img").decode().catch(() => {})));
    const off = [], hidden = [];
    for (const a of as) {
      // (the menu scrolls up and down: each brought into view first)
      a.scrollIntoView({ block: "nearest", inline: "nearest" });
      const r = a.querySelector("img").getBoundingClientRect();
      if (r.left < 0 || r.right > innerWidth || r.width === 0) off.push(a.title + " " + Math.round(r.left) + ".." + Math.round(r.right));
      const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
      if (!hit || !a.contains(hit)) hidden.push(a.title);
    }
    const box = document.querySelector(${JSON.stringify(sel)}).closest("#settings-sheet, .drawer") || document.documentElement;
    return { n: as.length, off, hidden, sideways: box.scrollWidth > box.clientWidth + 1 || document.documentElement.scrollWidth > innerWidth };
  })()`;
  await vic.goto(`${BASE}/`);
  await vic.waitFor(`!!document.querySelector(".source-login")`, "the sign-in screen");
  await ann.goto(`${BASE}/`);
  await ann.waitFor(`typeof openSettings === "function" && !!state.realUser`, "Ann's app");
  for (const width of [320, 360]) {
    await vic.phone(width, 640);
    const login = await vic.eval(reachable(".source-login"));
    check(login.n === 11 && login.off.length === 0 && login.hidden.length === 0 && !login.sideways, `${width} px sign-in screen: all 11 marks on the screen, tappable`, login);
    // (two lines now: the sign-in button above them still clear)
    const google = await vic.eval(`(() => { const b = document.getElementById("btn-google").getBoundingClientRect(), row = document.querySelector(".source-login").getBoundingClientRect(); const hit = document.elementFromPoint(b.left + b.width / 2, b.top + b.height / 2); return { clear: b.bottom <= row.top, tappable: !!hit && document.getElementById("btn-google").contains(hit) }; })()`);
    check(google.clear && google.tappable, `${width} px: the sign-in button clear of the marks, tappable`, google);
    // (round 42) …and the agreement line's Terms and Privacy Policy: the
    // second line of marks lay over them, taking their taps
    const fine = await vic.eval(`(() => {
      const row = document.querySelector(".source-login").getBoundingClientRect(), f = document.querySelector(".fineprint").getBoundingClientRect();
      // (each link's first line: one broken over two lines has a gap mid-box)
      const tappable = [...document.querySelectorAll(".fineprint a")].map((a) => { const r = a.getClientRects()[0]; const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return !!hit && a.contains(hit); });
      return { clear: f.bottom <= row.top + 0.5, tappable, onScreen: f.top >= 0 };
    })()`);
    check(fine.clear && fine.tappable.length === 2 && fine.tappable.every(Boolean), `${width} px: Terms and Privacy Policy clear of the marks, tappable`, fine);
    await ann.phone(width, 640);
    await ann.eval(`(openSettings(), true)`);
    // (its slide in finished: the menu's edge still for 3 looks in a row)
    await ann.waitFor(`(() => { const l = Math.round(document.getElementById("settings-sheet").getBoundingClientRect().left); window.__still = (window.__lastLeft === l) ? (window.__still || 0) + 1 : 0; window.__lastLeft = l; return l >= 0 && window.__still >= 3; })()`, "the menu open, still");
    const menu = await ann.eval(reachable(".drawer-source"));
    check(menu.n === 11 && menu.off.length === 0 && menu.hidden.length === 0 && !menu.sideways, `${width} px menu: all 11 marks in it, tappable, nothing sideways`, menu);
    await ann.eval(`(closeSettings(), true)`);
  }
  // (round 43) short screens — a small phone with its browser's bars, a
  // phone on its side: the footer (fixed then) lay over the sign-in button
  // — a tap on it opened Terms, or nothing. Each reachable: scrolled to,
  // the button itself takes the tap, and the footer's links too
  // (round 44) on a tall phone: the logo, words and buttons centered in the
  // room above the footer — round 43's rule landed on the language button
  // (first in the page, out of the flow): all of it pinned to the top, the
  // language button over the logo
  step("a tall phone: the sign-in screen centered above its footer, the language button clear of the logo");
  for (const [w, h] of [[390, 844], [360, 740]]) {
    await vic.phone(w, h);
    const lay = await vic.eval(`(() => {
      const r = (e) => e.getBoundingClientRect();
      const brand = r(document.querySelector("#screen-login .brand")), buttons = r(document.getElementById("auth-buttons")), foot = r(document.querySelector(".login-foot")), lang = r(document.getElementById("btn-lang-login"));
      const above = brand.top, below = foot.top - buttons.bottom;
      return { above: Math.round(above), below: Math.round(below), clear: lang.bottom <= brand.top || lang.height === 0 };
    })()`);
    check(lay.clear && Math.abs(lay.above - lay.below) <= 60 && lay.above > 60, `${w}×${h}: centered (room above ≈ room below), the language button clear of the logo`, lay);
  }
  // (round 45) a screen too short for it all (the footer, with two rows
  // of marks, in the page's flow): the language button — placed on its own
  // in the corner — lay over the car. Room kept for it at the top
  step("a short screen, left to right and right to left: the language button clear of the logo");
  for (const lang of ["en", "ar"]) {
    await vic.goto(`${BASE}/${lang === "en" ? "" : lang}`);
    await vic.waitFor(`!!document.querySelector(".login-foot")`, "the sign-in screen");
    for (const [w, h] of [[320, 460], [320, 568]]) {
      await vic.phone(w, h);
      const clear = await vic.eval(`(() => {
        window.scrollTo(0, 0);
        const b = document.getElementById("btn-lang-login").getBoundingClientRect(), c = document.querySelector("#screen-login .brand-car").getBoundingClientRect();
        // (round 46: the button shown — hidden, "clear" proved nothing)
        const apart = b.height > 0 && (b.bottom <= c.top || c.bottom <= b.top || b.right <= c.left || c.right <= b.left);
        return { apart, shown: b.height > 0, button: [Math.round(b.left), Math.round(b.top), Math.round(b.right), Math.round(b.bottom)], car: [Math.round(c.left), Math.round(c.top), Math.round(c.right), Math.round(c.bottom)] };
      })()`);
      check(clear.apart, `${lang} ${w}×${h}: the language button clear of the logo`, clear);
    }
  }
  await vic.goto(`${BASE}/`);
  await vic.waitFor(`!!document.querySelector(".login-foot")`, "the sign-in screen");
  // (round 46) that room only where the button could be over something —
  // a narrow screen: a phone on its side, its Google button below the fold
  // without scrolling for room kept for a button far away in the corner
  step("a phone on its side: the sign-in button seen without scrolling");
  // (an iPhone on its side in Safari, its bars showing: 844 × 340)
  for (const [w, h] of [[844, 340]]) {
    await vic.phone(w, h);
    const seen = await vic.eval(`(() => { window.scrollTo(0, 0); const r = document.getElementById("btn-google").getBoundingClientRect(); return { top: Math.round(r.top), bottom: Math.round(r.bottom), h: innerHeight }; })()`);
    // (a screen this short scrolls — the content is taller — but the button
    // shows as it opens, a thumb's 24 px of it at least: it was below)
    check(seen.top <= seen.h - 24, `${w}×${h}: the Google button showing as it opens`, seen);
  }
  step("short screens and a phone on its side: the sign-in button and the footer's links all tappable");
  for (const [w, h] of [[320, 568], [320, 460], [568, 320], [667, 375]]) {
    await vic.phone(w, h);
    const tap = await vic.eval(`(async () => {
      const at = (e) => { e.scrollIntoView({ block: "center" }); const r = e.getClientRects()[0]; const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return !!hit && e.contains(hit); };
      const google = at(document.getElementById("btn-google"));
      const links = [...document.querySelectorAll(".fineprint a, .source-login a.source-link")].map(at);
      return { google, links: links.every(Boolean), n: links.length };
    })()`);
    check(tap.google && tap.links && tap.n === 13, `${w}×${h}: the sign-in button and every footer link tappable`, tap);
  }
  await vic.normalView();
  check(vic.errors.length === 0 && ann.errors.length === 0, "no page errors", [vic.errors, ann.errors]);

  await server("admin_reset");
});
