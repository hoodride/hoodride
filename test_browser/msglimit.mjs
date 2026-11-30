// The message box's limits (owner, 2026-11-22): 160, counted as X counts a
// post — a letter 1, CJK and emoji 2, an emoji one however many pieces —
// and 640 bytes, the server's own cap. A warning, never a cut: Send keeps
// the text and says why. What the box lets go, the server takes.
import { journey, step, check } from "./cdp.mjs";
import { goOnline, sees, openChatWith, typeText, box, send, textsFrom } from "./app.mjs";

const count = (p) => p.eval(`(() => { const c = document.getElementById("chat-count"); return { hidden: c.classList.contains("hidden"), over: c.classList.contains("over"), text: c.textContent }; })()`);
const mine = (p) => p.eval(`chatFor(state.chatPeer).msgs.filter((m) => m.mine).map((m) => m.text)`);

await journey("msglimit: 160 as X counts, and 640 bytes — over either, Send keeps the text and says why; at the limit it goes", async (browser) => {
  step("Dan drives; Rita opens a chat with him");
  const dan = await browser.person("BT-LimDan");
  const rita = await browser.person("BT-LimRita");
  const [danId, ritaId] = [await dan.id(), await rita.id()];
  await goOnline(dan);
  await sees(rita, danId, "(his car)");
  await openChatWith(rita, danId);

  step("161 letters: '1 too many'; Send keeps it and sends nothing");
  await typeText(rita, "a".repeat(161));
  let c = await count(rita);
  check(!c.hidden && c.over && c.text === "1 too many", "the counter: 1 too many", c);
  await send(rita);
  check((await box(rita)).length === 161 && (await mine(rita)).length === 0, "kept in the box, nothing sent");

  step("80 emoji weigh 160 — at the limit, it goes");
  await typeText(rita, "😀".repeat(80));
  c = await count(rita);
  check(!c.over && c.text === "0 left", "80 emoji: 0 left", c);
  await send(rita);
  await dan.waitFor(`chats.has(realPeersById.get(${ritaId}))`, "Dan has Rita's chat", 15000);
  await dan.waitFor(`chatFor(realPeersById.get(${ritaId})).msgs.some((m) => m.text === ${JSON.stringify("😀".repeat(80))})`, "Dan got the 80 emoji", 15000);

  step("26 families weigh 52 but carry 650 bytes: 'too long'; Send keeps it");
  const families = "👨‍👩‍👧‍👦".repeat(26);
  await typeText(rita, families);
  c = await count(rita);
  check(!c.hidden && c.over && c.text === "Too long — shorten your message to send", "over 640 bytes: too long", c);
  await send(rita);
  check((await box(rita)) === families, "kept in the box");
  check((await mine(rita)).length === 1, "nothing more sent");

  step("25 families (625 bytes): it goes, and Dan gets it");
  const fits = "👨‍👩‍👧‍👦".repeat(25);
  await typeText(rita, fits);
  await send(rita);
  await dan.waitFor(`chatFor(realPeersById.get(${ritaId})).msgs.some((m) => m.text === ${JSON.stringify(fits)})`, "Dan got the 25 families", 15000);
  check((await textsFrom(dan, ritaId)).length === 2, "Dan has both messages");
});
