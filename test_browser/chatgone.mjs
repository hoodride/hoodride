// A chat found gone after a reconnect (owner, 2026-11-15). Ann has her chat
// with Bob open; she drops off; meanwhile the chat ends (here: as the
// cleanup ends one). When she's back, the reconnect can't know why it went
// — so it says neither "away" nor "ended it": "Chat with BT-GoneBob ended",
// and the chat is kept, read-only, to report (owner, 2026-12-16). Before,
// it reopened EMPTY, with no word.
import { journey, step, check, server } from "./cdp.mjs";
import { openChatWith, typeText, send, dropAndWait, restoreAndWait, goOnline, sees } from "./app.mjs";

await journey("chatgone: a chat gone while you were away — kept read-only on your return, with a neutral line", async (browser) => {
  step("Ann and Bob chat; Ann has it open");
  const bob = await browser.person("BT-GoneBob");
  const ann = await browser.person("BT-GoneAnn");
  const [bobId, annId] = [await bob.id(), await ann.id()];
  await goOnline(bob);
  await sees(ann, bobId, "(his car)");
  await openChatWith(ann, bobId);
  await typeText(ann, "see you soon");
  await send(ann);
  await ann.waitFor(`chats.get(state.chatPeer).msgs.some((m) => m.id != null)`, "sent");

  step("Ann drops off; meanwhile their chat ends");
  await dropAndWait(ann);
  await server(`close_chat ${annId} ${bobId}`);

  // (owner, 2026-12-16: kept, read-only, to report — journey chatended)
  step("back: the chat kept, ended — 'Chat with BT-GoneBob ended', its messages — never an empty chat");
  await restoreAndWait(ann);
  await ann.waitFor(`(endedRowsOf(${bobId}).length ? chats.get(endedRowsOf(${bobId})[0]).ended : null)`, "kept, ended", 10000);
  check((await ann.eval(`chats.get(endedRowsOf(${bobId})[0]).ended.why`)) === "neutral", "why, it can't know: the neutral close");
  check(JSON.stringify(await ann.eval(`chats.get(endedRowsOf(${bobId})[0]).msgs.map((m) => m.text)`)) === JSON.stringify(["see you soon"]), "its message kept — not an empty chat");
  await ann.eval(`openChat(endedRowsOf(${bobId})[0]), true`);
  await ann.waitFor(`[...document.querySelectorAll(".chat-ended-note p")].some((p) => p.textContent === "Chat with BT-GoneBob ended")`, "the neutral line");
});
