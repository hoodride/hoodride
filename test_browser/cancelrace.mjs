// A rider's Cancel just after the driver's Accept (leftovers review,
// 2026-11-13): the app cleared the request and said "Request cancelled" at
// once, before the server answered — then the ride opened anyway, the
// driver on the way. Now the app waits for the server: "accepted" (the
// ride's already starting) — no "Request cancelled", the ride comes.
// (HoodrideWeb.CancelAcceptRaceTest: the server's side)
import { journey, step, check, HOME } from "./cdp.mjs";
import { goOnline, sees, openChatWith } from "./app.mjs";

const AWAY = { latitude: HOME.latitude + 0.006, longitude: HOME.longitude };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

await journey("cancelrace: Cancel just after the Accept — never 'Request cancelled', the ride comes", async (browser) => {
  step("Rita (rider) and Dan (driver, online, a few blocks away)");
  const rita = await browser.person("BT-Rita");
  const dan = await browser.person("BT-Dan", AWAY);
  await goOnline(dan, { color: "Gray", make: "Honda", model: "Civic" });
  const ritaId = await rita.id();
  const danId = await dan.id();
  await sees(rita, danId);

  step("Rita asks Dan for a ride");
  await openChatWith(rita, danId);
  await rita.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride button");
  await rita.click("btn-ride-action");
  await rita.waitFor(`state.ride && state.ride.status === "requested"`, "requested");
  await rita.eval(`closeChat(), true`);

  step("Dan accepts — but the news hasn't reached Rita's phone yet (held back)");
  await rita.eval(`(() => {
    window.__held = [];
    const t = userChannel.trigger.bind(userChannel);
    window.__trigger = t;
    userChannel.trigger = (ev, ...a) => (ev === "ride_started" ? void window.__held.push([ev, ...a]) : t(ev, ...a));
    // what the server answers her Cancel
    const push = userChannel.push.bind(userChannel);
    userChannel.push = (ev, ...a) => {
      const p = push(ev, ...a);
      if (ev === "cancel_request") p.receive("ok", () => (window.__cancelReply = "ok")).receive("error", (e) => (window.__cancelReply = e.reason));
      return p;
    };
    return true;
  })()`);
  await dan.waitFor(`realPeersById.has(${ritaId}) && realPeersById.get(${ritaId}).pending`, "Dan has the request");
  await dan.eval(`openChat(realPeersById.get(${ritaId})), true`);
  await dan.waitFor(`document.getElementById("btn-ride-action").textContent === "Accept ride"`, "Accept ride button");
  await dan.click("btn-ride-action");
  await dan.waitFor(`state.ride && state.ride.status === "connected"`, "Dan in the ride");
  await rita.waitFor(`window.__held.length === 1`, "the ride's news reached Rita's phone (held back)");

  step("Rita taps Cancel: the server says the driver already accepted — no 'Request cancelled'");
  await rita.click("btn-endride");
  const reply = await rita.waitFor(`window.__cancelReply`, "the server's answer");
  check(reply === "accepted", "the answer: already accepted", reply);
  await sleep(300);
  const banner = await rita.eval(`document.getElementById("banner").textContent`);
  check(!banner.includes("Request cancelled"), "never 'Request cancelled'", banner);
  check(await rita.eval(`!!state.ride`), "her request isn't dropped");

  step("the news never reaches her phone: within seconds the app asks the server itself — Rita's in the ride");
  // (crash review 2026-11-14: "accepted" and then nothing — the ride's start
  // failed after all, or its news was lost — left the Cancel doing nothing)
  await rita.waitFor(`state.ride && state.ride.status === "connected"`, "Rita in the ride, from the server", 15000);
  check((await rita.eval(`window.__held.length`)) >= 1, "(the live news never got through)");
  await rita.eval(`(userChannel.trigger = window.__trigger, true)`);

  // (round S2 review, 2026-12-05) the other race: Dan DECLINES as she
  // cancels — her cancel finds nothing ("done: false"). Her request is gone:
  // "⏳ Waiting for the driver…" must not stay up (nothing redrew it, and the
  // decline's own news then found no request and said nothing)
  step("Dan declines as Rita cancels: her cancel finds nothing — no 'Waiting for the driver' left up");
  await rita.click("btn-endride");
  await rita.waitFor(`!state.ride`, "Rita: the ride over");
  await dan.waitFor(`!state.ride`, "Dan: the ride over");
  await goOnline(dan, { color: "Gray", make: "Honda", model: "Civic" });
  await sees(rita, danId);
  await openChatWith(rita, danId);
  await rita.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride button");
  await rita.click("btn-ride-action");
  await rita.waitFor(`state.ride && state.ride.status === "requested"`, "requested again");
  await rita.eval(`closeChat(), true`);
  await rita.eval(`(() => {
    window.__held2 = [];
    const t = window.__trigger;
    userChannel.trigger = (ev, ...a) => (ev === "request_declined" ? void window.__held2.push([ev, ...a]) : t(ev, ...a));
    window.__cancelReply = undefined;
    return true;
  })()`);
  await dan.waitFor(`realPeersById.get(${ritaId}).pending`, "Dan has it");
  await dan.eval(`openChat(realPeersById.get(${ritaId})), true`);
  await dan.waitFor(`!document.getElementById("btn-decline").classList.contains("hidden")`, "Dan: Decline");
  await dan.click("btn-decline");
  await rita.waitFor(`window.__held2.length === 1`, "the decline reached Rita's phone (held back)");
  // her Cancel's answer held too: the decline's news lands FIRST, its words
  // shown — then the answer ("nothing was there") must not wipe them
  // (round T2 review, 2026-12-05: the line redrawn over "can't take this one")
  await rita.eval(`(() => {
    const push = window.__origPushCR || userChannel.push.bind(userChannel);
    window.__origPushCR = push;
    userChannel.push = (ev, ...a) => {
      const p = push(ev, ...a);
      if (ev !== "cancel_request") return p;
      const real = p.receive.bind(p);
      p.receive = (status, cb) => (status === "ok" ? real("ok", (r) => ((window.__cancelReply = "ok"), (window.__okHeld = () => cb(r)))) : real(status, cb));
      return p;
    };
    return true;
  })()`);
  await rita.click("btn-endride");
  await rita.waitFor(`window.__cancelReply !== undefined && !!window.__okHeld`, "the server's answer (held)");
  await rita.eval(`(window.__held2.forEach(([ev, ...a]) => window.__trigger(ev, ...a)), true)`);
  await rita.waitFor(`!state.ride`, "her request gone (the decline's news)");
  await rita.eval(`(window.__okHeld(), true)`);
  await sleep(300);
  const after = await rita.banner();
  check(!after.includes("Waiting for"), "no 'Waiting for the driver' left up", after);
  check(after.includes("can't take this one"), "the decline's words kept — not wiped by the answer", after);
  await rita.eval(`(userChannel.push = window.__origPushCR, true)`);
  await rita.eval(`(userChannel.trigger = window.__trigger, true)`);
});
