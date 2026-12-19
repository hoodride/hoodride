// Store and forward (feature 4b, owner 2026-11-30): the server keeps a
// message only until the recipient's phone has it — the history is the
// phones'. Kept on this phone per account and per chat (HoodChatStore); a
// reload brings only what waited, merged in, each once, then confirmed
// ("got") — the server's copy goes only then. A chat ended (here or while
// away, a restart) is kept, read-only, marked ended, to report (owner,
// 2026-12-16 — journey chatended) until Remove or 14 days; all of it goes
// at sign-out. A full
// waiting box (20 messages or 6 KB) says so, and the text stays.
import { journey, step, check, server, serverAsk } from "./cdp.mjs";
import { goOnline, sees, openChatWith, typeText, box, send, dropAndWait, restoreAndWait, signOut, allConfirmed } from "./app.mjs";

const chatOf = (id) => `chats.get(realPeersById.get(${id}))`;
const texts = (p, id) => p.eval(`${chatOf(id)} ? ${chatOf(id)}.msgs.map((m) => m.text) : null`);
// what this phone keeps of the chat with #id (its texts), or null: nothing
const kept = (p, id) =>
  p.eval(`(() => { const k = HoodChatStore.read(window.localStorage, state.realUser.id, ${id}); return k.msgs.length ? k.msgs.map((m) => m.text) : null; })()`);
const waiting = async (to, from) => Number(await serverAsk(`waiting ${to} ${from}`));
const reload = async (p) => {
  await p.eval(`softReload(), true`);
  await p.waitFor(`hydrated && !reloading`, `${p.name}: reloaded`, 15000);
};
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

await journey("chatstore: the history on the phone — kept, confirmed, merged once; gone when the chat ends; a full box says so", async (browser) => {
  step("Ann drives; Bea writes her, Ann replies: both kept on Bea's phone, nothing left waiting on the server");
  const ann = await browser.person("BT-StAnn");
  const bea = await browser.person("BT-StBea");
  const [annId, beaId] = [await ann.id(), await bea.id()];
  await goOnline(ann);
  await sees(bea, annId, "(her car)");
  await openChatWith(bea, annId);
  await typeText(bea, "hi Ann");
  await send(bea);
  await ann.waitFor(`${chatOf(beaId)} && ${chatOf(beaId)}.msgs.some((m) => m.text === "hi Ann")`, "Ann has it", 15000);
  await ann.eval(`openChat(realPeersById.get(${beaId})), true`);
  await typeText(ann, "on my way");
  await send(ann);
  await bea.waitFor(`${chatOf(annId)}.msgs.some((m) => m.text === "on my way")`, "Bea has the reply", 15000);
  await bea.waitFor(`(() => { const k = HoodChatStore.read(window.localStorage, state.realUser.id, ${annId}).msgs.map((m) => m.text); return k.includes("hi Ann") && k.includes("on my way"); })()`, "both kept on her phone");
  for (let i = 0; i < 50 && (await waiting(beaId, annId)) > 0; i++) await new Promise((r) => setTimeout(r, 100));
  check((await waiting(beaId, annId)) === 0, "Ann's reply confirmed: gone from the server");
  // …and Bea's, on Ann's phone: gone too (confirmed ~250 ms after it came)
  await allConfirmed(annId, beaId);

  // (review of 4b, round 3) the reply to her send lost to a reconnect: the
  // reload rebuilt the chat without it (the server keeps none of her own,
  // her phone kept it only on the reply) — and the late reply went to the
  // chat object that was gone: delivered, never shown again
  step("Bea's 'sent' answer comes only after a reload rebuilt her chat: her message is there, and kept");
  await bea.eval(`(() => {
    const push = userChannel.push.bind(userChannel);
    window.__heldOk = null;
    userChannel.push = (ev, ...rest) => {
      const p = push(ev, ...rest);
      if (ev !== "send_msg") return p;
      const rcv = p.receive.bind(p);
      p.receive = (status, cb) => (status === "ok" ? (rcv("ok", (r) => (window.__heldOk = () => cb(r))), p) : rcv(status, cb));
      return p;
    };
    return true;
  })()`);
  await typeText(bea, "lost reply");
  await send(bea);
  await bea.waitFor(`!!window.__heldOk`, "the server answered (held)");
  await bea.eval(`(delete userChannel.push, true)`);
  await reload(bea);
  check(!(await texts(bea, annId)).includes("lost reply"), "(rebuilt without it: the answer not here yet)", await texts(bea, annId));
  await bea.eval(`window.__heldOk(), true`);
  await bea.waitFor(`${chatOf(annId)}.msgs.some((m) => m.text === "lost reply" && m.id != null)`, "her message back in her chat", 5000);
  await bea.waitFor(`HoodChatStore.read(window.localStorage, state.realUser.id, ${annId}).msgs.some((m) => m.text === "lost reply")`, "and kept on her phone");
  await reload(bea);
  check((await texts(bea, annId)).includes("lost reply"), "still there after another reload", await texts(bea, annId));
  await bea.eval(`openChat(realPeersById.get(${annId})), true`);

  // (review of 4b, round 4) put back by redrawing the whole chat: the redraw
  // went to the newest — every unread message above taken as read, unseen
  step("…and with unread waiting at her 'New messages' line when that answer comes: she stays there, nothing read for her");
  await bea.phone(390, 600);
  await bea.eval(`(() => {
    const push = userChannel.push.bind(userChannel);
    window.__heldOk = null;
    userChannel.push = (ev, ...rest) => {
      const p = push(ev, ...rest);
      if (ev !== "send_msg") return p;
      const rcv = p.receive.bind(p);
      p.receive = (status, cb) => (status === "ok" ? (rcv("ok", (r) => (window.__heldOk = () => cb(r))), p) : rcv(status, cb));
      return p;
    };
    return true;
  })()`);
  await typeText(bea, "still there?");
  await send(bea);
  await bea.waitFor(`!!window.__heldOk`, "the server answered (held)");
  await bea.eval(`(delete userChannel.push, true)`);
  await allConfirmed(beaId, annId);
  await dropAndWait(bea);
  await server(`many_msgs ${annId} ${beaId} 18 u`);
  await restoreAndWait(bea);
  await bea.waitFor(`${chatOf(annId)} && ${chatOf(annId)}.msgs.some((m) => m.text === "u18") && ${chatOf(annId)}.unread > 0`, "back: Ann's 18, unread", 15000);
  await new Promise((r) => setTimeout(r, 300));
  const before = await bea.eval(`({ unread: ${chatOf(annId)}.unread, line: !!document.querySelector("#chat-messages .chat-line"), stuck: chatStick.stuck })`);
  check(before.unread > 1 && before.line, "(at the line, some unread)", before);
  await bea.eval(`window.__heldOk(), true`);
  await bea.waitFor(`${chatOf(annId)}.msgs.some((m) => m.text === "still there?" && m.id != null)`, "her message put back", 5000);
  await new Promise((r) => setTimeout(r, 300));
  const after = await bea.eval(`({ unread: ${chatOf(annId)}.unread, line: !!document.querySelector("#chat-messages .chat-line"), stuck: chatStick.stuck })`);
  check(after.unread === before.unread && after.line && after.stuck === before.stuck, "the same place, the same unread", { before, after });
  await bea.eval(`(() => { const b = document.getElementById("chat-messages"); b.scrollTop = b.scrollHeight; b.dispatchEvent(new Event("scroll")); return true; })()`);
  await bea.waitFor(`${chatOf(annId)}.unread === 0`, "(read to the end)");

  step("Bea reloads: her chat back from her phone — the server had none of her own");
  await bea.eval(`closeChat(), true`);
  await reload(bea);
  await bea.waitFor(`${chatOf(annId)} && ${chatOf(annId)}.loaded === true`, "her chat back");
  check(same(await texts(bea, annId), ["hi Ann", "on my way", "lost reply", "still there?", ...Array.from({ length: 18 }, (_, i) => `u${i + 1}`)].slice(-20)), "her history, in order (the newest 20)", await texts(bea, annId));

  step("Bea's connection drops; Ann writes 2; Bea's back: the 2 after her history, once each — then confirmed");
  await allConfirmed(beaId, annId);
  await dropAndWait(bea);
  await typeText(ann, "here");
  await send(ann);
  await typeText(ann, "blue car");
  await send(ann);
  await ann.waitFor(`["here", "blue car"].every((t) => ${chatOf(beaId)}.msgs.some((m) => m.text === t && m.id != null))`, "both sent");
  check((await waiting(beaId, annId)) === 2, "the 2 wait on the server (Bea's connection is gone)");
  await restoreAndWait(bea);
  await bea.waitFor(`${chatOf(annId)} && ${chatOf(annId)}.msgs.some((m) => m.text === "blue car")`, "they came", 15000);
  check(same(await texts(bea, annId), [...["hi Ann", "on my way", "lost reply", "still there?", ...Array.from({ length: 18 }, (_, i) => `u${i + 1}`)], "here", "blue car"].slice(-20)), "after her history, each once", await texts(bea, annId));
  check((await bea.eval(`${chatOf(annId)}.unread`)) === 2, "2 unread");
  for (let i = 0; i < 50 && (await waiting(beaId, annId)) > 0; i++) await new Promise((r) => setTimeout(r, 100));
  check((await waiting(beaId, annId)) === 0, "confirmed: gone from the server");
  await reload(bea);
  check(same(await texts(bea, annId), [...["hi Ann", "on my way", "lost reply", "still there?", ...Array.from({ length: 18 }, (_, i) => `u${i + 1}`)], "here", "blue car"].slice(-20)), "a reload: the same, nothing twice", await texts(bea, annId));
  check((await bea.eval(`${chatOf(annId)}.unread`)) === 2, "still 2 unread (read only as seen)");

  // (owner, 2026-12-10) the receiver's word, end to end: a "got" that never
  // reaches the server frees nothing — what was pushed alone still waits,
  // comes again with the next reload, shown and kept once. And every "got"
  // names only messages already kept on the phone (kept FIRST, then
  // confirmed — a "got" for one not kept would lose it at the next reload)
  step("Bea's 'got' lost on its way: Ann's 2 still wait on the server; each reload brings them again, once; every 'got' names only what her phone kept");
  await allConfirmed(beaId, annId);
  await bea.eval(`(() => {
    const push = userChannel.push.bind(userChannel);
    window.__gotKept = [];
    window.__gotUnkept = [];
    window.__loseGot = true;
    userChannel.push = (ev, payload, ...rest) => {
      if (ev !== "got") return push(ev, payload, ...rest);
      for (const { peer, ids } of payload.chats) {
        const k = new Set(HoodChatStore.read(window.localStorage, state.realUser.id, peer).msgs.map((m) => m.id));
        ids.forEach((id) => (k.has(id) ? window.__gotKept : window.__gotUnkept).push(id));
      }
      // (lost: the server hears a "got" naming nothing)
      return push(ev, window.__loseGot ? { chats: [] } : payload, ...rest);
    };
    return true;
  })()`);
  await typeText(ann, "lost got 1");
  await send(ann);
  await typeText(ann, "lost got 2");
  await send(ann);
  await bea.waitFor(`["lost got 1", "lost got 2"].every((t) => ${chatOf(annId)}.msgs.some((m) => m.text === t))`, "Bea has both", 15000);
  await bea.waitFor(`window.__gotKept.length + window.__gotUnkept.length >= 2`, "her 'got' went (and was lost)");
  await new Promise((r) => setTimeout(r, 500));
  check((await waiting(beaId, annId)) === 2, "both still wait on the server: pushed to her phone frees nothing", await waiting(beaId, annId));
  const withLost = [...["hi Ann", "on my way", "lost reply", "still there?", ...Array.from({ length: 18 }, (_, i) => `u${i + 1}`)], "here", "blue car", "lost got 1", "lost got 2"].slice(-20);
  const gotsBefore = await bea.eval(`window.__gotKept.length + window.__gotUnkept.length`);
  await reload(bea);
  await bea.waitFor(`window.__gotKept.length + window.__gotUnkept.length >= ${gotsBefore + 2}`, "the reload brought them again (and her 'got', lost again)");
  check(same(await texts(bea, annId), withLost), "shown once each", await texts(bea, annId));
  check(same(await kept(bea, annId), withLost), "kept once each", await kept(bea, annId));
  check((await waiting(beaId, annId)) === 2, "still waiting on the server", await waiting(beaId, annId));
  await bea.eval(`(window.__loseGot = false, true)`);
  await reload(bea);
  for (let i = 0; i < 50 && (await waiting(beaId, annId)) > 0; i++) await new Promise((r) => setTimeout(r, 100));
  check((await waiting(beaId, annId)) === 0, "her 'got' arrives: gone from the server");
  check(same(await texts(bea, annId), withLost), "still once each", await texts(bea, annId));
  check(same(await kept(bea, annId), withLost), "kept once each", await kept(bea, annId));
  const got = await bea.eval(`({ kept: window.__gotKept.length, unkept: window.__gotUnkept })`);
  check(got.kept >= 6 && got.unkept.length === 0, "every 'got' named only messages already kept on her phone", got);
  await bea.eval(`(delete userChannel.push, true)`);

  step("Bea away; Ann's earlier messages fill what may wait for her: the next is refused, said, and the text stays");
  await allConfirmed(beaId, annId);
  await dropAndWait(bea);
  const went = Number(await serverAsk(`fill_box ${annId} ${beaId}`));
  check(went === 20, "20 went, then the box was full", went);
  await ann.eval(`(window.__banners = [], new MutationObserver(() => window.__banners.push(document.getElementById("banner").textContent)).observe(document.getElementById("banner"), { childList: true, characterData: true, subtree: true }), true)`);
  await typeText(ann, "are you there?");
  await send(ann);
  await ann.waitFor(`window.__banners.includes("BT-StBea hasn't received your earlier messages yet — try again later")`, "said", 10000);
  check((await box(ann)) === "are you there?", "the text back in the box", await box(ann));
  check(!(await ann.eval(`${chatOf(beaId)}.msgs.some((m) => m.text === "are you there?")`)), "not shown as sent");
  await restoreAndWait(bea);
  await bea.waitFor(`${chatOf(annId)} && ${chatOf(annId)}.msgs.some((m) => m.text === "box20")`, "Bea's back: the 20 came", 15000);
  // (a chat keeps its newest 20: the box's 20)
  check((await bea.eval(`${chatOf(annId)}.msgs.length`)) === 20, "her newest 20 kept", await bea.eval(`${chatOf(annId)}.msgs.length`));
  for (let i = 0; i < 50 && (await waiting(beaId, annId)) > 0; i++) await new Promise((r) => setTimeout(r, 100));
  check((await waiting(beaId, annId)) === 0, "confirmed: the box empty");
  await send(ann);
  await bea.waitFor(`${chatOf(annId)}.msgs.some((m) => m.text === "are you there?")`, "now it goes", 15000);

  // (owner, 2026-12-16: ended by Ann — Bea's copy kept, read-only, to
  // report: journey chatended; her Remove takes it)
  step("Ann ends the chat: Bea's copy kept, marked ended; her Remove takes it");
  await bea.waitFor(`(() => { const k = HoodChatStore.read(window.localStorage, state.realUser.id, ${annId}).msgs; return k.some((m) => m.text === "are you there?"); })()`, "(kept)");
  await server(`end_chat ${annId} ${beaId}`);
  await bea.waitFor(`(endedRowsOf(${annId}).length ? chats.get(endedRowsOf(${annId})[0]).ended : null)`, "the chat ended", 10000);
  check(await bea.eval(`HoodChatStore.kept(window.localStorage, state.realUser.id, 0, 1e12).some((e) => e.peer === ${annId} && e.why === "peer") && !HoodChatStore.read(window.localStorage, state.realUser.id, ${annId}).msgs.length`), "its copy kept apart, marked ended by her — no live one");
  await bea.eval(`(closeChatWith(realPeersById.get(${annId}), "me"), true)`);
  check((await kept(bea, annId)) === null, "removed: nothing of it kept on her phone", await kept(bea, annId));
  check(await bea.eval(`Object.keys(localStorage).filter((k) => k.startsWith("hoodride_chat_" + state.realUser.id + "_${annId}_")).length === 0`), "…nor its ended copy");

  step("a chat ends while Bea's away, and Ann writes her again — a new chat: none of the old one's history in it");
  await bea.eval(`openChat(realPeersById.get(${annId})), true`);
  await typeText(bea, "old chat");
  await send(bea);
  await bea.waitFor(`${chatOf(annId)}.msgs.some((m) => m.text === "old chat" && m.id != null)`, "sent");
  await bea.eval(`closeChat(), true`);
  check(same(await kept(bea, annId), ["old chat"]), "(kept)", await kept(bea, annId));
  await dropAndWait(bea);
  await server(`close_chat ${annId} ${beaId}`);
  await server(`many_msgs ${annId} ${beaId} 1 new`);
  await restoreAndWait(bea);
  await bea.waitFor(`${chatOf(annId)} && ${chatOf(annId)}.msgs.some((m) => m.text === "new1")`, "the new chat", 15000);
  check(same(await texts(bea, annId), ["new1"]), "only the new chat's message", await texts(bea, annId));
  await bea.waitFor(`(() => { const k = HoodChatStore.read(window.localStorage, state.realUser.id, ${annId}).msgs.map((m) => m.text); return k.length === 1 && k[0] === "new1"; })()`, "and only it kept");

  step("a restart (every chat gone, nobody told): back, kept as ended — then removed");
  check((await kept(bea, annId)) !== null, "(kept)");
  await dropAndWait(bea);
  await server(`chats_vanish`);
  await restoreAndWait(bea);
  await bea.waitFor(`hydrated && !reloading && (endedRowsOf(${annId}).length ? chats.get(endedRowsOf(${annId})[0]).ended : null)`, "Ann's chat: ended, kept", 15000);
  check(await bea.eval(`HoodChatStore.kept(window.localStorage, state.realUser.id, 0, 1e12).some((e) => e.peer === ${annId} && e.why === "neutral")`), "its copy marked ended — how, it can't know");
  await bea.eval(`(closeChatWith(realPeersById.get(${annId}), "me"), true)`);
  check((await kept(bea, annId)) === null, "removed: nothing of it kept", await kept(bea, annId));
  check(await bea.eval(`Object.keys(localStorage).filter((k) => k.startsWith("hoodride_chat_" + state.realUser.id + "_${annId}_")).length === 0`), "…nor its ended copy");

  step("a chat on the list's second page, not loaded here, ends: its copy kept as ended too — in the list at once");
  await server(`many_msgs ${annId} ${beaId} 1 pg`);
  await bea.waitFor(`${chatOf(annId)} && ${chatOf(annId)}.msgs.some((m) => m.text === "pg1")`, "a chat with Ann again", 15000);
  await bea.waitFor(`(() => HoodChatStore.read(window.localStorage, state.realUser.id, ${annId}).msgs.length > 0)()`, "(kept)");
  await server(`chat_crowd 35 ${beaId}`);
  await server(`chat_age ${annId} ${beaId} 3600`);
  await reload(bea);
  await bea.waitFor(`chats.size === 30 && !!chatsMore && !chats.has(realPeersById.get(${annId}))`, "Ann's chat past the first page");
  check(same(await kept(bea, annId), ["pg1"]), "its copy still kept (the server listed it past the page)", await kept(bea, annId));
  // (review of 4b, 2026-11-30) a live message into a chat not loaded here
  // was shown — never confirmed: 20 later, Ann was told Bea hadn't
  // received them
  await server(`many_msgs ${annId} ${beaId} 1 live`);
  await bea.waitFor(`${chatOf(annId)} && ${chatOf(annId)}.msgs.some((m) => m.text === "live1")`, "heard live", 15000);
  for (let i = 0; i < 50 && (await waiting(beaId, annId)) > 0; i++) await new Promise((r) => setTimeout(r, 100));
  check((await waiting(beaId, annId)) === 0, "confirmed, though her chat isn't open: nothing left waiting");
  await bea.waitFor(`(() => { const k = HoodChatStore.read(window.localStorage, state.realUser.id, ${annId}).msgs.map((m) => m.text); return k.includes("pg1") && k.includes("live1"); })()`, "kept with the rest of its history");
  // (back past the page for the next look)
  await server(`chat_age ${annId} ${beaId} 3600`);
  await reload(bea);
  await bea.waitFor(`!chats.has(realPeersById.get(${annId}))`, "past the first page again");
  await server(`end_chat ${annId} ${beaId}`);
  // (owner, 2026-12-16: kept as ended — in the list at once, read-only)
  await bea.waitFor(`HoodChatStore.kept(window.localStorage, state.realUser.id, 0, 1e12).some((e) => e.peer === ${annId} && true)`, "its copy kept, marked ended", 10000);
  await bea.waitFor(`(endedRowsOf(${annId}).length ? chats.get(endedRowsOf(${annId})[0]).ended : null)`, "in her list at once, ended");

  step("signing out: every chat kept on the phone goes");
  await server(`many_msgs ${annId} ${beaId} 1 last`);
  await bea.waitFor(`${chatOf(annId)} && ${chatOf(annId)}.msgs.some((m) => m.text === "last1")`, "a chat again", 15000);
  await bea.waitFor(`(() => HoodChatStore.peers(window.localStorage, state.realUser.id).length > 0)()`, "(kept)");
  // (her id, for the look after: signed out, the page has none)
  const keys = () => bea.eval(`Object.keys(window.localStorage).filter((k) => k.startsWith("hoodride_chat_"))`);
  check((await keys()).length > 0, "(stored)");
  await signOut(bea);
  check((await keys()).length === 0, "none left", await keys());
  check(bea.errors.length === 0 && ann.errors.length === 0, "no page errors", [bea.errors, ann.errors]);
});
