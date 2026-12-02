// Memory short on the server (owner, 2026-11-30; Hoodride.Admission): NEW
// people are told "busy" at their join and closed — the app says so and
// comes back by itself at a moment in the server's window. Everyone already
// on keeps going; someone in a ride always gets back in; once memory is
// fine, the waiting app gets in by itself.
import { journey, step, check, server, BASE } from "./cdp.mjs";

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const BUSY = "Hood Ride is busy — trying again…";
const banner = `(() => { const b = document.getElementById("banner"); return b.classList.contains("hidden") ? "" : b.textContent.trim(); })()`;

await journey("memorybusy: memory short — new people wait (busy), everyone on keeps going, a ride gets back in, then in by itself", async (browser) => {
  step("Ann is on the map; Bob and Cy have accounts but have left (gone past their grace); Cy is in a ride with Dee");
  const ann = await browser.person("BT-MemAnn");
  const bob = await browser.person("BT-MemBob");
  const cy = await browser.person("BT-MemCy");
  const dee = await browser.person("BT-MemDee");
  const [bobId, cyId, deeId] = [await bob.id(), await cy.id(), await dee.id()];
  await server(`start_ride ${cyId} ${deeId}`);
  for (const p of [bob, cy]) await p.goto("about:blank");
  await sleep(500);
  // (each once their old page's connection is gone — else it fails)
  await server(`forget_presence ${bobId}`);
  await server(`forget_presence ${cyId}`);

  step("the server's memory runs short");
  await server("memory_short");

  step("Bob opens the app: told it's busy, not connected — and it keeps trying by itself");
  await bob.goto(`${BASE}/`);
  await bob.waitFor(`${banner} === ${JSON.stringify(BUSY)}`, "Bob: the busy line", 15000);
  check((await bob.eval(`liveNow()`)) === false, "Bob not connected");
  // (a few windows later — the server's is 4-5 s here: refused each time,
  // the line stays, no flash of "Reconnecting…" between the tries; and each
  // try comes inside the window, never sooner — the app's own backoff is
  // ~1 s: review 2026-12-01)
  await bob.eval(`(() => { window.__conn = []; socket.onClose(() => __conn.push(["close", Date.now()])); socket.onOpen(() => __conn.push(["open", Date.now()])); })()`);
  const seen = new Set();
  for (let i = 0; i < 120; i++) {
    seen.add(await bob.eval(banner));
    await sleep(100);
  }
  check(seen.size === 1 && seen.has(BUSY), "Bob: only the busy line while waiting", [...seen]);
  const conn = await bob.eval(`__conn`);
  const waits = [];
  for (let i = 1; i < conn.length; i++) if (conn[i - 1][0] === "close" && conn[i][0] === "open") waits.push(conn[i][1] - conn[i - 1][1]);
  check(waits.length >= 1, "Bob: tried again while waiting", conn);
  check(waits.every((w) => w >= 3900), "Bob: each try inside the server's window (4-5 s), never sooner", waits);

  step("Bob's signal goes: the busy line gives way — the server isn't the one saying anything now");
  await bob.offline(true);
  await bob.waitFor(`${banner} !== ${JSON.stringify(BUSY)} && ${banner} !== ""`, "Bob: no longer 'busy' once a try fails", 15000);
  step("signal back: refused again — busy again");
  await bob.offline(false);
  await bob.waitFor(`${banner} === ${JSON.stringify(BUSY)}`, "Bob: the busy line again", 20000);

  step("Cy (in a ride) opens the app: in, as always");
  await cy.goto(`${BASE}/`);
  await cy.waitFor(`typeof liveNow === "function" && liveNow()`, "Cy connected", 15000);
  check((await cy.eval(banner)) !== BUSY, "Cy: no busy line", await cy.eval(banner));

  step("Ann, on all along, is untouched");
  check((await ann.eval(`liveNow()`)) === true, "Ann still connected");
  check((await ann.eval(banner)) !== BUSY, "Ann: no busy line", await ann.eval(banner));

  step("memory fine again: Bob gets in by himself, the busy line gone");
  await server("memory_fine");
  await bob.waitFor(`liveNow()`, "Bob connected by himself", 15000);
  await bob.waitFor(`${banner} !== ${JSON.stringify(BUSY)}`, "Bob: the busy line gone", 5000);

  for (const p of [ann, bob, cy, dee]) check(p.errors.length === 0, `${p.name}: no page errors`, p.errors);
});
