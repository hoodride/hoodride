// Node tests for priv/static/browse.js — how a map snapshot merges into the
// markers the app already holds. A full snapshot REPLACES its cell; a live
// update only patches. (Before: snapshots only added, so a car that left
// while the app was disconnected stayed on the map as a ghost.)
// Run: node --test "test_js/*.test.mjs"   (part of `mix precommit`)
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const B = require("../priv/static/browse.js");

// the app's marker store: id → {type, cell}
const entries = (rows) => new Map(rows.map(([id, type, cell]) => [id, { type, cell }]));

test("THE GHOST REPRO: a car that left while disconnected is removed by the next snapshot", () => {
  // Maria (7) was in cell A; she left while we were offline (her
  // driver_left was lost). The reconnect snapshot for A doesn't list her.
  const held = entries([[7, "driver", "A"]]);
  const stale = B.staleInSnapshot(held, [{ cell: "A", drivers: [], hands: [] }]);
  assert.deepEqual(stale, [7]);
});

test("everything still listed stays; other cells are untouched", () => {
  const held = entries([
    [1, "driver", "A"],
    [2, "hand", "A"],
    [3, "driver", "B"], // B isn't in this snapshot: not ours to judge
  ]);
  const stale = B.staleInSnapshot(held, [{ cell: "A", drivers: [{ id: 1 }], hands: [{ id: 2 }] }]);
  assert.deepEqual(stale, []);
});

test("a one-sided snapshot (the role changed) also clears the other layer in that cell", () => {
  // we were a rider (cars), now an online driver: the snapshot has no
  // drivers key at all, so the old cars in A must go
  const held = entries([
    [1, "driver", "A"],
    [2, "hand", "A"],
  ]);
  const stale = B.staleInSnapshot(held, [{ cell: "A", hands: [{ id: 2 }] }]);
  assert.deepEqual(stale, [1]);
});

test("the ride partner's marker is never removed by a snapshot", () => {
  const held = entries([[9, "ridepeer", "A"]]);
  assert.deepEqual(B.staleInSnapshot(held, [{ cell: "A", drivers: [], hands: [] }]), []);
});

test("several snapshot cells at once, each judged on its own list", () => {
  const held = entries([
    [1, "driver", "A"],
    [2, "driver", "B"],
    [3, "hand", "B"],
  ]);
  const stale = B.staleInSnapshot(held, [
    { cell: "A", drivers: [{ id: 1 }] },
    { cell: "B", drivers: [], hands: [{ id: 3 }] },
  ]);
  assert.deepEqual(stale, [2]);
});

// ---- chats: which empty chats the app may drop ----

test("a local-only empty chat (opened from a card, never sent) is dropped", () => {
  assert.equal(B.chatPrunable({ msgs: [], server: false }, false), true);
});

test("a server-backed empty chat (a silent ride) is KEPT after the ride ends", () => {
  assert.equal(B.chatPrunable({ msgs: [], server: true }, false), false);
});

test("a chat with messages, or with the current ride partner, is kept", () => {
  assert.equal(B.chatPrunable({ msgs: [{ text: "hi" }], server: false }, false), false);
  assert.equal(B.chatPrunable({ msgs: [], server: false }, true), false);
});

test("an empty chat with something typed in it (a draft) is KEPT; spaces alone are no draft", () => {
  assert.equal(B.chatPrunable({ msgs: [], server: false, draft: "on my way?" }, false), false);
  assert.equal(B.chatPrunable({ msgs: [], server: false, draft: "  \n " }, false), true);
  assert.equal(B.chatPrunable({ msgs: [], server: false, draft: "" }, false), true);
});

// ---- chat_closed: the server deleted a conversation ----

test("chat_closed for a chat I have: remove it, and say why", () => {
  const a = B.chatClosedActions({ hasChat: true, isOpen: false, name: "Maria" });
  assert.equal(a.remove, true);
  assert.equal(a.close, false);
  assert.equal(a.banner, "Chat with Maria ended — they've been away a while");
});

test("chat_closed for the chat on screen: also close the panel", () => {
  const a = B.chatClosedActions({ hasChat: true, isOpen: true, name: "Maria" });
  assert.deepEqual([a.remove, a.close], [true, true]);
  assert.match(a.banner, /Maria/);
});

// (owner, 2026-12-16) a chat ended by anything but your own End chat — and
// with messages in it — STAYS, read-only, so it can be reported: never
// removed, never closed on screen; said in its corner only when not on
// screen (on screen its last line says it); your own block says nothing
test("ended, not by me, with messages: kept — not removed, not closed; said when not on screen", () => {
  for (const [endedBy, why] of [["peer", "peer"], ["declined", "peer"], ["neutral", "neutral"], [null, "away"], [undefined, "away"]]) {
    const off = B.chatClosedActions({ hasChat: true, isOpen: false, name: "Maria", endedBy, messages: true });
    assert.equal(off.keep, why, String(endedBy));
    assert.deepEqual([off.remove, off.close, off.toList], [false, false, false]);
    assert.equal(off.banner, endedBy === "declined" ? null : B.endedLine(why, "Maria"));
    const on = B.chatClosedActions({ hasChat: true, isOpen: true, name: "Maria", endedBy, messages: true, others: 2 });
    assert.equal(on.keep, why);
    assert.deepEqual([on.remove, on.close, on.toList, on.banner], [false, false, false, null]);
  }
});

test("I blocked them, with messages: kept as 'blocked' — nothing said, on screen or not", () => {
  for (const isOpen of [true, false]) {
    const a = B.chatClosedActions({ hasChat: true, isOpen, name: "Maria", endedBy: "blocked", messages: true, others: 3 });
    assert.deepEqual(a, { remove: false, keep: "blocked", close: false, toList: false, banner: null });
  }
});

test("I ended it (End chat, Remove), with messages: removed as before — never kept", () => {
  const a = B.chatClosedActions({ hasChat: true, isOpen: true, name: "Maria", endedBy: "me", messages: true });
  assert.deepEqual(a, { remove: true, close: true, toList: false, banner: null });
});

test("I blocked them, no messages: removed, as I ended it", () => {
  const a = B.chatClosedActions({ hasChat: true, isOpen: true, name: "Maria", endedBy: "blocked", messages: false, others: 2 });
  assert.deepEqual(a, { remove: true, close: false, toList: true, banner: null });
});

// (owner, 2026-12-17 — B) an ended chat is a row of its own: an empty new
// chat with them is dropped as any empty one; the ended row (its messages)
// never is
test("chatPrunable: an empty new chat — dropped; one with messages (an ended row has them) — never", () => {
  assert.equal(B.chatPrunable({ msgs: [], server: false }, false), true);
  assert.equal(B.chatPrunable({ msgs: [{ id: 1 }], server: false }, false), false);
});

test("endedLine: what the kept chat's last line says — facts only", () => {
  assert.equal(B.endedLine("peer", "Maria"), "Maria ended the chat");
  assert.equal(B.endedLine("neutral", "Maria"), "Chat with Maria ended");
  assert.equal(B.endedLine("away", "Maria"), "Chat with Maria ended — they've been away a while");
  assert.equal(B.endedLine("blocked", "Maria"), "You blocked Maria");
});

// End chat (owner, 2026-11-12): who ended it decides what's said
test("they tapped End chat: '{name} ended the chat'", () => {
  const a = B.chatClosedActions({ hasChat: true, isOpen: true, name: "Maria", endedBy: "peer" });
  assert.deepEqual([a.remove, a.close], [true, true]);
  assert.equal(a.banner, "Maria ended the chat");
});

test("I tapped End chat, no other chat: removed and closed, nothing said", () => {
  const a = B.chatClosedActions({ hasChat: true, isOpen: true, name: "Maria", endedBy: "me" });
  assert.deepEqual(a, { remove: true, close: true, toList: false, banner: null });
});

// owner, 2026-11-17: you ended it (End chat, Block) — the list, even with
// one chat left; never straight into a chat you didn't pick
test("I ended it with other chats left (even one): the list, nothing said", () => {
  for (const others of [1, 5]) {
    const a = B.chatClosedActions({ hasChat: true, isOpen: true, name: "Maria", endedBy: "me", others });
    assert.deepEqual(a, { remove: true, close: false, toList: true, banner: null });
  }
});

// (round SR review) he ended it with her request waiting: his decline's line
// ("Driver can't take this one — try another") says it — closed as any
// chat they ended (never the list: she didn't end it), nothing said over it
test("ended by him with her request (declined): closed, not the list, nothing said", () => {
  for (const others of [0, 3]) {
    const a = B.chatClosedActions({ hasChat: true, isOpen: true, name: "Maria", endedBy: "declined", others });
    assert.deepEqual(a, { remove: true, close: true, toList: false, banner: null });
  }
});

test("they or the server ended it, other chats left: closed with the banner — not the list", () => {
  for (const endedBy of ["peer", "neutral", null]) {
    const a = B.chatClosedActions({ hasChat: true, isOpen: true, name: "Maria", endedBy, others: 3 });
    assert.deepEqual([a.close, a.toList], [true, false]);
    assert.match(a.banner, /Maria/);
  }
});

test("ended by me but not on screen: nothing to move", () => {
  const a = B.chatClosedActions({ hasChat: true, isOpen: false, name: "Maria", endedBy: "me", others: 2 });
  assert.deepEqual([a.close, a.toList], [false, false]);
});

test("chat_closed for a chat I don't have (a reload already dropped it): nothing at all", () => {
  assert.deepEqual(B.chatClosedActions({ hasChat: false, isOpen: false, name: "Maria" }), {
    remove: false,
    close: false,
    toList: false,
    banner: null,
  });
});

// ---- the demo, zoomed out: its pretend people counted per hexagon ----
// (owner, 2026-11-02: the demo showed every car at every zoom; the real app
// turns them into counted hexagons, then "Zoom in to see who's around")
const h3 = require("../priv/static/h3-js.umd.js");
const HOME = { lat: 40.7154, lng: -74.0086 };
const near = (dLat, dLng) => ({ lat: HOME.lat + dLat, lng: HOME.lng + dLng });

test("demo counts: cars and hands per hexagon, in the server's {cell, drivers, hands} shape", () => {
  const res = 7;
  const here = h3.latLngToCell(HOME.lat, HOME.lng, res);
  const people = [
    { kind: "driver", pos: near(0, 0) },
    { kind: "driver", pos: near(0.0004, 0.0004) },
    { kind: "hand", pos: near(-0.0003, 0.0002) },
  ];
  const counts = B.demoCounts(h3, people, res, new Set([here]));
  assert.deepEqual(counts, [{ cell: here, drivers: 2, hands: 1 }]);
});

test("demo counts: two hexagons apart, each counted on its own", () => {
  const res = 7;
  const a = { kind: "driver", pos: near(0, 0) };
  const b = { kind: "driver", pos: near(0.2, 0.2) }; // ~25 km away: another hexagon
  const ca = h3.latLngToCell(a.pos.lat, a.pos.lng, res);
  const cb = h3.latLngToCell(b.pos.lat, b.pos.lng, res);
  assert.notEqual(ca, cb);
  const counts = B.demoCounts(h3, [a, b], res, new Set([ca, cb]));
  assert.deepEqual(
    counts.sort((x, y) => (x.cell < y.cell ? -1 : 1)),
    [{ cell: ca, drivers: 1, hands: 0 }, { cell: cb, drivers: 1, hands: 0 }].sort((x, y) => (x.cell < y.cell ? -1 : 1))
  );
});

test("demo counts: only the hexagons being watched (the screen's), never an empty one", () => {
  const res = 5;
  const here = h3.latLngToCell(HOME.lat, HOME.lng, res);
  const people = [{ kind: "driver", pos: near(0, 0) }];
  assert.deepEqual(B.demoCounts(h3, people, res, new Set()), [], "off screen: not drawn");
  assert.deepEqual(B.demoCounts(h3, [], res, new Set([here])), [], "nobody: no hexagon (never a 0)");
});

test("demo counts: someone without a position isn't counted", () => {
  const res = 7;
  const here = h3.latLngToCell(HOME.lat, HOME.lng, res);
  const counts = B.demoCounts(h3, [{ kind: "driver", pos: null }, { kind: "driver", pos: near(0, 0) }], res, new Set([here]));
  assert.deepEqual(counts, [{ cell: here, drivers: 1, hands: 0 }]);
});

// a map message applied to what the app holds for that person (owner,
// 2026-11-10): find the nearest counts what's on the map — a ghost "finds"
// someone gone, a wrong delete says "nobody" with someone right there
test("mapMessageAction: an update in a watched area upserts; in an unwatched one it takes the stale entry off (a batch folded their 'left' into it)", () => {
  const car = { type: "driver", cell: "A" };
  assert.equal(B.mapMessageAction(car, "update", { id: 1, cell: "B" }, "driver", true), "upsert");
  assert.equal(B.mapMessageAction(undefined, "update", { id: 1, cell: "B" }, "driver", true), "upsert");
  assert.equal(B.mapMessageAction(car, "update", { id: 1, cell: "B" }, "driver", false), "remove", "now somewhere unwatched: the old entry goes — never a ghost in A");
  assert.equal(B.mapMessageAction(undefined, "update", { id: 1, cell: "B" }, "driver", false), "keep");
  assert.equal(B.mapMessageAction({ type: "hand", cell: "A" }, "update", { id: 1, cell: "B" }, "driver", false), "keep", "another kind of entry: not this message's");
});

test("mapMessageAction: a 'left' only where the app has them — a late 'left' for an area they've left again keeps them; an old server's (no area) still applies", () => {
  const car = { type: "driver", cell: "B" };
  assert.equal(B.mapMessageAction(car, "left", { id: 1, cell: "B" }, "driver", true), "remove");
  assert.equal(B.mapMessageAction(car, "left", { id: 1, cell: "A" }, "driver", true), "keep", "left A — but the app has them in B: kept");
  assert.equal(B.mapMessageAction(car, "left", { id: 1 }, "driver", true), "remove", "no area named: as before");
  assert.equal(B.mapMessageAction(undefined, "left", { id: 1, cell: "B" }, "driver", true), "keep");
  assert.equal(B.mapMessageAction({ type: "ridepeer", cell: "B" }, "left", { id: 1, cell: "B" }, "driver", true), "keep", "the ride partner: never a map entry's to drop");
});

// the ride partner: an update about them in a watched cell says "upsert" —
// upsertBrowseEntry is what keeps their exact ride position (checked first
// there; test_browser/ride.mjs). Pinned so a change here is seen.
test("mapMessageAction: the ride partner — an update upserts (guarded in upsertBrowseEntry), a left keeps", () => {
  assert.equal(B.mapMessageAction({ type: "ridepeer", cell: "B" }, "update", { id: 1, cell: "B" }, "driver", true), "upsert");
  assert.equal(B.mapMessageAction({ type: "ridepeer", cell: "B" }, "update", { id: 1, cell: "Z" }, "driver", false), "keep");
  assert.equal(B.mapMessageAction({ type: "ridepeer", cell: "B" }, "left", { id: 1 }, "driver", true), "keep");
});

test("mapMessageAction, hands: the same rules as cars", () => {
  const hand = { type: "hand", cell: "A" };
  assert.equal(B.mapMessageAction(hand, "update", { id: 1, cell: "A" }, "hand", true), "upsert");
  assert.equal(B.mapMessageAction(hand, "update", { id: 1, cell: "Z" }, "hand", false), "remove", "an update elsewhere: the stale ✋ goes");
  assert.equal(B.mapMessageAction(undefined, "update", { id: 1, cell: "Z" }, "hand", false), "keep");
  assert.equal(B.mapMessageAction(hand, "left", { id: 1 }, "hand", true), "remove");
  // a car's message never touches a ✋ entry, nor the reverse
  assert.equal(B.mapMessageAction(hand, "left", { id: 1 }, "driver", true), "keep");
  assert.equal(B.mapMessageAction({ type: "driver", cell: "A" }, "update", { id: 1, cell: "Z" }, "hand", false), "keep");
  // the ride partner (a rider): never removed by a ✋ message
  assert.equal(B.mapMessageAction({ type: "ridepeer", cell: "A" }, "update", { id: 1, cell: "Z" }, "hand", false), "keep");
  assert.equal(B.mapMessageAction({ type: "ridepeer", cell: "A" }, "left", { id: 1 }, "hand", true), "keep");
});

// (owner, 2026-11-15) a close whose reason can't be said — a block, or a
// chat found gone after a reconnect: neither "away" (untrue) nor "ended it"
test("a neutral close: 'Chat with {name} ended' — no reason given", () => {
  const a = B.chatClosedActions({ hasChat: true, isOpen: true, name: "Maria", endedBy: "neutral" });
  assert.deepEqual(a, { remove: true, close: true, toList: false, banner: "Chat with Maria ended" });
});
