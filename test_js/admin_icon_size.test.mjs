// The admin's own car or raised hand, drawn in their browser (admin.js
// hoodAdminIconSize — next batch, owner OK 2026-12-20): its shape kept,
// the longest side the server's (Limits.brand_icon_px), the other at least
// half of it — what Hoodride.BrandFiles.save_icon takes, never refused.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const src = readFileSync(new URL("../priv/static/admin.js", import.meta.url), "utf8");
const fn = src.match(/function hoodAdminIconSize\([\s\S]*?\n\}/)[0];
const ctx = vm.createContext({});
vm.runInContext(fn + "\n;globalThis.size = hoodAdminIconSize;", ctx);
const size = (w, h) => ({ ...ctx.size(w, h, 192) });

// the server's own rule (BrandFiles.app_icon_png?)
const taken = ({ w, h }) => Math.max(w, h) === 192 && Math.min(w, h) * 2 >= 192;

test("the shape kept: square, wide, tall", () => {
  assert.deepEqual(size(1000, 1000), { w: 192, h: 192 });
  assert.deepEqual(size(384, 213), { w: 192, h: 107 });
  assert.deepEqual(size(213, 384), { w: 107, h: 192 });
  assert.deepEqual(size(16, 16), { w: 192, h: 192 });
});

test("past 2:1: the short side half the long one — the picture inside it", () => {
  assert.deepEqual(size(1000, 100), { w: 192, h: 96 });
  assert.deepEqual(size(100, 1000), { w: 96, h: 192 });
});

test("every picture's size one the server takes", () => {
  for (const [w, h] of [[1, 1], [1, 5000], [5000, 1], [191, 97], [97, 191], [3, 2], [2, 3], [1920, 1080], [0, 0]]) {
    assert.ok(taken(size(w, h)), `${w}×${h} → ${JSON.stringify(size(w, h))}`);
  }
});
