// Your phone number and Trips (owner, 2026-12-03 — HoodTripStore,
// HoodrideWeb.RidePhoneTest): the number is optional, added in Settings,
// kept on your own phone, never on your card; when a ride starts it's sent
// to your ride partner, who keeps it in their Trips until they sign out.
// A partner who joins later (reloaded, offline) still gets it. The demo
// shows a pretend trip.
import { journey, step, check, HOME, BASE } from "./cdp.mjs";
import { goOnline, sees, openChatWith, signOut } from "./app.mjs";

const AWAY = { latitude: HOME.latitude + 0.006, longitude: HOME.longitude };
const RIA_NUMBER = "+1 (555) 010-0177";
const DAN_NUMBER = "555 010 0188";

// back after a reload, settled: live, the server re-read on reconnecting
// (softReload) done, and the ride channel that one joined — it joins the
// ride again and closes the page load's channel: an End ride tapped in
// between went on the closed one (2026-12-03; reported, a separate fix)
const SETTLED = `typeof state !== "undefined" && state.ride && state.ride.status === "connected" && liveNow() && !reloading && !!rideChannel && rideChannel.state === "joined"`;

const shown = (id) => `!document.getElementById(${JSON.stringify(id)}).classList.contains("hidden")`;

async function openSettings(p) {
  if (!(await p.eval(`settingsOpen()`))) {
    await p.click("btn-account");
    await p.waitFor(`settingsOpen()`, `${p.name}: Settings open`);
  }
}

async function addNumber(p, number) {
  await openSettings(p);
  await p.click("btn-phone");
  await p.waitFor(shown("phone-sheet"), `${p.name}: the phone number form`);
  await p.eval(`(document.getElementById("phone-input").value = ${JSON.stringify(number)}, true)`);
  await p.click("phone-save");
  await p.waitFor(`!${shown("phone-sheet")}`, `${p.name}: saved, the form closed`);
}

// the trips as the Trips sheet shows them
async function trips(p) {
  await openSettings(p);
  await p.click("btn-trips");
  await p.waitFor(shown("trips-sheet"), `${p.name}: Trips open`);
  const rows = await p.eval(`[...document.querySelectorAll("#trips-list .trip-row")].map((r) => ({
    name: r.querySelector("strong").textContent,
    when: r.querySelector(".trip-when").textContent,
    car: (r.querySelector(".trip-car") || {}).textContent || null,
    pay: (r.querySelector(".trip-pay") || {}).textContent || null,
    call: (r.querySelector(".trip-call") || {}).href || null,
    number: (r.querySelector(".trip-call span") || {}).textContent || null,
  }))`);
  await p.click("trips-close");
  return rows;
}

await journey("trips: your number to your ride partner, kept in their Trips until they sign out", async (browser) => {
  step("Ria adds her number in Settings: a bad one is refused, a good one shown");
  const ria = await browser.person("BT-Ria");
  const dan = await browser.person("BT-Dan", AWAY);
  await openSettings(ria);
  check((await ria.eval(`document.getElementById("phone-note").textContent`)) === "Not added", "none yet: 'Not added'");
  await ria.click("btn-phone");
  await ria.waitFor(shown("phone-sheet"), "the form");
  check((await ria.eval(`document.getElementById("phone-input").type`)) === "tel", "the phone keypad (type=tel)");
  await ria.eval(`(document.getElementById("phone-input").value = "call me maybe", true)`);
  await ria.click("phone-save");
  await ria.waitFor(shown("phone-error"), "refused");
  check((await ria.eval(`document.getElementById("phone-error").textContent`)) === "That doesn't look like a phone number", "said so");
  await ria.click("phone-cancel");
  await addNumber(ria, "  " + RIA_NUMBER + " ");
  check((await ria.eval(`document.getElementById("phone-note").textContent`)) === RIA_NUMBER, "Settings shows it", await ria.eval(`document.getElementById("phone-note").textContent`));
  const me = await ria.eval(`fetch("/api/me").then((r) => r.text())`);
  check(!me.includes("010-0177") && !me.includes("0100177"), "the server doesn't have it", me);
  await ria.eval(`closeSettings(), true`);

  step("Ria asks Dan (no number); he accepts: a trip on each phone — Dan's has Ria's number");
  await goOnline(dan, { color: "Gray", make: "Honda", model: "Civic" });
  const [riaId, danId] = [await ria.id(), await dan.id()];
  await sees(ria, danId);
  await openChatWith(ria, danId);
  await ria.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await ria.click("btn-ride-action");
  await dan.waitFor(`realPeersById.has(${riaId}) && realPeersById.get(${riaId}).pending`, "Dan has the request");
  await dan.eval(`openChat(realPeersById.get(${riaId})), true`);
  await dan.waitFor(`document.getElementById("btn-ride-action").textContent === "Accept ride"`, "Accept ride");
  await dan.click("btn-ride-action");
  await ria.waitFor(`state.ride && state.ride.status === "connected"`, "Ria in the ride");
  await dan.waitFor(`state.ride && state.ride.status === "connected"`, "Dan in the ride");
  await dan.waitFor(`HoodTripStore.read(localStorage, ${danId}).some((t) => t.phone === ${JSON.stringify(RIA_NUMBER)})`, "Ria's number in Dan's trip", 10000);
  const danTrips = await trips(dan);
  check(danTrips.length === 1 && danTrips[0].name === "BT-Ria" && danTrips[0].when.startsWith("You drove · "), "Dan: one trip, he drove Ria", danTrips);
  check(danTrips[0].number === RIA_NUMBER && danTrips[0].call === "tel:+15550100177", "Ria's number, a tap to call", danTrips);
  check(danTrips[0].car === null && danTrips[0].pay === null, "no car or payments (Ria didn't drive)", danTrips);
  const riaTrips = await trips(ria);
  check(riaTrips.length === 1 && riaTrips[0].name === "BT-Dan" && riaTrips[0].when.startsWith("You rode · "), "Ria: one trip, she rode with Dan", riaTrips);
  check(riaTrips[0].car && riaTrips[0].car.includes("Civic") && riaTrips[0].pay === "Cash", "Dan's car and how he takes payment", riaTrips);
  check(riaTrips[0].number === null, "no number: Dan didn't add one", riaTrips);

  // (review round 3, 2026-12-03: the database stalled at the ride's start —
  // the server's stand-in "Neighbor", no car: the trip took it as his name,
  // and over what it had)
  step("Dan as the server's stand-in (\"Neighbor\", no car): Ria's trip keeps his name, car and payments");
  await ria.eval(`(noteTrip(tripFields({ id: ${danId}, name: "Neighbor", photo: null }, "rider")), true)`);
  const kept = await ria.eval(`HoodTripStore.read(localStorage, ${riaId})[0]`);
  check(kept.name === "BT-Dan" && kept.car && kept.car.includes("Civic") && kept.payments.join() === "Cash", "his name, car and payments kept", kept);

  step("Dan adds his number mid-ride: Ria gets it now");
  await addNumber(dan, DAN_NUMBER);
  await dan.eval(`closeSettings(), true`);
  await ria.waitFor(`HoodTripStore.read(localStorage, ${riaId}).some((t) => t.phone === ${JSON.stringify(DAN_NUMBER)})`, "Dan's number in Ria's trip", 10000);
  // (and never on his card: Ria opens it)
  await ria.eval(`(openPeerCard(state.ride.peer), true)`);
  await ria.waitFor(`!document.getElementById("peer-card").classList.contains("hidden")`, "Dan's card open");
  check(!(await ria.eval(`/010.?0188/.test(document.getElementById("peer-card").textContent)`)), "his number never on his card");
  await ria.eval(`(closePeerCard(), true)`);

  step("Dan's phone lost his trip (as if it missed the number): his reload rejoins the ride, Ria's app sends hers again");
  await dan.eval(`(localStorage.removeItem("hoodride_trips_${danId}"), true)`);
  await dan.reload();
  await dan.waitFor(SETTLED, "Dan back in the ride, settled", 15000);
  await dan.waitFor(`HoodTripStore.read(localStorage, ${danId}).some((t) => t.phone === ${JSON.stringify(RIA_NUMBER)})`, "Ria's number again, after his reload", 10000);
  check((await dan.eval(`HoodTripStore.read(localStorage, ${danId}).length`)) === 1, "one trip, not two");

  step("Ria reloads: still one trip, its time kept");
  const before = await ria.eval(`HoodTripStore.read(localStorage, ${riaId})[0].at`);
  await ria.reload();
  await ria.waitFor(SETTLED, "Ria back in the ride, settled", 15000);
  const after = await ria.eval(`HoodTripStore.read(localStorage, ${riaId})`);
  check(after.length === 1 && after[0].at === before, "one trip, the same time", after);

  step("the ride ends: the trips stay");
  await ria.click("btn-endride");
  await ria.waitFor(`!state.ride`, "Ria's ride over");
  await dan.waitFor(`!state.ride`, "Dan's ride over");
  check((await trips(dan)).length === 1 && (await trips(ria)).length === 1, "both still have their trip");

  step("Ria signs out: her trips and her number are gone from this phone");
  await signOut(ria);
  const left = await ria.eval(`Object.keys(localStorage).filter((k) => /trips|myphone/.test(k))`);
  check(left.length === 0, "nothing of them left", left);
  // (Dan's phone: his still there — signing out is Ria's alone)
  check((await dan.eval(`HoodTripStore.read(localStorage, ${danId}).length`)) === 1, "Dan's trip stays on his phone");

  step("the demo: a pretend ride, then a pretend trip in Trips — with a made-up number");
  const vic = await browser.visitor("BT-TripsDemo");
  await vic.goto(`${BASE}/?demo`);
  await vic.waitFor(`typeof DEMO !== "undefined" && DEMO && !!map && drivers.length > 1`, "the demo's pretend drivers", 15000);
  await openSettings(vic);
  check((await vic.eval(`document.getElementById("trips-note").textContent`)) === "None yet", "no trips yet");
  await vic.eval(`closeSettings(), true`);
  await vic.eval(`(openPeerCard(drivers[0]), true)`);
  await vic.click("btn-msg");
  await vic.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await vic.click("btn-ride-action");
  await vic.waitFor(`state.ride && state.ride.status === "connected"`, "the pretend ride", 10000);
  const demo = await trips(vic);
  check(demo.length === 1 && demo[0].name === (await vic.eval(`drivers[0].name`)) && demo[0].when.startsWith("You rode · "), "the pretend trip", demo);
  check(/^\+1 202-555-01\d\d$/.test(demo[0].number || "") && /^tel:\+120255501\d\d$/.test(demo[0].call || ""), "a made-up +1 …555-01xx number", demo);
  check(!(await vic.eval(`Object.keys(localStorage).some((k) => /trips|myphone/.test(k))`)), "kept on the page only");
  // (a pretend trip as the driver: no car, no payments — shown all the same)
  await vic.eval(`(noteDemoTrip({ name: "Aaliyah", photo: HoodAvatar.url("Aaliyah") }, "driver"), true)`);
  const both = await trips(vic);
  check(both.length === 2 && both.some((r) => r.name === "Aaliyah" && r.when.startsWith("You drove · ")) && vic.errors.length === 0, "a pretend trip as the driver too", [both, vic.errors]);
});
