// The app's look (admin batch 2, part 8 — owner, 2026-12-11; Hoodride.Brand,
// Hoodride.BrandFiles): the admin renames it, gives it a color (a dark one
// refused — unreadable on the dark app), and a logo picked from their
// computer (drawn at each size in this browser, admin.js); a visitor's page
// then shows the name, the color, the logo and the tab icon; the home
// screen's manifest names it. Back to the app's own after.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";
// (a page landed: loaded, or put in place after a save — admin.js
// counts those on <html data-swaps>: owner, 2026-12-15)
const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;

const text = (p) => p.eval(`document.body.innerText`);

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

await journey("adminlook: name, color (a dark one refused), logo — a visitor's page shows them", async (browser) => {
  await server("admin_reset");

  step("Ann renames the app");
  const ann = await browser.person("BT-LookAnn");
  await becomeAdmin(ann, "BT-LookAnn");
  await ann.goto(`${BASE}/admin`);
  await submitAndWait(ann, `(document.querySelector('form[action="/admin/look/name"] input[name="name"]').value = "Southside Rides", document.querySelector('form[action="/admin/look/name"]').requestSubmit())`, "name saved");
  check((await text(ann)).includes("Saved"), "saved");

  // (round 41) a name of one long word (27 letters — up to 30 allowed): on
  // a 360 px phone it ran off the sign-in screen (sideways scrolling) and,
  // in the top bar, under the buttons. Wrapped, never wider than the screen
  step("a one-word name 27 letters long: wrapped on a 360 px phone — sign-in screen, top bar, the account screen's title");
  await submitAndWait(ann, `(document.querySelector('form[action="/admin/look/name"] input[name="name"]').value = "Mitfahrgelegenheitszentrale", document.querySelector('form[action="/admin/look/name"]').requestSubmit())`, "long name saved");
  const longVis = await browser.visitor("BT-LookLong");
  await longVis.phone(360, 740);
  await longVis.goto(`${BASE}/`);
  await longVis.waitFor(`!!document.querySelector(".brand h1") && document.querySelector(".brand h1").textContent.includes("Mitfahr")`, "the sign-in screen, the long name");
  const signin = await longVis.eval(`(() => { const r = document.querySelector(".brand h1").getBoundingClientRect(); return { left: Math.round(r.left), right: Math.round(r.right), width: innerWidth, page: document.documentElement.scrollWidth }; })()`);
  check(signin.left >= 0 && signin.right <= 360 && signin.width === 360 && signin.page <= 360, "sign-in screen: the name inside the screen, nothing sideways", signin);
  await ann.goto(`${BASE}/`);
  await ann.phone(360, 740);
  await ann.waitFor(`!!state.realUser && document.querySelector(".topbar-title").textContent.includes("Mitfahr")`, "Ann's app, the long name");
  const bar = await ann.eval(`(() => { const e = document.querySelector(".topbar-title"), t = e.getBoundingClientRect(), r = document.querySelector(".topbar-right").getBoundingClientRect(), s = getComputedStyle(e); return { titleRight: Math.round(t.right), buttonsLeft: Math.round(r.left), width: innerWidth, page: document.documentElement.scrollWidth, cut: e.scrollWidth > e.clientWidth, overflow: s.overflow, ellipsis: s.textOverflow }; })()`);
  // (round 42: its words, not only its box — cut short with "…", never
  // spilling under the buttons)
  check(bar.titleRight <= bar.buttonsLeft && bar.width === 360 && bar.page <= 360 && bar.cut && bar.overflow === "hidden" && bar.ellipsis === "ellipsis", "top bar: the name cut short with …, clear of the buttons", bar);
  // (the "can't use" screen's title, 28 px: the name in it wraps too)
  const gate = await ann.eval(`getComputedStyle(document.getElementById("gate-title")).overflowWrap`);
  check(gate === "anywhere", "the account screen's title wraps a long word", gate);
  await ann.normalView();
  await ann.goto(`${BASE}/admin`);
  await submitAndWait(ann, `(document.querySelector('form[action="/admin/look/name"] input[name="name"]').value = "Southside Rides", document.querySelector('form[action="/admin/look/name"]').requestSubmit())`, "name back");

  step("a color too dark for the dark app: refused, told; a readable one: saved");
  await submitAndWait(ann, `(document.querySelector('form[action="/admin/look/accent"] input[name="accent"]').value = "#0d1b4c", document.querySelector('form[action="/admin/look/accent"]').requestSubmit())`, "dark refused");
  check((await text(ann)).includes("Too dark to read on the app"), "told why", await text(ann));
  await submitAndWait(ann, `(document.querySelector('form[action="/admin/look/accent"] input[name="accent"]').value = "#66bb6a", document.querySelector('form[action="/admin/look/accent"]').requestSubmit())`, "color saved");

  // (round 41; owner's plan, 2026-12-11: the color "in app + admin") the
  // panel's own buttons, links and tabs in her color — it stayed yellow.
  // Dark: as the app (the color is checked readable on dark). Light: the
  // buttons in it (their words black or white, whichever reads), the text
  // links the panel's own dark gold — no color reads on both
  step("the panel itself in her color: dark — buttons, links, tabs; light — the buttons");
  const look = () => ann.eval(`(() => {
    const c = (sel, prop) => { const e = document.querySelector(sel); return e ? getComputedStyle(e)[prop] : null; };
    return { button: c(".admin-button", "backgroundColor"), words: c(".admin-button", "color"), link: c("main a:not(.admin-button)", "color"), tab: c('.admin-nav a[aria-current="page"]', "color") };
  })()`);
  await ann.colorScheme("dark");
  await ann.goto(`${BASE}/admin`);
  const dark = await look();
  check(dark.button === "rgb(102, 187, 106)" && dark.words === "rgb(17, 17, 17)" && dark.link === "rgb(102, 187, 106)" && dark.tab === "rgb(102, 187, 106)", "dark: buttons, links, the current place — green", dark);
  await ann.colorScheme("light");
  await ann.goto(`${BASE}/admin`);
  const light = await look();
  check(light.button === "rgb(102, 187, 106)" && light.words === "rgb(17, 17, 17)" && light.link === "rgb(138, 97, 0)", "light: the buttons green, the links the readable gold", light);
  await ann.colorScheme("");

  // (round 14) the server busy, or not reached: said as that — never "try
  // another picture", which the server never said
  step("a logo while the server is busy, then unreachable: said as that, not the picture's fault");
  await ann.eval(`(async () => {
    window.__f = fetch; fetch = async () => new Response('{"error":"busy"}', { status: 503 });
    const c = document.createElement("canvas"); c.width = 300; c.height = 300;
    c.getContext("2d").fillRect(0, 0, 300, 300);
    const b = await new Promise((ok) => c.toBlob(ok, "image/png"));
    const dt = new DataTransfer(); dt.items.add(new File([b], "logo.png", { type: "image/png" }));
    const input = document.getElementById("logo-file"); input.files = dt.files; input.dispatchEvent(new Event("change"));
    return true;
  })()`);
  await ann.waitFor(`!document.getElementById("logo-error").hidden`, "refused");
  check((await ann.eval(`document.getElementById("logo-error").textContent`)) === "Couldn't save that — try again", "busy: try again");
  await ann.eval(`(async () => {
    fetch = async () => { throw new TypeError("offline"); };
    const c = document.createElement("canvas"); c.width = 300; c.height = 300;
    c.getContext("2d").fillRect(0, 0, 300, 300);
    const b = await new Promise((ok) => c.toBlob(ok, "image/png"));
    const dt = new DataTransfer(); dt.items.add(new File([b], "logo.png", { type: "image/png" }));
    const input = document.getElementById("logo-file"); input.files = dt.files; input.dispatchEvent(new Event("change"));
    return true;
  })()`);
  await ann.waitFor(`document.getElementById("logo-error").textContent.startsWith("Couldn't reach")`, "unreachable: said so");
  await ann.eval(`(fetch = window.__f, true)`);

  // (round 40: the answers no journey reached) the server refusing the
  // picture itself (422): "try another" — the only time it's said; a file
  // that isn't a picture at all: the same, nothing sent; the preview
  // picture's own three answers, in its own note
  step("a picture refused (422), a file that isn't one, the preview's own answers: each said as what it was");
  const pick = (input, kind) =>
    ann.eval(`(async () => {
      let b;
      if (${JSON.stringify(kind)} === "junk") b = new Blob(["not a picture at all"], { type: "image/png" });
      else { const c = document.createElement("canvas"); c.width = 300; c.height = 300; c.getContext("2d").fillRect(0, 0, 300, 300); b = await new Promise((ok) => c.toBlob(ok, "image/png")); }
      const dt = new DataTransfer(); dt.items.add(new File([b], "p.png", { type: "image/png" }));
      const input = document.getElementById(${JSON.stringify(input)}); input.files = dt.files; input.dispatchEvent(new Event("change"));
      return true;
    })()`);
  const answers = (how) =>
    ann.eval(`(window.__sent = 0, fetch = async () => { window.__sent++; ${how} }, true)`);
  const said = async (note, text, what) => {
    await ann.waitFor(`!document.getElementById(${JSON.stringify(note)}).hidden && !document.getElementById("logo-file").disabled`, what);
    const got = await ann.eval(`document.getElementById(${JSON.stringify(note)}).textContent`);
    check(got.startsWith(text), what, got);
    await ann.eval(`(document.getElementById(${JSON.stringify(note)}).hidden = true, true)`);
  };
  await answers(`return new Response('{"error":"logo"}', { status: 422 });`);
  await pick("logo-file", "png");
  await said("logo-error", "Couldn't use that picture — try another.", "the logo refused (422): try another picture");
  // (over the whole upload's limit: the same one again never saves)
  await answers(`return new Response('{"error":"too_large"}', { status: 413 });`);
  await pick("logo-file", "png");
  await said("logo-error", "Couldn't use that picture — try another.", "the logo over the limit (413): try another picture");
  await answers("");
  await pick("logo-file", "junk");
  await said("logo-error", "Couldn't use that picture — try another.", "not a picture: try another");
  check((await ann.eval(`window.__sent`)) === 0, "…and nothing sent for it", await ann.eval(`window.__sent`));
  await pick("preview-file", "junk");
  await said("preview-error", "Couldn't use that picture — try another.", "the preview: not a picture");
  await answers(`return new Response('{"error":"preview"}', { status: 422 });`);
  await pick("preview-file", "png");
  await said("preview-error", "Couldn't use that picture — try another.", "the preview refused (422)");
  await answers(`return new Response('{"error":"busy"}', { status: 503 });`);
  await pick("preview-file", "png");
  await said("preview-error", "Couldn't save that — try again", "the preview while busy: try again");
  await answers(`throw new TypeError("offline");`);
  await pick("preview-file", "png");
  await said("preview-error", "Couldn't reach", "the preview unreachable: said so");
  check(await ann.eval(`document.getElementById("logo-error").hidden`), "the logo's note untouched by the preview's");
  await ann.eval(`(fetch = window.__f, true)`);

  // (round 23) a picture still being sent: no second pick meanwhile (two
  // sent, either could be kept — and "Saved." said for the first)
  step("a logo still being sent: the picker off until it's answered");
  await ann.eval(`(async () => {
    window.__f = fetch;
    window.__sent = 0;
    fetch = (u, o) => { window.__sent++; return new Promise((ok) => (window.__answer = () => ok(new Response('{"error":"busy"}', { status: 503 })))); };
    const c = document.createElement("canvas"); c.width = 300; c.height = 300;
    c.getContext("2d").fillRect(0, 0, 300, 300);
    const b = await new Promise((ok) => c.toBlob(ok, "image/png"));
    const dt = new DataTransfer(); dt.items.add(new File([b], "logo.png", { type: "image/png" }));
    const input = document.getElementById("logo-file"); input.files = dt.files; input.dispatchEvent(new Event("change"));
    return true;
  })()`);
  await ann.waitFor(`window.__sent === 1`, "the first sent");
  check(await ann.eval(`document.getElementById("logo-file").disabled && document.getElementById("preview-file").disabled`), "both pickers off while it's sent");
  // (round 34) the pictures' "Back to the default" off too — a reset racing
  // the upload, the upload landing after it
  check(await ann.eval(`(() => { const b = [...document.querySelectorAll('form[action="/admin/look/reset"]')].filter((f) => ["logo", "preview"].includes(f.querySelector('input[name="what"]').value)).map((f) => f.querySelector("button")); return b.length === 2 && b.every((x) => x.disabled); })()`), "both pictures' resets off while it's sent");
  await ann.eval(`(window.__answer(), true)`);
  await ann.waitFor(`!document.getElementById("logo-error").hidden`, "answered: said");
  check(await ann.eval(`!document.getElementById("logo-file").disabled && !document.getElementById("preview-file").disabled`), "the pickers back once answered");
  check(await ann.eval(`[...document.querySelectorAll('form[action="/admin/look/reset"]')].filter((f) => ["logo", "preview"].includes(f.querySelector('input[name="what"]').value)).map((f) => f.querySelector("button")).every((x) => !x.disabled)`), "the resets back once answered");
  await ann.eval(`(fetch = window.__f, true)`);

  // (round 24) a save, then Back: the page restored from the browser's
  // back/forward cache as it was left — the pickers off; back on
  step("Back to the page after a save (the back/forward cache): the pickers on");
  // (…and the pictures' resets, off with them since round 34 — round 35)
  await ann.eval(`(document.getElementById("logo-file").disabled = true, document.getElementById("preview-file").disabled = true, [...document.querySelectorAll('form[action="/admin/look/reset"]')].filter((f) => ["logo", "preview"].includes(f.querySelector('input[name="what"]').value)).map((f) => f.querySelector("button")).forEach((b) => (b.disabled = true)), window.dispatchEvent(new PageTransitionEvent("pageshow", { persisted: true })), true)`);
  check(await ann.eval(`!document.getElementById("logo-file").disabled && !document.getElementById("preview-file").disabled && [...document.querySelectorAll('form[action="/admin/look/reset"]')].filter((f) => ["logo", "preview"].includes(f.querySelector('input[name="what"]').value)).map((f) => f.querySelector("button")).every((b) => !b.disabled)`), "both pickers and both resets on again");

  // (round 25) an upload that stalls (signal lost, never answered): given
  // up after the page's limit — said, the pickers on again (they stayed off)
  step("an upload that never answers: given up, said, the pickers on again");
  check(Number(await ann.eval(`document.getElementById("logo-box").getAttribute("data-upload-ms")`)) > 0, "the limit on the page");
  await ann.eval(`(async () => {
    window.__f = fetch;
    window.__uploadMs = document.getElementById("logo-box").getAttribute("data-upload-ms");
    document.getElementById("logo-box").setAttribute("data-upload-ms", "500");
    fetch = (u, o) => new Promise((ok, no) => o.signal && o.signal.addEventListener("abort", () => no(new DOMException("aborted", "AbortError"))));
    const c = document.createElement("canvas"); c.width = 300; c.height = 300;
    c.getContext("2d").fillRect(0, 0, 300, 300);
    const b = await new Promise((ok) => c.toBlob(ok, "image/png"));
    const dt = new DataTransfer(); dt.items.add(new File([b], "logo.png", { type: "image/png" }));
    const input = document.getElementById("logo-file"); input.files = dt.files; input.dispatchEvent(new Event("change"));
    return true;
  })()`);
  await ann.waitFor(`!document.getElementById("logo-error").hidden && document.getElementById("logo-error").textContent.startsWith("Couldn't reach")`, "given up: said", 10000);
  check(await ann.eval(`!document.getElementById("logo-file").disabled && !document.getElementById("preview-file").disabled && [...document.querySelectorAll('form[action="/admin/look/reset"]')].filter((f) => ["logo", "preview"].includes(f.querySelector('input[name="what"]').value)).map((f) => f.querySelector("button")).every((b) => !b.disabled)`), "the pickers and the resets on again");
  // (the page's limit put back: the next step's real upload under it — round 26)
  await ann.eval(`(fetch = window.__f, document.getElementById("logo-box").setAttribute("data-upload-ms", window.__uploadMs), true)`);

  // (round 41) a real photo's sizes are hundreds of KB — every picture above
  // is one color, a few hundred bytes: the server's 64 KB for the app's
  // JSON refused a real one (413) before it reached the upload
  step("a photo as the logo and as the preview picture (hundreds of KB): sent, kept");
  const noisy = (input, w, h) =>
    ann.eval(`(async () => {
      const c = document.createElement("canvas"); c.width = ${w}; c.height = ${h};
      const x = c.getContext("2d"); const d = x.createImageData(${w}, ${h});
      for (let k = 0; k < d.data.length; k++) d.data[k] = (k % 4 === 3) ? 255 : Math.floor(Math.random() * 256);
      x.putImageData(d, 0, 0);
      const b = await new Promise((ok) => c.toBlob(ok, "image/png"));
      const dt = new DataTransfer(); dt.items.add(new File([b], "photo.png", { type: "image/png" }));
      const input = document.getElementById(${JSON.stringify(input)}); input.files = dt.files; input.dispatchEvent(new Event("change"));
      return b.size;
    })()`);
  const photoAt = await ann.eval(LANDED);
  // (round 51: as the page goes after the save, what it marked itself —
  // kept in the tab's sessionStorage, read on the next page)
  // (owner, 2026-12-15) …the page then put in place, not loaded again
  await ann.eval(`(window.__lookStay = 1, true)`);
  const photoBytes = await noisy("logo-file", 800, 800);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(photoAt)} && document.body.innerText.includes("Saved")`, "the photo logo saved", 20000);
  check((await ann.eval(`window.__lookStay`)) === 1, "after the save: the page in place, not loaded again");
  // (round 51) on its way to that page, the trip stopped (the browser's
  // Stop): the pickers stayed off, the controls dead. The Navigation API's
  // navigateerror (MDN): on again. (Its event stood in for)
  const stoppedLook = await ann.eval(`(() => {
    const box = document.getElementById("logo-box"), logo = document.getElementById("logo-file");
    logo.disabled = true; box.dataset.leaving = "1";
    navigation.dispatchEvent(new ErrorEvent("navigateerror", { message: "aborted" }));
    const after = logo.disabled;
    // (not leaving — a failure's own message decides: nothing done)
    logo.disabled = true;
    navigation.dispatchEvent(new ErrorEvent("navigateerror", { message: "aborted" }));
    const notLeaving = logo.disabled;
    logo.disabled = false;
    return { after, notLeaving, mark: box.dataset.leaving || "" };
  })()`);
  check(stoppedLook.after === false && stoppedLook.notLeaving === true && stoppedLook.mark === "", "the trip after a save stopped: the pickers on again; otherwise left alone", stoppedLook);
  const bigIcon = await ann.eval(`(async () => {
    const m = await (await fetch("/manifest.json")).json();
    const src = (m.icons.find((i) => i.sizes === "512x512") || {}).src;
    return { src, bytes: src ? (await (await fetch(src)).blob()).size : 0 };
  })()`);
  check(bigIcon.src && bigIcon.src.includes("/brand/icon-512.png?v=") && bigIcon.bytes > 64000, "kept: its 512 px size alone over 64 KB", { photoBytes, bigIcon });
  const previewAt = await ann.eval(LANDED);
  // (next batch, owner OK 2026-12-20: WhatsApp reportedly shows no picture
  // past ~300 KB) the JPEG's quality stepped down here until it fits — a
  // photo of pure noise never does: the least quality, its size said
  await ann.eval(`(() => {
    sessionStorage.setItem("__q", "[]");
    const real = HTMLCanvasElement.prototype.toBlob;
    HTMLCanvasElement.prototype.toBlob = function (cb, type, q) {
      return real.call(this, (b) => { if (type === "image/jpeg") sessionStorage.setItem("__q", JSON.stringify([...JSON.parse(sessionStorage.getItem("__q")), { q, size: b.size }])); cb(b); }, type, q);
    };
    return true;
  })()`);
  await noisy("preview-file", 1200, 630);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(previewAt)} && document.body.innerText.includes("Saved")`, "the photo preview saved", 20000);
  const bigPreview = await ann.eval(`(async () => {
    const src = document.getElementById("preview-current").getAttribute("src");
    const box = document.getElementById("preview-box");
    return { src, bytes: (await (await fetch(src)).blob()).size, made: JSON.parse(sessionStorage.getItem("__q")), target: Number(box.dataset.target), least: Number(box.dataset.minQuality), first: Number(box.dataset.quality), size: (document.getElementById("preview-size") || {}).textContent, big: (document.getElementById("preview-big") || {}).textContent };
  })()`);
  check(bigPreview.src.startsWith("/brand/preview.jpg?v=") && bigPreview.bytes > 64000, "kept: the preview picture over 64 KB", bigPreview);
  const qs = bigPreview.made.map((m) => m.q);
  check(qs.length > 1 && qs[0] === bigPreview.first && qs.every((q, i) => i === 0 || q < qs[i - 1]) && qs.at(-1) >= bigPreview.least, "too big: the quality stepped down, never below the least", qs);
  check(bigPreview.made.at(-1).size === bigPreview.bytes, "the one kept: the last made", { made: bigPreview.made, bytes: bigPreview.bytes });
  // (round N3) it stops as soon as one fits — every one before was too big;
  // none fits: the last at the least quality
  check(bigPreview.made.slice(0, -1).every((m) => m.size > bigPreview.target), "stepped down only while too big", bigPreview.made);
  check(bigPreview.bytes <= bigPreview.target || qs.at(-1) === bigPreview.least, "never fits: ended at the least quality", qs);
  check(bigPreview.size === `${Math.ceil(bigPreview.bytes / 1024)} KB`, "the card: its size", bigPreview.size);
  check(bigPreview.bytes <= bigPreview.target ? !bigPreview.big : bigPreview.big === "Over 300 KB: WhatsApp may show no picture.", "past 300 KB: said; within: nothing", bigPreview);

  // (round 40: a wide one, see-through around it — the 180 px size is the
  // iPhone's home-screen icon, and iOS shows see-through as black)
  step("a logo from her computer (wide, see-through around it): drawn at each size here, sent, kept");
  const before = await ann.eval(LANDED);
  await ann.eval(`(async () => {
    const c = document.createElement("canvas"); c.width = 300; c.height = 150;
    const x = c.getContext("2d"); x.fillStyle = "#66bb6a"; x.fillRect(0, 0, 300, 150); x.fillStyle = "#fff"; x.fillRect(100, 25, 100, 100);
    const b = await new Promise((ok) => c.toBlob(ok, "image/png"));
    const dt = new DataTransfer(); dt.items.add(new File([b], "logo.png", { type: "image/png" }));
    const input = document.getElementById("logo-file"); input.files = dt.files; input.dispatchEvent(new Event("change"));
    return true;
  })()`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(before)} && document.body.innerText.includes("Saved")`, "logo saved", 15000);
  // the home-screen icon (180 px, the page's apple-touch-icon): no see-through
  // — on white; the tab's icon (32 px) keeps its see-through bars
  const corners = await ann.eval(`(async () => {
    const at = async (src) => {
      const i = await createImageBitmap(await (await fetch(src)).blob());
      const c = document.createElement("canvas"); c.width = i.width; c.height = i.height;
      const x = c.getContext("2d"); x.drawImage(i, 0, 0);
      return { w: i.width, corner: [...x.getImageData(1, 1, 1, 1).data], middle: [...x.getImageData(i.width >> 1, i.height >> 1, 1, 1).data] };
    };
    const home = await (await fetch("/")).text();
    const touch = (home.match(/rel="apple-touch-icon" href="([^"]+)"/) || [])[1];
    return { touch, big: touch ? await at(touch) : null, tab: await at(touch.replace("icon-180", "icon-32")) };
  })()`);
  check(corners.touch && corners.touch.startsWith("/brand/icon-180.png?v=") && corners.big.w === 180, "the home-screen icon: the admin's, 180 px", corners);
  check(corners.big.corner.join() === "255,255,255,255", "its see-through bars on white — never black on an iPhone", corners);
  check(corners.big.middle[3] === 255 && corners.big.middle[0] === 255, "the logo itself, in the middle", corners);
  check(corners.tab.w === 32 && corners.tab.corner[3] === 0, "the tab's icon keeps its see-through bars", corners);

  // (round 38) the link preview picture, as she'd pick one: a photo not
  // 1200 × 630 — cut to it here (centered, filled — not squashed), made a
  // JPEG by this browser, and the server's own size check passes it (only
  // hand-made JPEGs were checked before)
  step("a link preview picture from her computer (3000 × 1000): cut to 1200 × 630 here, sent, kept");
  const beforePreview = await ann.eval(LANDED);
  await ann.eval(`(async () => {
    const c = document.createElement("canvas"); c.width = 3000; c.height = 1000;
    const x = c.getContext("2d"); x.fillStyle = "#fff"; x.fillRect(0, 0, 3000, 1000); x.fillStyle = "#0a0"; x.fillRect(1400, 400, 200, 200);
    const b = await new Promise((ok) => c.toBlob(ok, "image/png"));
    const dt = new DataTransfer(); dt.items.add(new File([b], "photo.png", { type: "image/png" }));
    const input = document.getElementById("preview-file"); input.files = dt.files; input.dispatchEvent(new Event("change"));
    return true;
  })()`);
  await ann.waitFor(`${LANDED} !== ${JSON.stringify(beforePreview)} && document.body.innerText.includes("Saved")`, "preview picture saved", 15000);
  await ann.waitFor(`(() => { const i = document.getElementById("preview-current"); return !!i && i.complete && i.naturalWidth > 0; })()`, "the preview picture shown");
  const kept = await ann.eval(`(async () => {
    const i = document.getElementById("preview-current");
    const c = document.createElement("canvas"); c.width = i.naturalWidth; c.height = i.naturalHeight;
    const x = c.getContext("2d"); x.drawImage(i, 0, 0);
    const px = (a, b) => [...x.getImageData(a, b, 1, 1).data].slice(0, 3);
    // (the green square's width and height across the middle: a square
    // still — about 126 × 126 — if cut, about 80 × 126 if squashed)
    const green = (a, b) => { const [r, g, bl] = px(a, b); return g > 120 && r < 80 && bl < 80; };
    let sw = 0, sh = 0;
    for (let a = 0; a < c.width; a++) if (green(a, 315)) sw++;
    for (let b = 0; b < c.height; b++) if (green(600, b)) sh++;
    const type = (await fetch(i.getAttribute("src"))).headers.get("content-type");
    return { src: i.getAttribute("src"), w: i.naturalWidth, h: i.naturalHeight, type, middle: px(600, 315), corner: px(5, 5), sw, sh, share: document.getElementById("share-image").getAttribute("src") };
  })()`);
  check(kept.src.startsWith("/brand/preview.jpg?v=") && kept.type === "image/jpeg", "kept: a JPEG, the admin's address", kept);
  check(kept.w === 1200 && kept.h === 630, "exactly 1200 × 630", kept);
  const near = (p, q) => p.every((v, k) => Math.abs(v - q[k]) < 40);
  check(near(kept.middle, [0, 170, 0]) && near(kept.corner, [255, 255, 255]), "cut from the middle: the square still in the middle", kept);
  check(Math.abs(kept.sw - kept.sh) <= 4 && Math.abs(kept.sh - 126) <= 4, "filled, not squashed: the square still square (about 126 × 126)", kept);
  check(kept.share === kept.src, "the shared-link card shows it", kept);

  // (owner, 2026-12-12; Shopify / WordPress Site Icon) the logo in use shown
  // beside its picker — the one just saved, loaded; and "Roughly how a
  // shared link looks": as she types the name or the line, before saving
  step("the Look card: the saved logo beside its picker; the shared-link card follows her typing");
  await ann.waitFor(`(() => { const i = document.getElementById("logo-current"); return !!i && i.complete; })()`, "the logo shown");
  const shown = await ann.eval(`(() => { const i = document.getElementById("logo-current"), s = document.getElementById("share-image"); return { src: i.getAttribute("src"), w: i.naturalWidth, share: s.getAttribute("src") }; })()`);
  check(shown.src.startsWith("/brand/icon-192.png?v=") && shown.w === 192, "the logo shown: the one just saved", shown);
  check(await ann.eval(`document.getElementById("share-title").textContent === "Southside Rides"`), "the card: the saved name");
  await ann.eval(`(() => {
    const type = (sel, v) => { const el = document.querySelector(sel); el.value = v; el.dispatchEvent(new Event("input", { bubbles: true })); };
    type('form[action="/admin/look/name"] input[name="name"]', "  Northside   Cabs ");
    type('form[action="/admin/look/preview-line"] input[name="line"]', "Rides  at  night");
    return true;
  })()`);
  let card = await ann.eval(`[document.getElementById("share-title").textContent, document.getElementById("share-line").textContent]`);
  check(card[0] === "Northside Cabs" && card[1] === "Rides at night", "typed: shown at once, spaces as the server keeps them", card);
  // (round 65) typed into its <bdi> — the name keeps its own direction
  // ("Go!" read "!Go" on a right-to-left panel once the first key replaced it)
  check(await ann.eval(`(b => !!b && b.textContent === "Northside Cabs")(document.querySelector("#share-title > bdi"))`), "typed: still in its <bdi>");
  await ann.eval(`(() => { const el = document.querySelector('form[action="/admin/look/preview-line"] input[name="line"]'); el.value = "   "; el.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  card = await ann.eval(`document.getElementById("share-line").textContent`);
  check(card === "Rides from your neighborhood", "the line emptied: the app's own line, as a save would keep", card);
  // (round 39) the name emptied: the server refuses a blank name and keeps
  // the saved one — so the card shows the saved one, never no title
  await ann.eval(`(() => { const el = document.querySelector('form[action="/admin/look/name"] input[name="name"]'); el.value = "   "; el.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  card = await ann.eval(`document.getElementById("share-title").textContent`);
  check(card === "Southside Rides", "the name emptied: the saved name, as a save would keep", card);
  // (round 37) spaces as the server's: U+0085 is one (saved "a b"); U+FEFF
  // isn't (the server refuses it — never shown as a space)
  await ann.eval(`(() => { const el = document.querySelector('form[action="/admin/look/preview-line"] input[name="line"]'); el.value = "a\u0085b\uFEFFc"; el.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  card = await ann.eval(`document.getElementById("share-line").textContent`);
  check(card === "a b\uFEFFc", "spaces as the server counts them", JSON.stringify(card));
  // (round 38) U+180E: a space to the server's squeezing (and so dropped at
  // an edge, the server squeezing before it trims) — the same here
  await ann.eval(`(() => { const el = document.querySelector('form[action="/admin/look/preview-line"] input[name="line"]'); el.value = "\u180Ea\u180Eb\u180E"; el.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  card = await ann.eval(`document.getElementById("share-line").textContent`);
  check(card === "a b", "U+180E: a space, dropped at the edges", JSON.stringify(card));
  // (round 37) back to the page with unsaved typing put back (the back /
  // forward cache, a browser restoring the boxes): the card follows the
  // boxes as they are, not only as typed
  await ann.eval(`(() => { document.querySelector('form[action="/admin/look/name"] input[name="name"]').value = "Westside Rides"; window.dispatchEvent(new PageTransitionEvent("pageshow", { persisted: true })); return true; })()`);
  card = await ann.eval(`document.getElementById("share-title").textContent`);
  check(card === "Westside Rides", "back to the page: the card as the boxes are", card);

  step("a visitor: the name, the color, the logo, the tab icon — the home screen's name");
  const vic = await browser.visitor("BT-LookVic");
  await vic.goto(`${BASE}/`);
  await vic.waitFor(`!!document.querySelector(".brand-car")`, "the sign-in screen");
  const seen = await vic.eval(`(async () => {
    const logo = document.querySelector(".brand-car");
    await logo.decode().catch(() => {});
    const icon = document.querySelector('link[rel="icon"]').getAttribute("href");
    const iconOk = (await fetch(icon)).ok;
    const manifest = await (await fetch("/manifest.json")).json();
    return {
      title: document.title,
      h1: document.querySelector("#screen-login h1").textContent,
      accent: getComputedStyle(document.documentElement).getPropertyValue("--accent").trim(),
      logo: logo.getAttribute("src").replace(/\\?v=.*/, ""), logoW: logo.naturalWidth,
      icon: icon.replace(/\\?v=.*/, ""), iconOk, home: manifest.name,
    };
  })()`);
  check(
    JSON.stringify(seen) ===
      JSON.stringify({ title: "Southside Rides", h1: "Southside Rides", accent: "#66bb6a", logo: "/brand/icon-192.png", logoW: 192, icon: "/brand/icon-32.png", iconOk: true, home: "Southside Rides" }),
    "all of it",
    seen
  );
  step("Legal pages: Ann fills in who runs it — the Privacy Policy says so, in Spanish too");
  await ann.goto(`${BASE}/admin`);
  // (owner, 2026-12-31) the note on top: seen, and its button goes to the
  // card; once saved it's gone, the page never reloaded
  const unset = await ann.eval(`(() => { const n = document.getElementById("legal-unset"), r = n && n.getBoundingClientRect(); return !!r && r.height > 0 && r.top >= 0 && r.bottom <= innerHeight && n.innerText.includes("don't have your details yet"); })()`);
  check(unset, "a note on top: Hood Ride's details still shown", unset);
  const gap = await ann.eval(`(() => { const n = document.getElementById("legal-unset"); return n.nextElementSibling.getBoundingClientRect().top - n.getBoundingClientRect().bottom; })()`);
  check(gap >= 8, "room between the note and the first card", gap);
  await ann.eval(`document.querySelector("#legal-unset a").click()`);
  await ann.waitFor(`(() => { const r = document.getElementById("legal-card").getBoundingClientRect(); return r.top >= -1 && r.top < innerHeight / 2; })()`, "its button brings the card into view");
  await submitAndWait(
    ann,
    `(() => { const f = document.querySelector('form[action="/admin/legal"]'); f.querySelector('input[name="operator"]').value = "Southside Co-op"; f.querySelector('input[name="email"]').value = "hi@southside.example"; f.querySelector('select[name="country"]').value = "CA"; f.requestSubmit(); })()`,
    "legal saved"
  );
  check((await text(ann)).includes("Saved"), "saved");
  check(await ann.eval(`!document.getElementById("legal-unset")`), "the note on top is gone");
  await vic.goto(`${BASE}/privacy`);
  const pp = await text(vic);
  check(pp.includes("Run by: Southside Co-op (Canada).") && pp.includes("hi@southside.example") && !pp.includes("United States, ") , "the operator, the email", pp.slice(0, 400));
  await vic.goto(`${BASE}/es/privacy`);
  check((await text(vic)).includes("Southside Co-op · Canadá ·"), "Spanish: the country's own name");

  // (round 40: no journey had pressed them) the operator's own Privacy
  // page: /privacy (the app's links) sends a visitor there — answered here,
  // never the network
  step("Legal: her own Privacy page — /privacy takes a visitor there; cleared, ours again");
  const own = await vic.answerRequests([{ urlPattern: "https://southside.example/*", status: 200, headers: { "content-type": "text/html" }, body: "<title>Southside privacy</title>Their own" }]);
  await ann.goto(`${BASE}/admin`);
  await submitAndWait(ann, `(() => { const f = document.querySelector('form[action="/admin/legal"]'); f.querySelector('input[name="privacy_url"]').value = "https://southside.example/privacy"; f.requestSubmit(); })()`, "own page saved");
  check((await text(ann)).includes("Saved"), "saved");
  await vic.goto(`${BASE}/privacy`);
  await vic.waitFor(`location.href === "https://southside.example/privacy"`, "on to her own page", 10000);
  check(own.seen("https://southside.example/privacy") === 1, "her page asked for", own.seen());
  await own.stop();
  await submitAndWait(ann, `(() => { const f = document.querySelector('form[action="/admin/legal"]'); f.querySelector('input[name="privacy_url"]').value = ""; f.requestSubmit(); })()`, "own page cleared");
  await vic.goto(`${BASE}/privacy`);
  check((await vic.eval(`location.pathname`)) === "/privacy" && (await text(vic)).includes("Run by: Southside Co-op"), "ours again");

  step("Back to the default: the logo, the preview picture, the color — a visitor sees the app's own");
  for (const what of ["logo", "preview", "accent"]) {
    await ann.goto(`${BASE}/admin`);
    await submitAndWait(ann, `document.querySelector('form[action="/admin/look/reset"] input[name="what"][value="${what}"]').form.requestSubmit()`, `${what}: back to the default`);
    check((await text(ann)).includes("Saved"), `${what}: saved`);
  }
  await vic.goto(`${BASE}/`);
  await vic.waitFor(`!!document.querySelector(".brand-car")`, "the sign-in screen");
  const plain = await vic.eval(`({
    logo: document.querySelector(".brand-car").getAttribute("src"),
    touch: document.querySelector('link[rel="apple-touch-icon"]').getAttribute("href"),
    og: document.querySelector('meta[property="og:image"]').getAttribute("content"),
    accent: getComputedStyle(document.documentElement).getPropertyValue("--accent").trim(),
    name: document.title,
  })`);
  check(!plain.logo.includes("/brand/") && !plain.touch.includes("/brand/") && !plain.og.includes("/brand/"), "the app's own pictures", plain);
  check(plain.accent === "#ffc107" && plain.name === "Southside Rides", "the app's own color; the name left as she set it", plain);

  // (round 35) "Saved." from the last save, then a picture that fails: the
  // old "Saved." no longer shown over the failure
  step("'Saved.' shown, then a picture that fails: 'Saved.' gone, the failure said");
  await ann.goto(`${BASE}/admin?saved=look`);
  // ("Saved." said in its corner now — owner, 2026-12-15)
  await ann.waitFor(`(document.querySelector(".admin-toast") || {}).textContent === "Saved" && !!document.getElementById("logo-file")`, "'Saved.' shown");
  await ann.eval(`(async () => {
    window.__f35 = fetch;
    fetch = async () => new Response('{"error":"busy"}', { status: 503 });
    const c = document.createElement("canvas"); c.width = 300; c.height = 300;
    c.getContext("2d").fillRect(0, 0, 300, 300);
    const b = await new Promise((ok) => c.toBlob(ok, "image/png"));
    const dt = new DataTransfer(); dt.items.add(new File([b], "logo.png", { type: "image/png" }));
    const input = document.getElementById("logo-file"); input.files = dt.files; input.dispatchEvent(new Event("change"));
    // (at once, on the pick — never left to its own fading: review round 3)
    window.__hushed = !document.querySelector(".admin-toast");
    return true;
  })()`);
  await ann.waitFor(`!document.getElementById("logo-error").hidden`, "the failure said");
  check((await ann.eval(`window.__hushed`)) === true, "the old 'Saved.' put away on the pick");
  check(await ann.eval(`!document.querySelector(".admin-toast") && !document.querySelector("main .admin-ok:not([hidden])")`), "the old 'Saved.' gone");
  await ann.eval(`(fetch = window.__f35, true)`);

  // (round 35) a browser that can't draw pictures (no createImageBitmap —
  // Safari before 15): no picker that does nothing
  step("A browser that can't draw pictures: the picture pickers not offered");
  await ann.goto(`${BASE}/admin`);
  await ann.waitFor(`!!document.getElementById("logo-box")`, "the Look card");
  // (the script loaded again as a file — the page's CSP rightly refuses
  // eval — with drawing taken away first)
  await ann.eval(`(async () => {
    window.createImageBitmap = undefined;
    const el = document.createElement("script");
    const was = document.querySelector('script[src*="admin.js"]').src;
    el.src = was + (was.includes("?") ? "&" : "?") + "again=1";
    await new Promise((ok, no) => { el.onload = ok; el.onerror = no; document.body.appendChild(el); });
    return true;
  })()`);
  check(await ann.eval(`document.getElementById("logo-box").hidden && document.getElementById("preview-box").hidden`), "both picture pickers hidden");
  // (put back by the next step's own fresh page load: drawing restored, the
  // script run once — round 36)

  // (round 15) her admin time over (signed out of the panel) with the Look
  // page open: a picture picked goes nowhere — the panel's own page says
  // so, never "Saved." (the sign-in page, followed, read as saved)
  step("signed out of the panel with the page open: a logo picked — the panel's page, never 'saved'");
  await ann.goto(`${BASE}/admin`);
  await ann.waitFor(`!!document.getElementById("logo-file")`, "the Look section");
  await ann.eval(`(async () => {
    const csrf = document.getElementById("logo-box").getAttribute("data-csrf");
    await fetch("/admin/sign-out", { method: "POST", headers: { "x-csrf-token": csrf }, credentials: "same-origin" });
    const c = document.createElement("canvas"); c.width = 300; c.height = 300;
    c.getContext("2d").fillRect(0, 0, 300, 300);
    const b = await new Promise((ok) => c.toBlob(ok, "image/png"));
    const dt = new DataTransfer(); dt.items.add(new File([b], "logo.png", { type: "image/png" }));
    const input = document.getElementById("logo-file"); input.files = dt.files; input.dispatchEvent(new Event("change"));
    return true;
  })()`);
  await ann.waitFor(`!document.getElementById("logo-file")`, "the panel's page instead", 15000);
  check(!(await ann.eval(`location.search.includes("saved")`)), "never 'saved'", await ann.eval(`location.href`));

  check(vic.errors.length === 0 && ann.errors.length === 0, "no page errors", [vic.errors, ann.errors]);

  await server("admin_reset");
});
