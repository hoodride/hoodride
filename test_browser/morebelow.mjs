// "More below" (owner, 2026-12-07): phones hide their scrollbars (iPhones
// won't show them), so a long form or list gave no sign there was more.
// The standard: a soft shadow along the scroll area's bottom edge while
// there's more to scroll to (Chrome's scrollability hints — a shadow, not a
// fade, on forms), gone at the end and when it all fits; the request form
// also keeps Send and Cancel pinned in reach. An open conversation has its
// ↓ instead. The demo, on a small phone. (styles.css .more-below; app.js
// watchMoreBelow)
import { journey, step, check, BASE } from "./cdp.mjs";

const shown = (id) => `!document.getElementById(${JSON.stringify(id)}).classList.contains("hidden")`;
// the shadow ON for an element: its class, and its layer really drawn
const shadow = (sel) =>
  `(() => { const el = document.querySelector(${JSON.stringify(sel)}); return el.classList.contains("more-below") && getComputedStyle(el, "::after").display !== "none"; })()`;
const toEnd = (sel) => `(() => { const el = document.querySelector(${JSON.stringify(sel)}); el.scrollTop = el.scrollHeight; return true; })()`;
const settle = (p) => p.eval(`new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done(true))))`);

await journey("morebelow: a soft shadow while there's more below — the form (Send pinned), lists, the drawer; not the open chat", async (browser) => {
  step("a small phone, the demo: the request form is longer than the screen — shadow on, Send in reach without scrolling");
  const vic = await browser.visitor("BT-MoreVic");
  vic.formByHand = true;
  await vic.phone(360, 560);
  await vic.goto(`${BASE}/?demo=1`);
  await vic.waitFor(`typeof DEMO !== "undefined" && DEMO && !!map && drivers.length > 1`, "the demo", 15000);
  await vic.eval(`(receiveMsg(drivers[0], "hi!"), openChat(drivers[0]), true)`);
  await vic.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  await settle(vic);
  check(await vic.eval(shadow("#req-body")), "the form's fields: shadow on (more below)");
  const send = await vic.eval(`(() => { const r = document.getElementById("req-send").getBoundingClientRect(); return { top: r.top, bottom: r.bottom, h: innerHeight }; })()`);
  check(send.top >= 0 && send.bottom <= send.h, "Send on screen without scrolling (pinned)", send);
  // (round CA review, 2026-12-07) the fields' box scrolls — and so clips
  // what's past its sides: a box's focus ring (drawn just outside it) was
  // cut at the left and right. Room for it on both sides
  const sides = await vic.eval(`(() => {
    const body = document.getElementById("req-body").getBoundingClientRect();
    const box = document.getElementById("req-dest-text").getBoundingClientRect();
    return { left: Math.round(box.left - body.left), right: Math.round(body.right - box.right) };
  })()`);
  check(sides.left >= 2 && sides.right >= 2, "the boxes' focus rings: room at both sides", sides);
  await vic.eval(toEnd("#req-body"));
  await settle(vic);
  check(!(await vic.eval(shadow("#req-body"))), "scrolled to the end: shadow gone");
  // (round CD review, 2026-12-08) left scrolled down, a new form opened
  // there too — Pickup and Destination out of sight, nothing above said
  // (the title's focus used to scroll it back: now outside the scrolling
  // part). A fresh form starts at its top
  await vic.click("req-cancel");
  await vic.waitFor(`!(${shown("req-sheet")})`, "closed");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form again");
  await settle(vic);
  const reopened = await vic.eval(`(() => { const r = document.getElementById("req-pickup-text").getBoundingClientRect(), b = document.getElementById("req-body").getBoundingClientRect(); return { top: document.getElementById("req-body").scrollTop, sheet: document.getElementById("req-sheet").scrollTop, pickupSeen: r.top >= b.top && r.bottom <= b.bottom }; })()`);
  check(reopened.top === 0 && reopened.sheet === 0 && reopened.pickupSeen, "opened again: at its top, Pickup in view", reopened);
  // (round CC review, 2026-12-08) a small phone sideways and a long error
  // in the pinned part (a German-length "still finding you"): the fields'
  // box was squeezed to nothing — the box the error names out of reach.
  // The fields keep room; and every field and Send can still be reached
  await vic.phone(568, 300);
  await vic.eval(`(reqError("Wir suchen noch nach deinem Standort — versuche es gleich noch einmal oder wähle den Abholort auf der Karte, damit die fahrende Person weiß, wohin."), true)`);
  await settle(vic);
  const squeezed = await vic.eval(`(() => {
    const body = document.getElementById("req-body"), sheet = document.getElementById("req-sheet");
    const dest = document.getElementById("req-dest-text");
    dest.scrollIntoView({ block: "nearest" });
    // (a tap at its middle lands on it: seen and not clipped away)
    const hit = (el) => { const r = el.getBoundingClientRect(); const top = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return !!top && (top === el || el.contains(top)); };
    const destSeen = hit(dest);
    const b = body.getBoundingClientRect();
    const send = document.getElementById("req-send");
    send.scrollIntoView({ block: "nearest" });
    return { body: Math.round(b.height), destSeen, sendSeen: hit(send) };
  })()`);
  check(squeezed.body >= 80 && squeezed.destSeen && squeezed.sendSeen, "sideways with a long error: the fields keep room — the box it names, and Send, both reachable", squeezed);
  await vic.eval(`(document.getElementById("req-error").classList.add("hidden"), true)`);
  await vic.phone(360, 560);
  // (it takes no room: the last field's hint still fully above the end)
  await vic.click("req-cancel");
  await vic.waitFor(`!(${shown("req-sheet")})`, "the form closed");

  step("Trips: many rides — shadow on; at the end — gone; a few that fit — none");
  await vic.eval(`(closeChat(), openTripsSheet(), true)`);
  await vic.waitFor(shown("trips-sheet"), "Trips");
  await vic.eval(`(() => { const list = document.getElementById("trips-list"); window.__tripsWas = list.innerHTML; for (let i = 0; i < 30; i++) { const d = document.createElement("div"); d.className = "trip-row"; d.textContent = "ride " + i; list.append(d); } return true; })()`);
  await settle(vic);
  check(await vic.eval(shadow("#trips-list")), "many rides: shadow on");
  await vic.eval(toEnd("#trips-list"));
  await settle(vic);
  check(!(await vic.eval(shadow("#trips-list"))), "at the end: gone");
  // (round CB review, 2026-12-08) a row shown or hidden by its class only
  // (no rows added, the box's size the same): the shadow kept up too
  await vic.eval(`(() => { const d = document.createElement("div"); d.className = "trip-row hidden"; d.id = "__late"; d.style.height = "120px"; d.textContent = "late"; document.getElementById("trips-list").append(d); return true; })()`);
  await settle(vic);
  await vic.eval(`(document.getElementById("__late").classList.remove("hidden"), true)`);
  await settle(vic);
  check(await vic.eval(shadow("#trips-list")), "a row shown below the end: shadow on");
  await vic.eval(`(document.getElementById("trips-list").innerHTML = '<div class="trip-row">one ride</div>', true)`);
  await settle(vic);
  check(!(await vic.eval(shadow("#trips-list"))), "one ride that fits: no shadow");
  await vic.eval(`(document.getElementById("trips-list").innerHTML = window.__tripsWas, closeTripsSheet && closeTripsSheet(), true)`);

  step("an open conversation: its ↓ instead — no shadow, however long");
  await vic.eval(`(openChat(drivers[0]), true)`);
  await vic.waitFor(shown("chat"), "the chat");
  await vic.eval(`(() => { for (let i = 0; i < 40; i++) receiveMsg(drivers[0], "line " + i); return true; })()`);
  await settle(vic);
  await vic.eval(`(() => { const el = document.getElementById("chat-messages"); el.scrollTop = 0; return true; })()`);
  await settle(vic);
  check(!(await vic.eval(shadow("#chat-messages"))), "the conversation: no shadow (its ↓ does that)");

  step("the drawer, the phone sideways: longer than the screen — shadow on; at the end — gone");
  await vic.eval(`(closeChat(), true)`);
  await vic.phone(640, 340);
  await vic.eval(`(openSettings(), true)`);
  await vic.waitFor(`document.getElementById("settings-sheet").classList.contains("open")`, "Settings");
  await settle(vic);
  check(await vic.eval(shadow("#settings-sheet")), "sideways: the drawer's shadow on");
  await vic.eval(toEnd("#settings-sheet"));
  await settle(vic);
  check(!(await vic.eval(shadow("#settings-sheet"))), "at the end: gone");
  // (round CA review, 2026-12-07) the drawer's own bottom room (its ::after:
  // 16 px + the home bar's) was taken by the shadow: dragged to the end a
  // few px at a time, as a thumb does, the shadow went on and off, the end
  // jumped, and the last row sat on the edge. The scroll size never changes
  // with the shadow; at the end, the room below the last row is there
  const drag = await vic.eval(`(async () => {
    const el = document.getElementById("settings-sheet");
    const frame = () => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
    el.scrollTop = 0;
    await frame();
    const heights = new Set();
    for (let i = 0; i < 400 && el.scrollTop + el.clientHeight < el.scrollHeight - 1; i++) {
      el.scrollTop += 4;
      await frame();
      heights.add(el.scrollHeight);
    }
    for (let i = 0; i < 6; i++) {
      el.scrollTop += 4;
      await frame();
      heights.add(el.scrollHeight);
    }
    const kids = [...el.children].filter((k) => k.getClientRects().length);
    const lastBottom = Math.max(...kids.map((k) => k.getBoundingClientRect().bottom));
    return { heights: [...heights], room: Math.round(el.getBoundingClientRect().bottom - lastBottom), on: el.classList.contains("more-below") };
  })()`);
  check(drag.heights.length === 1 && drag.room >= 16 && !drag.on, "dragged to the end: one scroll size, the room below the last row kept, the shadow gone", drag);
  // (round CA review, 2026-12-07) in a padded box (the car, payment and
  // phone forms: 20 px; the chats list: 12 px) the shadow stopped short of
  // the bottom edge (a sticky box keeps out of the padding) — a band of
  // unshaded rows under it. Every watched box: its shadow down to the edge
  const edges = await vic.eval(`(() => {
    const out = [];
    for (const el of document.querySelectorAll("#places-list, #place-sheet, #req-sheet, #req-body, #requests-list, #trips-list, #blocked-list, #lang-list, #pile-list, #chat-messages, #settings-sheet, #car-sheet, #pay-sheet, #phone-sheet, #phoneask-sheet, #peer-card .peer-info")) {
      const had = el.classList.contains("more-below");
      el.classList.add("more-below");
      const pad = parseFloat(getComputedStyle(el).paddingBottom) || 0;
      const b = parseFloat(getComputedStyle(el, "::after").bottom) || 0;
      if (!had) el.classList.remove("more-below");
      if (Math.abs(b + pad) > 0.5) out.push([el.id || el.className, pad, b]);
    }
    return out;
  })()`);
  check(edges.length === 0, "every shadow down to its box's bottom edge, through the padding", edges);
  await vic.close();
});
