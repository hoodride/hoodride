// The device you chose last wins: what this tab says when it connects.
// Shared by the browser (HoodSession) and test_js/session.test.mjs.
//
// The server gives a tab a STAMP (a fencing token, Hoodride.SessionStamp)
// when a connect of it is a CHOICE: a page load, a refresh, "Use here".
// Until the tab has its stamp, connecting is that choice (takeover). After,
// every connect is automatic and carries the stamp: it gets in only if no
// newer choice exists — so a phone that missed "you moved" can't come back
// and kick the laptop in use.
//
// The stamp lives in this page's memory only: a duplicated tab copies
// sessionStorage, and two tabs holding one stamp would both pass as "the
// chosen one". The one exception is our silent update reload (update.js):
// not a choice, so it hands the stamp to the reloaded page in a one-time
// note, read and deleted the moment the page starts.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.HoodSession = factory();
})(typeof self !== "undefined" ? self : this, function () {
  const NOTE = "hoodride_quiet_reload_stamp";

  // the socket params of the next connect attempt (strings: they travel in
  // the URL; a stamp is ~1.8e15 µs, inside JS's exact integers)
  function connectParams(stamp) {
    return stamp === null || stamp === undefined
      ? { takeover: "true" }
      : { stamp: String(stamp), takeover: "false" };
  }

  // just before our own silent reload
  function noteQuietReload(storage, stamp) {
    if (stamp === null || stamp === undefined) return;
    try {
      storage.setItem(NOTE, String(stamp));
    } catch (_) {}
  }

  // at page start: the stamp a quiet reload handed over, or null (a page
  // load the user caused). Read once: the next refresh is a choice again.
  function takeQuietReload(storage) {
    try {
      const v = storage.getItem(NOTE);
      storage.removeItem(NOTE);
      return v !== null && /^[1-9]\d{0,19}$/.test(v) ? Number(v) : null;
    } catch (_) {
      return null;
    }
  }

  // (owner, 2026-12-06, "C") her kept trip (the request form's draft,
  // memory only) across a reload of the app's own — back from Settings after
  // "blocked" (it takes the browser's new "allow"), new Terms — or her tap on
  // "Update available" (app.js reloadKeepingTrip): each wiped her trip. Noted just before
  // it, read and deleted the moment the page starts — this tab only
  // (sessionStorage), never kept, never read twice
  // Each hand-over carries the account it came from: restored only into
  // that account — a second tab signed in as someone else, the reload landed
  // there with the first's trip and text (round AL review, 2026-12-06).
  // None without an account (signed out, the demo)
  const TRIP = "hoodride_trip_across_reload";
  const TRIP_FIELDS = ["req-pickup-text", "req-dest-text", "req-note", "req-amount"];
  const isOwner = (o) => Number.isSafeInteger(o) && o > 0;
  function noteTrip(storage, trip, owner) {
    if (!trip || !isOwner(owner)) return;
    try {
      storage.setItem(TRIP, JSON.stringify({ owner, trip }));
    } catch (_) {}
  }
  const place = (p) =>
    p === null || (!!p && typeof p === "object" && Number.isFinite(p.lat) && Number.isFinite(p.lng) && typeof p.spot === "string");
  // → {owner, trip} or null
  function takeTrip(storage) {
    let raw = null;
    try {
      raw = storage.getItem(TRIP);
      storage.removeItem(TRIP);
    } catch (_) {
      return null;
    }
    try {
      const held = JSON.parse(raw);
      const trip = held && held.trip;
      const v = trip && trip.values;
      const ok =
        isOwner(held.owner) &&
        !!v &&
        typeof v === "object" &&
        !Array.isArray(v) &&
        Object.keys(v).length === TRIP_FIELDS.length &&
        TRIP_FIELDS.every((k) => typeof v[k] === "string" && v[k].length <= 1000) &&
        place(trip.pickup) &&
        place(trip.dest);
      return ok ? { owner: held.owner, trip: { pickup: trip.pickup, dest: trip.dest, values: v } } : null;
    } catch (_) {
      return null;
    }
  }

  // …and her unsent chat text across the same reloads (new Terms: she can't
  // send it before agreeing — round AJ2 review, 2026-12-06), by the person:
  // their name with it (a first message: the chat only on her phone, the
  // person unknown after the reload — round AL) and a "server" flag (kept
  // for the shape; app.js puts every draft back the same way). Read and
  // deleted the moment the page starts
  const DRAFTS = "hoodride_drafts_across_reload";
  function noteDrafts(storage, drafts, owner) {
    if (!drafts || Object.keys(drafts).length === 0 || !isOwner(owner)) return;
    try {
      storage.setItem(DRAFTS, JSON.stringify({ owner, drafts }));
    } catch (_) {}
  }
  // → {owner, drafts: {id: {text, name, server}}} (owner null: none)
  function takeDrafts(storage) {
    const none = { owner: null, drafts: {} };
    let raw = null;
    try {
      raw = storage.getItem(DRAFTS);
      storage.removeItem(DRAFTS);
    } catch (_) {
      return none;
    }
    try {
      const held = JSON.parse(raw);
      if (!held || !isOwner(held.owner)) return none;
      const d = held.drafts;
      if (!d || typeof d !== "object" || Array.isArray(d)) return none;
      const out = {};
      for (const [id, x] of Object.entries(d).slice(0, 100)) {
        const ok =
          /^[1-9]\d{0,15}$/.test(id) &&
          !!x &&
          typeof x.text === "string" &&
          x.text.length > 0 &&
          x.text.length <= 10000 &&
          typeof x.name === "string" &&
          x.name.length <= 200 &&
          typeof x.server === "boolean";
        if (ok) out[id] = { text: x.text, name: x.name, server: x.server };
      }
      return { owner: held.owner, drafts: out };
    } catch (_) {
      return none;
    }
  }

  // …and the chat on screen across the same reloads: the person's id, or
  // "list" — the same view after (back from Settings it closed: Chrome's
  // Page Lifecycle guide, save the state when hidden and restore the view;
  // later list #15, 2026-12-10). Read and deleted the moment the page starts
  const OPEN_CHAT = "hoodride_chat_open_across_reload";
  const isOpen = (o) => o === "list" || isOwner(o);
  function noteOpenChat(storage, open, owner) {
    if (!isOpen(open) || !isOwner(owner)) return;
    try {
      storage.setItem(OPEN_CHAT, JSON.stringify({ owner, open }));
    } catch (_) {}
  }
  // → {owner, open} (owner null: none)
  function takeOpenChat(storage) {
    const none = { owner: null, open: null };
    let raw = null;
    try {
      raw = storage.getItem(OPEN_CHAT);
      storage.removeItem(OPEN_CHAT);
    } catch (_) {
      return none;
    }
    try {
      const held = JSON.parse(raw);
      return held && isOwner(held.owner) && isOpen(held.open) ? { owner: held.owner, open: held.open } : none;
    } catch (_) {
      return none;
    }
  }

  // where "Sign in with Google" goes: Google, except on this machine, where
  // the dev login works (the server allows it only for a local request)
  function loginRoute(hostname) {
    return ["localhost", "127.0.0.1", "[::1]"].includes(hostname) ? "dev" : "google";
  }

  return { connectParams, noteQuietReload, takeQuietReload, noteTrip, takeTrip, noteDrafts, takeDrafts, noteOpenChat, takeOpenChat, loginRoute };
});
