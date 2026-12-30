// Every timer in the app's own scripts, and why it is (or needn't be)
// jittered (4c jitter audit, owner, 2026-11-26/30). Jitter is for waits
// that MANY phones could reach at the same moment — after a restart, an
// outage, a deploy — and then hit the server together (Google SRE ch. 22:
// "Always use randomized exponential backoff when scheduling retries";
// AWS Builders' Library: "consider adding some jitter to all timers,
// periodic jobs, and other delayed work"). A server's "wait X" is a
// minimum: any spread goes AFTER it, never before.
//
// A new timer fails this test until it is listed here with its kind:
//   jittered — calls the server; its wait is random (`via`: the code that
//              makes it so, found on the call or the lines after it)
//   own      — calls the server, but only after ONE person's own action
//              (a tap, a message): phones can't line up on it — `why`
//   local    — the screen only (banners, scrolling, the chat list's times)
//   plumbing — hands a timer function to a module (its timers are listed
//              in that module)
//   demo     — the pretend world (?demo=1): no server
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";

const DIR = new URL("../priv/static/", import.meta.url);
const VENDOR = /^(i18n-|maplibre|phoenix\.min|h3-js|bowser)|\.min\./;

// [file, text on the call's line, text on the next line, kind, via / why]
const TIMERS = [
  ["app.js", "setTimer: (f, ms) => setTimeout(f, ms),", "clearTimer", "plumbing", "the timers of the module it's handed to"],
  ["app.js", "bannerTimer = setTimeout(() => {", "bannerTimer = null;", "local", "a banner's time on screen"],
  ["app.js", "el.__fade = setTimeout(() => {", "el.classList.remove(\"closing\");", "local", "a closed sheet's fade (0.2 s), then what it was to do (the Requests list's rows cleared)"],
  ["app.js", "chip.__back = setTimeout(() => (chip.textContent = t(\"Copy\")), 1200);", "} else showToast(", "local", "a Copy's \"Copied ✓\" back to \"Copy\""],
  ["app.js", "requestsTimer = setInterval(() => requestsSheetOpen() && renderRequests(), 30000);", "}", "local", "the Requests list's \"5m\" ages, while it's open"],
  ["app.js", "setTimeout(r, 5000)", "} else {", "local", "sign-in's message stays a moment"],
  ["app.js", "setTimeout(r, 2000)", "}", "local", "sign-in's message stays a moment"],
  ["app.js", "setTimeout(() => {", "img.isConnected && img.src === fallback", "jittered", "HoodAvatarRetry.retryDelay"],
  ["app.js", "setTimeout(() => stop.abort(), DELETE_TIMEOUT_MS);", "try {", "local", "gives up waiting (no retry)"],
  // the same on the banned / waiting screen's own Delete account
  ["app.js", "setTimeout(() => stop.abort(), DELETE_TIMEOUT_MS);", "let res = null;", "local", "gives up waiting (no retry)"],
  ["app.js", "setTimeout(() => stop.abort(), API_TIMEOUT_MS);", "signal = stop.signal;", "local", "gives up waiting (no retry)"],
  ["app.js", "setTimeout: (fn, ms) => setTimeout(fn, ms),", "clearTimeout", "plumbing", "the map sync's timers (sync.js)"],
  ["app.js", "reloadRetry = setTimeout(softReload, HoodSync.reconnectBackoff", "return;", "jittered", "reconnectBackoff"],
  // (review round N1) "access changed": approvals turned on cuts off many
  // at once — each asks a random moment later (AWS's backoff and jitter)
  ["app.js", "accessAskTimer = setTimeout(() => {", "accessAskTimer = null;", "jittered", "Math.random() * ACCESS_CHANGED_SPREAD_MS"],
  ["app.js", 'if (reason === "busy") return void setTimeout(again', "again();", "jittered", "retry_ms"],
  ["app.js", "arrivedTimer = setTimeout(() => {", 'state.ride.status === "arrived"', "local", "the arrived banner"],
  ["app.js", "toastTimer = setTimeout(() => $(\"toast\").classList.add(\"hidden\"), 2000);", "}", "local", "a copy's word, 2 s on screen"],
  ["app.js", "reqNudgeWait = setTimeout(() => {", "reqNudgeWait = null;", "local", "the request form's \"Finding your location… If your browser asks, allow it\" after 5 s with no reading"],
  ["app.js", "reqFixWait = setTimeout(() => {", "reqFixWait = null;", "local", "the request form's \"Still finding where you are\" after 15 s waiting for a live reading"],
  // (a loop: its sends — pushDriverUpdate, pushRidePos — go out only when
  // HoodSendFilter says so: a new spot, or a jittered heartbeat)
  ["app.js", "setInterval(tick, 1500);", "refreshControls();", "jittered", "pushDriverUpdate", "tick"],
  ["app.js", "setInterval(refreshChatDistance, 30_000);", "", "local", "the chat's distance, redrawn"],
  ["app.js", "endTimer = setTimeout(disarmEndChat, 3000);", "return;", "local", "End chat's second tap, disarmed"],
  ["app.js", "setTimeout(() => {", "chatStick.resizeDone();", "local", "chat scrolling"],
  ["app.js", "setTimeout(() => {", "window.scrollTo(window.scrollX, y);", "local", "the viewport nudge"],
  ["app.js", "setTimeout(() => {", "const vv = window.visualViewport;", "local", "the viewport nudge"],
  ["app.js", "setInterval(() => {", 'if (state.chatView !== "list"', "local", "the chat list's times"],
  // ("got", store and forward 4b: its first send follows a message, or a
  // reload — which is spread itself; its retries are spread in sendGot)
  ["app.js", "gotTimer = setTimeout(sendGot, ms);", "}", "jittered", "spreadBackoff", "sendGot"],
  ["app.js", "const timer = setTimeout(() => stop.abort(), CHAT_LOAD_MS);", "", "local", "gives up waiting (no retry)"],
  ["app.js", "chatCountTimer = setTimeout(", "}", "local", "the character count"],
  ["app.js", "setTimeout(() => {", "the chat ended meanwhile (End chat, Block)", "demo", "a pretend reply"],
  ["app.js", "setTimeout(() => {", 'if (state.ride !== asked || state.ride.status !== "requested") return;', "demo", "a pretend driver accepts"],
  ["app.js", "setTimeout(() => {", "if (stillAsked()) softReload();", "jittered", "HoodSync.jittered"],
  ["app.js", "nobodyCheck = on ? setInterval(nearbyArrived, 1000)", "", "local", "find-nearest reads the map"],
  ["app.js", "foundCheck = setInterval(watchLook, 1000);", "}", "local", "find-nearest reads the map"],
  ["app.js", "if (mapOutOfSight()) return setTimeout(check, NEAR_HIDDEN_MS);", "", "local", "find-nearest reads the map"],
  ["app.js", "if (map.isMoving() || !answered()) return setTimeout(check, 100);", "", "local", "find-nearest reads the map"],
  ["app.js", "setTimeout(check, 100);", "};", "local", "find-nearest reads the map"],
  ["app.js", "setTimeout(check, 100);", "}", "local", "find-nearest reads the map"],
  ["app.js", "handPingTimer = setTimeout(() => {", "", "demo", "a pretend driver pings"],
  ["app.js", "demandTimer = setTimeout(() => {", "", "demo", "pretend riders"],
  ["app.js", "requestTimer = setTimeout(() => {", "", "demo", "a pretend request"],
  ["app.js", "setTimeout(() => {", "if (chats.has(rider) && rider.pending && !(state.ride && state.ride.peer === rider)) receiveMsg(rider, text);", "demo", "a pretend rider's message after her request's banner, while it still waits (rounds U4/W2/X2)"],
  ["app.js", "setInterval(() => forgetUnusedPeers(), PEER_QUIET_MS / 2);", "", "local", "forgets people no longer in use"],
  ["app.js", "return void setTimeout(() => settle(i + 1)", "", "jittered", "HoodSync.jittered"],
  // a report's resend: its answer lost, or refused for now (round 16)
  ["app.js", "setTimeout(() => sendReport(peer, payload, tries + 1)", "", "jittered", "HoodSync.jittered"],
  // the waiting-for-approval screen asks again every minute (Hoodride.Approvals)
  ["app.js", "gateTimer = setTimeout(", "", "jittered", "HoodSync.jittered"],
  ["loadcheck.js", "wait: (ms) => new Promise((r) => setTimeout(r, ms)),", "", "plumbing", "the page's reloads (at most 2, counted)"],
  ["locator.js", "setTimer = (fn, ms) => setTimeout(fn, ms),", "", "plumbing", "GPS: the phone only"],
  ["reveal_queue.js", "setTimer = setTimer || ((f, ms) => setTimeout(f, ms));", "", "plumbing", "its own wait: jittered below"],
  ["sw.js", "timer = setTimeout(r, NETWORK_WAIT_MS)", "", "local", "gives up waiting for the network (no retry)"],
  // (review round N6) the admin's car and hand: the same wait, then the app's own
  ["sw.js", "wait = setTimeout(r, NETWORK_WAIT_MS)", "", "local", "her car or hand: gives up waiting for the network (no retry)"],
  // an admin picture's upload: given up after the page's limit (round 25)
  ["admin.js", "var timer = setTimeout(function () {", "stop.abort();", "local", "gives up waiting (no retry)"],
  // the Today card's own refresh: every 60 s ±20%, only while seen (round 37)
  ["admin.js", "timer = setTimeout(function () {", "ask().then(schedule);", "jittered", "Math.random"],
  ["admin.js", "timer = setTimeout(function () {", "ask().then(function () {", "jittered", "Math.random"],
  // the Today card's ask given up after Limits.admin_stats_wait_ms (round 37)
  ["admin.js", "var giveUp = setTimeout(function () {", "stop.abort();", "local", "gives up waiting (no retry)"],
  // (owner, 2026-12-15: saves in place) a part's error said without
  // stopping the others; "Saved." fading from its corner; a save given up
  // after Limits.admin_save_ms — one admin's own tap each
  ["admin.js", "setTimeout(function () {", "throw e;", "local", "a part's error thrown on its own, the others started"],
  ["admin.js", "fade = setTimeout(function () {", "card.remove();", "local", "a toast's time in its corner"],
  ["admin.js", "var limit = setTimeout(function () {", "late = true;", "local", "gives up waiting (no retry)"],
  ["admin.js", "var limit = setTimeout(function () {", "if (stop) stop.abort();", "local", "a list's next batch: gives up waiting (a tap asks again)"],
  ["admin.js", "setTimeout(function () {", "clicked = false;", "local", "a click's mark, for the submit it makes (the same task)"],
  ["admin.js", "timer = setTimeout(run, slowLatin ? wait * 3 : wait);", "", "own", "People's search: the admin's own typing, once they pause"],
  ["admin.js", "var tooLong = setTimeout(function () {", "stop.abort();", "local", "People's search: gives up waiting (the next change asks again)"],
  // (wizard part 2) an update's steps: asked only by the admins watching an
  // update one of them began — a few at most, never the app's many phones;
  // less often while nothing changes, a 429 waited out as told
  ["admin.js", "timer = setTimeout(ask, ms || every);", "every = Math.min(Math.round(every * 1.5), most);", "own", "an update's steps: the admins watching an update they began (a few at most)"],
  ["admin.js", "setTimeout(look, 2000);", "});", "own", "the setup page's keys being saved: one person's page, asked again"],
  ["sync.js", "settleTimer = deps.setTimeout(flush, SETTLE_MS);", "", "own", "the map settling after the person's own pan or zoom"],
  ["sync.js", "retryTimer = deps.setTimeout(flush, ms);", "", "jittered", "retryIn"],
  ["sync.js", "deps.setTimeout(() => {", "if (joined && !inFlight && !retryPending) flush();", "jittered", "jittered(SAFETY_RESYNC_MS"],
];

// every set(Timeout|Interval)( in the app's own scripts, with what follows
function found() {
  const out = [];
  for (const file of readdirSync(DIR).filter((f) => f.endsWith(".js") && !VENDOR.test(f))) {
    const lines = readFileSync(new URL(file, DIR), "utf8").split("\n");
    lines.forEach((line, i) => {
      if (/\bset(Timeout|Interval)\(/.test(line))
        // (around: the call's own lines, and the few before — a wait
        // computed just above it)
        out.push({ file, n: i + 1, line: line.trim(), next: (lines[i + 1] || "").trim(), around: lines.slice(Math.max(0, i - 6), i + 6).join("\n"), all: lines });
    });
  }
  return out;
}

// (a next line of a brace or two — "}", "};" — must be exactly that)
const nextIs = (got, want) => (want === "" ? true : want.length <= 2 ? got === want : got.includes(want));
const matches = (t, [file, line, next]) => t.file === file && t.line.includes(line) && nextIs(t.next, next);

test("every timer in the app's scripts is listed, once", () => {
  for (const t of found()) {
    const hits = TIMERS.filter((e) => matches(t, e));
    assert.ok(hits.length > 0, `${t.file}:${t.n} not listed — add it to TIMERS with its kind: ${t.line}`);
    // (two alike — "setTimeout(check, 100)" — are told apart by the next line)
    assert.ok(new Set(hits.map((e) => e.join("|"))).size === 1, `${t.file}:${t.n} matches more than one entry`);
  }
  for (const e of TIMERS) assert.ok(found().some((t) => matches(t, e)), `listed but gone: ${e[0]} ${e[1]}`);
});

test("each timer that may reach the server together with other phones is jittered", () => {
  for (const t of found()) {
    const [, , , kind, via, fn] = TIMERS.find((e) => matches(t, e));
    if (kind !== "jittered") continue;
    // (the randomizing code on the call, or — a loop — in the function it runs)
    const where = fn ? t.all.join("\n").slice(t.all.join("\n").indexOf(`function ${fn}(`)) : t.around;
    assert.ok(where.includes(via), `${t.file}:${t.n} is listed as jittered, but ${via} isn't there: ${t.line}`);
  }
});

test("a server's 'wait X' is never cut short: spread only after it", () => {
  // (sync.js and reveal_queue.js: X + slack + random × spread)
  for (const f of ["sync.js", "reveal_queue.js"]) {
    const s = readFileSync(new URL(f, DIR), "utf8");
    assert.match(s, /retry_ms[^;\n]*\+\s*RETRY_SLACK_MS\s*\+\s*random\(\)\s*\*\s*RETRY_JITTER_MS/, f);
  }
});
