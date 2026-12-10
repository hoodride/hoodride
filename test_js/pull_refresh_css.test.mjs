// A downward drag never reloads the page (owner, 2026-12-10: the drawer
// out, a drag down refreshed the page). The standard: overscroll-behavior-y:
// contain on BOTH html and body — Chrome 140+ reads the viewport's from the
// root (html: the spec, other browsers), older Chrome from body; Google's
// own advice for the change (blink-dev "Intent to Ship: Propagate
// overscroll-behavior from html / root"): set it on both. Vertical only —
// sideways overscroll is swipe back and forward, kept. iPhone Safari's
// pull-to-refresh is Safari's own, not the page's: no CSS stops it (WebKit
// bug 275947, open).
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
const containY = (r) => /(^|;|\s)overscroll-behavior-y:\s*contain\s*(;|$)/.test(r.body);

for (const el of ["html", "body"])
  test(`${el}: overscroll-behavior-y: contain (no pull-to-refresh)`, () => {
    assert.ok(own(el).some(containY), `a ${el} rule sets overscroll-behavior-y: contain`);
  });

test("never the sideways one (swipe back and forward kept)", () => {
  for (const el of ["html", "body"])
    assert.ok(!own(el).some((r) => /overscroll-behavior(-x)?\s*:/.test(r.body)), `no overscroll-behavior or -x on ${el}`);
});
