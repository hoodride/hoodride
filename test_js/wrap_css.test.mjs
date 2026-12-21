// `overflow-wrap: anywhere` needs `break-word` before it in the same rule:
// Safari before 15.4 (iOS 13.4–15.3, in the app's range) drops `anywhere`
// — caniuse — and with nothing else a long unbroken word is cut or runs
// out of its box. The fallback still breaks it there (styles.css, the
// `.btn.btn-why` note, 2026-11-24; round SN review, 2026-12-09: 8 rules
// had `anywhere` alone, the saved-places chips among them).
// Run: node --test "test_js/*.test.mjs"
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const here = dirname(fileURLToPath(import.meta.url));
const read = (f) => readFileSync(join(here, "..", "priv", "static", f), "utf8").replace(/\/\*[\s\S]*?\*\//g, "");
const css = read("styles.css");
// (round B5) the admin panel's stylesheet too — its long names wrap the same
const admin = read("admin.css");

test("every overflow-wrap: anywhere has the break-word fallback before it", () => {
  const missing = [];
  for (const m of (css + "\n" + admin).matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
    const body = m[2];
    const any = body.search(/overflow-wrap:\s*anywhere/);
    if (any === -1) continue;
    const fallback = body.search(/overflow-wrap:\s*break-word/);
    if (fallback === -1 || fallback > any) missing.push(m[1].trim());
  }
  assert.deepEqual(missing, []);
});

// (round SO review) every `anywhere` in the file sits in a rule the check
// read — a nested rule (CSS nesting) would be skipped, and pass
test("the check reads every rule with `anywhere` in it", () => {
  for (const [name, text, least] of [["styles.css", css, 5], ["admin.css", admin, 3]]) {
    const total = (text.match(/overflow-wrap:\s*anywhere/g) || []).length;
    let inRules = 0;
    for (const m of text.matchAll(/([^{}]+)\{([^{}]*)\}/g)) inRules += (m[2].match(/overflow-wrap:\s*anywhere/g) || []).length;
    assert.ok(total >= least, `${name}: only ${total} found`);
    assert.equal(inRules, total, name);
  }
});

// (round 45 — the sign-in screen's footer sits at the bottom of a screen at
// least its height: `.screen { min-height: 100dvh }`) dvh is Chrome 108+,
// Safari 15.4+ — in the app's range (Chrome 87, Safari 14.1) it's dropped,
// the screen no taller than its content, the footer mid-screen. Each dvh
// size has its vh fallback before it, in the same rule (MDN's sticky
// footer; the 100vh-then-100dvh pattern). Inside @supports (height: 100dvh)
// none is needed
test("every height or min-height in dvh has a vh fallback before it", () => {
  const missing = [];
  const outside = css.replace(/@supports\s*\(height:\s*100dvh\)\s*\{[^{}]*\{[^{}]*\}\s*\}/g, "");
  for (const m of outside.matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
    const checks = {
      "min-height": [/(^|[;\s])min-height:\s*[^;]*dvh/, /(^|[;\s])min-height:\s*[^;]*\d+vh/],
      height: [/(^|[;\s])height:\s*[^;]*dvh/, /(^|[;\s])height:\s*[^;]*\d+vh/],
    };
    for (const [prop, [dvhRe, vhRe]] of Object.entries(checks)) {
      const dvh = m[2].search(dvhRe);
      if (dvh === -1) continue;
      const vh = m[2].search(vhRe);
      if (vh === -1 || vh > dvh) missing.push(`${m[1].trim()} (${prop})`);
    }
  }
  assert.deepEqual(missing, []);
});
