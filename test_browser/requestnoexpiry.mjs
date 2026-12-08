// A ride request has no timer (owner, 2026-12-03/04): it ends the way a
// chat does. An hour old with both people still around, it still stands —
// it used to end 5 minutes after it was sent. The rider gone past the
// presence grace: it ends, and the driver's Accept is gone with it.
import { journey, step, check, server, serverAsk, HOME } from "./cdp.mjs";
import { goOnline, sees, openChatWith } from "./app.mjs";

const AWAY = { latitude: HOME.latitude + 0.006, longitude: HOME.longitude };

await journey("requestnoexpiry: a request stands as long as both are around; the rider gone, it ends", async (browser) => {
  step("Ria asks Dan for a ride");
  const ria = await browser.person("BT-Ria");
  const dan = await browser.person("BT-Dan", AWAY);
  await goOnline(dan);
  const [riaId, danId] = [await ria.id(), await dan.id()];
  await sees(ria, danId);
  await openChatWith(ria, danId);
  await ria.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await ria.click("btn-ride-action");
  await ria.waitFor(`state.ride && state.ride.status === "requested"`, "requested");
  await dan.waitFor(`realPeersById.has(${riaId}) && realPeersById.get(${riaId}).pending`, "Dan has the request");

  // (server-races review, 2026-12-04) a late "request ended" for an older
  // request of hers (she came back and asked again at once): the live one
  // stays — only the request it names ends
  // (round I4 review, 2026-12-05) a late announce of a request she already
  // withdrew: it never replaces the waiting one's details
  step("a late announce of a withdrawn request: the waiting one's details stay");
  const kept = await dan.eval(`(() => {
    const p = realPeersById.get(${riaId});
    const before = JSON.stringify(p.reqDetails);
    p.withdrawnReq = p.pendingReq - 3;
    userChannel.trigger("request", { from: { id: ${riaId}, name: p.name, photo: null }, req: p.pendingReq - 3, details: { dest_text: "OLD PLACE", amount: 99 } });
    p.withdrawnReq = null;
    return JSON.stringify(p.reqDetails) === before;
  })()`);
  check(kept, "her waiting request's details kept");

  step("a late 'ended' naming an older request: hers still waits");
  await dan.eval(`(userChannel.trigger("request_expired_driver", { from_id: ${riaId}, req: realPeersById.get(${riaId}).pendingReq - 7 }), true)`);
  check(await dan.eval(`realPeersById.get(${riaId}).pending === true`), "still waiting");

  step("an hour on, both still here: the sweeper leaves it — still waiting for both");
  await server(`age_request ${riaId}`);
  await server("sweep");
  // (the sweep's news, if any, would come at once — give it a moment)
  await ria.eval(`new Promise((done) => setTimeout(() => done(true), 1500))`);
  check(await ria.eval(`!!state.ride && state.ride.status === "requested"`), "Ria still waiting");
  check(await dan.eval(`realPeersById.get(${riaId}).pending`), "Dan still has her request");
  // (aging rewrote the request's time — its stamp: Dan re-reads the server,
  // as a reconnect would, to know it by its stamp again)
  await dan.eval(`softReload().then(() => true)`);
  await dan.waitFor(`realPeersById.get(${riaId}).pending === true && !reloading`, "Dan: her request, re-read");

  step("Ria's phone goes away, and she's gone past the grace: the request ends — Dan's Accept goes");
  await ria.close();
  // (the server sees her leave: no channel of hers left)
  let gone = "";
  for (let i = 0; i < 50 && (gone = await serverAsk(`gone_long ${riaId}`)) !== "ok"; i++) await new Promise((r) => setTimeout(r, 200));
  check(gone === "ok", "(gone an hour)", gone);
  await server("sweep");
  await dan.waitFor(`!realPeersById.get(${riaId}) || !realPeersById.get(${riaId}).pending`, "Dan's request from Ria gone", 10000);
  check(dan.errors.length === 0, "no page errors", dan.errors);
});
