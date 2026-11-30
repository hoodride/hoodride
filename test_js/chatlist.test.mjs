// Node tests for priv/static/chatlist.js — the chat list (ARCHITECTURE.md
// "Chat list"): newest conversation first, unread ones bold, and how long
// ago the last message came ("now", "2m", "1h"), like Messenger/Instagram.
// Run: node --test "test_js/*.test.mjs"   (part of `mix precommit`)
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const L = require("../priv/static/chatlist.js");

test("how long ago: now, minutes, hours, days", () => {
  assert.equal(L.ago(0), "now");
  assert.equal(L.ago(59_999), "now");
  assert.equal(L.ago(60_000), "1m");
  assert.equal(L.ago(59 * 60_000 + 59_999), "59m");
  assert.equal(L.ago(3_600_000), "1h");
  assert.equal(L.ago(23 * 3_600_000 + 3_599_999), "23h");
  assert.equal(L.ago(24 * 3_600_000), "1d");
});

test("a time a little in the future (two clocks a hair apart): now, never '-1m'", () => {
  assert.equal(L.ago(-5_000), "now");
});

test("newest first; the original order breaks ties", () => {
  const a = { name: "a", lastAt: 100 };
  const b = { name: "b", lastAt: 300 };
  const c = { name: "c", lastAt: 200 };
  const d = { name: "d", lastAt: 300 };
  assert.deepEqual(L.newestFirst([a, b, c, d]).map((x) => x.name), ["b", "d", "c", "a"]);
});

test("last messages in the same second (server times are whole seconds): the higher server id is newer", () => {
  const older = { name: "older", lastAt: 300, lastId: 7 };
  const newer = { name: "newer", lastAt: 300, lastId: 9 };
  const noId = { name: "noId", lastAt: 300 };
  assert.deepEqual(L.newestFirst([older, newer]).map((x) => x.name), ["newer", "older"]);
  assert.deepEqual(L.newestFirst([noId, older]).map((x) => x.name), ["older", "noId"]);
  // a later second still wins over a higher id
  assert.deepEqual(L.newestFirst([{ name: "x", lastAt: 299, lastId: 99 }, older]).map((x) => x.name), ["older", "x"]);
});

test("newest first doesn't touch the list it was given", () => {
  const list = [{ lastAt: 1 }, { lastAt: 2 }];
  L.newestFirst(list);
  assert.deepEqual(list.map((x) => x.lastAt), [1, 2]);
});

test("a server time on this phone's clock: the phone's clock may be off", () => {
  // the server said it was 1,000,000 ms when this phone read 400,000 (the
  // phone is 600 s slow): a message the server stamped at 990 s happened
  // 10 s before that — on this phone, at 390,000
  const skew = L.skew(1_000_000, 400_000);
  assert.equal(L.localAt(990, skew), 390_000);
  assert.equal(L.skew(undefined, 400_000), 0, "no server time: trust the phone");
});

// ── the message box's limit: 160, counted as X counts a post (owner,
// 2026-11-22 — HoodMsgCount: letters 1, CJK and emoji 2, an emoji one
// however many pieces), and 640 bytes, the server's own cap (an emoji
// stuffed message can weigh 160 but carry kilobytes). A warning, never a
// cut (GOV.UK / Scottish Government design systems: "non-destructive… a
// warning instead of losing any of it").

test("count: as X counts — a letter 1, CJK 2, an emoji 2 however many pieces", () => {
  assert.equal(L.count("hello"), 5);
  assert.equal(L.count("👨‍👩‍👧‍👦"), 2);
  assert.equal(L.count("👩🏻‍❤️‍💋‍👨🏼"), 2);
  assert.equal(L.count("🇺🇸🇲🇽"), 4);
  assert.equal(L.count("שלום"), 4);
  assert.equal(L.count("你好"), 4);
  assert.equal(L.count("e\u0301"), 1, "e + combining accent");
  assert.equal(L.count(""), 0);
});

test("bytes: as the server counts them (UTF-8)", () => {
  assert.equal(L.bytes("hello"), 5);
  assert.equal(L.bytes("é"), 2);
  assert.equal(L.bytes("👨‍👩‍👧‍👦"), 25);
  assert.equal(L.MAX_BYTES, 640);
});

test("the counter: hidden until 128 (80%), then what's left, then how many too many", () => {
  assert.equal(L.MAX_CHARS, 160);
  assert.equal(L.COUNT_FROM, 128);
  assert.deepEqual(L.limit(0), { show: false, over: false, text: "160 left" });
  assert.equal(L.limit(127).show, false);
  assert.deepEqual(L.limit(128), { show: true, over: false, text: "32 left" });
  assert.deepEqual(L.limit(159), { show: true, over: false, text: "1 left" });
  assert.deepEqual(L.limit(160), { show: true, over: false, text: "0 left" });
  assert.deepEqual(L.limit(161), { show: true, over: true, text: "1 too many" });
  assert.deepEqual(L.limit(180), { show: true, over: true, text: "20 too many" });
});

test("within 160 but over 640 bytes (stuffed with heavy emoji): over — 'too long', never a count that says it fits", () => {
  const families = "👨‍👩‍👧‍👦".repeat(26); // weighs 52, 650 bytes
  assert.equal(L.count(families), 52);
  assert.deepEqual(L.limit(L.count(families), L.bytes(families)), { show: true, over: true, text: "Too long — shorten your message to send" });
  // (25 of them: 625 bytes — fits)
  const fits = "👨‍👩‍👧‍👦".repeat(25);
  assert.equal(L.limit(L.count(fits), L.bytes(fits)).over, false);
});

test("a full message in every script fits both limits (160 weighted ≤ 640 bytes)", () => {
  // the heaviest letter weighing 1 is 3 bytes (U+0800–U+10FF): 160 × 3 = 480
  for (const t of ["a".repeat(160), "я".repeat(160), "क".repeat(160), "ก".repeat(160), "ა".repeat(160), "你".repeat(80), "😀".repeat(80), "👍🏽".repeat(80)]) {
    const r = L.limit(L.count(t), L.bytes(t));
    assert.equal(r.over, false, t.slice(0, 4));
  }
});

test("an unread badge: the number, 99+ past 99", () => {
  assert.equal(L.unreadLabel(1), "1");
  assert.equal(L.unreadLabel(99), "99");
  assert.equal(L.unreadLabel(100), "99+");
  assert.equal(L.unreadLabel(2500), "99+");
});

// ---- a chat's line in the list, and what survives a rebuild ----

test("the list line: what you typed and didn't send (a draft) over the last message", () => {
  const msgs = [{ text: "hi" }, { text: "where are you?" }];
  assert.deepEqual(L.preview({ msgs, draft: "" }), { draft: false, text: "where are you?" });
  assert.deepEqual(L.preview({ msgs, draft: "  be there in 5 " }), { draft: true, text: "be there in 5" });
  assert.deepEqual(L.preview({ msgs, draft: "   " }), { draft: false, text: "where are you?" });
  assert.deepEqual(L.preview({ msgs: [] }), { draft: false, text: "" });
  assert.deepEqual(L.preview({ msgs: [], draft: "hey" }), { draft: true, text: "hey" });
});

// a request's note put back by a reload, older than the chat's last
// message (still a summary): the line is that newer message (2026-11-24)
test("the list line: a note put back behind a newer message shows the message, not the note", () => {
  const summary = { last: { preview: "I'm by the benches" } };
  const note = { text: "📩 requested a ride", behind: true };
  assert.deepEqual(L.preview({ msgs: [note], summary }), { draft: false, text: "I'm by the benches" });
  // (the note newer — not behind — it's the line, as any held message)
  assert.deepEqual(L.preview({ msgs: [{ text: "📩 requested a ride" }], summary }), { draft: false, text: "📩 requested a ride" });
  // (behind, but no summary to show instead: the note)
  assert.deepEqual(L.preview({ msgs: [note] }), { draft: false, text: "📩 requested a ride" });
});

test("a rebuild (reconnect, reopen) keeps every draft, and — while the chat window is open — the empty chats too", () => {
  const held = [
    { id: 1, server: true, msgs: [{ text: "hi" }], draft: "half typed" },
    { id: 2, server: false, msgs: [], draft: "" },
    { id: 3, server: false, msgs: [], draft: "for 3" },
    { id: 4, server: true, msgs: [{ text: "x" }], draft: "" },
    { id: 5, server: false, msgs: [], draft: "  " },
  ];
  assert.deepEqual(L.carried(held, true), [
    { id: 1, draft: "half typed" },
    { id: 2, draft: "" },
    { id: 3, draft: "for 3" },
    { id: 5, draft: "  " },
  ]);
  // closed: an empty chat is gone anyway (✕ drops it) — drafts only
  assert.deepEqual(L.carried(held, false), [
    { id: 1, draft: "half typed" },
    { id: 3, draft: "for 3" },
  ]);
});

// light reload (owner, 2026-11-08): a chat the reload brought as a summary
// has no messages until it's opened — its line is the summary's preview
test("a chat not loaded yet: the summary's preview — a draft still first, then anything newer held", () => {
  const summary = { last: { id: 9, ts: 1, mine: false, preview: "see you soon" }, theirs: [] };
  assert.deepEqual(L.preview({ msgs: [], draft: "", summary }), { draft: false, text: "see you soon" });
  assert.deepEqual(L.preview({ msgs: [], draft: "on my way", summary }), { draft: true, text: "on my way" });
  // something came while it waits to load: that's newer
  assert.deepEqual(L.preview({ msgs: [{ text: "here now" }], draft: "", summary }), { draft: false, text: "here now" });
  // a ride's chat, nothing said yet
  assert.deepEqual(L.preview({ msgs: [], draft: "", summary: { last: null, theirs: [] } }), { draft: false, text: "" });
  // a loaded chat has no summary
  assert.deepEqual(L.preview({ msgs: [], draft: "" }), { draft: false, text: "" });
});
