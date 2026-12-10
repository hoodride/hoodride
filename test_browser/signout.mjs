// Signing out takes you off the map at once (owner, 2026-10-31): a rider's ✋
// leaves the drivers' maps, a driver's car the riders' (and whoever was
// waiting on it is declined) — not minutes later. Refused by the server
// during a ride or while your own request waits, even when the phone hadn't
// heard of it yet (a waiting request, a ride).
import { journey, step, check, HOME } from "./cdp.mjs";
import { goOnline, sees, openChatWith, signOut, bannerIs } from "./app.mjs";


await journey("signout: off the map at once; refused in a ride or a waiting request", async (browser) => {
  step("Rita (rider) and Dan (driver, online) sign in; Rita raises ✋, Dan sees it");
  const rita = await browser.person("BT-Rita");
  const dan = await browser.person("BT-Dan");
  await goOnline(dan);
  const [ritaId, danId] = [await rita.id(), await dan.id()];
  await rita.click("btn-hand");
  await rita.waitFor("state.handRaised", "✋ up");
  await sees(dan, ritaId, "(her ✋)");
  // a ✋ on the map is the hand picture (icons.js), not the emoji
  // (drawn just after Dan's app has her: wait for it)
  await dan.waitFor(`[...pileMarkers.values()].some((pm) => pm.el.querySelector('img[src^="hand.svg"]') && !pm.el.textContent.includes("✋"))`, "Dan's map: the hand picture");

  // (owner, 2026-12-03) a small link beside Delete account, asked first —
  // the big red row invited it
  step("Sign out asks first: the facts; Cancel keeps her signed in, on the map");
  await rita.click("btn-account");
  await rita.waitFor(`settingsOpen()`, "Settings open");
  check((await rita.eval(`document.querySelector(".drawer-account").innerText.trim()`)) === "Delete account · Sign out", "the account line: Delete account · Sign out", await rita.eval(`document.querySelector(".drawer-account").innerText.trim()`));
  await rita.click("btn-logout");
  await rita.waitFor(`document.getElementById("signout-yes").offsetParent !== null`, "the confirm step");
  check((await rita.eval(`document.getElementById("signout-title").textContent`)) === "Sign out on all your devices?", "the question");
  check((await rita.eval(`document.getElementById("signout-desc").textContent`)) === "You'll be taken off the map, and your chats, trips, saved places and phone number on this phone will be removed.", "the facts");
  check(await rita.eval(`document.activeElement === document.getElementById("signout-cancel")`), "Cancel: the safe choice, focused");
  check(await rita.eval(`document.getElementById("delete-yes").offsetParent === null`), "not the delete step");
  // (a mark on this page: a sign-out reloads it, and the mark goes)
  await rita.eval(`(window.__staysHere = true, true)`);
  await rita.click("signout-cancel");
  await rita.waitFor(`!document.getElementById("settings-sheet").classList.contains("confirming")`, "back to Settings");
  // anything a tap set off has had time to arrive and answer
  await new Promise((r) => setTimeout(r, 2000));
  check(await rita.eval(`window.__staysHere === true && !!state.realUser`), "the page never reloaded: still here, signed in");
  const still = await rita.eval(`fetch("/api/me").then((r) => r.json())`);
  check(!!still.user && still.user.id === ritaId, "still signed in", still);
  check(await rita.eval(`state.handRaised`), "her ✋ still up");
  await rita.eval(`closeSettings(), true`);

  // (review 2026-12-03) the server's answer arriving after Settings closed:
  // it went into the hidden panel — no word at all, still signed in. Said
  // on the map instead (as before the confirm step)
  step("a sign-out that fails after Settings closed: said anyway; a retry starts without the old error");
  const answerLogout = (status, ms) =>
    rita.eval(`(() => {
      window.__fetch = window.__fetch || window.fetch;
      window.fetch = (u, o) => String(u).startsWith("/api/logout")
        ? new Promise((r) => setTimeout(() => r(new Response(JSON.stringify({ error: "x" }), { status: ${status}, headers: { "content-type": "application/json" } })), ${ms}))
        : window.__fetch(u, o);
      return true;
    })()`);
  await answerLogout(500, 800);
  await rita.click("btn-account");
  await rita.waitFor(`settingsOpen()`, "Settings open");
  await rita.click("btn-logout");
  await rita.click("signout-yes");
  await rita.eval(`closeSettings(), true`);
  await bannerIs(rita, "Couldn't sign out — try again", "the drawer closed meanwhile");
  // in the confirm step: said there; tapped again, the old error goes at once
  await answerLogout(500, 0);
  await rita.click("btn-account");
  await rita.waitFor(`settingsOpen()`, "Settings open");
  await rita.click("btn-logout");
  await rita.click("signout-yes");
  await rita.waitFor(`document.getElementById("signout-error").textContent === "Couldn't sign out — try again" && !document.getElementById("signout-error").classList.contains("hidden")`, "said in the confirm step");
  await answerLogout(500, 1500);
  await rita.click("signout-yes");
  check(await rita.eval(`document.getElementById("signout-error").classList.contains("hidden")`), "retrying: the old error gone while it waits");
  // (review round 2, 2026-12-03) while it waits, the step's Cancel waits too:
  // back in the drawer, its answer was a banner under the drawer, unseen —
  // and Delete account could start beside it
  check(await rita.eval(`document.getElementById("signout-cancel").disabled`), "while it waits: Cancel waits too");
  await rita.waitFor(`!document.getElementById("signout-error").classList.contains("hidden")`, "said again");
  check(await rita.eval(`!document.getElementById("signout-cancel").disabled`), "answered: Cancel back");
  // closed while it waits, then reopened: neither account link until it answers
  await answerLogout(500, 2500);
  await rita.click("signout-yes");
  await rita.eval(`closeSettings(), true`);
  await rita.click("btn-account");
  await rita.waitFor(`settingsOpen()`, "Settings open again");
  check(await rita.eval(`document.getElementById("btn-delete").disabled && document.getElementById("btn-logout").disabled`), "a sign-out waiting: Delete account and Sign out greyed out");
  await rita.eval(`closeSettings(), true`);
  await bannerIs(rita, "Couldn't sign out — try again", "its answer, on the map");
  await rita.click("btn-account");
  await rita.waitFor(`settingsOpen() && !document.getElementById("btn-delete").disabled && !document.getElementById("btn-logout").disabled`, "answered: both back");
  await rita.eval(`(window.fetch = window.__fetch, closeSettings(), true)`);

  // (review 2026-12-03) a deletion still waiting (it can take ~30 s) and
  // Sign out tapped: the deletion's "you've been signed out" went into the
  // hidden delete panel, and a second request raced it. Not offered then
  step("a deletion waiting: Sign out isn't offered; its answer still lands (signed out → the sign-in screen)");
  await rita.eval(`(() => {
    window.__fetch = window.__fetch || window.fetch;
    window.__logoutTried = false;
    window.fetch = (u, o) => {
      if (String(u).startsWith("/api/logout")) window.__logoutTried = true;
      return String(u).startsWith("/api/account/delete")
        ? new Promise((r) => setTimeout(() => r(new Response(JSON.stringify({ error: "failed_signed_out" }), { status: 500, headers: { "content-type": "application/json" } })), 2500))
        : window.__fetch(u, o);
    };
    window.__staysHere = true;
    return true;
  })()`);
  await rita.click("btn-account");
  await rita.waitFor(`settingsOpen()`, "Settings open");
  await rita.click("btn-delete");
  await rita.eval(`(() => { const i = document.getElementById("delete-typed"); i.value = "DELETE"; i.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  await rita.click("delete-yes");
  await rita.eval(`closeSettings(), true`);
  await rita.click("btn-account");
  await rita.waitFor(`settingsOpen()`, "Settings open again");
  // (review round 2) not a link that does nothing: greyed out, both
  check(await rita.eval(`document.getElementById("btn-logout").disabled && document.getElementById("btn-delete").disabled`), "a deletion waiting: Sign out and Delete account greyed out");
  await rita.click("btn-logout");
  check(await rita.eval(`!document.getElementById("settings-sheet").classList.contains("confirming") && !window.__logoutTried`), "no sign-out step while the deletion waits");
  // the deletion's answer: signed out, the erase failed — not left unsaid in
  // a hidden panel: the page goes on to the sign-in screen
  await rita.waitFor(`window.__staysHere !== true`, "the page moved on (reloaded)", 10000);
  // (connected, as open() waits: its start-up done — the seen requests are
  // pruned then, and a mark made before it went with them)
  await rita.waitFor(`typeof liveNow === "function" && liveNow() && !!state.realUser`, "back, still signed in (the server never signed her out)", 15000);
  if (!(await rita.eval(`state.handRaised`))) {
    await rita.click("btn-hand");
    await rita.waitFor("state.handRaised", "✋ up again");
  }

  step("Rita signs out: her ✋ leaves Dan's map at once — and the requests she'd seen (as a driver) leave this phone");
  // (who asked her for a ride, and when: privacy page, "Signing out removes
  // them" — cross-feature review, 2026-11-25)
  await rita.eval(`(markReqSeen(900000001, 1234), true)`);
  check((await rita.eval(`Object.keys(localStorage).filter((k) => /seenreq/i.test(k)).length`)) > 0, "a seen request kept on this phone", await rita.eval(`Object.keys(localStorage).filter((k) => /seenreq/i.test(k))`));
  await signOut(rita);
  await dan.waitFor(`!realEntries.has(${ritaId})`, "Rita's ✋ gone from Dan's map", 5000);
  check((await rita.eval(`Object.keys(localStorage).filter((k) => /seenreq/i.test(k)).length`)) === 0, "the seen requests gone from this phone", await rita.eval(`Object.keys(localStorage).filter((k) => /seenreq/i.test(k))`));
  await rita.close(); // done: fewer pages open for the rest

  step("Ria (rider) asks Dan for a ride: waiting");
  const ria = await browser.person("BT-Ria");
  const riaId = await ria.id();
  await sees(ria, danId, "(his car)");
  await openChatWith(ria, danId);
  await ria.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride button");
  await ria.click("btn-ride-action");
  await ria.waitFor(`state.ride && state.ride.status === "requested"`, "requested");
  await ria.eval(`closeChat(), true`);

  step("Ria's phone hasn't heard of her request (as in a race): the server refuses the sign-out");
  // first, as her phone knows it: both account links off, the note says why
  await ria.click("btn-account");
  await ria.waitFor(`settingsOpen()`, "Settings open");
  const busyLine = await ria.eval(`({ out: document.getElementById("btn-logout").disabled, del: document.getElementById("btn-delete").disabled, note: document.getElementById("account-note").offsetParent !== null ? document.getElementById("account-note").textContent : "" })`);
  check(busyLine.out && busyLine.del && busyLine.note === "Cancel your ride request first", "waiting: Sign out and Delete account off, and why", busyLine);
  await ria.eval(`(state.ride = null, renderSettings(), true)`);
  await ria.click("btn-logout");
  await ria.waitFor(`document.getElementById("signout-yes").offsetParent !== null`, "the confirm step");
  await ria.click("signout-yes");
  // the server's refusal, said in the confirm step
  await ria.waitFor(`!document.getElementById("signout-error").classList.contains("hidden") && document.getElementById("signout-error").textContent === "Cancel your ride request first"`, "said: Cancel your ride request first");
  await ria.eval(`closeSettings(), true`);
  const me = await ria.eval(`fetch("/api/me").then((r) => r.json())`);
  check(!!me.user && me.user.id === riaId, "Ria still signed in", me);
  check(await dan.eval(`realPeersById.get(${riaId}).pending`), "Dan still has her request");

  step("Rob (rider) and Eve (driver) are in a ride");
  // a few blocks away: at the same spot she'd have "arrived" at once
  const eve = await browser.person("BT-Eve", { latitude: HOME.latitude + 0.006, longitude: HOME.longitude });
  await goOnline(eve);
  const rob = await browser.person("BT-Rob");
  const [eveId, robId] = [await eve.id(), await rob.id()];
  await sees(rob, eveId, "(her car)");
  // her card stays open through the app's own reload (it runs right after
  // start-up connects, and after every reconnect): it closed silently, so a
  // tap in the first seconds lost the card — this journey failed now and
  // then on a busy machine, the reload landing just after the tap (2026-11-04)
  await rob.eval(`openMarkerCard(realPeersById.get(${eveId}), "driver"), true`);
  await rob.waitFor(`!document.getElementById("peer-card").classList.contains("hidden") && state.cardPeer && state.cardPeer.id === ${eveId}`, "Rob: Eve's card open");
  await rob.eval(`softReload().then(() => true)`);
  check(
    await rob.eval(`!document.getElementById("peer-card").classList.contains("hidden") && state.cardPeer === realPeersById.get(${eveId})`),
    "Rob: after the app's reload, Eve's card is still open",
    await rob.eval(`({ open: !document.getElementById("peer-card").classList.contains("hidden"), card: state.cardPeer && state.cardPeer.id })`)
  );
  await rob.eval(`closePeerCard(), true`);
  await openChatWith(rob, eveId);
  await rob.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride button");
  await rob.click("btn-ride-action");
  await eve.waitFor(`realPeersById.has(${robId}) && realPeersById.get(${robId}).pending`, "Eve has the request");
  await eve.eval(`openChat(realPeersById.get(${robId})), true`);
  await eve.waitFor(`document.getElementById("btn-ride-action").textContent === "Accept ride"`, "Accept ride button");
  await eve.click("btn-ride-action");
  await rob.waitFor(`state.ride && state.ride.status === "connected"`, "Rob in the ride");
  await eve.waitFor(`state.ride && state.ride.status === "connected"`, "Eve in the ride");
  await rob.eval(`closeChat(), true`);

  step("Rob's phone has lost track of the ride: the server refuses the sign-out");
  // (as the app itself drops a ride: the ride channel left, then the ride)
  await rob.eval(`(realRideCleanup(), true)`);
  await rob.click("btn-account");
  await rob.waitFor(`settingsOpen()`, "Settings open");
  await rob.click("btn-logout");
  await rob.waitFor(`document.getElementById("signout-yes").offsetParent !== null`, "the confirm step");
  await rob.click("signout-yes");
  await rob.waitFor(`document.getElementById("signout-error").textContent === "End your ride first"`, "said: End your ride first");
  await rob.eval(`closeSettings(), true`);
  const robMe = await rob.eval(`fetch("/api/me").then((r) => r.json())`);
  check(!!robMe.user && robMe.user.id === robId, "Rob still signed in", robMe);
  await rob.open();
  await rob.waitFor(`state.ride && state.ride.status === "connected"`, "Rob: the ride, from the server");
  check(await eve.eval(`!!state.ride && state.ride.status === "connected"`), "Eve still in the ride");
  // the moment after a reload: the ride known, the connection up, the
  // ride's own channel not set up yet — a tap on End ride then did nothing
  // at all (this journey failed now and then on it, 2026-11-05). Made
  // certain here: the channel left and gone, then the tap
  await rob.waitFor(`liveNow()`, "Rob: connected");
  await rob.eval(`(rideChannel && rideChannel.leave(), rideChannel = null, true)`);
  await rob.click("btn-endride");
  await rob.waitFor(`!state.ride`, "Rob's ride ended");
  await eve.waitFor(`!state.ride`, "Eve's ride ended");
  await rob.close();
  await eve.close();

  step("Dan signs out: his car leaves Ria's map, her request is declined");
  await ria.open();
  await ria.waitFor(`state.ride && state.ride.status === "requested"`, "the request, from the server");
  await signOut(dan);
  await ria.waitFor(`!realEntries.has(${danId})`, "Dan's car gone from Ria's map", 5000);
  await ria.waitFor(`!state.ride`, "Ria's request ended (declined)", 5000);
});
