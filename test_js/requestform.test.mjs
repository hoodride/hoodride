// Node tests for priv/static/requestform.js — a ride request's amount
// (owner, 2026-12-04): what's typed, and how it reads.
// Run: node --test "test_js/*.test.mjs"   (part of `mix precommit`)
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const F = require("../priv/static/requestform.js");

test("an amount: whole, or with cents — a dot or a comma", () => {
  assert.equal(F.parseAmount("10"), 10);
  assert.equal(F.parseAmount(" 7.50 "), 7.5);
  assert.equal(F.parseAmount("7,50"), 7.5);
  assert.equal(F.parseAmount("0"), 0);
  assert.equal(F.parseAmount(""), null);
  assert.equal(F.parseAmount("   "), null);
  for (const bad of ["ten", "1,000", "1.000", "7.505", "-5", "1e3", "$10"]) assert.equal(F.parseAmount(bad), false, bad);
});

// (round L4 review, 2026-12-05) a number, too big: said as that — it was
// told "a number, like 10 or 7.50"
test("an amount over the most: too big, not 'not a number'", () => {
  assert.equal(F.parseAmount(String(F.AMOUNT_MAX)), F.AMOUNT_MAX);
  for (const big of ["10000000", "9999999.50", "99999999999999999999"]) assert.equal(F.parseAmount(big), "too_big", big);
});

// (review round 1: an Arabic or Persian keyboard types its own digits)
test("Arabic-Indic and Persian digits, and the Arabic decimal mark", () => {
  assert.equal(F.parseAmount("١٠"), 10);
  assert.equal(F.parseAmount("٧٫٥٠"), 7.5);
  assert.equal(F.parseAmount("۱۲"), 12);
  assert.equal(F.parseAmount("۷,۵"), 7.5);
});

// (round SN review) a Japanese, Chinese or Korean input method on a
// computer can type full-width digits and marks: "１０", "７．５０", "７，５"
test("full-width digits, decimal point and comma", () => {
  assert.equal(F.parseAmount("１０"), 10);
  assert.equal(F.parseAmount("７．５０"), 7.5);
  assert.equal(F.parseAmount("７，５"), 7.5);
  assert.equal(F.parseAmount("１，０００"), false);
});

test("how it reads: the reader's way; 0 or none: free", () => {
  assert.equal(F.amountText(10, "en-US", "USD", "Free ride"), "$10.00");
  assert.equal(F.amountText(0, "en-US", "USD", "Free ride"), "Free ride");
  assert.equal(F.amountText(null, "en-US", "USD", "Free ride"), "Free ride");
  // (review round 1: a currency without cents rounded 7.50 to ¥8)
  assert.equal(F.amountText(7.5, "en-US", "JPY", "Free ride"), "¥7.5");
  assert.equal(F.amountText(8, "en-US", "JPY", "Free ride"), "¥8");
  // a currency code Intl doesn't take: the number and the code
  assert.equal(F.amountText(10, "en-US", "??", "Free ride"), "10 ??");
});

// (round CA review, 2026-12-07) the amount box's grey 0 is in the language's
// own digits — Bengali ০, Marathi (Devanagari) ० — and a keyboard in those
// languages types them: taken as the amount, not refused
test("Bengali and Devanagari digits: an amount", () => {
  assert.equal(F.parseAmount("১০"), 10);
  assert.equal(F.parseAmount("১২.৫০"), 12.5);
  assert.equal(F.parseAmount("१०"), 10);
  assert.equal(F.parseAmount("७,५०"), 7.5);
  assert.equal(F.parseAmount("০"), 0);
});

// (2026-12-08, owner's next batch) the other scripts a phone's keyboard in
// our languages may type digits in: Gujarati, Gurmukhi (Punjabi), Odia,
// Tamil, Telugu, Kannada, Malayalam, Thai — "10" in each
test("Gujarati, Gurmukhi, Odia, Tamil, Telugu, Kannada, Malayalam and Thai digits: an amount", () => {
  for (const zero of [0x0ae6, 0x0a66, 0x0b66, 0x0be6, 0x0c66, 0x0ce6, 0x0d66, 0x0e50]) {
    const d = (n) => String.fromCodePoint(zero + n);
    assert.equal(F.parseAmount(d(1) + d(0)), 10, zero.toString(16));
    assert.equal(F.parseAmount(d(7) + "." + d(5) + d(0)), 7.5, zero.toString(16));
  }
});
