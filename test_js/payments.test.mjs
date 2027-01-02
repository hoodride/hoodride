// Node tests for priv/static/payments.js — a driver's payment methods
// (owner, 2026-12-02). The server's Hoodride.Payments is checked against the
// SAME fixture (test/hoodride/payments_test.exs): the app and the server
// never disagree on a tag.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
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

// (owner, 2027-01-01: "Cash" picked, the language changed — still "Cash",
// and "+ Efectivo" offered beside it) the two offered are kept as themselves
// and shown in each reader's own language; what a driver typed stays typed
const CATALOGS = readdirSync(new URL("../priv/static/", import.meta.url))
  .filter((f) => /^i18n-.+\.js$/.test(f))
  .map((f) => {
    const text = readFileSync(new URL(`../priv/static/${f}`, import.meta.url), "utf8");
    return JSON.parse(text.slice(text.indexOf("HoodI18n.load(") + 14, text.lastIndexOf("}") + 1));
  })
  .filter((c) => c.messages.Cash);

test("Free and Cash in every language: kept as themselves, shown in the reader's", () => {
  assert.ok(CATALOGS.length >= 50, `${CATALOGS.length} languages`);
  for (const { lang, messages } of CATALOGS) {
    const words = { Free: messages.Free, Cash: messages.Cash };
    assert.ok(words.Free && words.Free !== words.Cash, lang);
    for (const k of P.SUGGEST) {
      // tapped, or typed by hand in this language — capitals, spaces too
      for (const typed of [words[k], ` ${words[k].toLowerCase()} `, k, k.toLowerCase(), k.toUpperCase()])
        assert.equal(P.keep(typed, words), k, `${lang}: ${typed}`);
      assert.deepEqual(P.problem(P.keep(words[k], words)), { ok: k }, lang);
      assert.deepEqual(P.problem(P.keep(words[k], words), [k]), { problem: "duplicate" }, lang);
    }
    assert.deepEqual(P.shown(["Cash", "Venmo", "Free"], words), [words.Cash, "Venmo", words.Free], lang);
  }
});

test("what a driver typed: never changed, whatever the language", () => {
  const es = { Free: "Gratis", Cash: "Efectivo" };
  for (const tag of ["Venmo", "Cash App", "Free rides", "Zelle", "微信支付", "Bar"]) {
    assert.equal(P.keep(tag, es), tag);
    assert.deepEqual(P.shown([tag], es), [tag]);
  }
});

// saved before this: the word itself, in the language of the day
test("an older save in the reader's language: the same choice — never twice", () => {
  const es = { Free: "Gratis", Cash: "Efectivo" };
  assert.deepEqual(P.shown(["Efectivo", "Cash", "Venmo"], es), ["Efectivo", "Venmo"]);
  assert.deepEqual(P.shown(["cash"], es), ["Efectivo"]);
  assert.deepEqual(P.kept(["Efectivo", "Cash", "Venmo", "gratis"], es), ["Cash", "Venmo", "Free"]);
  // (in another language it's only a word someone typed)
  assert.deepEqual(P.shown(["Efectivo"], { Free: "Gratuit", Cash: "Espèces" }), ["Efectivo"]);
  assert.deepEqual(P.shown([], es), []);
});

// (review, 2027-01-01) a phone's capitals: Turkish İ and Greek without its
// accents weren't the same word to toLowerCase
test("typed in capitals or without accents: still the same choice, every language", () => {
  for (const c of CATALOGS) {
    const words = { Free: c.messages.Free, Cash: c.messages.Cash };
    for (const s of P.SUGGEST) {
      const locale = c.lang.replace("_", "-");
      for (const typed of [words[s].toLocaleUpperCase(locale), words[s].toUpperCase(), s.toUpperCase()])
        assert.equal(P.keep(typed, words), s, `${c.lang}: ${typed}`);
    }
  }
  assert.equal(P.keep("ΜΕΤΡΗΤΑ", { Free: "Δωρεάν", Cash: "Μετρητά" }), "Cash");
  assert.equal(P.keep("NAKİT", { Free: "Ücretsiz", Cash: "Nakit" }), "Cash");
  // a vowel sign is a letter, never an accent: another word stays itself
  assert.equal(P.keep("नकद", { Free: "मुफ़्त", Cash: "नकदी" }), "नकद");
});
