// The driver ends the chat while her request to him waits (round SQ review,
// 2026-12-09): the server declines it first — "Driver can't take this one
// — try another" — then closes the chat. "{name} ended the chat" came right
// after and replaced it: "Waiting for the driver…" just went, nothing said
// the request was over or to try another. Now the decline's line stays.
import { journey, step, check, HOME } from "./cdp.mjs";
import { goOnline, sees, openChatWith } from "./app.mjs";

const AWAY = { latitude: HOME.latitude + 0.006, longitude: HOME.longitude };
const shown = (id) => `!document.getElementById(${JSON.stringify(id)}).classList.contains("hidden")`;

await journey("endchatdecline: the driver ends the chat while her request waits — she's told it's declined, to try another", async (browser) => {
  step("Ria asks Zed for a ride; it waits");
  const ria = await browser.person("BT-EcdRia");
  ria.formByHand = true;
  const riaId = await ria.id();
  const zed = await browser.person("BT-EcdZed", AWAY);
  await goOnline(zed);
  const zedId = await zed.id();
  await sees(ria, zedId);
  await openChatWith(ria, zedId);
  await ria.eval(`(document.getElementById("chat-input").value = "at the corner", document.getElementById("chat-form").requestSubmit(), true)`);
  await ria.waitFor(`chats.get(state.chatPeer).msgs.some((m) => m.text === "at the corner" && m.id != null)`, "her message on the server");
  await ria.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride");
  await ria.click("btn-ride-action");
  await ria.waitFor(shown("req-sheet"), "the form");
  await ria.eval(`(reqForm.pickup = reqPlace(${HOME.latitude + 0.002}, ${HOME.longitude}), document.getElementById("req-pickup-text").value = "", document.getElementById("req-dest-text").value = "Riverside Mall", document.getElementById("req-amount").value = "", renderRequestForm(), true)`);
  await ria.click("req-send");
  await ria.waitFor(`state.ride && state.ride.status === "requested"`, "her request waiting", 10000);
  await zed.waitFor(`[...chats.keys()].some((p) => p.id === ${riaId} && p.pending)`, "Zed: her request");

  step("Zed ends the chat: Ria is told her request is declined — try another");
  await ria.eval(`(() => { window.__banners = []; const b = document.getElementById("banner"); new MutationObserver(() => b.textContent && window.__banners.push(b.textContent)).observe(b, { childList: true, characterData: true, subtree: true }); return true; })()`);
  await zed.eval(`(openChat([...chats.keys()].find((p) => p.id === ${riaId})), true)`);
  await zed.waitFor(shown("chat-end"), "Zed: End chat");
  await zed.click("chat-end");
  await zed.click("chat-end");
  // (a chat with messages: kept, read-only, to report — owner, 2026-12-16)
  await ria.waitFor(`!state.ride && [...chats].every(([p, c]) => p.id !== ${zedId} || c.ended)`, "Ria: no request, no live chat with Zed", 10000);
  await new Promise((r) => setTimeout(r, 1000));
  const told = await ria.eval(`({ now: document.getElementById("banner").classList.contains("hidden") ? "" : document.getElementById("banner").textContent, seen: window.__banners })`);
  check(told.now.includes("Driver can't take this one"), "Ria: 'Driver can't take this one — try another' — not replaced by 'ended the chat'", told);

  // (round SR review) a Decline he tapped, then — at once, his own second
  // tap — End chat: that close is HIS, said ("ended the chat"); only the
  // decline End chat itself sends keeps the line (5 s after any decline
  // swallowed it). Another driver: a decline holds her off Zed for a minute
  step("Yan declines, then ends the chat himself at once: Ria told he ended it");
  const yan = await browser.person("BT-EcdYan", { latitude: HOME.latitude - 0.006, longitude: HOME.longitude });
  await goOnline(yan);
  const yanId = await yan.id();
  await sees(ria, yanId);
  await openChatWith(ria, yanId);
  await ria.eval(`(document.getElementById("chat-input").value = "hi Yan", document.getElementById("chat-form").requestSubmit(), true)`);
  await ria.waitFor(`chats.get(state.chatPeer).msgs.some((m) => m.text === "hi Yan" && m.id != null)`, "her message to Yan on the server");
  await ria.waitFor(`document.getElementById("btn-ride-action").textContent === "Request ride"`, "Request ride (Yan)");
  await ria.click("btn-ride-action");
  await ria.waitFor(shown("req-sheet"), "the form (Yan)");
  await ria.eval(`(reqForm.pickup = reqPlace(${HOME.latitude + 0.002}, ${HOME.longitude}), document.getElementById("req-pickup-text").value = "", document.getElementById("req-dest-text").value = "Riverside Mall", document.getElementById("req-amount").value = "", renderRequestForm(), true)`);
  await ria.click("req-send");
  await ria.waitFor(`state.ride && state.ride.status === "requested" && state.ride.peer.id === ${yanId}`, "her request to Yan waiting", 10000);
  await yan.waitFor(`[...chats.keys()].some((p) => p.id === ${riaId} && p.pending)`, "Yan: her request");
  await yan.eval(`(openChat([...chats.keys()].find((p) => p.id === ${riaId})), true)`);
  await yan.waitFor(shown("btn-decline"), "Yan: Decline");
  await yan.click("btn-decline");
  await ria.waitFor(`!state.ride`, "Ria: declined", 10000);
  await yan.waitFor(shown("chat-end"), "Yan: End chat");
  await yan.click("chat-end");
  await yan.click("chat-end");
  await ria.waitFor(`!chats.has(realPeersById.get(${yanId})) && endedRowsOf(${yanId}).some((r) => chats.get(r).ended.why === "peer")`, "Ria: her chat with Yan ended — by him, kept", 10000);
  await new Promise((r) => setTimeout(r, 500));
  // (said in the banner — or, her chat with him on screen, in its last line)
  const toldYan = await ria.eval(`({ now: document.getElementById("banner").classList.contains("hidden") ? "" : document.getElementById("banner").textContent, line: [...document.querySelectorAll(".chat-ended-note p")].map((p) => p.textContent) })`);
  check(toldYan.now.includes("ended the chat") || toldYan.line.some((l) => l === "BT-EcdYan ended the chat"), "Ria: 'BT-EcdYan ended the chat' — his own End chat, after his Decline", toldYan);
});
