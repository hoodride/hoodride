// The link preview's picture made small enough (admin.js
// hoodAdminSmallEnough — next batch, owner OK 2026-12-20: WhatsApp
// reportedly shows no picture past ~300 KB): the JPEG's quality stepped
// down from Limits.preview_jpeg_quality until it's within the target, never
// below the least quality; the smallest made if none is.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const src = readFileSync(new URL("../priv/static/admin.js", import.meta.url), "utf8");
const fn = src.match(/function hoodAdminSmallEnough\([\s\S]*?\n\}/)[0];
const ctx = vm.createContext({ Promise });
vm.runInContext(fn + "\n;globalThis.small = hoodAdminSmallEnough;", ctx);

// a picture whose bytes are its quality × perUnit; the qualities asked
const encoder = (perUnit) => {
  const asked = [];
  const make = (q) => {
    // (a loop that never ends fails here, never hangs the run: round N3)
    if (asked.length >= 20) return Promise.reject(new Error("asked 20 times: a loop"));
    asked.push(Math.round(q * 100) / 100);
    return Promise.resolve({ size: Math.round(q * perUnit), q });
  };
  return { asked, make };
};

test("within the target at once: made once, at the usual quality", async () => {
  const e = encoder(100_000);
  const b = await ctx.small(e.make, 0.88, 0.5, 0.08, 300_000);
  assert.equal(b.q, 0.88);
  assert.deepEqual(e.asked, [0.88]);
});

test("too big: stepped down until within", async () => {
  const e = encoder(400_000);
  const b = await ctx.small(e.make, 0.88, 0.5, 0.08, 300_000);
  assert.ok(b.size <= 300_000, JSON.stringify(b));
  assert.deepEqual(e.asked, [0.88, 0.8, 0.72]);
});

test("never within: the least quality, never below", async () => {
  const e = encoder(10_000_000);
  const b = await ctx.small(e.make, 0.88, 0.5, 0.08, 300_000);
  assert.equal(Math.round(b.q * 100) / 100, 0.5);
  assert.ok(e.asked.every((q) => q >= 0.5), JSON.stringify(e.asked));
  assert.equal(e.asked.at(-1), 0.5);
});

// (review round N2) a step too small to change the quality at its rounding
// (or none): one picture, never a loop that never ends
test("a step that changes nothing: made once, never a loop", async () => {
  for (const step of [0.004, 0, -0.1]) {
    const e = encoder(10_000_000);
    const b = await Promise.race([
      ctx.small(e.make, 0.88, 0.5, step, 300_000),
      new Promise((_, no) => setTimeout(() => no(new Error(`step ${step}: still going`)), 500)),
    ]);
    assert.equal(b.q, 0.88);
    assert.deepEqual(e.asked, [0.88]);
  }
});
