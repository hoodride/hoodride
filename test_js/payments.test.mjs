// Node tests for priv/static/payments.js — a driver's payment methods
// (owner, 2026-12-02). The server's Hoodride.Payments is checked against the
// SAME fixture (test/hoodride/payments_test.exs): the app and the server
// never disagree on a tag.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
const P = createRequire(import.meta.url)("../priv/static/payments.js");
const F = JSON.parse(readFileSync(new URL("../test/fixtures/payment_tags.json", import.meta.url), "utf8"));
const LIMITS = readFileSync(new URL("../lib/hoodride/limits.ex", import.meta.url), "utf8");

test("every shared case: kept as tidied, or refused for its reason — as the server says", () => {
  assert.ok(F.cases.length >= 30);
  for (const c of F.cases) {
    const got = P.problem(c.tag, c.before || []);
    if ("ok" in c) assert.deepEqual(got, { ok: c.ok }, JSON.stringify(c.tag));
    else assert.deepEqual(got, { problem: c.problem }, JSON.stringify(c.tag));
  }
});

test("the limits are limits.ex's (change one there: this points here)", () => {
  const n = (name) => Number(new RegExp(`:${name}, (\\d+)`).exec(LIMITS)[1]);
  assert.equal(P.MAX_TAGS, n("payment_tags_max"));
  assert.equal(P.MIN, n("payment_tag_min"));
  assert.equal(P.MAX, n("payment_tag_max"));
  assert.equal(P.BYTES, n("payment_tag_bytes"));
});

test("suggestions: only Free and Cash — no brand names (a driver's country is unknown)", () => {
  assert.deepEqual(P.SUGGEST, ["Free", "Cash"]);
});

test("tidy: hidden characters dropped, spaces squeezed, composed form", () => {
  assert.equal(P.tidy("  Ca​sh \t App "), "Cash App");
  // e + a combining circumflex (two code points) → the one letter "ê"
  assert.equal(P.tidy("Transferência"), "Transferência");
});
