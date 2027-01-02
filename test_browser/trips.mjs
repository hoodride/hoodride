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
    sms: (r.querySelector(".trip-sms") || {}).href || null,
    copy: !!r.querySelector(".trip-copy-phone"),
    price: (r.querySelector(".trip-price") || {}).textContent || null,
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
  // (later list #2, 2026-12-08) the ride card read her number only from the
  // trips kept on the phone: with storage blocked (Safari "Block all
  // cookies"), nothing kept — her card showed no number, though she gave it
  const blockedCard = await dan.eval(`(() => {
    const real = window.storageOrNull;
    window.storageOrNull = () => null;
    try {
      openPeerCard(state.ride.peer);
      const box = document.getElementById("peer-phone");
      return { shown: !box.classList.contains("hidden"), text: box.textContent };
    } finally {
      window.storageOrNull = real;
      closePeerCard();
    }
  })()`);
  check(blockedCard.shown && blockedCard.text.includes(RIA_NUMBER), "storage blocked: her number still on her card in the ride", blockedCard);
  const danTrips = await trips(dan);
  check(danTrips.length === 1 && danTrips[0].name === "BT-Ria" && danTrips[0].when.startsWith("You drove · "), "Dan: one trip, he drove Ria", danTrips);
  check(danTrips[0].number === RIA_NUMBER && danTrips[0].call === "tel:+15550100177", "Ria's number, a tap to call", danTrips);
  // (round AQ2 review, 2026-12-07) Copy in Trips: its "Copied ✓" seen —
  // it showed BEHIND the Trips sheet (the banner sits under sheets): no
  // word whether it copied, or that it couldn't. (What's on top there: the
  // word let take taps for the look — elementFromPoint skips what doesn't)
  await openSettings(dan);
  await dan.click("btn-trips");
  await dan.waitFor(shown("trips-sheet"), "Dan: Trips open");
  await dan.eval(`(document.querySelector("#trips-list .trip-copy-phone").click(), true)`);
  const said = await dan.waitFor(`(() => { const els = [...document.querySelectorAll("body *")].filter((e) => e.children.length === 0 && /^(Copied ✓|Couldn't copy)$/.test(e.textContent.trim()) && e.getClientRects().length); return els.some((e) => { const r = e.getBoundingClientRect(); const pe = e.style.pointerEvents; e.style.pointerEvents = "auto"; const top = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); e.style.pointerEvents = pe; return top && (top === e || e.contains(top) || top.contains(e)); }); })()`, "Dan: 'Copied ✓' seen over Trips", 5000).then(() => true, () => false);
  check(said, "Copy in Trips: its word seen, over the sheet");
  await dan.click("trips-close");
  // (step 4, owner 2026-12-06) …and to text, and to copy
  check(danTrips[0].sms === "sms:+15550100177" && danTrips[0].copy, "💬 Text and Copy beside Call", danTrips);
  check(danTrips[0].car === null && danTrips[0].pay === null, "no car or payments (Ria didn't drive)", danTrips);
  const riaTrips = await trips(ria);
  check(riaTrips.length === 1 && riaTrips[0].name === "BT-Dan" && riaTrips[0].when.startsWith("You rode · "), "Ria: one trip, she rode with Dan", riaTrips);
  check(riaTrips[0].car && riaTrips[0].car.includes("Civic") && riaTrips[0].pay === "Cash", "Dan's car and how he takes payment", riaTrips);
  check(riaTrips[0].number === null && riaTrips[0].sms === null && !riaTrips[0].copy, "no number: Dan didn't add one — nothing to call, text or copy", riaTrips);
  // (owner, 2026-12-07) the ride's price on both phones — hers was empty: free
  check(danTrips[0].price === "Free ride" && riaTrips[0].price === "Free ride", "the price on both: a free ride", [danTrips[0].price, riaTrips[0].price]);
  // (owner, 2026-12-07) her pickup was "Current location": both Trips keep
  // where she EXACTLY was when she sent the request — a live reading sent
  // with it, given Dan only with his Accept — not her block's middle
  for (const [who, p, id] of [["Dan", dan, danId], ["Ria", ria, riaId]]) {
    await p.waitFor(`(() => { const t0 = HoodTripStore.read(localStorage, ${id})[0]; return !!t0 && !!t0.pickup && t0.pickup.lat !== null; })()`, `${who}: the pickup's point in the trip`, 15000);
    const pu = await p.eval(`HoodTripStore.read(localStorage, ${id})[0].pickup`);
    check(Math.abs(pu.lat - HOME.latitude) < 1e-6 && Math.abs(pu.lng - HOME.longitude) < 1e-6 && pu.pin === false, `${who}'s Trips: her pickup where she exactly was`, pu);
  }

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
  // (step 4, owner 2026-12-06) on his card DURING the ride — to her, his ride
  // partner — Call, Text, Copy; never on his card otherwise (below)
  await ria.eval(`(openPeerCard(state.ride.peer), true)`);
  await ria.waitFor(`!document.getElementById("peer-card").classList.contains("hidden")`, "Dan's card open");
  const onCard = await ria.eval(`(() => { const b = document.getElementById("peer-phone"); return { shown: !b.classList.contains("hidden"), call: (b.querySelector(".trip-call") || {}).href || null, sms: (b.querySelector(".trip-sms") || {}).href || null, copy: !!b.querySelector(".trip-copy-phone") }; })()`);
  check(onCard.shown && onCard.call === "tel:5550100188" && onCard.sms === "sms:5550100188" && onCard.copy, "in the ride: his number on his card — Call, Text, Copy", onCard);
  // (step 4 layout pass, 2026-12-06) a narrow phone: the number wraps in the
  // card — its last digits were cut off
  // (360 px: the narrowest common phone — at 320 the card's column is ~60 px,
  // narrower than "Copy" itself)
  await ria.phone(360, 740);
  // (a number typed with no spaces: nothing to break it at)
  const danPhone = await ria.eval(`partnerPhone()`);
  await ria.eval(`(noteTrip({ phone: "+4407700900123456789" }), openPeerCard(state.ride.peer), true)`);
  const narrow = await ria.eval(`(() => { const i = document.querySelector("#peer-card .peer-info"); return { scroll: i.scrollWidth, client: i.clientWidth }; })()`);
  check(narrow.scroll <= narrow.client + 1, "a narrow phone: the number all in the card", narrow);
  await ria.eval(`(noteTrip({ phone: ${JSON.stringify(danPhone)} }), true)`);
  await ria.phone(390, 844);
  // (round AO2 review, 2026-12-06) "💬 Text" reads as its neighbours do —
  // it was the browser's dark-blue link colour on the dark card
  check(await ria.eval(`getComputedStyle(document.querySelector("#peer-phone .trip-sms")).color === getComputedStyle(document.querySelector("#peer-phone .trip-copy-phone")).color`), "Text in the same colour as Copy", await ria.eval(`[getComputedStyle(document.querySelector("#peer-phone .trip-sms")).color, getComputedStyle(document.querySelector("#peer-phone .trip-copy-phone")).color]`));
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
  // (round AO4 review, 2026-12-06 — reported: his number stayed on her open
  // card; not so: the ride's end closes his card. Kept as a guard)
  await ria.eval(`(openPeerCard(state.ride.peer), true)`);
  await ria.waitFor(`!document.getElementById("peer-phone").classList.contains("hidden")`, "his number on his open card");
  // (Dan ends it: her card open, the news comes to her)
  await dan.eval(`(endRide(), true)`);
  await ria.waitFor(`!state.ride`, "Ria's ride over (card open)");
  check(await ria.eval(`document.getElementById("peer-card").classList.contains("hidden") || document.getElementById("peer-phone").classList.contains("hidden")`), "the ride over: his number gone from the open card", await ria.eval(`JSON.stringify({ card: !document.getElementById("peer-card").classList.contains("hidden"), phone: !document.getElementById("peer-phone").classList.contains("hidden"), reloading })`));
  await ria.eval(`(closePeerCard(), true)`);
  await dan.waitFor(`!state.ride`, "Dan's ride over");
  check((await trips(dan)).length === 1 && (await trips(ria)).length === 1, "both still have their trip");
  // the ride over: his number on his card no more — in her Trips only
  await ria.eval(`(openPeerCard(realPeersById.get(${danId})), true)`);
  await ria.waitFor(`!document.getElementById("peer-card").classList.contains("hidden")`, "Dan's card open, after the ride");
  check(!(await ria.eval(`/010.?0188/.test(document.getElementById("peer-card").textContent)`)) && (await ria.eval(`document.getElementById("peer-phone").classList.contains("hidden")`)), "the ride over: never on his card");
  await ria.eval(`(closePeerCard(), true)`);

  // (owner, 2027-01-01) the trip's car and payments were the words of the
  // day: English after she changed the app's language (during the ride the
  // trip is written again at each reload: only after it did it show)
  step("the ride over, Ria changes to Spanish: Dan's car and payment in Spanish, in her Trips — back to English after");
  const inLang = async (lang) => {
    await ria.eval(`(document.cookie = "hoodride_lang=${lang}; path=/; SameSite=Lax", true)`);
    await ria.open();
    await ria.waitFor(`document.documentElement.lang === "${lang}" && !!state.realUser`, `in ${lang}`, 15000);
    return ria.eval(`(() => {
      const r = tripRow(HoodTripStore.read(localStorage, ${riaId})[0]);
      return { car: r.querySelector(".trip-car").textContent, pay: r.querySelector(".trip-pay").textContent };
    })()`);
  };
  const es = await inLang("es");
  check(es.pay === "Efectivo" && es.car.startsWith("Honda Civic ") && es.car !== riaTrips[0].car, "Spanish", es);
  const back = await inLang("en");
  check(back.pay === "Cash" && back.car === riaTrips[0].car, "English again", back);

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
  // (later list #3, 2026-12-08) the pretend partner's number is in Trips —
  // and on their card during the pretend ride, as the real app's
  const demoCard = await vic.eval(`(() => {
    closeChat();
    openPeerCard(state.ride.peer);
    const box = document.getElementById("peer-phone");
    const out = { shown: !box.classList.contains("hidden"), text: box.textContent };
    closePeerCard();
    return out;
  })()`);
  check(demoCard.shown && /\+1 202-555-01\d\d/.test(demoCard.text), "the pretend ride: the partner's number on their card", demoCard);
  const demo = await trips(vic);
  check(demo.length === 1 && demo[0].name === (await vic.eval(`drivers[0].name`)) && demo[0].when.startsWith("You rode · "), "the pretend trip", demo);
  check(/^\+1 202-555-01\d\d$/.test(demo[0].number || "") && /^tel:\+120255501\d\d$/.test(demo[0].call || ""), "a made-up +1 …555-01xx number", demo);
  check(!(await vic.eval(`Object.keys(localStorage).some((k) => /trips|myphone/.test(k))`)), "kept on the page only");
  // (a pretend trip as the driver: no car, no payments — shown all the same)
  await vic.eval(`(noteDemoTrip({ name: "Aaliyah", photo: HoodAvatar.url("Aaliyah") }, "driver"), true)`);
  const both = await trips(vic);
  check(both.length === 2 && both.some((r) => r.name === "Aaliyah" && r.when.startsWith("You drove · ")) && vic.errors.length === 0, "a pretend trip as the driver too", [both, vic.errors]);
});
