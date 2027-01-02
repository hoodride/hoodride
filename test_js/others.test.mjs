// Node tests for priv/static/others.js — what another account left
// saved in this browser goes (Switch accounts: review, 2027-01-01).
// Run: node --test test_js/others.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { readFileSync, readdirSync } from "node:fs";

const require = createRequire(import.meta.url);
const O = require("../priv/static/others.js");

function storage(entries) {
  const m = new Map(Object.entries(entries));
  return {
    get length() { return m.size; },
    key: (i) => [...m.keys()][i] ?? null,
    removeItem: (k) => void m.delete(k),
    keys: () => [...m.keys()].sort(),
  };
}
const KINDS = ["trips", "places", "myphone", "phoneasked", "read", "seenreq", "spot", "view"];
const of = (id) => Object.fromEntries([...KINDS.map((k) => [`hoodride_${k}_${id}`, "1"]), [`hoodride_chat_${id}_5`, "1"], [`hoodride_chat_${id}_5_9`, "1"]]);

test("another account's: gone, every kind; mine and the device's own: kept", () => {
  const device = { hoodride_lang: "es", hoodride_navapp: "x", hoodride_mode_12: "rider", hoodride_mode_7: "rider", hoodride_loc_no: "1", other: "1" };
  const s = storage({ ...of(12), ...of(7), ...of(123), ...device });
  assert.equal(O.forget(s, 12), true);
  assert.deepEqual(s.keys(), Object.keys({ ...of(12), ...device }).sort());
  assert.equal(O.forget(s, "12"), false, "nothing left to forget; an id as text too");
  assert.deepEqual(s.keys(), Object.keys({ ...of(12), ...device }).sort());
});

// (round 3) one note for the whole browser, whoever asked: gone with them —
// the next account was taken to Google for a refresh it never asked for
test("their Google refresh still due: gone too; none of theirs here: mine kept", () => {
  const s = storage({ hoodride_trips_7: "[]", hoodride_google_refresh_due: "1" });
  assert.equal(O.forget(s, 12), true);
  assert.deepEqual(s.keys(), []);
  const mine = storage({ hoodride_trips_12: "[]", hoodride_google_refresh_due: "1" });
  assert.equal(O.forget(mine, 12), false);
  assert.equal(mine.keys().length, 2);
});

test("no account known, or no storage: nothing touched, nothing thrown", () => {
  const s = storage(of(7));
  for (const id of [null, undefined, "", "x", 0]) assert.equal(O.forget(s, id), false);
  assert.equal(s.keys().length, KINDS.length + 2);
  assert.equal(O.forget(null, 12), false);
  assert.equal(O.forget({ get length() { throw new Error("blocked"); } }, 12), false);
});

// a new kind kept per account later: named here too, or left behind
test("every per-account key the app writes is one it knows", () => {
  const dir = new URL("../priv/static/", import.meta.url);
  const kinds = new Set();
  for (const f of readdirSync(dir).filter((f) => f.endsWith(".js") && !f.startsWith("i18n")))
    for (const m of readFileSync(new URL(f, dir), "utf8").matchAll(/hoodride_([a-z]+)_(?=["'`]|\$\{)/g)) kinds.add(m[1]);
  // (which mode the map opens in: a setting — signing out keeps it as well)
  kinds.delete("mode");
  assert.deepEqual([...kinds].sort(), [...O.KINDS].sort());
});
