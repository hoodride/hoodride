// Access changed (next batch, owner OK 2026-12-20): someone cut off — a
// ban, their account deleted, approvals turned on — is TOLD by the server
// before it closes the connection, so the app asks at once whether it may
// still connect and shows the right screen in seconds. Before, a cut off
// right after connecting (its pass under 5 s old) retried the old pass and
// reached its screen only after up to a minute (app.js socket.onError:
// against a whole city asking at once in an outage — that rule stays).
// Standard: the server says why it closes (websocket close guidance); a
// client never reconnects on a pass it was told is stale.
import { journey, step, check, server } from "./cdp.mjs";

// the app connected, its pass FRESH (under 5 s: the case that waited)
async function freshlyConnected(p, who) {
  await p.waitFor(`liveNow() && !!state.realUser`, `${who} connected`, 15000);
  const age = await p.eval(`Math.round(performance.now() - socketTokenAt)`);
  check(age < 4000, `${who}'s pass fresh (else this proves nothing)`, age);
  // (its age when the connection CLOSES — what the old rule went by; a
  // slow server step before it could age it past 5 s: review round N4)
  await p.eval(`(sessionStorage.removeItem("__ageAtClose"), socket.onClose(() => { if (!sessionStorage.getItem("__ageAtClose")) sessionStorage.setItem("__ageAtClose", String(Math.round(performance.now() - socketTokenAt))); }), true)`);
}
// the pass still fresh as the connection closed — else the old rule
// (a pass over 5 s: asked at once) would pass this step without the word
async function closedFresh(p, who) {
  const at = Number(await p.eval(`sessionStorage.getItem("__ageAtClose") || "NaN"`));
  check(at < 5000, `${who}: the pass under 5 s old as it closed (else this proves nothing)`, at);
}

const on = (id) => `document.getElementById(${JSON.stringify(id)}).classList.contains("active")`;

await journey("accesschanged: cut off right after connecting — the right screen in seconds", async (browser) => {
  step("Bo is banned seconds after his app connected: the sign-in screen within 10 s");
  const bo = await browser.person("BT-AcBo");
  const boId = await bo.id();
  await freshlyConnected(bo, "Bo");
  const t0 = Date.now();
  await server(`ban_user ${boId}`);
  await bo.waitFor(on("screen-login"), "Bo: signed out", 10000);
  // (timed at the screen itself — never the steps after it: round N5)
  const boTook = Date.now() - t0;
  await closedFresh(bo, "Bo");
  await bo.close();
  check(boTook < 10000, "in seconds, never a minute", boTook);

  // (review round N1 — AWS's backoff and jitter: many cut off at once —
  // approvals turned on — never ask for a pass at the same instant) the
  // ask after the word waits a random moment, up to a second: here the
  // longest (its random number pinned), still the right screen in seconds
  step("told, the app waits a random moment (up to a second) before asking — never all at once");
  const kim = await browser.person("BT-AcKim");
  const kimId = await kim.id();
  await freshlyConnected(kim, "Kim");
  // (kept across the reload to the sign-in screen: sessionStorage)
  await kim.eval(`(() => { Math.random = () => 0.99; sessionStorage.removeItem("__tokAt"); const f = window.fetch; window.fetch = function (u) { if (!sessionStorage.getItem("__tokAt") && String(u).includes("/api/socket_token")) sessionStorage.setItem("__tokAt", String(Date.now())); return f.apply(this, arguments); }; return true; })()`);
  // (the clock from the word itself — never before the server's own work,
  // which a slow run would count as the wait: review round N2)
  await kim.eval(`(userChannel.on("access_changed", () => sessionStorage.setItem("__toldAt", String(Date.now()))), true)`);
  await server(`ban_user ${kimId}`);
  await kim.waitFor(on("screen-login"), "Kim: signed out", 10000);
  const asked = Number(await kim.eval(`sessionStorage.getItem("__tokAt") || 0`));
  const told = Number(await kim.eval(`sessionStorage.getItem("__toldAt") || 0`));
  check(told > 0 && asked - told >= 800, "the ask came a random moment after the word (pinned near a second)", { gap: asked - told });
  await kim.close();

  // (review round N2 — single flight) a pass over 5 s old: the close's own
  // failed reconnect used to ask at once too — two asks each, a city's
  // worth at once. One ask: the timed one
  step("told, with an older pass: the close's own reconnect never asks first — the ask stays the timed one");
  const lou = await browser.person("BT-AcLou");
  const louId = await lou.id();
  await lou.waitFor(`liveNow() && !!state.realUser`, "Lou connected", 15000);
  await lou.eval(`new Promise((ok) => setTimeout(() => ok(true), 6000))`);
  check((await lou.eval(`Math.round(performance.now() - socketTokenAt)`)) > 5000, "Lou's pass over 5 s old (else this proves nothing)");
  // (the close's reconnect quick, the timed ask late: the order where the
  // reconnect's failure asked at once — unspread, a city's worth together)
  await lou.eval(`(() => { Math.random = () => 0.99; HoodSync.restartWait = () => 50; sessionStorage.removeItem("__tokAt"); const f = window.fetch; window.fetch = function (u) { if (!sessionStorage.getItem("__tokAt") && String(u).includes("/api/socket_token")) sessionStorage.setItem("__tokAt", String(Date.now())); return f.apply(this, arguments); }; return true; })()`);
  // (the clock from the word itself, not before the server's own work)
  await lou.eval(`(userChannel.on("access_changed", () => sessionStorage.setItem("__toldAt", String(Date.now()))), true)`);
  await server(`ban_user ${louId}`);
  await lou.waitFor(on("screen-login"), "Lou: signed out", 10000);
  const louGap = Number(await lou.eval(`sessionStorage.getItem("__tokAt") || 0`)) - Number(await lou.eval(`sessionStorage.getItem("__toldAt") || 0`));
  check(louGap >= 800, "the first ask a random moment after the word (pinned near a second) — never the reconnect's at once", louGap);
  await lou.close();

  // (review round N3) told, but still allowed — a rider when approvals turn
  // to Drivers only — and its one ask for a pass failing (a weak signal):
  // back on the pass it has, in seconds — never a minute "Reconnecting…"
  step("told, still allowed, its ask for a pass failing: back online in seconds on the pass it has");
  const max = await browser.person("BT-AcMax");
  const maxId = await max.id();
  await max.waitFor(`liveNow() && !!state.realUser`, "Max connected", 15000);
  const noPass = await max.failRequests("*/api/socket_token*");
  try {
    // (its timed ask at once — it fails, before the reconnect: else this
    // proves nothing)
    await max.eval(`(Math.random = () => 0, window.__closed = 0, socket.onClose(() => window.__closed++), true)`);
    await server(`cut_off ${maxId}`);
    // (closed — counted, not seen: it's back too fast to catch offline)
    await max.waitFor(`window.__closed > 0`, "Max closed", 10000);
    const t1 = Date.now();
    await max.waitFor(`liveNow()`, "Max back online", 15000);
    check(Date.now() - t1 < 15000, "back in seconds", Date.now() - t1);
    check(noPass.count() >= 1, "its ask for a pass did fail (else this proves nothing)", noPass.count());
  } finally {
    await noPass.stop();
  }
  await max.close();

  step("Dee's account is deleted seconds after her app connected: the sign-in screen within 10 s");
  const dee = await browser.person("BT-AcDee");
  const deeId = await dee.id();
  await freshlyConnected(dee, "Dee");
  await server(`delete_user ${deeId}`);
  await dee.waitFor(on("screen-login"), "Dee: signed out", 10000);
  await closedFresh(dee, "Dee");
  await dee.close();

  step("approvals turned on seconds after Ivy's app connected (never approved): her waiting screen within 10 s");
  const ivy = await browser.person("BT-AcIvy");
  await freshlyConnected(ivy, "Ivy");
  try {
    await server("approvals_mode everyone");
    await ivy.waitFor(on("screen-banned"), "Ivy: her waiting screen", 10000);
    await closedFresh(ivy, "Ivy");
    check((await ivy.eval(`document.getElementById("gate-title").textContent`)) === "Waiting for approval", "Ivy: Waiting for approval");
  } finally {
    await server("approvals_mode off");
  }
});
