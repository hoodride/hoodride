// Report from an open chat (admin batch 2, part 4 — Hoodride.Reports): the
// chat's header has End chat, Block and Report side by side under the
// name. Round 40: Report, the last of the three, was cut off at 360 px in
// longer languages (Russian, Greek, Hungarian, Malayalam…) — the header's
// one-line, clipped row — and for someone only in a chat it's the only place
// to report them. Also: the report's and the appeal's text boxes at 16 px
// (smaller, an iPhone zooms the page in on a tap) in the app's dark field
// look; a turn-down reason keeps its lines in the drive sheet.
import { readFileSync, readdirSync } from "node:fs";
import { journey, step, check } from "./cdp.mjs";
import { goOnline, sees, openChatWith, typeText, send } from "./app.mjs";

// each language's words for the header's three links (the .po files)
const po = (lang, id) => {
  if (lang === "en") return id;
  const s = readFileSync(`priv/gettext/${lang}/LC_MESSAGES/default.po`, "utf8");
  const m = s.match(new RegExp(`\\nmsgid "${id}"\\nmsgstr "((?:[^"\\\\]|\\\\.)*)"`));
  return m && m[1] ? JSON.parse(`"${m[1]}"`) : id;
};

await journey("chatreport: Report from an open chat — shown, opens the report sheet; the header's three links fit at 360 px in every language; the text boxes at 16 px", async (browser) => {
  step("Dan drives; Rita sees his car and messages him: End chat, Block and Report show");
  const dan = await browser.person("BT-ChRepDan");
  const rita = await browser.person("BT-ChRepRita");
  const danId = await dan.id();
  await goOnline(dan);
  await sees(rita, danId);
  await openChatWith(rita, danId);
  await typeText(rita, "hi Dan");
  await send(rita);
  await rita.waitFor(`chats.get(state.chatPeer).msgs.some((m) => m.id != null)`, "delivered");
  await rita.waitFor(`!document.getElementById("chat-report").classList.contains("hidden")`, "Report shown");

  step("tap Report: the report sheet, for Dan");
  await rita.click("chat-report");
  await rita.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report sheet open");
  const title = await rita.eval(`document.getElementById("report-title").textContent`);
  check(title === "Report BT-ChRepDan", "named for Dan", title);

  step("its Details box (and the appeal's): 16 px, not bold, the dark field look — an iPhone doesn't zoom in");
  const field = (id) =>
    rita.eval(`(() => { const s = getComputedStyle(document.getElementById(${JSON.stringify(id)})); return { size: parseFloat(s.fontSize), weight: s.fontWeight, bg: s.backgroundColor, color: s.color }; })()`);
  for (const id of ["report-details", "appeal-text"]) {
    const f = await field(id);
    check(f.size >= 16 && f.weight === "400" && f.bg === "rgb(44, 44, 46)" && f.color === "rgb(245, 245, 245)", `${id}: 16 px, regular, dark`, f);
  }
  await rita.click("report-cancel");
  await rita.waitFor(`document.getElementById("report-sheet").classList.contains("hidden")`, "closed");

  step("a turn-down reason in the drive sheet: its own lines, long words wrapped");
  const desc = await rita.eval(`(() => { const s = getComputedStyle(document.getElementById("drive-desc")); return { ws: s.whiteSpace, wrap: s.overflowWrap }; })()`);
  check(desc.ws === "pre-wrap" && desc.wrap === "anywhere", "pre-wrap, wraps anywhere", desc);

  step("at 360 px, every language (End chat, and armed — 'Tap again to end'): Block and Report whole, inside the header");
  await rita.phone(360, 740);
  const langs = readdirSync("priv/gettext").filter((d) => d !== "default.pot");
  check(langs.length === 50, "50 languages", langs.length);
  const ids = { "chat-end": ["End chat", "Tap again to end"], "chat-block": ["Block"], "chat-report": ["Report"] };
  const was = await rita.eval(`["chat-end", "chat-block", "chat-report"].map((id) => document.getElementById(id).textContent)`);
  const spilled = [];
  for (const lang of [...langs, "en"]) {
    for (const armed of [0, 1]) {
      const words = Object.fromEntries(Object.entries(ids).map(([id, ws]) => [id, po(lang, ws[Math.min(armed, ws.length - 1)])]));
      const out = await rita.eval(`(() => {
        const words = ${JSON.stringify(words)};
        for (const [id, w] of Object.entries(words)) document.getElementById(id).textContent = w;
        const head = document.querySelector("#chat .chat-title").getBoundingClientRect();
        const row = document.querySelector("#chat .chat-links");
        const bad = [];
        for (const id of Object.keys(words)) {
          const r = document.getElementById(id).getBoundingClientRect();
          if (r.width === 0 || r.right > head.right + 0.5 || r.left < head.left - 0.5) bad.push({ id, left: Math.round(r.left), right: Math.round(r.right), head: [Math.round(head.left), Math.round(head.right)] });
        }
        if (row.scrollWidth > row.clientWidth + 1) bad.push({ clipped: row.scrollWidth - row.clientWidth });
        return bad;
      })()`);
      if (out.length) spilled.push({ lang, armed, words, out });
    }
  }
  await rita.eval(`(${JSON.stringify(was)}.forEach((w, i) => (document.getElementById(["chat-end", "chat-block", "chat-report"][i]).textContent = w)), true)`);
  await rita.normalView();
  check(spilled.length === 0, "every language: the three links whole, inside the header", spilled);
});
