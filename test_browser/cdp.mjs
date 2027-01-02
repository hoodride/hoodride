// Browser journeys: a real browser drives the real app (owner, 2026-10-30).
// app.js is glue the Node tests can't load and the Elixir tests only read;
// these run it. No download: the Chrome-engine browser already on the
// machine (Microsoft Edge ships with Windows; BROWSER= picks another, e.g.
// Brave or Chrome), headless, in a throwaway profile, driven over its own
// debugging connection (the Chrome DevTools Protocol) with Node's built-in
// WebSocket. Run by test/browser/journeys_test.exs, which starts the app on
// its own port with the test database; BASE is that address.
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

export const BASE = process.env.BASE || "http://localhost:4100";
// the home cell's centre: the same block for everyone, so they see each other
export const HOME = { latitude: 40.7154, longitude: -74.0086 };

const CANDIDATES = [
  process.env.BROWSER,
  `${process.env["ProgramFiles(x86)"]}\\Microsoft\\Edge\\Application\\msedge.exe`,
  `${process.env.ProgramFiles}\\Microsoft\\Edge\\Application\\msedge.exe`,
  `${process.env.ProgramFiles}\\Google\\Chrome\\Application\\chrome.exe`,
  `${process.env.ProgramFiles}\\BraveSoftware\\Brave-Browser\\Application\\brave.exe`,
  "/usr/bin/google-chrome",
  "/usr/bin/chromium",
  "/usr/bin/microsoft-edge",
].filter(Boolean);

export function findBrowser() {
  const exe = CANDIDATES.find((p) => existsSync(p));
  if (!exe) throw new Error(`no Chrome-engine browser found (set BROWSER=): ${CANDIDATES.join(", ")}`);
  return exe;
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// ---- asking the test that started us to do something on the server ----
// (e.g. "new_build": as if a new version were deployed). One line out
// ("@@server <what>"), one line back ("ok", or why not).
let stdinLines = null;
function readStdin() {
  if (stdinLines) return;
  stdinLines = [];
  let buf = "";
  const waiting = [];
  process.stdin.setEncoding("utf8");
  process.stdin.on("data", (d) => {
    buf += d;
    let i;
    while ((i = buf.indexOf("\n")) >= 0) {
      const line = buf.slice(0, i).trim();
      buf = buf.slice(i + 1);
      waiting.length ? waiting.shift()(line) : stdinLines.push(line);
    }
  });
  stdinLines.next = () => (stdinLines.length ? Promise.resolve(stdinLines.shift()) : new Promise((r) => waiting.push(r)));
}

// The test that started us is on the other end of our stdin: when it's
// gone — stopped, crashed, timed out — the pipe closes. Then quit, and take
// the browser along: a crashed run's script and its headless browser kept
// running for hours, its pages reconnecting to every later test server
// (2026-11-07). (Run by hand in a terminal, stdin is the keyboard: no pipe.)
const browsersOpen = new Set();
// the browsers this script started and that still run (their process ids) —
// for test_js/journey_orphans.test.mjs
export const browserPids = () => [...browsersOpen].map((proc) => proc.pid);
// (Only once a journey runs: a file that merely imports this one — a Node
// test — must not start watching its own stdin.)
function watchTheTest() {
  if (process.stdin.isTTY) return;
  readStdin();
  process.stdin.on("end", () => {
    console.log("  the test that started this journey is gone: quitting");
    for (const proc of browsersOpen) {
      try {
        proc.kill();
      } catch (_) {}
    }
    process.exit(1);
  });
}

// …and one whose reply is an answer, not "ok" (diagnostics)
export async function serverAsk(what) {
  readStdin();
  console.log(`@@server ${what}`);
  return await stdinLines.next();
}

export async function server(what) {
  readStdin();
  console.log(`@@server ${what}`);
  const reply = await stdinLines.next();
  if (reply !== "ok") throw new Error(`the server couldn't ${what}: ${reply}`);
}

// ---- the steps, printed as they go: a failure shows where ----
let stepNo = 0;
// each step with the seconds since the script started: a journey near its
// 150 s limit shows which steps cost the time (requestdetails, 2026-12-09)
const scriptStart = Date.now();
export function step(text) {
  console.log(`  ${++stepNo}. ${text} [${Math.round((Date.now() - scriptStart) / 1000)} s]`);
}
export function check(ok, what, got) {
  if (!ok) throw new Error(`FAILED: ${what}${got === undefined ? "" : ` — got ${JSON.stringify(got)}`}`);
}

// ---- one debugging connection to the browser; pages are sessions on it ----
// (every call still unanswered, for a stuck journey's report: which call,
// with what, how long — 2026-11-14, a journey hung silently till its limit)
const unanswered = new Map();
function connect(url) {
  const ws = new WebSocket(url);
  let next = 0;
  const waiting = unanswered;
  const listeners = new Set();
  ws.onmessage = (ev) => {
    const msg = JSON.parse(ev.data);
    if (msg.id != null && waiting.has(msg.id)) {
      const { resolve, reject, method } = waiting.get(msg.id);
      waiting.delete(msg.id);
      msg.error ? reject(new Error(`${method}: ${msg.error.message}`)) : resolve(msg.result);
    } else if (msg.method) {
      for (const l of listeners) l(msg);
    }
  };
  const opened = new Promise((resolve, reject) => {
    ws.onopen = resolve;
    ws.onerror = () => reject(new Error("couldn't connect to the browser"));
  });
  return {
    opened,
    send(method, params = {}, sessionId) {
      const id = ++next;
      ws.send(JSON.stringify({ id, method, params, sessionId }));
      const what = `${method} ${JSON.stringify(params).slice(0, 160)}`;
      return new Promise((resolve, reject) => waiting.set(id, { resolve, reject, method, what, since: Date.now() }));
    },
    on: (f) => listeners.add(f),
    close: () => ws.close(),
  };
}

export async function launch() {
  const exe = findBrowser();
  const dir = mkdtempSync(join(tmpdir(), "hoodride-browser-"));
  const proc = spawn(
    exe,
    [
      "--headless=new",
      "--remote-debugging-port=0",
      `--user-data-dir=${dir}`,
      "--no-first-run",
      "--no-default-browser-check",
      "--disable-extensions",
      "--disable-sync",
      "--window-size=1280,900",
      // several people's pages share this browser, and only one is "in
      // front": Chrome slows the others — timers, drawing (a pulse's clock
      // stood at 0 ms for 3 s), the whole page under load. A real phone runs
      // the app in front. These four, as Puppeteer's launcher sets by default
      // (ChromeLauncher.ts defaultArgs), keep every page running (2026-11-02)
      "--disable-background-timer-throttling",
      "--disable-backgrounding-occluded-windows",
      "--disable-renderer-backgrounding",
      "--disable-ipc-flooding-protection",
      "about:blank",
    ],
    { stdio: "ignore" }
  );
  browsersOpen.add(proc);
  proc.on("exit", () => browsersOpen.delete(proc));
  // the browser writes its debugging port here once it listens
  const portFile = join(dir, "DevToolsActivePort");
  let port = null;
  for (let i = 0; i < 150 && !port; i++) {
    await sleep(100);
    // (Windows: the file can be locked while it's being written — try again)
    try {
      if (existsSync(portFile)) port = Number(readFileSync(portFile, "utf8").split("\n")[0]) || null;
    } catch (_) {}
  }
  if (!port) throw new Error(`the browser didn't start: ${exe}`);
  const { webSocketDebuggerUrl } = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
  const cdp = connect(webSocketDebuggerUrl);
  await cdp.opened;

  const people = [];
  return {
    // a person: their own browser profile (cookies, storage), signed in by
    // name, located at `at` (the browser's location, allowed; null: no
    // GPS signal yet)
    async person(name, at = HOME) {
      const p = await this.visitor(name, at);
      await p.signIn();
      return p;
    },
    // someone not signed in (yet): their own profile, located, on a blank page
    async visitor(name, at = HOME) {
      const { browserContextId } = await cdp.send("Target.createBrowserContext", { disposeOnDetach: true });
      const { targetId } = await cdp.send("Target.createTarget", { url: "about:blank", browserContextId });
      const { sessionId } = await cdp.send("Target.attachToTarget", { targetId, flatten: true });
      const p = page(cdp, sessionId, name, browserContextId);
      // the location permission for this person: "granted", "prompt" (asks:
      // a headless browser answers its own question "blocked"), "denied"
      p.locationPermission = (setting) =>
        cdp.send("Browser.setPermission", { permission: { name: "geolocation" }, setting, origin: BASE, browserContextId });
      await cdp.send("Page.enable", {}, sessionId);
      await cdp.send("Runtime.enable", {}, sessionId);
      await cdp.send("Browser.grantPermissions", { permissions: ["geolocation"], origin: BASE, browserContextId });
      if (at) await p.locate(at);
      else await p.noSignal();
      // done with this person: their page and profile closed (a slow machine
      // with five pages open timed out — owner, 2026-10-31); their page
      // errors so far still count
      p.close = async () => {
        await cdp.send("Target.disposeBrowserContext", { browserContextId });
        const { targetInfos } = await cdp.send("Target.getTargets");
        if (targetInfos.some((t) => t.targetId === targetId)) throw new Error(`${name}: the page didn't close`);
      };
      // another tab of this same browser profile — the same cookies and
      // storage, so the same sign-in (one account per tab, 2026-11-08).
      // Closed on its own; p.close() closes the whole profile, both tabs.
      p.openSameProfileTab = async (tabName = `${name} (tab 2)`, where = at) => {
        const t = await cdp.send("Target.createTarget", { url: "about:blank", browserContextId });
        const s = await cdp.send("Target.attachToTarget", { targetId: t.targetId, flatten: true });
        const q = page(cdp, s.sessionId, tabName, browserContextId);
        q.locationPermission = p.locationPermission;
        await cdp.send("Page.enable", {}, s.sessionId);
        await cdp.send("Runtime.enable", {}, s.sessionId);
        if (where) await q.locate(where);
        else await q.noSignal();
        q.close = () => cdp.send("Target.closeTarget", { targetId: t.targetId });
        people.push(q);
        return q;
      };
      people.push(p);
      return p;
    },
    async close() {
      try {
        await cdp.send("Browser.close");
      } catch (_) {}
      cdp.close();
      proc.kill();
      await sleep(300);
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_) {}
    },
    // page errors anywhere (uncaught exceptions, console.error)
    errors: () => people.flatMap((p) => p.errors.map((e) => `${p.name}: ${e}`)),
  };
}

// a wait that ran out says where this person's app stood: its screen and
// its live connection (intermittent failures at the start, 2026-11-01)
const WHY = `(() => ({
  screen: [...document.querySelectorAll(".screen.active")].map((s) => s.id),
  realUser: typeof state === "object" ? (state.realUser ? state.realUser.id : false) : "no state",
  live: typeof liveNow === "function" ? liveNow() : "no liveNow",
  socket: typeof socket === "object" && socket ? socket.connectionState() : "no socket",
  channel: typeof userChannel === "object" && userChannel ? userChannel.state : "no channel",
  // a join stuck "joining" (2026-11-02): how often it tried, its last answer
  joinTries: typeof userChannel === "object" && userChannel && userChannel.rejoinTimer ? userChannel.rejoinTimer.tries : null,
  joinReply: typeof userChannel === "object" && userChannel && userChannel.joinPush ? userChannel.joinPush.receivedResp : null,
  world: typeof worldChannel === "object" && worldChannel ? worldChannel.state : "no world",
  pageMs: Math.round(performance.now()),
  banner: document.getElementById("banner")?.textContent || "",
  moved: !!document.getElementById("session-moved"),
}))()`;

function page(cdp, sessionId, name, browserContextId) {
  // the profile's offline workers (sw.js): their own network, cut with the page's
  const workers = new Map();
  // the network conditions of every offline worker of this person's profile
  // (attached as found: a stopped worker starts afresh on the next request)
  const workersNetwork = async (conditions) => {
    const { targetInfos } = await cdp.send("Target.getTargets");
    for (const t of targetInfos) {
      if (t.type !== "service_worker" || t.browserContextId !== browserContextId) continue;
      try {
        if (!workers.has(t.targetId)) {
          const { sessionId: ws } = await cdp.send("Target.attachToTarget", { targetId: t.targetId, flatten: true });
          workers.set(t.targetId, ws);
          await cdp.send("Network.enable", {}, ws);
        }
        await cdp.send("Network.emulateNetworkConditions", conditions, workers.get(t.targetId));
      } catch (_) {
        // (a worker that just stopped: its session gone — found again next try)
        workers.delete(t.targetId);
      }
    }
  };
  const errors = [];
  let loads = 0;
  cdp.on((msg) => {
    if (msg.sessionId !== sessionId) return;
    if (msg.method === "Page.loadEventFired") loads++;
    // (where it came from too: a bare "Error" alone can't be traced)
    if (msg.method === "Runtime.exceptionThrown") {
      const d = msg.params.exceptionDetails;
      const what = d.exception?.description || d.text;
      const at = d.url ? ` @ ${d.url.replace(/^https?:\/\/[^/]+/, "")}:${d.lineNumber}:${d.columnNumber}` : "";
      const top = (d.stackTrace?.callFrames || []).slice(0, 4).map((f) => `${f.functionName || "?"} ${f.url.replace(/^https?:\/\/[^/]+/, "")}:${f.lineNumber}`).join(" < ");
      errors.push(`${what} [${d.text}]${at}${top ? " :: " + top : ""}`);
    }
    if (msg.method === "Runtime.consoleAPICalled" && msg.params.type === "error") {
      const f = msg.params.stackTrace?.callFrames?.[0];
      const at = f ? ` @ ${f.url.replace(/^https?:\/\/[^/]+/, "")}:${f.lineNumber}` : "";
      errors.push(msg.params.args.map((a) => a.value ?? a.description).join(" ") + at);
    }
  });
  const send = (m, p) => cdp.send(m, p, sessionId);

  const p = {
    name,
    errors,
    // run JS in the page (awaits a promise); the value comes back
    async eval(expression) {
      const r = await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
      if (r.exceptionDetails) throw new Error(`${name}: ${r.exceptionDetails.exception?.description || r.exceptionDetails.text}\n  in: ${expression}`);
      return r.result.value;
    },
    // until `expression` is truthy (checked every 100 ms) → its value
    async waitFor(expression, what, ms = 10000) {
      const until = Date.now() + ms;
      let last;
      for (;;) {
        try {
          last = await p.eval(expression);
          if (last) return last;
        } catch (e) {
          last = String(e.message).split("\n")[0];
        }
        if (Date.now() > until) {
          const why = await p.eval(WHY).catch((x) => String(x.message).split("\n")[0]);
          throw new Error(`FAILED (${name}, ${ms} ms): ${what} — last: ${JSON.stringify(last)}\n  why: ${JSON.stringify(why)}`);
        }
        await sleep(100);
      }
    },
    async goto(url) {
      const before = loads;
      await send("Page.navigate", { url });
      await p.waitForLoad(before);
      await p.phoneAsked();
      if (!p.demoAsksCar) await p.demoCar();
    },
    // the demo asks for a car and payments at the first Go online, as the
    // real app does (owner, 2026-12-08) — set already for the journeys
    // looking at something else, as the real test drivers' are; a journey
    // testing the asks sets demoAsksCar. Kept on the page: set at every load
    async demoCar() {
      await p
        .eval(`(() => {
          if (typeof DEMO === "undefined" || !DEMO || typeof state === "undefined" || state.myCar) return true;
          state.myCar = HoodCar.tidy({ color: "Gray", make: "Honda", model: "Civic" });
          // (picked as a driver picks it: the offered word, in the page's
          // language — a tag shows as written: "Cash" read as English left
          // in a made-up language, the languages journey)
          state.myPayments = [PAY_WORDS.Cash()];
          if (typeof renderCarNote === "function") renderCarNote();
          if (typeof renderPayNote === "function") renderPayNote();
          return true;
        })()`)
        .catch(() => {});
    },
    // a driver's one-time "Add your phone number?" (owner, 2026-12-03) is
    // answered already for every test person — it pops up at the first Go
    // online, over what the journey looks at. phoneask.mjs takes it back
    // (askPhoneAgain) to test it. The demo keeps it on the page: set again
    // at every load
    async phoneAsked() {
      await p
        .eval(`(() => {
          if (typeof DEMO !== "undefined" && DEMO && typeof demoPhoneAsked !== "undefined") demoPhoneAsked = true;
          if (typeof state !== "undefined" && state.realUser) localStorage.setItem("hoodride_phoneasked_" + state.realUser.id, "1");
          return true;
        })()`)
        .catch(() => {});
    },
    async askPhoneAgain() {
      await p.eval(`(() => {
        if (typeof DEMO !== "undefined" && DEMO) demoPhoneAsked = false;
        else localStorage.removeItem("hoodride_phoneasked_" + state.realUser.id);
        return true;
      })()`);
    },
    // a phone-sized view (CSS pixels, drawn at `scale`) — for the README's
    // picture (test_browser/screenshot.mjs)
    // (a phone's scrollbars lie over the page and take no width — a
    // desktop's took ~15 px when a page grew past the screen, which no phone
    // does: round 8)
    async phone(width, height, scale = 2) {
      // (hidden first: the size's own resize already a phone's width)
      await send("Emulation.setScrollbarsHidden", { hidden: true });
      await send("Emulation.setDeviceMetricsOverride", { width, height, deviceScaleFactor: scale, mobile: true });
    },
    // a desktop-sized window (CSS pixels) — the admin panel's layout
    // (journey `admin`); `normalView()` puts the window back
    async desktop(width, height) {
      await send("Emulation.setDeviceMetricsOverride", { width, height, deviceScaleFactor: 1, mobile: false });
      await send("Emulation.setScrollbarsHidden", { hidden: false });
    },
    async normalView() {
      await send("Emulation.clearDeviceMetricsOverride", {});
      await send("Emulation.setScrollbarsHidden", { hidden: false });
    },
    // this page's time zone (IANA id, e.g. "America/Los_Angeles"; "" puts
    // the machine's back) — dates shown in the reader's own zone (admin
    // dates: owner, 2026-12-12)
    async timeZone(id) {
      await send("Emulation.setTimezoneOverride", { timezoneId: id });
    },
    // this page as another device: what it says it is, and its touchscreen
    // the languages this browser asks pages for ("ar,en;q=0.5"), from the
    // next load on
    async speaks(acceptLanguage) {
      const { result } = await send("Runtime.evaluate", { expression: "navigator.userAgent", returnByValue: true });
      await send("Emulation.setUserAgentOverride", { userAgent: result.value, acceptLanguage });
    },
    // (touch points; none = a desktop's) — for phones-and-tablets-only
    // (HoodDevice: journey `desktopqr`). Before goto: the next load sees it
    async asDevice({ userAgent, touchPoints = 0 }) {
      await send("Emulation.setUserAgentOverride", { userAgent });
      await send("Emulation.setTouchEmulationEnabled", { enabled: touchPoints > 0, maxTouchPoints: Math.max(touchPoints, 1) });
    },
    // hold back every request whose address matches `urlPattern` (Chrome's
    // wildcards: *) for `ms`, then let it through — to see what a slow
    // network does (e.g. the map server's fonts)
    async delayRequests(urlPattern, ms) {
      await send("Fetch.enable", { patterns: [{ urlPattern }] });
      cdp.on((msg) => {
        if (msg.sessionId !== sessionId || msg.method !== "Fetch.requestPaused") return;
        setTimeout(() => send("Fetch.continueRequest", { requestId: msg.params.requestId }).catch(() => {}), ms);
      });
    },
    // hold every request whose address matches `urlPattern` (Chrome's
    // wildcards: *) — no answer at all, as on a connection that died
    // silently — until `release()`; `count()`: how many have been held
    // (owner, 2026-11-13: a request with no time limit left the app stuck)
    // (one pattern, or several at once — each Fetch.enable replaces the
    // last one's patterns, so two holds can't run side by side; count(start)
    // counts only the requests whose address starts so)
    async holdRequests(urlPatterns) {
      let done = false;
      const urls = [];
      const paused = [];
      const patterns = [].concat(urlPatterns).map((urlPattern) => ({ urlPattern }));
      await send("Fetch.enable", { patterns });
      // (released: this one stops listening — a later hold's requests are
      // that hold's, never let through by this one)
      cdp.on((msg) => {
        if (done || msg.sessionId !== sessionId || msg.method !== "Fetch.requestPaused") return;
        urls.push(msg.params.request.url);
        paused.push(msg.params.requestId);
      });
      return {
        count: (start = "") => urls.filter((u) => u.startsWith(start)).length,
        async release() {
          done = true;
          // (one the page gave up on is gone: continuing it fails, harmlessly)
          for (const id of paused.splice(0)) await send("Fetch.continueRequest", { requestId: id }).catch(() => {});
          await send("Fetch.disable", {}).catch(() => {});
        },
        // (the ones held: failed now, as a dropped connection — round 9)
        async fail() {
          done = true;
          for (const id of paused.splice(0)) await send("Fetch.failRequest", { requestId: id, errorReason: "ConnectionReset" }).catch(() => {});
          await send("Fetch.disable", {}).catch(() => {});
        },
      };
    },
    // answer requests in the browser itself, never reaching the network:
    // `rules` = [{ urlPattern (Chrome's wildcards: *), status, headers:
    // {name: value}, body }] — e.g. Google's sign-in as a redirect to its
    // real address and that address as a plain page (no Google in tests).
    // `seen(start)`: the requests answered whose address starts so;
    // `stop()`: all go through again
    async answerRequests(rules) {
      let done = false;
      const urls = [];
      const match = (url, p) => new RegExp("^" + p.split("*").map((s) => s.replace(/[.?+^$()[\]{}|\\]/g, "\\$&")).join(".*") + "$").test(url);
      await send("Fetch.enable", { patterns: rules.map((r) => ({ urlPattern: r.urlPattern })) });
      cdp.on((msg) => {
        if (done || msg.sessionId !== sessionId || msg.method !== "Fetch.requestPaused") return;
        const { requestId, request } = msg.params;
        const rule = rules.find((r) => match(request.url, r.urlPattern));
        if (!rule) return send("Fetch.continueRequest", { requestId }).catch(() => {});
        urls.push(request.url);
        send("Fetch.fulfillRequest", {
          requestId,
          responseCode: rule.status,
          responseHeaders: Object.entries(rule.headers || {}).map(([name, value]) => ({ name, value })),
          body: Buffer.from(rule.body || "").toString("base64"),
        }).catch(() => {});
      });
      return {
        seen: (start = "") => urls.filter((u) => u.startsWith(start)).length,
        async stop() {
          done = true;
          await send("Fetch.disable", {}).catch(() => {});
        },
      };
    },
    // one file that doesn't arrive (owner, 2026-11-19: one phone's
    // sendfilter.js never did, and the app broke): every request matching
    // `urlPattern` (Chrome's wildcards: *) FAILS, as a dropped connection —
    // the first `times` of them (Infinity: always), then they go through.
    // Past the offline worker (sw.js), straight to the network: what it
    // would answer from its saved copies isn't this test's. `count()`: how
    // many failed; `stop()`: they all go through again
    async failRequests(urlPattern, times = Infinity) {
      let failed = 0;
      let done = false;
      await send("Network.enable");
      await send("Network.setBypassServiceWorker", { bypass: true });
      await send("Fetch.enable", { patterns: [{ urlPattern }] });
      cdp.on((msg) => {
        // (stopped: quiet — another rule's interception, set after it,
        // answers its own paused requests alone: owner, 2026-12-15)
        if (done || msg.sessionId !== sessionId || msg.method !== "Fetch.requestPaused") return;
        const id = msg.params.requestId;
        if (failed < times) {
          failed++;
          send("Fetch.failRequest", { requestId: id, errorReason: "ConnectionFailed" }).catch(() => {});
        } else send("Fetch.continueRequest", { requestId: id }).catch(() => {});
      });
      return {
        count: () => failed,
        async stop() {
          done = true;
          await send("Fetch.disable", {}).catch(() => {});
          // (the offline worker back in the way too — a later step on this
          // page sees what a phone sees: review round N6)
          await send("Network.setBypassServiceWorker", { bypass: false }).catch(() => {});
        },
      };
    },
    // (round B5 — Playwright's request assertions) every POST the page
    // sends, counted as it LEAVES (fetch or a plain form submit alike) —
    // "nothing sent" checked by the request itself, never by waiting for a
    // landing a busy PC could make late. `count()`, `stop()`
    async countPosts(urlPart = "") {
      let posts = 0;
      let done = false;
      await send("Network.enable");
      cdp.on((msg) => {
        if (done || msg.sessionId !== sessionId || msg.method !== "Network.requestWillBeSent") return;
        const r = msg.params.request;
        if (r.method === "POST" && r.url.includes(urlPart)) posts++;
      });
      return {
        count: () => posts,
        stop() {
          done = true;
        },
      };
    },
    // one file that arrives BROKEN (owner, 2026-11-19): the first `times`
    // requests matching `urlPattern` answered "200 OK" with `body` instead
    // — empty, cut off, anything — then the real file. Past the offline
    // worker, as failRequests. `count()`, `stop()` as there
    // (`headers`: more response headers — e.g. our year-long cache, to see
    // a broken copy kept by the browser)
    // (`opts`: { status, type } — a 404 JSON answer, say; else 200 JavaScript)
    async answerWith(urlPattern, body, times = Infinity, headers = [], opts = {}) {
      let answered = 0;
      let done = false;
      await send("Network.enable");
      await send("Network.setBypassServiceWorker", { bypass: true });
      await send("Fetch.enable", { patterns: [{ urlPattern }] });
      cdp.on((msg) => {
        if (msg.sessionId !== sessionId || msg.method !== "Fetch.requestPaused") return;
        const id = msg.params.requestId;
        if (!done && answered < times) {
          answered++;
          send("Fetch.fulfillRequest", {
            requestId: id,
            responseCode: opts.status || 200,
            responseHeaders: [{ name: "content-type", value: opts.type || "text/javascript" }, ...headers],
            body: Buffer.from(body, "utf8").toString("base64"),
          }).catch(() => {});
        } else send("Fetch.continueRequest", { requestId: id }).catch(() => {});
      });
      return {
        count: () => answered,
        async stop() {
          done = true;
          await send("Fetch.disable", {}).catch(() => {});
          // (as failRequests: the offline worker back in the way — round N7)
          await send("Network.setBypassServiceWorker", { bypass: false }).catch(() => {});
        },
      };
    },
    // how many times this page has loaded (each reload one more)
    loads: () => loads,
    // hold every ANSWER whose address matches `urlPattern` — the server has
    // already answered, the page doesn't have it yet — until `release()`:
    // something can happen in between (a chat ending while a page of older
    // chats is on its way). `count()`: how many held
    // (one pattern, or several; `count(part)` / `release(part)`: only those
    // whose address contains `part` — the rest stay held. `release()`: all,
    // and holding ends)
    async holdResponses(urlPatterns) {
      let done = false;
      const paused = [];
      // (a probe: Chrome can answer Fetch.enable before the page's loaders
      // use it — a request soon after slipped past, asked and answered but
      // never held: the page-2 mystery's trace, 2026-12-08. Held only once
      // a probe of our own is caught — answered here, never the server)
      // (under /api/: the service worker steps aside there — sw.js)
      const PROBE = "/api/__hold_probe";
      let probeCaught = false;
      // (the probe's own network life when it isn't caught — sent at all?
      // answered by the server? — says which: the page stuck, or the
      // interception not live; 4th sighting, 2026-12-09, only knew "not
      // caught" — 2026-12-10)
      const probeNet = { sent: 0, answered: [], failed: 0 };
      const probeIds = new Set();
      await send("Network.enable");
      await send("Fetch.enable", {
        patterns: [].concat(urlPatterns).map((urlPattern) => ({ urlPattern, requestStage: "Response" })).concat([{ urlPattern: `*${PROBE}*`, requestStage: "Request" }]),
      });
      // what the browser's own network saw of matching requests — sent,
      // answered, finished — beside what was held: a hold that "got 0"
      // tells whether the app never asked, the answer never came, or it
      // came and wasn't held (2026-11-23: two such failures, causes unknown)
      const globs = [].concat(urlPatterns).map((g) => new RegExp("^" + g.replace(/[.+^${}()|[\]\\]/g, "\\$&").replace(/\*/g, ".*").replace(/\?/g, ".?") + "$"));
      // (Chrome's own matching above: `*` any run, `?` ZERO or one
      // character — base::MatchPattern — over the whole URL)
      const seen = new Map();
      const t0 = Date.now();
      cdp.on((msg) => {
        if (done || msg.sessionId !== sessionId) return;
        if (msg.method === "Fetch.requestPaused" && msg.params.request.url.includes(PROBE)) {
          probeCaught = true;
          send("Fetch.fulfillRequest", { requestId: msg.params.requestId, responseCode: 204, responseHeaders: [] }).catch(() => {});
          return;
        }
        if (msg.method === "Fetch.requestPaused") {
          paused.push({ id: msg.params.requestId, url: msg.params.request.url });
          // (by Chrome's own id for it — the same as its Network events';
          // by URL only as a fallback: a retry of the same URL marked the
          // first, failed try as the one held — review, 2026-11-23)
          const s = seen.get(msg.params.networkId) || [...seen.values()].find((r) => r.url === msg.params.request.url && !r.held);
          if (s) s.held = Date.now() - t0;
          return;
        }
        const id = msg.params && msg.params.requestId;
        if (msg.method === "Network.requestWillBeSent" && msg.params.request.url.includes(PROBE)) {
          probeNet.sent++;
          probeIds.add(id);
          return;
        }
        if (probeIds.has(id)) {
          if (msg.method === "Network.responseReceived") probeNet.answered.push(msg.params.response.status);
          else if (msg.method === "Network.loadingFailed") probeNet.failed++;
          return;
        }
        if (msg.method === "Network.requestWillBeSent" && globs.some((g) => g.test(msg.params.request.url)))
          seen.set(id, { url: msg.params.request.url, sent: Date.now() - t0, from: msg.params.initiator && msg.params.initiator.type });
        else if (msg.method === "Network.responseReceived" && seen.has(id))
          Object.assign(seen.get(id), { status: msg.params.response.status, answered: Date.now() - t0, fromWorker: !!msg.params.response.fromServiceWorker });
        else if (msg.method === "Network.loadingFinished" && seen.has(id)) seen.get(id).finished = Date.now() - t0;
        else if (msg.method === "Network.loadingFailed" && seen.has(id)) seen.get(id).failed = msg.params.errorText;
      });
      // …the probe, until caught (a few tries). Not caught in 15 s (once,
      // under a full precommit's load — chatolder2, 2026-12-08; three runs
      // after it, caught at once): the hold goes on as it did before the
      // probe, and its trace says so — a "held — got 0" then tells whether
      // interception was live
      const probeUntil = Date.now() + 15000;
      for (let n = 1; !probeCaught && Date.now() < probeUntil; n++) {
        await send("Runtime.evaluate", { expression: `fetch("${PROBE}?${n}").catch(() => {}), true` }).catch(() => {});
        const tryUntil = Date.now() + 500;
        while (!probeCaught && Date.now() < tryUntil) await new Promise((r) => setTimeout(r, 20));
      }
      // (read when the trace is printed: what came of the probes by then)
      const probeNote = () => (probeCaught ? [] : [{ probe: "not caught in 15 s — interception may not have been live", probeNet }]);
      return {
        count: (part = "") => paused.filter((r) => r.url.includes(part)).length,
        // (ms since the hold began: sent, answered, held, finished, failed)
        trace: () => [...probeNote(), ...seen.values()],
        // until `n` answers are held (or `ms` pass) → how many are. A
        // request is held when its ANSWER comes: the test server's one
        // database connection can keep it waiting its turn ~10 s or more
        // (DBConnection aims at queue_target, 5 s, and doubles it once its
        // queue stays slow for a whole queue_interval, 10 s) — a 5 s wait
        // failed once in a batch (chatreload, 2026-11-23: the app had asked
        // at once; with the database held busy 6 s on purpose, the server
        // answered in 6 s and the old wait missed it)
        async arrived(n = 1, ms = 20000) {
          const until = Date.now() + ms;
          while (paused.length < n && Date.now() < until) await new Promise((r) => setTimeout(r, 50));
          return paused.length;
        },
        async release(part) {
          const go = part === undefined ? paused.splice(0) : paused.filter((r) => r.url.includes(part));
          for (const r of go) {
            if (part !== undefined) paused.splice(paused.indexOf(r), 1);
            await send("Fetch.continueRequest", { requestId: r.id }).catch(() => {});
          }
          if (part === undefined) {
            done = true;
            await send("Fetch.disable", {}).catch(() => {});
          }
        },
      };
    },
    // a recording: every frame as Chrome paints it (JPEG bytes, and its time
    // in seconds) to `onFrame`, until the function this returns is called —
    // for videos of the app (screenshots are too slow to catch a zoom)
    async screencast(onFrame) {
      let on = true;
      cdp.on((msg) => {
        if (!on || msg.sessionId !== sessionId || msg.method !== "Page.screencastFrame") return;
        onFrame(Buffer.from(msg.params.data, "base64"), msg.params.metadata.timestamp);
        send("Page.screencastFrameAck", { sessionId: msg.params.sessionId }).catch(() => {});
      });
      await send("Page.startScreencast", { format: "jpeg", quality: 90, everyNthFrame: 1 });
      return async () => {
        on = false;
        await send("Page.stopScreencast", {});
      };
    },
    // the page as a PNG (bytes)
    async screenshot() {
      const { data } = await send("Page.captureScreenshot", { format: "png" });
      return Buffer.from(data, "base64");
    },
    async reload() {
      const before = loads;
      await send("Page.reload", {});
      await p.waitForLoad(before);
      await p.phoneAsked();
      if (!p.demoAsksCar) await p.demoCar();
    },
    async waitForLoad(before) {
      const until = Date.now() + 15000;
      while (loads === before) {
        if (Date.now() > until) {
          // slow or stuck? how far it got, and what it still waits for
          // (2 in 10 runs under load, 2026-11-02)
          const how = await p
            .eval(`JSON.stringify({ url: location.pathname, state: document.readyState, pageMs: Math.round(performance.now()), files: performance.getEntriesByType("resource").length, unfinished: performance.getEntriesByType("resource").filter((r) => !r.responseEnd).map((r) => r.name.split("/").pop()) })`)
            .catch((x) => "no answer: " + String(x.message).split("\n")[0]);
          throw new Error(`${name}: the page didn't load — ${how}`);
        }
        await sleep(50);
      }
    },
    async locate({ latitude, longitude, accuracy = 10 }) {
      await send("Emulation.setGeolocationOverride", { latitude, longitude, accuracy });
    },
    // no position (no GPS signal: "position unavailable") — a waiting tap
    // keeps waiting until locate() gives one again
    async noSignal() {
      await send("Emulation.setGeolocationOverride", {});
    },
    // an error this test caused on purpose: it must have been logged (the
    // app reports it, never hides it) — then it isn't a failure
    async expectError(text) {
      const i = p.errors.findIndex((e) => e.includes(text));
      check(i >= 0, `${name}: the expected error logged ("${text}")`, p.errors);
      p.errors.splice(i, 1);
    },
    // the phone's "Reduce motion" setting on / off
    async reduceMotion(on) {
      await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-reduced-motion", value: on ? "reduce" : "" }] });
    },
    // the device's dark or light appearance ("dark" | "light"; "" — as it was)
    async colorScheme(scheme) {
      await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: scheme }] });
    },
    // the dev sign-in (local only), then the app, connected
    async signIn() {
      await p.goto(`${BASE}/privacy`);
      const ok = await p.eval(
        `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}})}).then(r => r.ok)`
      );
      check(ok, `${name}: dev sign-in`);
      // (the one-time number ask answered for this account: phoneAsked)
      await p.eval(`fetch("/api/me").then((r) => r.json()).then((b) => (localStorage.setItem("hoodride_phoneasked_" + b.user.id, "1"), true))`);
      // a new account: the Terms first ("I agree"), then the map
      await p.goto(`${BASE}/`);
      await p.waitFor(
        `document.getElementById("screen-terms").classList.contains("active") || (typeof liveNow === "function" && liveNow() && !!state.realUser)`,
        "the Terms or the app",
        15000
      );
      if (await p.eval(`document.getElementById("screen-terms").classList.contains("active")`)) {
        await p.click("btn-agree");
      }
      // straight on, as a quick refresh: the page just left may still be
      // joining as this one joins — the newer must win, never both told
      // "opened on another device" (2026-11-01, HoodrideWeb.UserChannel)
      await p.open();
    },
    // open the app and wait until it's connected
    async open() {
      await p.goto(`${BASE}/`);
      // the journeys run the minified app (what production runs)
      if (!(await p.eval(`fetch(document.querySelector("script[src^=\\"app.js\\"]").src).then((r) => r.headers.get("x-minified") === "1")`)))
        throw new Error(`${name}: app.js isn't the minified one`);
      // …and its stylesheet too (comments out, as at deploy — owner, 2026-11-02)
      if (!(await p.eval(`fetch(document.querySelector("link[href^=\\"styles.css\\"]").href).then((r) => r.headers.get("x-minified") === "1")`)))
        throw new Error(`${name}: styles.css isn't the minified one`);
      await p.waitFor(`typeof liveNow === "function" && liveNow() && !!state.realUser`, "the app connected", 15000);
      await p.phoneAsked();
    },
    // this person's account id
    id: () => p.eval("state.realUser.id"),
    // (an icon picture reads as its emoji — app.mjs SHOWN)
    banner: () => p.eval(`(() => { const b = document.getElementById("banner"); return b.classList.contains("hidden") ? "" : [...b.childNodes].map((n) => n.nodeType === 3 ? n.textContent : n.dataset && n.dataset.emoji ? n.dataset.emoji + " " : "").join(""); })()`),
    // (Request ride opens the request's form — owner, 2026-12-04: for every
    // journey but those testing the form (p.formByHand), it's filled with a
    // destination and sent at once, as the old one-tap request was)
    click: async (id) => {
      await p.eval(`document.getElementById(${JSON.stringify(id)}).click(), true`);
      if (id === "btn-ride-action" && !p.formByHand)
        await p.eval(`(() => {
          const form = document.getElementById("req-sheet");
          if (!form || form.classList.contains("hidden")) return true;
          document.getElementById("req-dest-text").value = "BT destination";
          form.requestSubmit();
          return true;
        })()`);
      return true;
    },
    // a real mouse click at a point on the page (e.g. on the map)
    // a real mouse drag from one point to another (as a finger drags the map)
    // a finger put down (no move yet) — and lifted, later, by release()
    // a mouse's double-click at (x, y): two clicks, the second counted as
    // the double — as the browser gets them from a person
    async doubleClick(x, y) {
      for (const clickCount of [1, 2]) {
        await send("Input.dispatchMouseEvent", { type: "mousePressed", x, y, button: "left", buttons: 1, clickCount });
        await send("Input.dispatchMouseEvent", { type: "mouseReleased", x, y, button: "left", buttons: 0, clickCount });
      }
    },
    async press(x, y) {
      await send("Input.dispatchMouseEvent", { type: "mousePressed", x, y, button: "left", buttons: 1, clickCount: 1 });
    },
    // (round B11) a real mouse-wheel scroll at a point — the admin's own
    // scroll, through Chrome's input as a person's
    async wheel(x, y, deltaX, deltaY) {
      await send("Input.dispatchMouseEvent", { type: "mouseWheel", x, y, deltaX, deltaY });
    },
    async release(x, y) {
      await send("Input.dispatchMouseEvent", { type: "mouseReleased", x, y, button: "left", buttons: 0, clickCount: 1 });
    },
    // (`modifiers`: keys held down — 8 Shift, as CDP numbers them;
    // `beforeRelease`: something done with the button still down, e.g. a key)
    async drag(x1, y1, x2, y2, modifiers = 0, { beforeRelease } = {}) {
      await send("Input.dispatchMouseEvent", { type: "mousePressed", x: x1, y: y1, button: "left", buttons: 1, clickCount: 1, modifiers });
      for (let i = 1; i <= 8; i++) {
        const x = x1 + ((x2 - x1) * i) / 8, y = y1 + ((y2 - y1) * i) / 8;
        await send("Input.dispatchMouseEvent", { type: "mouseMoved", x, y, button: "left", buttons: 1, modifiers });
      }
      if (beforeRelease) await beforeRelease();
      await send("Input.dispatchMouseEvent", { type: "mouseReleased", x: x2, y: y2, button: "left", buttons: 0, clickCount: 1, modifiers });
    },
    // a key pressed and let go (real input), e.g. "Escape". (The defaults
    // suit Escape and Enter only: a letter needs its code — "KeyA" — and
    // keyCode passed)
    async key(key, code = key, keyCode = { Escape: 27, Enter: 13 }[key] || 0) {
      // (Enter as a real keyboard sends it: with its "\r" — what makes a form
      // submit implicitly, as a phone's Go/Return does; without it, nothing
      // did: requestdetails, 2026-12-05)
      const text = key === "Enter" ? "\r" : undefined;
      await send("Input.dispatchKeyEvent", { type: "keyDown", key, code, windowsVirtualKeyCode: keyCode, ...(text ? { text, unmodifiedText: text } : {}) });
      await send("Input.dispatchKeyEvent", { type: "keyUp", key, code, windowsVirtualKeyCode: keyCode });
    },
    // the cookies the browser itself keeps for this page (its own store:
    // name, value, expires in seconds since 1970, session, secure…)
    async cookies() {
      return (await send("Network.getCookies", {})).cookies;
    },
    // a script run first on every page this person opens from now on
    // (before the page's own): e.g. a watcher of what each frame shows
    async onEveryPage(source) {
      await send("Page.addScriptToEvaluateOnNewDocument", { source });
    },
    // an input method's composition in the focused field — Korean, Japanese,
    // Chinese, Android's keyboards: `text` shown as being composed
    // (compositionstart/update, input events marked isComposing); `commit`:
    // the text put in for good (compositionend)
    async compose(text) {
      await send("Input.imeSetComposition", { text, selectionStart: text.length, selectionEnd: text.length });
    },
    async commit(text) {
      await send("Input.insertText", { text });
    },
    // type into the focused field as a keyboard would (real input events)
    async type(text) {
      await send("Input.insertText", { text });
    },
    // a FINGER's tap, as a phone makes it: touch down, held `holdMs`, lifted
    // — the click comes at the lift, its target found then (Chrome). tapAt
    // (a mouse, no time held) can't show what happens to a tap that starts
    // on one thing and lifts on another, or a double tap's real timing
    // (round TA review, 2026-12-09). Works with or without touch on
    async fingerTap(x, y, holdMs = 80) {
      await this.fingerTaps([{ x, y }], { holdMs, gapMs: 0 });
    },
    // finger taps in a row (a double tap: two at the same spot), each press
    // held `holdMs`, the next down `gapMs` after a lift — their times GIVEN
    // to Chrome (timestamps): a busy test browser took a touch 1-2 s late,
    // an 80 ms press became a long press and no double tap at all (round
    // TB). The page sees the times given, whatever the delay. Each tap's
    // press and lift sent together (no long press), its click let through
    // before the next tap (as a finger's: right after its lift)
    // (`pauseMs`: the real wait between taps — `gapMs` unless given; 0 for
    // a quick double tap, its gap already in the times given: round TJ)
    async fingerTaps(points, { holdMs = 80, gapMs = 170, pauseMs = gapMs } = {}) {
      let t = Date.now() / 1000;
      for (const { x, y } of points) {
        // (its click handled before going on — the next tap, or a check
        // reading the page: Chrome answers a touch before the page has run
        // its click (round TC). None coming (a tap on nothing): 1.5 s)
        await this.eval(`(window.__fingerClick = new Promise((r) => { const done = () => { clearTimeout(w); removeEventListener("click", done, true); r(true); }; const w = setTimeout(done, 1500); addEventListener("click", done, true); }), true)`);
        await Promise.all([
          send("Input.dispatchTouchEvent", { type: "touchStart", touchPoints: [{ x, y }], timestamp: t }),
          send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [], timestamp: t + holdMs / 1000 }),
        ]);
        await this.eval(`window.__fingerClick`);
        t += (holdMs + gapMs) / 1000;
        if (pauseMs) await new Promise((r) => setTimeout(r, pauseMs));
      }
    },
    // a finger down now, lifted later (`up()`): something can happen while
    // it's held — the page changing under it (round 7)
    // (`up()` answers whether a click came of it — none in 1.5 s: false —
    // and how long the finger was held, so a test can prove its tap was one:
    // round 8; `cancel()`: the press turned into a scroll, no click)
    async fingerDown(x, y) {
      const t = Date.now() / 1000;
      const at = Date.now();
      await send("Emulation.setTouchEmulationEnabled", { enabled: true, maxTouchPoints: 5 });
      await this.eval(`(window.__fingerClick = new Promise((r) => { const done = (v) => { clearTimeout(w); removeEventListener("click", hit, true); r(v); }; const hit = () => done(true); const w = setTimeout(() => done(false), 1500); addEventListener("click", hit, true); }), true)`);
      await send("Input.dispatchTouchEvent", { type: "touchStart", touchPoints: [{ x, y }], timestamp: t });
      return {
        up: async () => {
          const heldMs = Date.now() - at;
          await send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [], timestamp: Math.max(t + 0.08, Date.now() / 1000) });
          return { clicked: await this.eval(`window.__fingerClick`), heldMs };
        },
        cancel: async () => {
          await send("Input.dispatchTouchEvent", { type: "touchCancel", touchPoints: [], timestamp: Math.max(t + 0.08, Date.now() / 1000) });
        },
      };
    },
    async tapAt(x, y) {
      for (const type of ["mousePressed", "mouseReleased"])
        await send("Input.dispatchMouseEvent", { type, x, y, button: "left", clickCount: 1 });
    },
    // the live connection: drop it (Phoenix doesn't retry after this) / back
    drop: () => p.eval("socket.disconnect(), true"),
    restore: () => p.eval("socket.connect(), true"),
    // a phone's notch and home bar: the safe-area insets the page's
    // env(safe-area-inset-*) reads (the page has viewport-fit=cover), in px
    async safeArea({ top = 0, bottom = 0, left = 0, right = 0 }) {
      await send("Emulation.setSafeAreaInsetsOverride", {
        insets: { top, topMax: top, bottom, bottomMax: bottom, left, leftMax: left, right, rightMax: right },
      });
    },
    // a slow connection: at most `bytesPerSec` each way (light reload: a big
    // chat loading). Put back with offline(false) — a finally, so a failure
    // doesn't leave the next step slow
    // the browser's own download cache emptied (a phone may have dropped it
    // any time): only what the offline worker keeps is left
    async clearHttpCache() {
      await send("Network.enable");
      await send("Network.clearBrowserCache");
    },
    // a weak signal: connected, but every request (the page's AND the
    // offline worker's) takes `latencyMs` to answer — one bar, a café wifi
    // waiting for its login. Put back with offline(false)
    async weakSignal(latencyMs) {
      const conditions = { offline: false, latency: latencyMs, downloadThroughput: -1, uploadThroughput: -1 };
      await send("Network.enable");
      await send("Network.emulateNetworkConditions", conditions);
      await workersNetwork(conditions);
    },
    // a slow phone (or a busy machine): the page's CPU `rate` times slower;
    // 1 puts it back (Chrome DevTools Protocol, Emulation.setCPUThrottlingRate)
    async cpuSlow(rate) {
      await send("Emulation.setCPUThrottlingRate", { rate });
    },
    async throttle(bytesPerSec) {
      await send("Network.enable");
      await send("Network.emulateNetworkConditions", { offline: false, latency: 0, downloadThroughput: bytesPerSec, uploadThroughput: bytesPerSec });
    },
    // no network at all (every request fails) / back
    async offline(on) {
      const conditions = { offline: on, latency: 0, downloadThroughput: -1, uploadThroughput: -1 };
      await send("Network.enable");
      await send("Network.emulateNetworkConditions", conditions);
      // …and the offline worker's own requests: the page's switch doesn't
      // reach it — it fetched from the server "offline", and offline tests
      // passed that never were (found 2026-11-11, U1). Found afresh on each
      // try below: a worker the browser had stopped starts again on the
      // next request — a new one, its network to be cut too
      const toWorkers = () => workersNetwork(conditions);
      await toWorkers();
      // Chrome can answer before the switch has taken effect — a tap right
      // after then still reached the server offline, or failed back online
      // (the terms journey, ~1 run in 12 under load, 2026-11-01). Wait until
      // a request really fails / really arrives: one past the worker (/api/,
      // never answered from its cache) AND one through it (an address it
      // never keeps: a not-found — offline, nothing to answer it with).
      const reached = `Promise.all([
        fetch("/api/net-check", { method: "HEAD", cache: "no-store" }).then(() => true, () => false),
        fetch("/net-check-" + Date.now(), { cache: "no-store" }).then(() => true, () => false),
      ]).then(([direct, viaWorker]) => (${on} ? direct || viaWorker : direct && viaWorker))`;
      const t0 = Date.now();
      let tries = 0;
      while ((await p.eval(reached)) === on) {
        if (++tries > 100) throw new Error(`FAILED (${name}): the network never went ${on ? "off" : "back on"}`);
        await sleep(50);
        await toWorkers();
      }
      if (tries > 0) console.log(`  (the network took ${Date.now() - t0} ms to go ${on ? "off" : "on"})`);
    },
  };
  return p;
}

// run a journey: the steps, then the page errors check; exit code = verdict
export async function journey(title, body) {
  console.log(`journey: ${title}`);
  watchTheTest();
  // stuck (the test gives up at 170 s, saying nothing): say what it waits on
  setTimeout(() => {
    const now = Date.now();
    const calls = [...unanswered.values()].map((c) => `${Math.round((now - c.since) / 1000)} s: ${c.what}`);
    console.log(`  stuck — the browser hasn't answered:\n    ${calls.join("\n    ") || "(nothing — waiting in the script itself)"}`);
    process.exit(1);
  }, 150_000).unref();
  let browser;
  try {
    browser = await launch();
    await body(browser);
    const errs = browser.errors();
    check(errs.length === 0, "no page errors", errs);
    console.log("  ok");
    await browser.close();
    process.exit(0);
  } catch (e) {
    // (a check's own words; anything else whole — an error with no message
    // once failed a run with a blank line, 2026-11-14)
    console.log(`  ${(e && e.message) || (e && e.stack) || JSON.stringify(e)}`);
    if (browser) await browser.close();
    process.exit(1);
  }
}
