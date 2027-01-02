// A sign-in with no name is "Neighbor" to everyone (Accounts.first_name) —
// said in each reader's own language (owner, 2027-01-01): your own name in
// Settings, a chat, one ended and kept on this phone, the blocked list —
// and again after a change of language (kept as itself, never one
// language's word).
import { journey, step, check } from "./cdp.mjs";
import { goOnline, sees, openChatWith, typeText, send } from "./app.mjs";

const text = (p, id) => p.eval(`document.getElementById("${id}").textContent`);
const open = async (p, lang) => {
  await p.eval(`(document.cookie = "hoodride_lang=${lang}; path=/; SameSite=Lax", true)`);
  await p.open();
  await p.waitFor(`document.documentElement.lang === "${lang}"`, lang, 15000);
};

await journey("standin: someone with no name, in each reader's language — Settings, a chat, an ended chat kept, the blocked list", async (browser) => {
  step("no name from Google: their own Settings, in Spanish");
  const nia = await browser.person("Neighbor");
  const rita = await browser.person("BT-SiRita");
  const niaId = await nia.id();
  const ritaId = await rita.id();
  await open(nia, "es");
  await nia.eval(`(renderSettings(), true)`);
  check((await text(nia, "settings-name")) === "Vecino", "Settings: Vecino", await text(nia, "settings-name"));
  const label = await nia.eval(`document.getElementById("btn-account").getAttribute("aria-label")`);
  check(label.includes("Vecino"), "the button's name too", label);
  await goOnline(nia);

  step("Rita, in Spanish, chats with them: Vecino");
  await open(rita, "es");
  await sees(rita, niaId, "(the car)");
  await openChatWith(rita, niaId);
  await typeText(rita, "hola");
  await send(rita);
  check((await rita.eval(`state.chatPeer.name`)) === "Vecino", "the chat's name", await rita.eval(`state.chatPeer.name`));

  step("they end it: kept on her phone as Neighbor itself, shown as Vecino");
  await nia.waitFor(`chats.has(realPeersById.get(${ritaId}))`, "the chat there");
  await nia.eval(`openChat(realPeersById.get(${ritaId})), true`);
  await nia.click("chat-end");
  await nia.click("chat-end");
  await rita.waitFor(`endedRowsOf(${niaId}).length === 1`, "ended, kept", 10000);
  const kept = `Object.keys(localStorage).filter((k) => k.startsWith("hoodride_chat_${ritaId}_${niaId}_")).map((k) => JSON.parse(localStorage.getItem(k)).n)`;
  check(JSON.stringify(await rita.eval(kept)) === `["Neighbor"]`, "kept as itself", await rita.eval(kept));
  const rowName = `endedRowsOf(${niaId})[0].name`;
  check((await rita.eval(rowName)) === "Vecino", "the row: Vecino", await rita.eval(rowName));

  step("she changes to Japanese, and they're gone: the kept row in Japanese");
  await open(rita, "ja");
  await rita.waitFor(`endedRowsOf(${niaId}).length === 1`, "the kept row back", 15000);
  await rita.eval(`(realPeersById.delete(${niaId}), true)`);
  check((await rita.eval(rowName)) === "ご近所さん", "the row: ご近所さん", await rita.eval(rowName));

  step("blocked: the list says it in the language of the day");
  await rita.eval(`(sendBlockAction({ peer: ensurePeer({ id: ${niaId}, name: "Neighbor" }), mode: "block", opener: null, row: null }), true)`);
  await rita.waitFor(`fetch("/api/blocks").then((r) => r.json()).then((b) => b.blocked.length === 1)`, "blocked", 10000);
  await rita.eval(`(openBlockedSheet(), true)`);
  await rita.waitFor(`document.querySelector("#blocked-list .blocked-row strong")`, "the list, from the server", 10000);
  const row = await rita.eval(`document.querySelector("#blocked-list .blocked-row strong").textContent`);
  check(row === "ご近所さん", "the blocked row: ご近所さん", row);

  check([...nia.errors, ...rita.errors].length === 0, "no page errors", [...nia.errors, ...rita.errors]);
});
