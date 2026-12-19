// A block and the chats it ends (owner, 2026-11-20: "when you block someone
// or someone blocks you, does your chat with them disappear? … is it well
// tested?"). block.mjs checks the chat is gone for both and the blocked one
// told plainly; here, what that left unproven — on the BLOCKED one's side:
//   - the chat OPEN on their screen at that moment: it stays, read-only
//     (owner, 2026-12-16: kept to report), nothing to type into, the
//     neutral line;
//   - their chats LIST: the blocked chat greyed, the others live;
//   - away (no connection) when it happened: kept, ended, when they're
//     back — never an empty chat reopened;
//   - unblocked: a new chat starts empty — nothing of the old one.
import { journey, step, check } from "./cdp.mjs";
import { goOnline, sees, openChatWith, typeText, send, textsFrom, dropAndWait, restoreAndWait, chatOpenWith } from "./app.mjs";

// a block or unblock, as the app sends it (the blocker's own side is block.mjs's)
const push = (p, event, peer) =>
  p.eval(`new Promise((ok) => userChannel.push(${JSON.stringify(event)}, { peer: ${peer} }).receive("ok", () => ok("ok")).receive("error", (e) => ok(e.reason)).receive("timeout", () => ok("timeout")))`);
// the names in the chats list, as drawn
const listed = (p) => p.eval(`[...document.querySelectorAll("#chat-messages .chat-item strong")].map((s) => s.textContent)`);

await journey("blockchat: a block, on the blocked one's side — an open chat, the list, away meanwhile, and unblocked", async (browser) => {
  step("Bob drives; Ann, Cat and Dee each chat with him");
  const bob = await browser.person("BT-BcBob");
  const ann = await browser.person("BT-BcAnn");
  const cat = await browser.person("BT-BcCat");
  const dee = await browser.person("BT-BcDee");
  const [bobId, annId, catId, deeId] = [await bob.id(), await ann.id(), await cat.id(), await dee.id()];
  await goOnline(bob);
  for (const [p, text] of [
    [ann, "hi Bob, it's Ann"],
    [cat, "hi Bob, it's Cat"],
    [dee, "hi Bob, it's Dee"],
  ]) {
    await sees(p, bobId, "(his car)");
    await openChatWith(p, bobId);
    await typeText(p, text);
    await send(p);
    await p.waitFor(`chats.get(state.chatPeer).msgs.some((m) => m.id != null)`, `${p.name}: sent`);
    await p.eval(`closeChat(), true`);
  }
  await bob.waitFor(`[${annId}, ${catId}, ${deeId}].every((id) => chats.has(realPeersById.get(id)))`, "Bob has all three chats", 15000);

  // (owner, 2026-12-16: a chat ended for him is KEPT, read-only, to report
  // — journey chatended. What's unproven there, here: the blocked one's side)
  step("Bob has Ann's chat OPEN; Ann blocks him: it stays — read-only, nothing to type into — 'Chat with BT-BcAnn ended'");
  await bob.eval(`openChat(realPeersById.get(${annId})), true`);
  await bob.waitFor(`!document.getElementById("chat").classList.contains("hidden") && state.chatPeer && state.chatPeer.id === ${annId}`, "Ann's chat open on Bob's screen");
  check((await push(ann, "block", bobId)) === "ok", "Ann blocked Bob");
  await bob.waitFor(`(endedRowsOf(${annId}).length ? chats.get(endedRowsOf(${annId})[0]).ended : null)`, "Bob: the chat ended, kept", 10000);
  check((await bob.eval(`chats.get(endedRowsOf(${annId})[0]).ended.why`)) === "neutral", "the neutral close: never 'blocked'");
  check((await chatOpenWith(bob)) === annId, "still on his screen", await chatOpenWith(bob));
  check(JSON.stringify(await bob.eval(`[...document.querySelectorAll(".chat-ended-note p")].map((p) => p.textContent)`)).includes("Chat with BT-BcAnn ended"), "its last line: the neutral close");
  check(await bob.eval(`document.getElementById("chat-input").disabled`), "nothing to type into");
  check((await bob.eval(`chats.get(endedRowsOf(${annId})[0]).msgs.map((m) => m.text)`)).includes("hi Bob, it's Ann"), "its messages kept");

  step("Bob's chats list: Cat's and Dee's chats there, Ann's greyed — ended");
  await bob.eval(`(state.chatView = "list", renderChat(), true)`);
  await bob.waitFor(`state.chatView === "list" && document.querySelectorAll("#chat-messages .chat-item").length > 0`, "the list drawn");
  const names = await listed(bob);
  check(names.includes("BT-BcCat") && names.includes("BT-BcDee") && names.includes("BT-BcAnn"), "all three listed", names);
  const annRow = await bob.eval(`[...document.querySelectorAll("#chat-messages .chat-item")].find((r) => r.innerText.includes("BT-BcAnn")).classList.contains("chat-item-ended")`);
  check(annRow, "Ann's row greyed: ended");
  await bob.eval(`closeChat(), true`);

  step("Bob away (no connection) with Cat's chat open; Cat blocks him meanwhile");
  await bob.eval(`openChat(realPeersById.get(${catId})), true`);
  await bob.waitFor(`state.chatPeer && state.chatPeer.id === ${catId} && !document.getElementById("chat").classList.contains("hidden")`, "Cat's chat open on Bob's screen");
  await dropAndWait(bob);
  check((await push(cat, "block", bobId)) === "ok", "Cat blocked Bob");

  step("…back: Cat's chat kept, ended — its messages, never reopened empty, nothing to type into; Dee's live");
  await restoreAndWait(bob);
  await bob.waitFor(`(endedRowsOf(${catId}).length ? chats.get(endedRowsOf(${catId})[0]).ended : null)`, "Bob: Cat's chat ended, kept", 10000);
  check((await bob.eval(`chats.get(endedRowsOf(${catId})[0]).msgs.map((m) => m.text)`)).includes("hi Bob, it's Cat"), "its messages kept — never an empty chat");
  check(await bob.eval(`!chats.get(realPeersById.get(${deeId})).ended`), "Dee's chat: live");
  await bob.eval(`closeChat(), true`);

  // (an ended chat of hers: kept until she removes it — Remove, then a new
  // chat with him starts empty)
  step("Ann unblocks Bob: a new chat starts EMPTY on both sides — nothing of the old one");
  check((await push(ann, "unblock", bobId)) === "ok", "Ann unblocked Bob");
  await sees(ann, bobId, "(his car, back)");
  await ann.waitFor(`(endedRowsOf(${bobId}).length ? chats.get(endedRowsOf(${bobId})[0]).ended : null)`, "Ann's: the ended chat, kept");
  await ann.eval(`openChat(endedRowsOf(${bobId})[0]), true`);
  await ann.click("chat-end");
  await ann.click("chat-end");
  await ann.waitFor(`!endedRowsOf(${bobId}).length && !chats.has(realPeersById.get(${bobId}))`, "Ann removed it");
  await openChatWith(ann, bobId);
  check((await ann.eval(`chats.get(state.chatPeer).msgs.length`)) === 0, "Ann's new chat with Bob: empty", await ann.eval(`chats.get(state.chatPeer).msgs.map((m) => m.text)`));
  await typeText(ann, "hello again");
  await send(ann);
  await bob.waitFor(`chats.has(realPeersById.get(${annId}))`, "Bob has the new chat", 15000);
  const bobSees = await textsFrom(bob, annId);
  check(bobSees.length === 1 && bobSees[0] === "hello again", "Bob's new chat: only the new message", bobSees);
  // (review of this journey) from the SERVER too, not only the apps'
  // memory: both reconnect — the chat rebuilt from what it keeps — and it
  // holds only the new message
  for (const [p, otherId] of [
    [bob, annId],
    [ann, bobId],
  ]) {
    await dropAndWait(p);
    await restoreAndWait(p);
    const kept = await textsFrom(p, otherId);
    check(kept.length === 1 && kept[0] === "hello again", `${p.name}: the server's copy — only the new message`, kept);
  }
  check([bob, ann, cat, dee].every((p) => p.errors.length === 0), "no page errors", [...bob.errors, ...ann.errors, ...cat.errors, ...dee.errors]);
});
