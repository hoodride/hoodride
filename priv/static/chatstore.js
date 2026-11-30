// Each chat's history, kept on this phone (store and forward, 4b — owner,
// 2026-11-30). Shared by the browser (HoodChatStore) and
// test_js/chatstore.test.mjs.
//
// The server keeps a message only until the recipient's phone has it (the
// app says "got"), so the history is the phones'. This device keeps, per
// account and per chat (the other person's id), the newest 20 messages:
// the server's id and time, whose it is, the text — no names, no photos.
// `since`: where the chat begins (the server's) — anything kept from before
// it is an ended chat's, never run into a new one with the same person.
// Gone when the chat ends, at sign-out, at account deletion (the privacy
// page). Storage can be blocked or full: then nothing is kept, nothing
// breaks — the chat shows what this page has.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.HoodChatStore = factory();
})(typeof self !== "undefined" ? self : this, function () {
  const PREFIX = "hoodride_chat_";

  function key(userId, peerId) {
    return `${PREFIX}${userId}_${peerId}`;
  }

  const isMsg = (m) =>
    !!m && Number.isSafeInteger(m.id) && Number.isFinite(m.ts) && typeof m.mine === "boolean" && typeof m.text === "string";

  // the messages in `lists` (the first copy of an id wins), from `since`
  // on, oldest first, the newest `max` — only the four fields, new objects
  function tidy(lists, since, max) {
    const seen = new Map();
    for (const list of lists)
      for (const m of list || [])
        if (isMsg(m) && m.id >= since && !seen.has(m.id)) seen.set(m.id, { id: m.id, ts: m.ts, mine: m.mine, text: m.text });
    const out = [...seen.values()].sort((a, b) => a.id - b.id);
    return out.slice(Math.max(0, out.length - max));
  }

  // what the phone kept and what waited on the server: one list
  function merge(kept, waiting, since, max) {
    return tidy([kept, waiting], Number.isFinite(since) ? since : 0, max);
  }

  const NONE = () => ({ since: 0, msgs: [] });

  function read(storage, userId, peerId) {
    if (!storage || userId == null || peerId == null) return NONE();
    try {
      const raw = storage.getItem(key(userId, peerId));
      if (raw == null) return NONE();
      const v = JSON.parse(raw);
      if (!v || typeof v !== "object" || !Array.isArray(v.m)) return NONE();
      const since = Number.isFinite(v.s) ? v.s : 0;
      const msgs = v.m
        .filter((r) => Array.isArray(r) && r.length === 4)
        .map(([id, ts, mine, text]) => ({ id, ts, mine: mine === 1, text }));
      return { since, msgs: tidy([msgs], since, Infinity) };
    } catch (_) {
      return NONE();
    }
  }

  // the chat's copy now: these (the newest `max`, from `since` on) — none
  // left, the copy goes
  function save(storage, userId, peerId, since, msgs, max = 20) {
    if (!storage || userId == null || peerId == null) return;
    const s = Number.isFinite(since) ? since : 0;
    const keep = tidy([msgs], s, max);
    try {
      if (!keep.length) return storage.removeItem(key(userId, peerId));
      storage.setItem(key(userId, peerId), JSON.stringify({ s, m: keep.map((m) => [m.id, m.ts, m.mine ? 1 : 0, m.text]) }));
    } catch (_) {}
  }

  function forget(storage, userId, peerId) {
    if (!storage || userId == null || peerId == null) return;
    try {
      storage.removeItem(key(userId, peerId));
    } catch (_) {}
  }

  // this device's keys for `userId` (null: every account's), with the peer
  function keysOf(storage, userId) {
    const out = [];
    const head = userId == null ? PREFIX : `${PREFIX}${userId}_`;
    for (let i = 0; i < storage.length; i++) {
      const k = storage.key(i);
      if (!k || !k.startsWith(head)) continue;
      const m = /^(\d+)_(\d+)$/.exec(k.slice(PREFIX.length));
      if (m && (userId == null || m[1] === String(userId))) out.push({ k, peer: Number(m[2]) });
    }
    return out;
  }

  function peers(storage, userId) {
    if (!storage || userId == null) return [];
    try {
      return keysOf(storage, userId).map((x) => x.peer);
    } catch (_) {
      return [];
    }
  }

  function drop(storage, keys) {
    keys.forEach((k) => storage.removeItem(k));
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

  // the chats the server has now (every page of the list seen): the rest
  // ended while this phone was away — their copies go
  function prune(storage, userId, keep) {
    if (!storage || userId == null) return;
    try {
      const ids = new Set([...keep].map(String));
      drop(storage, keysOf(storage, userId).filter((x) => !ids.has(String(x.peer))).map((x) => x.k));
    } catch (_) {}
  }

  // at most `max` chats kept: the ones with the newest messages (chats on
  // pages never scrolled to end while nothing else removes their copies)
  function trim(storage, userId, max) {
    if (!storage || userId == null) return;
    try {
      const all = keysOf(storage, userId).map((x) => {
        const msgs = read(storage, userId, x.peer).msgs;
        return { k: x.k, newest: msgs.length ? msgs[msgs.length - 1].id : -1 };
      });
      if (all.length <= max) return;
      all.sort((a, b) => b.newest - a.newest);
      drop(storage, all.slice(Math.max(0, max)).map((x) => x.k));
    } catch (_) {}
  }

  return { key, merge, read, save, forget, forgetAccount, forgetAll, peers, prune, trim };
});
