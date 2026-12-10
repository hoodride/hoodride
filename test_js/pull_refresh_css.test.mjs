// A downward drag never reloads the page (owner, 2026-12-10: the drawer
// out, a drag down refreshed the page). Google's own way (Chrome for
// Developers, "Take control of your scroll"): on body,
// `overscroll-behavior-y: contain` — pull-to-refresh off, the overscroll
// glow kept. Not `none` (the bounce gone too), not on html (swipe back and
// forward blocked too).
// Run: node --test "test_js/*.test.mjs"
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const here = dirname(fileURLToPath(import.meta.url));
const css = readFileSync(join(here, "..", "priv", "static", "styles.css"), "utf8").replace(/\/\*[\s\S]*?\*\//g, "");
const rules = [...css.matchAll(/([^{}]+)\{([^{}]*)\}/g)].map((m) => ({ sel: m[1].trim(), body: m[2] }));
const own = (selector) => rules.filter((r) => r.sel.split(",").map((s) => s.trim()).includes(selector));

test("body: overscroll-behavior-y: contain (no pull-to-refresh)", () => {
  assert.ok(
    own("body").some((r) => /(^|;|\s)overscroll-behavior-y:\s*contain\s*(;|$)/.test(r.body)),
    "a body rule sets overscroll-behavior-y: contain"
  );
});

test("html: no overscroll-behavior (swipe back and forward kept)", () => {
  assert.ok(!own("html").some((r) => /overscroll-behavior/.test(r.body)), "no overscroll-behavior on html");
});
