// Node tests for priv/static/msgcount.js — a message's weighted length, as
// X counts a post (owner, 2026-11-22). The server's Hoodride.MsgCount is
// checked against the SAME fixture (test/hoodride/msg_count_test.exs): the
// app and the server never disagree on a message.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
const C = createRequire(import.meta.url)("../priv/static/msgcount.js");
const F = JSON.parse(readFileSync(new URL("../test/fixtures/msgcount.json", import.meta.url), "utf8"));

test("as X counts: twitter-text's own cases (links left out)", () => {
  assert.ok(F.twitter_text.length >= 14);
  for (const c of F.twitter_text) assert.equal(C.count(c.text), c.weight, c.about);
});

test("the same count as the server on every mixed string (the shared fixture)", () => {
  assert.ok(F.mixed.length > 3000);
  const bad = F.mixed.filter((c) => C.count(c.text) !== c.weight);
  assert.deepEqual(bad.slice(0, 5), []);
});

test("letters 1; CJK and the rest 2; an emoji 2, however many pieces", () => {
  assert.equal(C.count("hello"), 5);
  assert.equal(C.count("שלום"), 4);
  assert.equal(C.count("привет"), 6);
  assert.equal(C.count("你好"), 4);
  assert.equal(C.count("👍"), 2);
  assert.equal(C.count("👍🏽"), 2, "a skin tone: still one");
  assert.equal(C.count("👨‍👩‍👧‍👦"), 2, "a family of 7 pieces: one");
  assert.equal(C.count("🇺🇸"), 2, "a flag");
  assert.equal(C.count("1️⃣"), 2, "a keycap");
  assert.equal(C.count("é"), 1, "e + accent is the one letter é (NFC)");
  assert.equal(C.count(""), 0);
});

test("glued 'emoji' longer than the longest real one (10 pieces): every piece counts", () => {
  // the longest real one: a kiss with two skin tones — 10 pieces, one emoji
  assert.equal(C.count("🧑🏻‍❤️‍💋‍🧑🏼"), 2);
  const glued = Array(30).fill("😀").join("‍");
  assert.ok(C.count(glued) > 60, "30 smileys glued by joiners aren't one character");
});

test("the limit: 160", () => {
  assert.equal(C.MAX, 160);
});
