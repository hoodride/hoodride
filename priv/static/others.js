// What ANOTHER account left saved in this browser — its trips, phone
// numbers, places, chats, block — goes once someone else is signed in here
// (Switch accounts, /admin: review, 2027-01-01). Signing out clears it all
// (app.js onSignedOut); a switch goes straight from one account to the
// next. The privacy page: "only on your device, until you sign out". The
// app and every admin page ask, each time they open.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.HoodOthers = factory();
})(typeof self !== "undefined" ? self : this, function () {
  "use strict";
  // the kinds kept per account, `hoodride_<kind>_<id>…` (the test finds
  // each one the app writes). Not `mode`: a setting — signing out keeps it
  const KINDS = ["chat", "myphone", "phoneasked", "places", "read", "seenreq", "spot", "trips", "view"];
  const KEY = new RegExp("^hoodride_(?:" + KINDS.join("|") + ")_(\\d+)(?:_|$)");

  // → true when something was forgotten. No account known: nothing touched
  function forget(storage, id) {
    const mine = String(id == null ? "" : id);
    if (!storage || !/^[1-9]\d*$/.test(mine)) return false;
    try {
      const gone = [];
      for (let i = 0; i < storage.length; i++) {
        const k = storage.key(i);
        const m = k && KEY.exec(k);
        if (m && m[1] !== mine) gone.push(k);
      }
      // (one note for the whole browser — googlerefresh.js: theirs too)
      if (gone.length) gone.push("hoodride_google_refresh_due");
      gone.forEach((k) => storage.removeItem(k));
      return gone.length > 0;
    } catch (_) {
      return false;
    }
  }

  return { KINDS, forget };
});
