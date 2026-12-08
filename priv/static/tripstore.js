// Trips and your own phone number, kept on this phone only (owner,
// 2026-12-03). Shared by the browser (HoodTripStore) and
// test_js/tripstore.test.mjs.
//
// YOUR NUMBER: optional, added in Settings, never on the server and never on
// your card. When a ride starts, the app sends it over that ride's channel
// to your ride partner (the server passes it on and keeps no copy).
//
// TRIPS: one entry per ride, newest first — the other person's id, name,
// photo link, their car and payment methods if they drove, and their number
// if they added one (for something left behind). No fixed count: kept until
// sign-out, account deletion or a sign-in found expired (the privacy page);
// the oldest go first when the phone's storage is full, and past MAX (a
// ceiling, so trips never crowd out chats in the site's shared ~5 MB).
// Storage blocked or full: nothing kept, nothing breaks.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.HoodTripStore = factory();
})(typeof self !== "undefined" ? self : this, function () {
  const TRIPS = "hoodride_trips_";
  const PHONE = "hoodride_myphone_";
  // a driver asked for their number once (Add or Skip), per account
  const ASKED = "hoodride_phoneasked_";
  const MAX = 1000;
  // what a number may look like (owner, 2026-12-03): digits, a leading +,
  // spaces ( ) - . — at least 4 digits (Niue's landlines are 4), no digit
  // maximum (a number written with its 00 / 011 exit code counts those
  // too), at most 32 characters (Hoodride.Limits phone_chars). A format
  // check only: not proof the number is theirs.
  const MAX_CHARS = 32;
  const MIN_DIGITS = 4;

  // the number as it will be kept and sent (spaces tidied), or null
  function cleanPhone(raw) {
    if (typeof raw !== "string") return null;
    // (invisible formatting marks out first: a number copied from Contacts
    // on a Mac comes wrapped in direction marks — review, 2026-12-03)
    const s = raw.replace(/\p{Cf}/gu, "").trim().replace(/\s+/g, " ");
    if (!s || s.length > MAX_CHARS) return null;
    if (!/^\+?[0-9 ()\-.]+$/.test(s)) return null;
    const digits = s.replace(/\D/g, "").length;
    return digits >= MIN_DIGITS ? s : null;
  }

  // a tel: link's number: the + and the digits only
  function telHref(phone) {
    const s = cleanPhone(phone);
    return s ? "tel:" + (s.startsWith("+") ? "+" : "") + s.replace(/\D/g, "") : null;
  }

  // an sms: link's number (💬 Text — step 4, owner 2026-12-06): the same
  function smsHref(phone) {
    const tel = telHref(phone);
    return tel ? "sms:" + tel.slice(4) : null;
  }

  function readPhone(storage, userId) {
    if (!storage || userId == null) return null;
    try {
      return cleanPhone(storage.getItem(PHONE + userId));
    } catch (_) {
      return null;
    }
  }

  // saved: true; blocked or full storage: false. Empty or null: removed.
  function savePhone(storage, userId, phone) {
    if (!storage || userId == null) return false;
    try {
      if (phone == null || phone === "") {
        storage.removeItem(PHONE + userId);
        return true;
      }
      const s = cleanPhone(phone);
      if (!s) return false;
      storage.setItem(PHONE + userId, s);
      return true;
    } catch (_) {
      return false;
    }
  }

  // asked already, on this phone (storage blocked: as if never asked)
  function askedPhone(storage, userId) {
    if (!storage || userId == null) return false;
    try {
      return storage.getItem(ASKED + userId) === "1";
    } catch (_) {
      return false;
    }
  }
  function markAskedPhone(storage, userId) {
    if (!storage || userId == null) return;
    try {
      storage.setItem(ASKED + userId, "1");
    } catch (_) {}
  }

  const str = (v, max) => (typeof v === "string" && v.length <= max ? v : null);

  // a price past any request's (the server's cap, Limits
  // request_amount_max — the request form's AMOUNT_MAX): not one — dropped
  const PRICE_MAX = 9999999;

  // one trip, only the known fields (anything else dropped)
  function tidyTrip(x) {
    if (!x || typeof x !== "object") return null;
    const ride = str(x.ride, 64);
    if (!ride || !Number.isFinite(x.at) || (x.role !== "rider" && x.role !== "driver")) return null;
    if (!Number.isSafeInteger(x.peer)) return null;
    return {
      ride,
      at: x.at,
      role: x.role,
      peer: x.peer,
      name: str(x.name, 200) || "",
      photo: str(x.photo, 2000),
      car: str(x.car, 300),
      payments: Array.isArray(x.payments) ? x.payments.filter((p) => typeof p === "string" && p.length <= 100).slice(0, 5) : [],
      phone: cleanPhone(x.phone),
      pickup: tidyPlace(x.pickup),
      dest: tidyPlace(x.dest),
      // the ride's price as the request set it — 0 a free ride; none (an
      // older trip): no line (owner, 2026-12-07)
      price: typeof x.price === "number" && Number.isFinite(x.price) && x.price >= 0 && x.price <= PRICE_MAX ? x.price : null,
    };
  }

  // A ride's place (step 4, owner 2026-12-06): kept by BOTH phones — what
  // the rider set: the words typed, the point (exact if she picked it on
  // the map — pin; for "Current location", where she was when she sent
  // the request — not a pin: owner, 2026-12-07).
  // Nothing in it (no words, no point): none
  function tidyPlace(p) {
    if (!p || typeof p !== "object") return null;
    const text = typeof p.text === "string" ? p.text.slice(0, 200) : "";
    const ok = Number.isFinite(p.lat) && Number.isFinite(p.lng) && Math.abs(p.lat) <= 90 && Math.abs(p.lng) <= 180;
    const lat = ok ? p.lat : null;
    const lng = ok ? p.lng : null;
    if (!text.trim() && lat === null) return null;
    return { text, lat, lng, pin: ok && p.pin === true };
  }

  // a ride's places from its exact trip (the server's, at Accept) — or none
  function placesOf(trip) {
    if (!trip) return { pickup: null, dest: null };
    const pickup = trip.pickup || null;
    const dest = trip.dest || null;
    return {
      // ("Current location" — not chosen: where she was at Send, a live
      // reading sent with the request and given the driver on Accept —
      // owner, 2026-12-07; not a pin: never offered again as one. Only one
      // marked `live`: an older app sent her block's middle)
      pickup: tidyPlace({ text: trip.pickup_text || "", ...(pickup && (pickup.chosen || pickup.live === true) ? { lat: pickup.lat, lng: pickup.lng } : {}), pin: !!(pickup && pickup.chosen) }),
      dest: tidyPlace({ text: trip.dest_text || "", lat: dest && dest.lat, lng: dest && dest.lng, pin: !!dest }),
    };
  }

  // the request form's recent places: from her rides AS A RIDER only (the
  // owner, 2026-12-06 — a driver's trips hold others' places), newest first
  // (a trip's pickup, then its destination), each once (its words and
  // point), what she can set again: words, or a pin ("Current location"
  // with no words: never — its point is no pin). → [{text, lat, lng, pin, at}]
  function recentPlaces(trips, n = 3) {
    const out = [];
    const seen = new Set();
    for (const trip of trips || []) {
      if (!trip || trip.role !== "rider") continue;
      for (const p of [trip.pickup, trip.dest]) {
        if (!p || (!p.text.trim() && !p.pin)) continue;
        const key = p.text.trim().toLowerCase() + "|" + (p.pin ? `${p.lat.toFixed(5)},${p.lng.toFixed(5)}` : "");
        if (seen.has(key)) continue;
        seen.add(key);
        out.push({ text: p.text, lat: p.pin ? p.lat : null, lng: p.pin ? p.lng : null, pin: p.pin, at: trip.at });
        if (out.length >= n) return out;
      }
    }
    return out;
  }

  // newest first
  function read(storage, userId) {
    if (!storage || userId == null) return [];
    try {
      const raw = storage.getItem(TRIPS + userId);
      if (raw == null) return [];
      const v = JSON.parse(raw);
      if (!Array.isArray(v)) return [];
      const seen = new Set();
      return v
        .map(tidyTrip)
        .filter((trip) => trip && !seen.has(trip.ride) && seen.add(trip.ride))
        .sort((a, b) => b.at - a.at);
    } catch (_) {
      return [];
    }
  }

  // written, newest first; full storage: the oldest go until it fits
  function write(storage, userId, trips) {
    let keep = trips.slice(0, MAX);
    for (;;) {
      try {
        if (!keep.length) return storage.removeItem(TRIPS + userId), true;
        storage.setItem(TRIPS + userId, JSON.stringify(keep));
        return true;
      } catch (_) {
        // (a tenth at a time, at least one: a full phone is found fast)
        if (keep.length <= 1) {
          try {
            storage.removeItem(TRIPS + userId);
          } catch (_) {}
          return false;
        }
        keep = keep.slice(0, keep.length - Math.max(1, Math.floor(keep.length / 10)));
      }
    }
  }

  // this ride's trip: the given fields over what's kept (its time stays the
  // first one's); a new ride: a new trip, at `now`
  function update(storage, userId, ride, fields, now = Date.now()) {
    if (!storage || userId == null || typeof ride !== "string") return false;
    const trips = read(storage, userId);
    const i = trips.findIndex((trip) => trip.ride === ride);
    const base = i >= 0 ? trips[i] : { ride, at: now };
    // a place's point, once kept, stays: the ride's places written again
    // (none, or words only — a reload's re-read) never wipe it
    const merged = { ...fields };
    for (const k of ["pickup", "dest"]) {
      const old = base[k];
      if (!(k in merged) || !old || old.lat === null) continue;
      const neu = tidyPlace(merged[k]);
      if (!neu) merged[k] = old;
      else if (neu.lat === null) merged[k] = { ...neu, lat: old.lat, lng: old.lng, pin: old.pin };
    }
    const next = tidyTrip({ ...base, ...merged, ride, at: base.at });
    if (!next) return false;
    if (i >= 0) trips[i] = next;
    else trips.unshift(next);
    trips.sort((a, b) => b.at - a.at);
    try {
      return write(storage, userId, trips);
    } catch (_) {
      return false;
    }
  }

  function keysWith(storage, prefix, userId) {
    const out = [];
    for (let i = 0; i < storage.length; i++) {
      const k = storage.key(i);
      if (k && k.startsWith(prefix) && (userId == null ? /^\d+$/.test(k.slice(prefix.length)) : k === prefix + userId)) out.push(k);
    }
    return out;
  }

  function drop(storage, userId) {
    if (!storage) return;
    try {
      [TRIPS, PHONE, ASKED].flatMap((prefix) => keysWith(storage, prefix, userId)).forEach((k) => storage.removeItem(k));
    } catch (_) {}
  }

  // sign-out, account deletion: this account's trips and number
  function forgetAccount(storage, userId) {
    if (userId == null) return;
    drop(storage, userId);
  }

  // a sign-in found over: every account's on this device
  function forgetAll(storage) {
    drop(storage, null);
  }

  return { MAX, cleanPhone, telHref, readPhone, savePhone, askedPhone, markAskedPhone, read, update, forgetAccount, forgetAll, placesOf, recentPlaces, smsHref };
});
