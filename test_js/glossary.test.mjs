// One word per key term per language (owner, 2026-12-09) — the standard
// termbase practice (Microsoft: "stabilize source terms … translate those
// terms first"). test_js/glossary.json holds, per language, the word for each
// term (pin, pickup, destination, map, driver, ride, trip, request, chat,
// block, location, a saved place, Home, Work) as a stem (a case-insensitive
// regex covering its inflections); every translation whose English uses the
// term must use that word, unless listed as exempt there (the English word
// in another sense: a verb, map apps, a settings path read as the phone's own
// menu). Drift — "булавка" in one line, "метка" in the next — fails here.
// Run: node --test "test_js/*.test.mjs"   (part of `mix precommit`)
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const here = dirname(fileURLToPath(import.meta.url));
const G = JSON.parse(readFileSync(join(here, "glossary.json"), "utf8"));
// (another folder of catalogs: GLOSSARY_PO_DIR — to prove the test fails on
// the catalogs from before the glossary)
const PO = process.env.GLOSSARY_PO_DIR || join(here, "..", "priv", "gettext");

// msgid → its translations (one, or a plural's forms). Any line ending, and
// a string over several lines ("" then "…" lines) joined — a file read as
// nothing passed every check (round SK review)
function catalog(lang) {
  return parsePo(join(PO, lang, "LC_MESSAGES", "default.po"));
}
function parsePo(file) {
  const text = readFileSync(file, "utf8");
  const unq = (s) => JSON.parse(s);
  const out = new Map();
  let id = null;
  let field = null; // "id" | "str" — where a continuation line goes
  for (const line of text.split(/\r?\n/)) {
    let m;
    if ((m = /^msgid (".*")$/.exec(line))) {
      id = unq(m[1]);
      field = "id";
    } else if ((m = /^msgstr(?:\[\d+\])? (".*")$/.exec(line))) {
      if (!out.has(id)) out.set(id, []);
      out.get(id).push(unq(m[1]));
      field = "str";
    } else if ((m = /^(".*")$/.exec(line)) && field) {
      if (field === "id") id += unq(m[1]);
      else {
        const strs = out.get(id);
        strs[strs.length - 1] += unq(m[1]);
      }
    } else field = null;
  }
  out.delete("");
  return out;
}

// the English list (its size: a catalog read as (nearly) nothing fails) —
// read as the catalogs are: a string over several lines, escapes (round SL)
const potIds = new Set(parsePo(join(here, "..", "priv", "gettext", "default.pot")).keys());

function termsOf(msgid) {
  const english = msgid.replace(/Hood Ride/g, "");
  const found = [];
  for (const [term, pat] of Object.entries(G.patterns)) if (new RegExp(pat, "i").test(english)) found.push(term);
  for (const [term, ids] of Object.entries(G.exact)) if (ids.includes(msgid)) found.push(term);
  return found;
}

// (a scripted edit wrote "\b" as a backspace, twice — the pattern then
// matched nothing and its check passed: 2026-12-09)
test("no control characters in the glossary's patterns and stems", () => {
  const bad = [];
  const walk = (o, path) => {
    if (typeof o === "string") { if (/[\x00-\x1f]/.test(o)) bad.push(path); }
    else if (o && typeof o === "object") for (const k of Object.keys(o)) walk(o[k], `${path}.${k}`);
  };
  walk(G, "");
  assert.deepEqual(bad, []);
});

test("the glossary covers all 50 languages, each term a usable stem", () => {
  assert.equal(Object.keys(G.langs).length, 50);
  for (const [lang, g] of Object.entries(G.langs)) {
    for (const term of [...Object.keys(G.patterns), ...Object.keys(G.exact)]) {
      assert.ok(g.terms[term] && g.terms[term].stem, `${lang}: ${term} has a word`);
      new RegExp(g.terms[term].stem, "iu");
    }
  }
});

// (2026-12-09: 548 had piled up — written for the brand name, which the
// check never reads) an exemption names an English string that's there and
// uses its term
test("each exemption names a live use of its term", () => {
  const dead = [];
  for (const [lang, g] of Object.entries(G.langs))
    for (const e of g.exempt) if (!potIds.has(e.msgid) || !termsOf(e.msgid).includes(e.term)) dead.push(`${lang}: ${e.term} — ${e.msgid}`);
  assert.deepEqual(dead, []);
});

// (round SN review) the exact-string terms (Home, Work, Saved places…) name
// English strings that are there — one renamed, its check covered nothing
test("each exact-string term names an English string that's there", () => {
  const gone = Object.entries(G.exact).flatMap(([term, ids]) => ids.filter((id) => !potIds.has(id)).map((id) => `${term}: ${id}`));
  assert.deepEqual(gone, []);
});

// (owner, 2027-01-01: "don't miss anything in the glossary") every
// ready-made word the app offers or shows for a kept value is a term here:
// one added to its list later, and not here, fails — found by the lists
// themselves, never by memory
test("every ready-made word is a glossary term: payments, car colors, report reasons, the stand-in name", () => {
  const src = (f) => readFileSync(join(here, "..", f), "utf8");
  const list = (text, rx) => [...rx.exec(text)[1].matchAll(/"([^"]+)"/g)].map((m) => m[1]);
  const words = [
    ...list(src("priv/static/payments.js"), /SUGGEST = \[([^\]]+)\]/),
    ...list(src("priv/static/car.js"), /COLORS = \[([^\]]+)\]/),
    ...[...src("lib/hoodride_web/controllers/admin_people_controller.ex").matchAll(/defp reason_label\(lang, [^)]+\), do: I18n\.t\(lang, "([^"]+)"\)/g)].map((m) => m[1]),
    ...[...src("priv/static/index.html").matchAll(/name="report-reason"[^>]*> <span data-t>([^<]+)</g)].map((m) => m[1]),
    "Neighbor", "Free ride", "Home", "Work",
  ];
  assert.ok(words.length >= 2 + 14 + 7 + 7 + 4, `${words.length} words found`);
  assert.deepEqual(words.filter((w) => termsOf(w).length === 0), []);
});

for (const [lang, g] of Object.entries(G.langs)) {
  test(`${lang}: one word for each key term`, () => {
    const exempt = new Set(g.exempt.map((e) => `${e.term}\u0000${e.msgid}`));
    const wrong = [];
    const cat = catalog(lang);
    assert.ok(cat.size >= potIds.size * 0.95, `${lang}: ${cat.size} entries read, ${potIds.size} expected — read as (nearly) nothing?`);
    // (round SO review) an emptied translation shows English and skipped
    // every word check below
    const empty = [...cat].filter(([, strs]) => strs.some((s) => !s)).map(([id]) => id);
    assert.deepEqual(empty, [], `${lang}: empty translations`);
    // (round SP review) …and a missing one does the same: every English
    // string there
    const missing = [...potIds].filter((id) => !cat.has(id));
    assert.deepEqual(missing, [], `${lang}: English strings with no translation`);
    for (const [msgid, strs] of cat) {
      for (const term of termsOf(msgid)) {
        if (exempt.has(`${term}\u0000${msgid}`)) continue;
        const stem = new RegExp(g.terms[term].stem, "iu");
        for (const str of strs) if (str && !stem.test(str)) wrong.push(`${term} (${g.terms[term].word}): "${msgid}" → "${str}"`);
      }
    }
    assert.deepEqual(wrong, [], `${lang}: a key term not in its glossary word`);
  });
}

// The privacy page too (2026-12-09): it was written before the glossary, and
// in Swedish called a ride "resa" — the app's word for a trip. Each page has
// the English one's blocks in order (paragraphs, list items, table cells;
// its own "this is a translation" note aside) — each block with the same
// links and bold parts (a count alone let two swapped blocks pass: round SL
// review): a block whose English uses a term must use the language's word.
// Exempt: a PHRASE of the English (G.privacy.exempt for every language, a
// language's privacyExempt) is taken out before looking — the word in
// another sense there; the rest of its block is still checked (a whole
// block exempted hid "giving neighbors rides" beside "ride-sharing app").
// Besides the app's patterns, the page's own: "saved places", Home, Work
// (G.privacy.patterns — case kept: "Home" the place's name, not "home")
const PAGES = process.env.GLOSSARY_PAGES_DIR || join(here, "..", "priv", "static");
function blocks(file, dropNote) {
  const html = readFileSync(join(PAGES, file), "utf8").replace(/<(script|style)[\s\S]*?<\/\1>/g, "");
  const out = [];
  for (const m of html.matchAll(/<(p|li|td|th|h[1-6]|title)\b([^>]*)>([\s\S]*?)<\/\1>/g)) {
    if (dropNote && /class="translation-note"/.test(m[2])) continue;
    out.push({
      text: m[3].replace(/<[^>]+>/g, "").replace(/&nbsp;/g, " ").replace(/\s+/g, " "),
      shape: `${m[1]} a${(m[3].match(/<a\b/g) || []).length} strong${(m[3].match(/<strong\b/g) || []).length}`,
    });
  }
  return out;
}
const enBlocks = blocks("privacy.html", false);
const PATTERNS = [
  ...Object.entries(G.patterns).map(([term, pat]) => [term, new RegExp(pat, "i")]),
  ...Object.entries(G.privacy.patterns).map(([term, pat]) => [term, new RegExp(pat)]),
];
// the English block with the exempted phrases for this term taken out
const english = (en, term, lists) => {
  let out = en.replace(/Hood Ride/g, "");
  for (const e of lists.flat()) if (e && e.term === term) out = out.split(e.en).join(" ");
  return out;
};

// (round SM review) each check has something to check: every pattern used
// by some English string and some block of the English page (a pattern
// matching nothing, or a page parsed to no blocks, passed everywhere)
test("every glossary pattern is used — in the app's English and on the privacy page", () => {
  assert.ok(enBlocks.length > 50, `the English privacy page read as ${enBlocks.length} blocks`);
  for (const [term, pat] of Object.entries(G.patterns)) {
    const rx = new RegExp(pat, "i");
    assert.ok([...potIds].some((id) => rx.test(id.replace(/Hood Ride/g, ""))), `"${term}": no English string uses it`);
  }
  // (an app-only term — the admin panel's — never on the privacy page:
  // listed with why, G.appOnly)
  for (const [term, rx] of PATTERNS) {
    if ((G.appOnly || {})[term]) continue;
    assert.ok(enBlocks.some((b) => rx.test(b.text.replace(/Hood Ride/g, ""))), `"${term}": no block of the English page uses it`);
  }
  // …and an app-only term really is: none of the page's blocks uses it
  for (const term of Object.keys(G.appOnly || {})) {
    const rx = new RegExp(G.patterns[term], "i");
    assert.ok(!enBlocks.some((b) => rx.test(b.text.replace(/Hood Ride/g, ""))), `"${term}" is listed app-only but the page uses it`);
  }
});

test("each privacy exemption is a phrase of the English page that uses its term", () => {
  const all = [...G.privacy.exempt, ...Object.values(G.langs).flatMap((g) => g.privacyExempt || [])];
  const rx = Object.fromEntries(PATTERNS);
  for (const e of all) {
    assert.ok(enBlocks.some((b) => b.text.includes(e.en)), `no English block with "${e.en}"`);
    assert.ok(rx[e.term].test(e.en), `"${e.en}" doesn't use "${e.term}"`);
  }
});

for (const [lang, g] of Object.entries(G.langs)) {
  test(`${lang}: the privacy page uses the same words`, () => {
    const page = blocks(`privacy.${lang.replace("_", "-")}.html`, true);
    assert.equal(page.length, enBlocks.length, `${lang}: the page's blocks don't line up with the English page's`);
    const shapes = enBlocks.flatMap((en, i) => (en.shape === page[i].shape ? [] : [`#${i} ${en.shape} → ${page[i].shape}: "${en.text.slice(0, 50)}…"`]));
    assert.deepEqual(shapes, [], `${lang}: a block of the page doesn't match the English one's (links, bold parts)`);
    const wrong = [];
    enBlocks.forEach((en, i) => {
      for (const [term, rx] of PATTERNS) {
        if (!rx.test(english(en.text, term, [G.privacy.exempt, g.privacyExempt || []]))) continue;
        // (a whole-label stem — "^Hjem$", the app's button — inside a sentence
        // here: the word on its own, not "hjemme" — round SM review; a vowel
        // sign is part of the word too, "घरी" isn't "घर": round SN)
        const stem = g.terms[term].stem.replace(/^\^/, "(?<![\\p{L}\\p{M}])").replace(/\$$/, "(?![\\p{L}\\p{M}])");
        if (!new RegExp(stem, "iu").test(page[i].text)) wrong.push(`${term} (${g.terms[term].word}) in "${en.text.slice(0, 60)}…" → "${page[i].text.slice(0, 120)}…"`);
      }
    });
    assert.deepEqual(wrong, [], `${lang}: the privacy page — a key term not in its glossary word`);
  });
}
