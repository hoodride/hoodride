// End ride tapped just after a reload (found 2026-12-03, building Trips):
// the page load joins the ride's channel (join 1), then the user channel's
// join re-reads the server (softReload — "listen first, then snapshot"):
// that teardown left join 1 and joined again (join 2). An End ride tapped
// while join 1 was still joining waited on join 1 — and went with it: the
// tap did nothing, the ride went on. The same ride's channel, still joining
// or joined, is kept through the re-read now.
import { journey, step, check, server, HOME } from "./cdp.mjs";

const AWAY = { latitude: HOME.latitude + 0.006, longitude: HOME.longitude };

await journey("ridejoin: End ride tapped while the ride's channel is still joining, then the re-read — the ride ends", async (browser) => {
  step("Ria and Dan in a ride");
  const ria = await browser.person("BT-Ria");
  const dan = await browser.person("BT-Dan", AWAY);
  const [riaId, danId] = [await ria.id(), await dan.id()];
  await server(`start_ride ${riaId} ${danId}`);
  for (const p of [ria, dan]) await p.waitFor(`typeof state !== "undefined" && state.ride && state.ride.status === "connected" && !!rideChannel && rideChannel.state === "joined" && liveNow() && !reloading`, `${p.name} in the ride`, 15000);

  // (review, 2026-12-03: keeping a JOINED channel through the re-read lost
  // the partner — the rebuild clears their position, and only a join hands
  // it back: Rides.peer_position at confirm_seat)
  step("Dan stands still (his phone sends nothing now); Ria reloads: Dan is on her map again at once");
  await dan.waitFor(`!!lastRidePosSent`, "Dan's position sent once");
  await dan.eval(`(pushRidePos = () => {}, true)`);
  await ria.waitFor(`!!state.ride.peer.posExact`, "Ria has Dan's position");
  await ria.reload();
  await ria.waitFor(`typeof state !== "undefined" && state.ride && state.ride.status === "connected" && liveNow() && !reloading && !!rideChannel && rideChannel.state === "joined"`, "Ria back, settled", 15000);
  await ria.waitFor(`!!state.ride.peer.posExact && !!realEntries.get(${danId}) && !!realEntries.get(${danId}).marker._map`, "Dan's car on Ria's map again", 5000);

  step("as after a reload: join 1 still joining, End ride tapped, then the re-read's teardown and rebuild");
  // (the snapshot first: the re-read's own, fetched before — what's left
  // then runs at once, as it does there: resetMirror(); hydrate(st))
  const said = await ria.eval(`(async () => {
    const st = await (await apiFetch("/api/state?chats=list")).json();
    rideChannel.leave();
    rideChannel = null;
    joinRideChannel(); // join 1
    const one = rideChannel;
    const joining = one.state;
    endRide(); // the tap: waits on join 1
    resetMirror();
    hydrate(st); // join 2
    return { joining, kept: rideChannel === one };
  })()`);
  check(said.joining === "joining", "the tap came while join 1 was still joining", said);
  await ria.waitFor(`!state.ride`, "Ria's ride over", 10000);
  await dan.waitFor(`!state.ride`, "Dan's ride over", 10000);
});
