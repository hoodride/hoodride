// A request's form, and its picking on the map, end with the chat they're
// for (app-state review, 2026-12-04): End chat while picking a place left
// the picking armed for a chat that was gone — the next map tap reopened
// "Ask … for a ride" for that person, and its Send did nothing. The demo:
// two pretend drivers' chats, so ending one goes to the list.
import { journey, step, check, BASE } from "./cdp.mjs";

const shown = (id) => `!document.getElementById(${JSON.stringify(id)}).classList.contains("hidden")`;

await journey("requestformends: End chat while picking a place ends the form and the picking", async (browser) => {
  step("demo rider: two drivers' chats; Request ride to the first, picking the pickup on the map");
  const vic = await browser.visitor("BT-FormVic");
  vic.formByHand = true;
  await vic.goto(`${BASE}/?demo=1`);
  await vic.waitFor(`typeof DEMO !== "undefined" && DEMO && !!map && drivers.length > 1`, "the demo", 15000);
  // (a message each way in both: End chat is offered once one has gone)
  await vic.eval(`(receiveMsg(drivers[1], "need a ride?"), receiveMsg(drivers[0], "hi!"), openChat(drivers[0]), true)`);
  await vic.waitFor(`state.chatPeer === drivers[0] && ${shown("chat")}`, "the first driver's chat");
  await vic.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  await vic.click("req-pickup-pin");
  await vic.waitFor(`state.pickArmed === "pickup"`, "picking");

  // (round B3 review, 2026-12-04: a tap on a car while picking threw the
  // form away — owner, 2026-12-05: cars and hands are hidden while picking,
  // nothing there to tap)
  step("picking: the cars and hands are hidden — nothing to tap by mistake");
  await vic.eval(`(document.getElementById("req-dest-text").value = "Riverside Mall", true)`);
  await vic.click("req-pickup-pin");
  await vic.waitFor(`state.pickArmed === "pickup"`, "picking again");
  check(await vic.eval(`[...document.querySelectorAll(".marker-bubble")].every((m) => getComputedStyle(m).display === "none")`), "cars and hands hidden");
  check((await vic.eval(`document.getElementById("req-dest-text").value`)) === "Riverside Mall", "what's typed kept");
  // (round J3 review, 2026-12-05) the chat hidden while picking is NOT on
  // screen: a message now is unread, with its banner — it was read unseen
  await vic.eval(`(chats.get(drivers[0]).unread = 0, true)`);
  await vic.eval(`(receiveMsg(drivers[0], "where are you exactly?"), true)`);
  await vic.eval(`new Promise((done) => setTimeout(() => done(true), 600))`);
  check((await vic.eval(`chats.get(drivers[0]).unread`)) >= 1, "a message while picking: unread", await vic.eval(`chats.get(drivers[0]).unread`));
  check((await vic.banner()).includes("where are you exactly?"), "…with its banner", await vic.banner());
  // (round O4 review; owner, 2026-12-05 — the modal sheet's standard: it
  // blocks what's behind it) while the form or the picker is up, a banner
  // only tells: no tap — its own chat's opened nothing, another's threw the
  // form away with what she'd typed
  check(await vic.eval(`!document.getElementById("banner").classList.contains("tappable")`), "its banner: not a tap while picking");
  await vic.eval(`(receiveMsg(drivers[1], "free now?"), true)`);
  check((await vic.banner()).includes("free now?"), "another driver's message: its banner shown", await vic.banner());
  check(await vic.eval(`!document.getElementById("banner").classList.contains("tappable")`), "…not a tap either while picking");
  await vic.eval(`(document.getElementById("banner").click(), true)`);
  check(await vic.eval(`state.pickArmed === "pickup" && state.chatPeer === drivers[0]`), "a tap on it anyway: still picking, still her driver's form");
  // (round P1 review, 2026-12-05) picking ends while that banner's time
  // runs: the situation line replaces it — and no longer opens his chat
  const tapOk = `(() => { const b = document.getElementById("banner"); return !b.classList.contains("tappable") || b.textContent.includes("free now?"); })()`;
  await vic.eval(`(placeReqPick(state.me.lat + 0.0005, state.me.lng), true)`);
  await vic.waitFor(shown("req-sheet"), "the form back");
  await vic.eval(`(closeRequestForm(), true)`);
  check(await vic.eval(tapOk), "the banner a tap only while it shows his message", await vic.eval(`JSON.stringify([document.getElementById("banner").textContent, document.getElementById("banner").classList.contains("tappable")])`));
  await vic.eval(`(document.getElementById("banner").click(), true)`);
  check(await vic.eval(`state.chatPeer === drivers[0]`) || (await vic.banner()).includes("free now?"), "a tap on the situation line: nobody's chat opened", await vic.eval(`state.chatPeer && state.chatPeer.name`));
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form again");
  await vic.click("req-pickup-pin");
  await vic.waitFor(`state.pickArmed === "pickup"`, "picking again");
  // (closing the form read what came: the next steps want one unread)
  await vic.eval(`(receiveMsg(drivers[0], "where are you exactly?"), true)`);
  // (round K3 review, 2026-12-05) …and once she's back from picking, it's
  // there in the chat — it was never drawn
  await vic.click("req-pick-back");
  await vic.waitFor(`state.pickArmed === null`, "back from picking");
  // (round L2 review, 2026-12-05) back on the form, the chat still under it:
  // what came while picking stays unread, and so does a message now; both
  // read once the form closes and the chat is seen
  await vic.waitFor(shown("req-sheet"), "the form again");
  await vic.eval(`new Promise((done) => setTimeout(() => done(true), 300))`);
  check((await vic.eval(`chats.get(drivers[0]).unread`)) >= 1, "back on the form: still unread", await vic.eval(`chats.get(drivers[0]).unread`));
  await vic.eval(`(receiveMsg(drivers[0], "i'm by the bakery"), true)`);
  await vic.eval(`new Promise((done) => setTimeout(() => done(true), 600))`);
  check((await vic.eval(`chats.get(drivers[0]).unread`)) >= 2, "a message under the form: unread", await vic.eval(`chats.get(drivers[0]).unread`));
  // (its banner sits under the form — the sheet covers it: owner,
  // 2026-12-05, kept so; the message waits unread, read once seen)
  await vic.eval(`(closeRequestForm(), true)`);
  await vic.waitFor(`chats.get(drivers[0]).unread === 0`, "the form closed, the chat seen: read");
  check(await vic.eval(`[...document.querySelectorAll("#chat-messages .msg")].some((b) => b.textContent.includes("where are you exactly?"))`), "the message drawn in her chat");
  // the form closed: a banner is a tap again
  await vic.eval(`(receiveMsg(drivers[1], "still there?"), true)`);
  check(await vic.eval(`bannerPeer === drivers[1] && document.getElementById("banner").classList.contains("tappable")`), "the form closed: another driver's banner a tap again");
  // (owner, 2026-12-05: never silently lose what she typed) Cancel keeps
  // the form — her trip, whoever she asks next — as an unsent draft
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  await vic.eval(`(document.getElementById("req-note").value = "two bags, kept", true)`);
  await vic.click("req-cancel");
  await vic.waitFor(`!${shown("req-sheet")}`, "cancelled");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form again");
  check((await vic.eval(`document.getElementById("req-note").value`)) === "two bags, kept", "Cancel kept what she typed", await vic.eval(`document.getElementById("req-note").value`));
  check((await vic.eval(`document.getElementById("req-dest-text").value`)) === "Riverside Mall", "…all of it", await vic.eval(`document.getElementById("req-dest-text").value`));
  await vic.eval(`(closeRequestForm(), true)`);
  await vic.eval(`(openChat(drivers[1]), true)`);
  await vic.waitFor(`state.chatPeer === drivers[1] && document.getElementById("btn-ride-action").textContent === "Request ride"`, "the second driver's Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the second driver's form");
  // (owner, 2026-12-05: ONE form — her latest trip, whoever she asks: a
  // driver who can't take it, the next one gets the same, not retyped)
  check((await vic.eval(`document.getElementById("req-note").value`)) === "two bags, kept", "another driver's form: her latest trip, the same", await vic.eval(`document.getElementById("req-note").value`));
  await vic.eval(`(document.getElementById("req-note").value = "for the second", true)`);
  await vic.click("req-cancel");
  await vic.eval(`(openChat(drivers[0]), true)`);
  await vic.waitFor(`state.chatPeer === drivers[0] && document.getElementById("btn-ride-action").textContent === "Request ride"`, "the first driver's Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the first driver's form");
  check((await vic.eval(`document.getElementById("req-note").value`)) === "for the second", "back to the first: the latest, as last typed", await vic.eval(`document.getElementById("req-note").value`));
  await vic.eval(`(closeRequestForm(), true)`);
  // (owner, 2026-12-05) ✋ up keeps it — she may type first, then raise it;
  // ✋ down (she no longer needs one) clears it: the next starts fresh
  await vic.eval(`(setHand(true), true)`);
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form, ✋ up");
  check((await vic.eval(`document.getElementById("req-note").value`)) === "for the second", "✋ up: what she typed kept", await vic.eval(`document.getElementById("req-note").value`));
  await vic.eval(`(closeRequestForm(), setHand(false), true)`);
  // (the demo closes the chat with ✋ down: opened again)
  await vic.eval(`(openChat(drivers[0]), true)`);
  await vic.waitFor(`state.chatPeer === drivers[0] && document.getElementById("btn-ride-action").textContent === "Request ride"`, "the first driver's Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form, ✋ down");
  check((await vic.eval(`document.getElementById("req-note").value + "|" + document.getElementById("req-dest-text").value`)) === "|", "✋ down: a fresh form", await vic.eval(`document.getElementById("req-note").value + "|" + document.getElementById("req-dest-text").value`));
  await vic.eval(`(document.getElementById("req-dest-text").value = "Riverside Mall", closeRequestForm(), true)`);
  // (round U2 review, 2026-12-05) the mode switch lowers ✋ too: her trip
  // goes, as with ✋ down
  await vic.eval(`(setHand(true), true)`);
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form, ✋ up again");
  await vic.eval(`(document.getElementById("req-note").value = "before the switch", closeRequestForm(), true)`);
  check(await vic.eval(`!!reqDraft && reqDraft.values["req-note"] === "before the switch"`), "(her trip kept, ✋ up)");
  await vic.click("btn-mode");
  await vic.waitFor(`state.mode === "driver"`, "switched to driving");
  check(await vic.eval(`reqDraft === null && !state.handRaised`), "the switch lowered ✋: her trip gone", await vic.eval(`JSON.stringify(reqDraft)`));
  await vic.click("btn-mode");
  await vic.waitFor(`state.mode === "rider"`, "a rider again");
  // (the switch closed the chat: opened again for what follows)
  await vic.eval(`(openChat(drivers[0]), true)`);
  await vic.waitFor(`state.chatPeer === drivers[0] && document.getElementById("btn-ride-action").textContent === "Request ride"`, "the first driver's Request ride");
  // (owner, 2026-12-06, "option 2") the switch ALWAYS clears her trip —
  // ✋ never raised too: a rider again starts fresh
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form, ✋ never raised");
  await vic.eval(`(document.getElementById("req-note").value = "typed, no hand", closeRequestForm(), true)`);
  check(await vic.eval(`!!reqDraft && reqDraft.values["req-note"] === "typed, no hand" && !state.handRaised`), "(her trip kept, ✋ down)");
  await vic.click("btn-mode");
  await vic.waitFor(`state.mode === "driver"`, "switched to driving, ✋ down");
  check(await vic.eval(`reqDraft === null`), "the switch, ✋ never raised: her trip gone", await vic.eval(`JSON.stringify(reqDraft)`));
  await vic.click("btn-mode");
  await vic.waitFor(`state.mode === "rider"`, "a rider again, ✋ down");
  await vic.eval(`(openChat(drivers[0]), true)`);
  await vic.waitFor(`state.chatPeer === drivers[0] && document.getElementById("btn-ride-action").textContent === "Request ride"`, "the first driver's Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form after the switch");
  check((await vic.eval(`document.getElementById("req-note").value`)) === "", "after the switch: a fresh form", await vic.eval(`document.getElementById("req-note").value`));
  await vic.eval(`(closeRequestForm(), true)`);
  // a reader scrolled up stays where she was through picking (it read as
  // "at the bottom" — every unread above marked read unseen)
  await vic.eval(`(() => { for (let i = 0; i < 25; i++) receiveMsg(drivers[0], "line " + i); return true; })()`);
  // (the lines overflow the box: this desktop browser's 15 px scrollbar
  // appears, the box resizes, and a reader at the bottom is kept there for
  // that frame — a scroll-up in it is the app's own, ignored. A phone's
  // scrollbar takes no room, a finger's scroll lasts many frames: the test
  // scrolls once the layout has settled, 2026-12-05)
  await vic.eval(`new Promise((done) => setTimeout(() => requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(() => done(true), 50))), 100))`);
  await vic.eval(`(document.getElementById("chat-messages").scrollTop = 0, document.getElementById("chat-messages").dispatchEvent(new Event("scroll")), true)`);
  await vic.eval(`new Promise((done) => setTimeout(() => done(true), 300))`);
  const stuckBefore = await vic.eval(`chatStick.stuck`);
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  await vic.click("req-pickup-pin");
  await vic.waitFor(`state.pickArmed === "pickup"`, "picking");
  await vic.eval(`new Promise((done) => setTimeout(() => done(true), 500))`);
  await vic.click("req-pick-back");
  await vic.waitFor(`state.pickArmed === null`, "back");
  await vic.eval(`new Promise((done) => setTimeout(() => done(true), 300))`);
  check(stuckBefore === false && (await vic.eval(`chatStick.stuck`)) === false, "scrolled up: still scrolled up", [stuckBefore, await vic.eval(`chatStick.stuck`)]);

  // (round M2 review, 2026-12-05) at the newest, the form over the chat, a
  // screenful comes: once the form closes she's put at the first of them
  // under "New messages" — every one was read (the chat had followed them
  // down unseen)
  await vic.eval(`(closeRequestForm(), true)`);
  // (the chat uncovered: its jump back to the first unread runs a frame
  // later — scrolled to the newest before it, it moved her back up: a full
  // run's load, 2026-12-05. A person can't scroll inside that frame)
  await vic.eval(`new Promise((ok) => requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(() => ok(true), 50))))`);
  await vic.eval(`(chatScrollTo(document.getElementById("chat-messages").scrollHeight), document.getElementById("chat-messages").dispatchEvent(new Event("scroll")), true)`);
  try {
    await vic.waitFor(`chatStick.stuck && chats.get(drivers[0]).unread === 0`, "at the newest, all read");
  } catch (e) {
    console.log("chat then:", await vic.eval(`JSON.stringify({ stuck: chatStick.stuck, unread: chats.get(drivers[0]).unread, top: document.getElementById("chat-messages").scrollTop, h: document.getElementById("chat-messages").scrollHeight, ch: document.getElementById("chat-messages").clientHeight, covered: chatCovered(), line: !!document.querySelector("#chat-messages .chat-line") })`));
    throw e;
  }
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  await vic.eval(`(() => { for (let i = 0; i < 30; i++) receiveMsg(drivers[0], "behind the form " + i); return true; })()`);
  await vic.eval(`new Promise((done) => setTimeout(() => done(true), 400))`);
  await vic.eval(`(closeRequestForm(), true)`);
  await vic.eval(`new Promise((done) => setTimeout(() => done(true), 600))`);
  const behind = await vic.eval(`JSON.stringify({ unread: chats.get(drivers[0]).unread, line: !!document.querySelector("#chat-messages .chat-line") })`);
  check(JSON.parse(behind).unread > 0 && JSON.parse(behind).line, "a screenful behind the form: not all read, the New messages line", behind);

  // (round M2) a chat's load ending behind the form is drawn once it closes
  // — it stayed on "Loading…" for good
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  await vic.eval(`(() => { const c = chats.get(drivers[0]); window.__fetch = window.fetch; window.fetch = () => Promise.reject(new Error("offline")); c.loaded = false; renderChat(); loadChat(drivers[0], c).finally(() => { window.fetch = window.__fetch; }); return true; })()`);
  await vic.waitFor(`window.fetch === window.__fetch`, "the load over");
  await vic.eval(`(closeRequestForm(), true)`);
  await vic.eval(`new Promise((done) => setTimeout(() => done(true), 300))`);
  const shownNow = await vic.eval(`document.getElementById("chat-messages").textContent.slice(0, 80)`);
  check(!shownNow.includes("Loading…") && shownNow.includes("Couldn't load messages"), "not left on Loading…: what happened shown", shownNow);

  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  await vic.click("req-pickup-pin");
  await vic.waitFor(`state.pickArmed === "pickup"`, "picking again");

  // (owner, 2026-12-05: the chat is hidden while picking — its End chat
  // out of reach; the chat ended from the other side, the server's word)
  step("the chat ends while picking (from the other side): the form and the picking end");
  await vic.eval(`(closeChatWith(drivers[0], "them"), true)`);
  await vic.waitFor(`!chats.has(drivers[0])`, "the chat ended");
  check(await vic.eval(`state.pickArmed === null && !reqForm && !${shown("req-sheet")} && !${shown("req-pick-back")}`), "no form, no picking", await vic.eval(`JSON.stringify({ pick: state.pickArmed, form: !!reqForm })`));
  check(!(await vic.banner()).includes("put the pin on your pickup"), "no picking hint", await vic.banner());
  check(await vic.eval(`!document.body.classList.contains("picking") && [...document.querySelectorAll(".marker-bubble")].every((m) => getComputedStyle(m).display !== "none") && document.getElementById("pick-center").classList.contains("hidden")`), "the pin gone, the cars back");
  // (round B3 review, 2026-12-04) the form asks ONE person: its Send goes to
  // them even with their chat no longer the one on screen — it saved the
  // draft and sent nothing, with no word
  step("picking, back to the chat list, the pick placed: Send asks that driver all the same");
  await vic.eval(`(openChat(drivers[1]), true)`);
  await vic.waitFor(`state.chatPeer === drivers[1] && document.getElementById("btn-ride-action").textContent === "Request ride"`, "the second driver's Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  await vic.eval(`(document.getElementById("req-dest-text").value = "Library", true)`);
  await vic.click("req-pickup-pin");
  await vic.waitFor(`state.pickArmed === "pickup"`, "picking");
  // (a reconnect's reload, the list on screen, leaves no chat "open":
  // resetMirror's state.chatPeer = null — the path the review found)
  await vic.eval(`(state.chatPeer = null, true)`);
  await vic.eval(`(placeReqPick(state.me.lat + 0.001, state.me.lng), true)`);
  await vic.waitFor(shown("req-sheet"), "the form back");
  await vic.eval(`(document.getElementById("req-sheet").requestSubmit(), true)`);
  await vic.waitFor(`!!state.ride && state.ride.peer === drivers[1]`, "asked that driver");
  await vic.eval(`(endRide(), true)`);
  await vic.waitFor(`!state.ride`, "(cancelled)");

  // (owner, 2026-12-05 — round N4: a picked place could only be picked
  // again; the old pickup came back in the next form and became the ride's
  // pin) a ✕ on each picked place: pickup back to where you are, the
  // destination's pin removed (its address stays, still required)
  step("a ✕ on a picked place: the pickup back to where you are, the destination pin removed — and kept so");
  await vic.eval(`(openChat(drivers[1]), true)`);
  await vic.waitFor(`state.chatPeer === drivers[1] && document.getElementById("btn-ride-action").textContent === "Request ride"`, "the second driver's Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  check(await vic.eval(`!!reqForm.pickup && ${shown("req-pickup-clear")} && !${shown("req-dest-clear")}`), "the sent pickup came back: its ✕ shown, none on the unpicked destination");
  await vic.click("req-dest-pin");
  await vic.waitFor(`state.pickArmed === "dest"`, "picking the destination");
  await vic.eval(`(placeReqPick(state.me.lat + 0.01, state.me.lng), true)`);
  await vic.waitFor(shown("req-sheet"), "the form back");
  check(await vic.eval(`!!reqForm.dest && ${shown("req-dest-clear")} && !!reqMarkers.dest`), "the destination picked: its ✕ shown");
  await vic.click("req-pickup-clear");
  check(await vic.eval(`reqForm.pickup === null && !reqMarkers.pickup && !${shown("req-pickup-clear")}`), "✕: the pickup back to where you are, its pin gone");
  // (owner, 2026-12-06: "Current location", as Uber, Lyft and Google Maps
  // say it — "Where you are" before; its ✕ "Remove the pin", 2026-12-08)
  check((await vic.eval(`document.getElementById("req-pickup-pin").textContent`)).includes("Current location"), "…said so", await vic.eval(`document.getElementById("req-pickup-pin").textContent`));
  check((await vic.eval(`document.getElementById("req-pickup-clear").getAttribute("aria-label") + "|" + document.getElementById("req-pickup-clear").title`)) === "Remove the pin|Remove the pin", "its ✕: 'Remove the pin' (2026-12-08: with an address typed it isn't 'current location')", await vic.eval(`document.getElementById("req-pickup-clear").title`));
  await vic.click("req-dest-clear");
  check(await vic.eval(`reqForm.dest === null && !reqMarkers.dest && !${shown("req-dest-clear")}`), "✕: the destination's pin removed");
  check((await vic.eval(`document.getElementById("req-dest-text").value`)) === "Library", "its address kept", await vic.eval(`document.getElementById("req-dest-text").value`));
  await vic.eval(`(closeRequestForm(), true)`);
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form again");
  check(await vic.eval(`reqForm.pickup === null && reqForm.dest === null`), "cleared stays cleared: the next form doesn't bring them back", await vic.eval(`JSON.stringify({ p: reqForm.pickup, d: reqForm.dest })`));
  await vic.eval(`(closeRequestForm(), true)`);

  // (round-5 and app-state reviews, 2026-12-04) the demo's drivers have no
  // id: what was sent to one driver came back in ANOTHER driver's form
  step("demo: asked one driver with a destination, cancelled — another driver's form starts empty");
  await vic.eval(`(openChat(drivers[1]), true)`);
  await vic.waitFor(`state.chatPeer === drivers[1] && document.getElementById("btn-ride-action").textContent === "Request ride"`, "the second driver's Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  await vic.eval(`(document.getElementById("req-dest-text").value = "Riverside Mall", document.getElementById("req-sheet").requestSubmit(), true)`);
  await vic.waitFor(`!!state.ride && state.ride.status === "requested"`, "requested");
  await vic.eval(`(endRide(), true)`);
  await vic.waitFor(`!state.ride`, "cancelled");
  const third = await vic.eval(`drivers.findIndex((d, i) => i > 1 && !!d)`);
  check(third > 1, "(a third pretend driver)", third);
  await vic.eval(`(openPeerCard(drivers[${third}]), true)`);
  await vic.click("btn-msg");
  await vic.waitFor(`state.chatPeer === drivers[${third}] && document.getElementById("btn-ride-action").textContent === "Request ride"`, "the third driver's Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(shown("req-sheet"), "the form");
  // (owner, 2026-12-05: one form — the trip she asked one driver for comes
  // with her to the next; a demo person has no id, the form is no one's)
  check((await vic.eval(`document.getElementById("req-dest-text").value`)) === "Riverside Mall", "another driver: the same trip, not retyped", await vic.eval(`document.getElementById("req-dest-text").value`));

  // (round J3 review, 2026-12-05) sideways, the chat is a side sheet: hiding
  // it while picking changed the map's padding mid-pick — the pin landed
  // half a sheet off, and Back didn't return the view
  step("sideways: picking holds the map's padding still — the pin where it was put");
  await vic.phone(844, 390);
  await vic.waitFor(`document.documentElement.classList.contains("chat-side")`, "the chat a side sheet");
  await vic.eval(`new Promise((done) => setTimeout(() => done(true), 400))`);
  const padBefore = await vic.eval(`JSON.stringify(map.getPadding())`);
  await vic.click("req-pickup-pin");
  await vic.waitFor(`state.pickArmed === "pickup"`, "picking");
  await vic.eval(`new Promise((done) => setTimeout(() => done(true), 900))`);
  const padDuring = await vic.eval(`JSON.stringify(map.getPadding())`);
  check(padDuring === padBefore, "the padding held while picking", { padBefore, padDuring });
  // (the invisible chat covers nothing: find the nearest counts what's seen)
  const chatBox = await vic.eval(`JSON.stringify((() => { const b = document.getElementById("chat").getBoundingClientRect(), m = document.getElementById("map").getBoundingClientRect(); return { l: b.left - m.left, r: b.right - m.left }; })())`);
  const covered = await vic.eval(`(() => { const b = document.getElementById("chat").getBoundingClientRect(), m = document.getElementById("map").getBoundingClientRect(); const mid = { x: (b.left + b.right) / 2 - m.left, y: (b.top + b.bottom) / 2 - m.top }; return nearCovers().some((c) => c.left <= mid.x && mid.x <= c.right && c.top <= mid.y && mid.y <= c.bottom); })()`);
  check(covered === false, "the hidden chat counts as no cover", chatBox);
  await vic.click("req-pick-back");
  await vic.waitFor(`state.pickArmed === null`, "back");

  // (round U2 review, 2026-12-05) picking, a message up — the form ended by
  // something else (background news: a reload finding her request): the
  // message keeps its time
  step("picking, a message up, the form ended from elsewhere: the message stays its time");
  await vic.click("req-pickup-pin");
  await vic.waitFor(`state.pickArmed === "pickup"`, "picking");
  await vic.eval(`(receiveMsg(drivers[1], "running 5 late"), true)`);
  await vic.eval(`(endRequestForm(), true)`);
  check((await vic.banner()).includes("running 5 late"), "the message still up", await vic.banner());
  check(vic.errors.length === 0, "no page errors", vic.errors);
});
