// How server data merges into what the app holds — pure rules, no DOM or
// map, so test_js/browse.test.mjs runs them in Node (app.js only wires
// them up: the "Humble Object" split, as in sync.js and viewport.js).
//
// A FULL SNAPSHOT REPLACES ITS CELL; a live update only patches. The app
// removes a marker only on a *_left event, so anything that left while we
// couldn't hear it (a reconnect, a role switch) stayed forever as a ghost.
// The snapshot for a cell is the whole truth for that cell: whatever we
// hold there that it doesn't list is gone.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.HoodBrowse = factory();
})(typeof self !== "undefined" ? self : this, function () {
  // the words in the reader's language (i18n.js): HoodI18n in the page,
  // the file itself in the Node tests
  const I18n = typeof HoodI18n !== "undefined" ? HoodI18n : require("./i18n.js");
  const { t } = I18n;
  // entries: Map id → {type: "driver" | "hand" | "ridepeer", cell}
  // snaps:   [{cell, drivers?: [{id}], hands?: [{id}]}] — a layer the
  //          snapshot doesn't carry counts as empty (a one-sided snapshot
  //          after a role change clears the other layer too)
  // → the ids to remove. The ride partner is never touched: it isn't a
  //   map marker and no snapshot speaks for it.
  function staleInSnapshot(entries, snaps) {
    const listed = new Map(); // cell → Set of ids the snapshot lists
    for (const s of snaps) {
      const ids = new Set();
      (s.drivers || []).forEach((d) => ids.add(d.id));
      (s.hands || []).forEach((h) => ids.add(h.id));
      listed.set(s.cell, ids);
    }
    const stale = [];
    entries.forEach((e, id) => {
      if (e.type === "ridepeer") return;
      const ids = listed.get(e.cell);
      if (ids && !ids.has(id)) stale.push(id);
    });
    return stale;
  }

  // A map message about one person, applied to what the app holds for them
  // (`entry`: {type, cell} or none): "upsert" | "remove" | "keep".
  //   - an update in an area the app watches: upsert;
  //   - an update in an area it DOESN'T watch: what it had of them is stale
  //     — they're elsewhere now — so it goes (a batch keeps only a person's
  //     newest message: their "left" was folded into this update, and
  //     ignoring the update would leave a ghost where they were);
  //   - a "left": the server sends only the person's id (its privacy rule:
  //     each message carries exactly itself), so it's applied by id — a
  //     stale one for an area no longer watched is dropped by the server
  //     (world_channel's held check). Should a "left" ever name its area,
  //     it's applied only where the app has them.
  function mapMessageAction(entry, kind, msg, type, wanted) {
    const mine = !!entry && entry.type === type;
    if (kind === "update") return wanted ? "upsert" : mine ? "remove" : "keep";
    if (!mine) return "keep";
    if (msg && msg.cell && entry.cell && entry.cell !== msg.cell) return "keep";
    return "remove";
  }

  // An empty chat the app may drop: one opened from a card and never sent
  // (it exists only here). A chat the server holds — a ride's, which
  // exists from ride start even if nobody types — stays, so a silent ride's
  // partner is still in the inbox afterwards.
  // chat: {msgs, server}; isRidePeer: the chat is with the current ride's partner
  function chatPrunable(chat, isRidePeer) {
    // something typed and not sent (a draft) keeps it too, as WhatsApp's
    // "Draft" (owner, 2026-11-07)
    return !chat.msgs.length && !chat.server && !isRidePeer && !(chat.draft || "").trim();
  }

  // The server deleted a conversation (one of the two was gone past grace):
  // drop it, close it if it's on screen, and say plainly why — only if this
  // app still had it (after a reload it's simply not there).
  // endedBy: "peer" — they tapped End chat: say so; "me" — you did: nothing
  // to say; else the server ended it (they've been away past grace)
  // `others`: the chats left after this one. Ended by YOU (End chat, Block)
  // with others left: the chat list — even one left; none left: closed
  // (owner, 2026-11-17: as ‹, and as messengers — never into a chat you
  // didn't pick). Ended by them or the server: closed, with the banner
  //
  // (owner, 2026-12-16) `messages`: it has messages to keep. Ended by
  // anything but your own End chat (or Remove), it STAYS, read-only, so it
  // can be reported (Limits.ended_chat_keep_ms): `keep` says how it ended —
  // its last line (endedLine) — never removed, never closed on screen; said
  // in its corner only when not on screen. Your own block ("blocked"): kept
  // too, nothing said. With no messages: as before (a block as your end)
  function chatClosedActions({ hasChat, isOpen, name, endedBy, others = 0, messages = false }) {
    if (!hasChat) return { remove: false, close: false, toList: false, banner: null };
    if (messages && endedBy !== "me") {
      const keep = endedBy === "blocked" ? "blocked" : endedBy === "peer" || endedBy === "declined" ? "peer" : endedBy === "neutral" ? "neutral" : "away";
      const banner = isOpen || endedBy === "blocked" || endedBy === "declined" ? null : endedLine(keep, name);
      return { remove: false, keep, close: false, toList: false, banner };
    }
    if (endedBy === "blocked") endedBy = "me";
    const toList = !!isOpen && endedBy === "me" && others > 0;
    // "neutral": no reason can be given — a block, or a chat found gone
    // after a reconnect (owner, 2026-11-15)
    // "declined": he ended it with her request waiting — his decline's line
    // says it; closed as any chat they ended, nothing over it (round SR)
    const banner =
      endedBy === "me" || endedBy === "declined"
        ? null
        : endedBy === "peer"
          ? t("{name} ended the chat", { name })
          : endedBy === "neutral"
            ? t("Chat with {name} ended", { name })
            : t("Chat with {name} ended — they've been away a while", { name });
    return { remove: true, close: !!isOpen && !toList, toList, banner };
  }

  // a kept ended chat's last line (owner, 2026-12-16): how it ended, as
  // the server said — facts only (a block on you is "ended", never named)
  function endedLine(why, name) {
    if (why === "peer") return t("{name} ended the chat", { name });
    if (why === "blocked") return t("You blocked {name}", { name });
    if (why === "neutral") return t("Chat with {name} ended", { name });
    return t("Chat with {name} ended — they've been away a while", { name });
  }

  // PILES. Fuzzed markers in one block sit on EXACTLY the same point, so
  // they'd stack with only the top one tappable — and zooming never
  // separates identical points. One marker per (type, spot) instead; a tap
  // on a pile opens a list (research: lists beat tiny fanned-out pins on
  // phones, and bare numbered bubbles confuse people). The ride partner is
  // its own marker, never piled.
  // entries: Map id → {type, spot} → [{key, type, spot, ids}] in entry order
  function groupMarkers(entries) {
    const groups = new Map();
    entries.forEach((e, id) => {
      if (e.type === "ridepeer") return;
      const key = `${e.type}:${e.spot}`;
      if (!groups.has(key)) groups.set(key, { key, type: e.type, spot: e.spot, ids: [] });
      groups.get(key).ids.push(id);
    });
    return [...groups.values()];
  }

  // a visible pile, not an abstract number: up to three icons, then +N
  function pileLook(n) {
    return { icons: Math.min(n, 3), more: Math.max(0, n - 3) };
  }

  // names arrive only by `reveal` (or a message/request); ask only once
  function needsReveal(peer) {
    return !peer.name || peer.name === "…";
  }

  // the server speaks a different wire protocol than this (cached) app:
  // offer a reload. A server that doesn't say (older) never nags.
  function versionMismatch(serverV, appV) {
    return serverV !== undefined && serverV !== null && serverV !== appV;
  }

  // The demo, zoomed out (owner, 2026-11-02): its pretend people counted
  // per hexagon at the ladder's res, in the server's shape — {cell, drivers,
  // hands} — so the real hexagon layer draws them by the real rules (who
  // sees which side: app.js renderAggLayer). Only the watched (on-screen)
  // hexagons, never an empty one.
  // people: [{kind: "driver" | "hand", pos: {lat, lng} | null}]
  function demoCounts(h3, people, res, watched) {
    const byCell = new Map();
    for (const p of people) {
      if (!p.pos) continue;
      const cell = h3.latLngToCell(p.pos.lat, p.pos.lng, res);
      if (!watched.has(cell)) continue;
      const c = byCell.get(cell) || { cell, drivers: 0, hands: 0 };
      if (p.kind === "driver") c.drivers++;
      else if (p.kind === "hand") c.hands++;
      byCell.set(cell, c);
    }
    return [...byCell.values()].filter((c) => c.drivers + c.hands > 0);
  }

  return {
    mapMessageAction,
    staleInSnapshot,
    chatPrunable,
    chatClosedActions,
    endedLine,
    demoCounts,
    groupMarkers,
    pileLook,
    needsReveal,
    versionMismatch,
  };
});
