// Each chat's history, kept on this phone (store and forward, 4b — owner,
// 2026-11-30). Shared by the browser (HoodChatStore) and
// test_js/chatstore.test.mjs.
//
// The server keeps a message only until the recipient's phone has it (the
// app says "got"), so the history is the phones'. This device keeps, per
// account and per chat (the other person's id), the newest 20 messages:
// the server's id and time, whose it is, the text — and, apart by id, the
// server's mark (a report sends it — Hoodride.ChatTag) — and the other
// person's name (`n`: an ended chat is shown after a reload by it); no
// photos.
// `since`: where the chat begins (the server's) — anything kept from before
// it is an ended chat's, never run into a new one with the same person.
//
// A chat the other person ended (or a block, or someone away) is kept
// APART, read-only — its own copy, beside any new chat with them (owner,
// 2026-12-17, "B": never merged into one) — when it ended and how, for
// Limits.ended_chat_keep_ms from its last message so it can be reported,
// then it goes. Each ended copy is known by its last message's id (the
// server's: one per chat). One ended here (End chat) goes at once, with
// every ended copy of that person's (owner, 2026-12-17: "she wants it all
// gone"); Remove takes one ended copy. All at sign-out and account deletion
// (the privacy page). Storage can be blocked or full: then nothing is
// kept, nothing breaks — the chat shows what this page has.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.HoodChatStore = factory();
})(typeof self !== "undefined" ? self : this, function () {
  const PREFIX = "hoodride_chat_";
  // ended chats' messages kept with one person, in all
  // (Limits.ended_messages_per_person)
  const ENDED_MESSAGES = 60;

  // a live chat's copy
  function key(userId, peerId) {
    return `${PREFIX}${userId}_${peerId}`;
  }
  // an ended chat's — `k`: its last message's id
  function endedKey(userId, peerId, k) {
    return `${PREFIX}${userId}_${peerId}_${k}`;
  }

  const isMsg = (m) =>
    !!m && Number.isSafeInteger(m.id) && Number.isFinite(m.ts) && typeof m.mine === "boolean" && typeof m.text === "string";

  const isTag = (mark) => typeof mark === "string" && mark.length > 0 && mark.length <= 64;

  // the messages in `lists` (the first copy of an id wins — its mark from a
  // later copy when it has none), from `since` on, oldest first, the newest
  // `max` — only the four fields and the mark (when there is one), new objects
  function tidy(lists, since, max) {
    const seen = new Map();
    for (const list of lists)
      for (const m of list || []) {
        if (!isMsg(m) || m.id < since) continue;
        const had = seen.get(m.id);
        if (!had) seen.set(m.id, isTag(m.tag) ? { id: m.id, ts: m.ts, mine: m.mine, text: m.text, tag: m.tag } : { id: m.id, ts: m.ts, mine: m.mine, text: m.text });
        else if (had.tag == null && isTag(m.tag)) had.tag = m.tag;
      }
    const out = [...seen.values()].sort((a, b) => a.id - b.id);
    return out.slice(Math.max(0, out.length - max));
  }

  // what the phone kept and what waited on the server: one list
  function merge(kept, waiting, since, max) {
    return tidy([kept, waiting], Number.isFinite(since) ? since : 0, max);
  }

  const NONE = () => ({ since: 0, msgs: [], name: "" });
  const WHYS = ["peer", "neutral", "away", "blocked"];
  // the newest message's time (the server's, seconds) — what the 14 days
  // count from (owner, 2026-12-17)
  const lastTs = (msgs) => (msgs.length ? msgs[msgs.length - 1].ts : -Infinity);

  // rows of four (as before the marks) and the marks apart, by id — the app
  // before them still reads every message: a rollback, an old tab
  function rows(m, marksIn) {
    const marks = marksIn && typeof marksIn === "object" ? marksIn : {};
    return (Array.isArray(m) ? m : [])
      .filter((r) => Array.isArray(r) && r.length === 4)
      .map(([id, ts, mine, text]) => ({ id, ts, mine: mine === 1, text, tag: Object.prototype.hasOwnProperty.call(marks, id) ? marks[id] : undefined }));
  }
  function packed(msgs) {
    const marks = {};
    msgs.forEach((m) => {
      if (m.tag) marks[m.id] = m.tag;
    });
    const out = { m: msgs.map((m) => [m.id, m.ts, m.mine ? 1 : 0, m.text]) };
    if (Object.keys(marks).length) out.t = marks;
    return out;
  }
  function parse(storage, k) {
    const raw = storage.getItem(k);
    if (raw == null) return null;
    const v = JSON.parse(raw);
    return v && typeof v === "object" && Array.isArray(v.m) ? v : null;
  }

  // a live chat's copy: { since, msgs, name }
  function read(storage, userId, peerId) {
    if (!storage || userId == null || peerId == null) return NONE();
    try {
      const v = parse(storage, key(userId, peerId));
      if (!v) return NONE();
      const since = Number.isFinite(v.s) ? v.s : 0;
      return { since, msgs: tidy([rows(v.m, v.t)], since, Infinity), name: typeof v.n === "string" ? v.n : "" };
    } catch (_) {
      return NONE();
    }
  }

  // an ended chat's copy: { peer, key, msgs, name, at, why, unread } — `at`
  // this phone's clock; `unread` -1: not known yet (ended while away — the
  // app counts it by its read marks). null: none
  function readEnded(storage, userId, peerId, k) {
    if (!storage || userId == null || peerId == null || !Number.isSafeInteger(k)) return null;
    try {
      const v = parse(storage, endedKey(userId, peerId, k));
      if (!v || !Number.isFinite(v.a) || !WHYS.includes(v.w)) return null;
      const msgs = tidy([rows(v.m, v.t)], 0, Infinity);
      if (!msgs.length) return null;
      return { peer: Number(peerId), key: k, msgs, name: typeof v.n === "string" ? v.n : "", at: v.a, why: v.w, unread: Number.isSafeInteger(v.u) ? Math.max(-1, v.u) : 0 };
    } catch (_) {
      return null;
    }
  }

  // (its key: its last message's id — the one it was read by, kept)
  function writeEnded(storage, userId, peerId, k, e) {
    const copy = { ...packed(e.msgs), a: e.at, w: e.why };
    if (e.name) copy.n = e.name;
    if (e.unread) copy.u = e.unread;
    storage.setItem(endedKey(userId, peerId, k), JSON.stringify(copy));
  }

  // these messages kept as an ended chat of its own → its key (its last
  // message's id), null: nothing to keep. One person's ended chats hold at
  // most ENDED_MESSAGES messages in all (Limits.ended_messages_per_person —
  // owner, 2026-12-18): their OLDEST messages go first, a chat only when
  // it's empty — and BEFORE this one is written, making its room (round
  // 15: a full storage lost the newest). A count of chats let a few cheap
  // "hi"-and-end ones push out a long one; one person ending and
  // restarting chats filled the storage (round 14)
  function keepEnded(storage, userId, peerId, msgs, at, why, name, unread, max) {
    const kept = tidy([msgs], 0, max);
    if (!kept.length) return null;
    const k = kept[kept.length - 1].id;
    const theirs = keysOf(storage, userId)
      .filter((x) => x.ended != null && x.peer === Number(peerId) && x.ended !== k)
      .sort((a, b) => a.ended - b.ended)
      .map((x) => ({ x, e: readEnded(storage, userId, peerId, x.ended) }));
    let over = theirs.reduce((n, one) => n + (one.e ? one.e.msgs.length : 0), 0) + kept.length - ENDED_MESSAGES;
    for (const one of theirs) {
      if (over <= 0) break;
      if (!one.e || one.e.msgs.length <= over) {
        over -= one.e ? one.e.msgs.length : 0;
        storage.removeItem(one.x.k);
      } else {
        writeEnded(storage, userId, peerId, one.x.ended, { ...one.e, msgs: one.e.msgs.slice(over) });
        over = 0;
      }
    }
    writeEnded(storage, userId, peerId, k, { msgs: kept, at, why, name, unread: Number.isSafeInteger(unread) ? unread : 0 });
    return k;
  }

  // the live chat's copy now: these (the newest `max`, from `since` on) —
  // none left, the copy goes. What the copy kept of an OLDER chat with them
  // (from before where this one begins) is kept apart as an ended chat,
  // "neutral", at `at` — never dropped (round 12: a reload saved the new
  // chat first and the old one was gone — the other person could wipe it by
  // ending, then writing while she was away). `name`: the other person's
  // (the copy's own kept when not given)
  function save(storage, userId, peerId, since, msgs, max = 20, name, at = Date.now()) {
    if (!storage || userId == null || peerId == null) return;
    const s = Number.isFinite(since) ? since : 0;
    try {
      const c = read(storage, userId, peerId);
      const keep = tidy([msgs], s, max);
      const nm = typeof name === "string" && name ? name : c.name;
      const ids = new Set(keep.map((m) => m.id));
      const older = c.msgs.filter((m) => m.id < s && !ids.has(m.id));
      if (older.length) keepEnded(storage, userId, peerId, older, at, "neutral", nm, -1, max);
      if (!keep.length) return storage.removeItem(key(userId, peerId));
      const copy = { s, ...packed(keep) };
      if (nm) copy.n = nm;
      storage.setItem(key(userId, peerId), JSON.stringify(copy));
    } catch (_) {}
  }

  // the chat ended — not here (owner, 2026-12-16): these messages kept
  // apart, read-only, with when (`at`, this phone's clock) and how (`why`:
  // "peer" — they ended it; "blocked" — you blocked them; "away";
  // "neutral" — nothing more can be said); the live copy gone. `unread`:
  // of theirs not read yet — still unread after a reload. → its key (null:
  // nothing kept — nothing to report)
  function end(storage, userId, peerId, msgs, at, why, name, unread = 0, max = 20) {
    if (!storage || userId == null || peerId == null || !WHYS.includes(why) || !Number.isFinite(at)) return null;
    try {
      const nm = typeof name === "string" && name ? name : read(storage, userId, peerId).name;
      let k;
      try {
        k = keepEnded(storage, userId, peerId, msgs, at, why, nm, unread, max);
      } catch (_) {
        // (storage full: the live copy holds the same messages — it goes
        // first, making room; then the ended one — round 14. Still no
        // room: the live copy put back, never both lost — round 15)
        const live = storage.getItem(key(userId, peerId));
        storage.removeItem(key(userId, peerId));
        try {
          k = keepEnded(storage, userId, peerId, msgs, at, why, nm, unread, max);
        } catch (e) {
          if (live != null) storage.setItem(key(userId, peerId), live);
          throw e;
        }
      }
      storage.removeItem(key(userId, peerId));
      return k;
    } catch (_) {
      return null;
    }
  }

  // an ended chat's how and unread now (`changes`: {why?, unread?}) — the
  // rest as it was
  function updateEnded(storage, userId, peerId, k, changes) {
    try {
      const e = readEnded(storage, userId, peerId, k);
      if (!e) return;
      if (WHYS.includes(changes.why)) e.why = changes.why;
      if (Number.isSafeInteger(changes.unread)) e.unread = Math.max(0, changes.unread);
      writeEnded(storage, userId, peerId, k, e);
    } catch (_) {}
  }

  function forgetEnded(storage, userId, peerId, k) {
    if (!storage || userId == null || peerId == null) return;
    try {
      storage.removeItem(endedKey(userId, peerId, k));
    } catch (_) {}
  }

  // this device's keys for `userId` (null: every account's), with the peer
  // and — an ended copy's — its key
  function keysOf(storage, userId) {
    const out = [];
    const head = userId == null ? PREFIX : `${PREFIX}${userId}_`;
    for (let i = 0; i < storage.length; i++) {
      const k = storage.key(i);
      if (!k || !k.startsWith(head)) continue;
      const m = /^(\d+)_(\d+)(?:_(\d+))?$/.exec(k.slice(PREFIX.length));
      if (m && (userId == null || m[1] === String(userId))) out.push({ k, peer: Number(m[2]), ended: m[3] == null ? null : Number(m[3]) });
    }
    return out;
  }

  // the ended chats kept while their newest message is less than `keepS`
  // old (the server's `nowS`, seconds — owner, 2026-12-17: the 14 days
  // count from the last message), oldest first: [readEnded's]; the ones
  // past it (or unreadable) gone
  function kept(storage, userId, nowS, keepS) {
    if (!storage || userId == null) return [];
    try {
      const out = [];
      keysOf(storage, userId).forEach((x) => {
        if (x.ended == null) return;
        const e = readEnded(storage, userId, x.peer, x.ended);
        if (e && lastTs(e.msgs) + keepS > nowS) out.push(e);
        else storage.removeItem(x.k);
      });
      return out.sort((a, b) => a.key - b.key);
    } catch (_) {
      return [];
    }
  }

  // the live chat's copy gone
  function forget(storage, userId, peerId) {
    if (!storage || userId == null || peerId == null) return;
    try {
      storage.removeItem(key(userId, peerId));
    } catch (_) {}
  }

  function drop(storage, keys) {
    keys.forEach((k) => storage.removeItem(k));
  }

  // everything with that person — the live chat's copy and every ended
  // one (your own End chat: owner, 2026-12-17)
  function forgetPeer(storage, userId, peerId) {
    if (!storage || userId == null || peerId == null) return;
    try {
      drop(storage, keysOf(storage, userId).filter((x) => x.peer === Number(peerId)).map((x) => x.k));
    } catch (_) {}
  }

  // the people with a live chat's copy
  function peers(storage, userId) {
    if (!storage || userId == null) return [];
    try {
      return keysOf(storage, userId)
        .filter((x) => x.ended == null)
        .map((x) => x.peer);
    } catch (_) {
      return [];
    }
  }

  function forgetAccount(storage, userId) {
    if (!storage || userId == null) return;
    try {
      drop(storage, keysOf(storage, userId).map((x) => x.k));
    } catch (_) {}
  }

  function forgetAll(storage) {
    if (!storage) return;
    try {
      drop(storage, keysOf(storage, null).map((x) => x.k));
    } catch (_) {}
  }

  // the chats the server has now (every page of the list seen; `sinceOf`:
  // where each begins, the server's): a live copy of any other ended while
  // this phone was away — kept as ended at `now`, "neutral" (how, it can't
  // know: owner, 2026-12-16); its unread not known (-1). One the server
  // has, begun again while away: what was kept from before where it begins
  // — an ended chat of its own (owner, 2026-12-17). Ended copies: as they
  // are. No `now` (an older caller): the rest's live copies go, as before
  function prune(storage, userId, keep, now, sinceOf, max = 20) {
    if (!storage || userId == null) return;
    try {
      const ids = new Set([...keep].map(String));
      keysOf(storage, userId).forEach((x) => {
        if (x.ended != null) return;
        const c = read(storage, userId, x.peer);
        if (ids.has(String(x.peer))) {
          const since = sinceOf && sinceOf.get(x.peer);
          if (Number.isFinite(since) && Number.isFinite(now) && c.msgs.some((m) => m.id < since)) save(storage, userId, x.peer, since, c.msgs, max, c.name, now);
        } else if (Number.isFinite(now)) end(storage, userId, x.peer, c.msgs, now, "neutral", c.name, -1, max);
        else storage.removeItem(x.k);
      });
    } catch (_) {}
  }

  // at most `max` copies kept, live or ended: the ones with the newest
  // messages (chats on pages never scrolled to end while nothing else
  // removes their copies)
  function trim(storage, userId, max) {
    if (!storage || userId == null) return;
    try {
      const all = keysOf(storage, userId).map((x) => {
        const msgs = x.ended == null ? read(storage, userId, x.peer).msgs : (readEnded(storage, userId, x.peer, x.ended) || { msgs: [] }).msgs;
        return { k: x.k, newest: msgs.length ? msgs[msgs.length - 1].id : -1 };
      });
      if (all.length <= max) return;
      all.sort((a, b) => b.newest - a.newest);
      drop(storage, all.slice(Math.max(0, max)).map((x) => x.k));
    } catch (_) {}
  }

  // what a report sends of a chat (Hoodride.Reports — owner, 2026-12-16):
  // the messages in `lists` with the server's mark, each once, oldest
  // first — the newest `max`; and EVERY ended chat with them (`ended`: each
  // a list of messages, oldest chat first — owner, 2026-12-18) its own
  // newest `max`, before them, each marked `e` with its chat's number from
  // 1 (the server keeps them apart by it; at most ENDED_MESSAGES in all).
  // No date: the server takes a real message however old (owner,
  // 2026-12-17). The oldest left out until they're at most `bytes` as JSON
  // (UTF-8), so the report fits
  function forReport(lists, max, bytes, ended = []) {
    const pick = (ls) => tidy(ls, 0, Infinity).filter((m) => m.tag != null).slice(-max);
    const now = pick(lists);
    const ids = new Set(now.map((m) => m.id));
    const before = [];
    let n = 0;
    for (const c of ended) {
      const part = pick([c]).filter((m) => !ids.has(m.id));
      if (!part.length) continue;
      n++;
      part.forEach((m) => {
        ids.add(m.id);
        before.push({ id: m.id, ts: m.ts, mine: m.mine, text: m.text, tag: m.tag, e: n });
      });
    }
    const chat = [...before.slice(-ENDED_MESSAGES), ...now.map((m) => ({ id: m.id, ts: m.ts, mine: m.mine, text: m.text, tag: m.tag }))].sort((a, b) => a.id - b.id);
    const size = (list) => new TextEncoder().encode(JSON.stringify(list)).length;
    while (chat.length && size(chat) > bytes) chat.shift();
    return chat;
  }

  return { ENDED_MESSAGES, key, endedKey, merge, read, readEnded, save, end, updateEnded, forgetEnded, kept, forget, forgetPeer, forgetAccount, forgetAll, peers, prune, trim, forReport };
});
