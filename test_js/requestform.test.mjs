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
