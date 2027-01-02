// Hood Ride in the reader's language (owner, 2026-11-04): HoodI18n's
// lookup. English is the key and the fallback — never a blank, never a key.
// Run: node --test "test_js/*.test.mjs"   (part of `mix precommit`)
import { test, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const I = require("../priv/static/i18n.js");

const ES = {
  lang: "es",
  messages: {
    "Need a ride": "Necesito un viaje",
    "Hi {name}": "Hola, {name}",
    ["button" + "\u0004" + "Drive"]: "Conducir",
    ["{count} car" + "\u0000" + "{count} cars"]: { one: "{count} auto", other: "{count} autos" },
    ["{count} ride" + "\u0000" + "{count} rides"]: { one: "{count} viaje", many: "{count} de viajes", other: "{count} viajes" },
    "Left blank": "",
  },
};

beforeEach(() => I.load(null));

test("English: the message itself, with its placeholders filled", () => {
  assert.equal(I.lang(), "en");
  assert.equal(I.t("Need a ride"), "Need a ride");
  assert.equal(I.t("Hi {name}", { name: "Rita" }), "Hi Rita");
});

test("a catalog: the translation, placeholders filled", () => {
  assert.equal(I.load(ES), "es");
  assert.equal(I.t("Need a ride"), "Necesito un viaje");
  assert.equal(I.t("Hi {name}", { name: "Rita" }), "Hola, Rita");
});

test("not translated (missing, or left empty): the English, never blank", () => {
  I.load(ES);
  assert.equal(I.t("Go online"), "Go online");
  assert.equal(I.t("Left blank"), "Left blank");
});

test("a placeholder with no value stays visible, never 'undefined'", () => {
  assert.equal(I.t("Hi {name}"), "Hi {name}");
  assert.equal(I.t("Hi {name}", { name: null }), "Hi {name}");
  assert.equal(I.t("Hi {name}", { other: 1 }), "Hi {name}");
});

test("a value that looks like a placeholder is not filled again", () => {
  assert.equal(I.t("Hi {name}", { name: "{name}" }), "Hi {name}");
  assert.equal(I.fill("{a} {b}", { a: "{b}", b: "x" }), "{b} x");
});

test("context: the same English, two meanings", () => {
  I.load(ES);
  assert.equal(I.tc("button", "Drive"), "Conducir");
  assert.equal(I.tc("verb", "Drive"), "Drive"); // another context: not translated
  assert.equal(I.t("Drive"), "Drive"); // no context: a different message
});

test("plurals in English: 1 is singular, everything else plural", () => {
  for (const [n, s] of [[0, "0 cars"], [1, "1 car"], [2, "2 cars"], [1000000, "1000000 cars"]])
    assert.equal(I.tn("{count} car", "{count} cars", n), s);
});

test("plurals in Spanish: one / other by the browser's rules", () => {
  I.load(ES);
  assert.equal(I.tn("{count} car", "{count} cars", 1), "1 auto");
  assert.equal(I.tn("{count} car", "{count} cars", 2), "2 autos");
  assert.equal(I.tn("{count} car", "{count} cars", 0), "0 autos");
});

// CLDR gives Spanish a third form for exact millions ("1 millón DE viajes");
// a .po with only two forms has none: "other" then, never blank
test("Spanish 'many' (millions): used when present, else 'other'", () => {
  I.load(ES);
  const category = new Intl.PluralRules("es").select(1000000);
  assert.equal(I.tn("{count} ride", "{count} rides", 1000000), category === "many" ? "1000000 de viajes" : "1000000 viajes");
  assert.equal(I.tn("{count} car", "{count} cars", 1000000), "1000000 autos");
});

test("a plural left empty: the English forms, never blank", () => {
  I.load({ lang: "es", messages: { ["{count} car" + "\u0000" + "{count} cars"]: { one: "", other: "" } } });
  assert.equal(I.tn("{count} car", "{count} cars", 1), "1 car");
  assert.equal(I.tn("{count} car", "{count} cars", 4), "4 cars");
});

test("a plural not translated: the English forms", () => {
  I.load(ES);
  assert.equal(I.tn("{count} hand", "{count} hands", 1), "1 hand");
  assert.equal(I.tn("{count} hand", "{count} hands", 3), "3 hands");
});

test("a broken catalog is no catalog: English", () => {
  for (const bad of [undefined, {}, { lang: "es" }, { messages: {} }, { lang: 5, messages: {} }, "es"]) {
    assert.equal(I.load(bad), "en");
    assert.equal(I.t("Need a ride"), "Need a ride");
  }
});

// ----- translatePage: the page's marked words (index.html) -----
// a stand-in for the few DOM parts it uses (Node has no page)
function textNode(value) {
  return { nodeType: 3, nodeValue: value, get textContent() { return this.nodeValue; } };
}
function el(tag, attrs = {}, ...kids) {
  const e = {
    nodeType: 1,
    tag,
    attrs: { ...attrs },
    childNodes: [],
    ownerDocument: { createTextNode: textNode },
    hasAttribute: (n) => n in e.attrs,
    getAttribute: (n) => (n in e.attrs ? e.attrs[n] : null),
    setAttribute: (n, v) => (e.attrs[n] = String(v)),
    replaceChildren: (...ns) => (e.childNodes = ns),
    querySelectorAll: (sel) => {
      const name = sel.slice(1, -1); // "[data-t]"
      const out = [];
      const walk = (n) => n.childNodes.forEach((c) => c.nodeType === 1 && (c.hasAttribute(name) && out.push(c), walk(c)));
      walk(e);
      return out;
    },
    get text() {
      return e.childNodes.map((c) => (c.nodeType === 3 ? c.nodeValue : `<${c.tag}>${c.text}</${c.tag}>`)).join("");
    },
  };
  e.childNodes = kids.map((k) => (typeof k === "string" ? textNode(k) : k));
  return e;
}

const PAGE_ES = {
  lang: "es",
  messages: {
    Save: "Guardar",
    ["nav" + "\u0004" + "Change"]: "Cambiar",
    "By continuing, you agree to our {terms} and {privacy}.": "Al continuar, aceptas nuestra {privacy} y nuestros {terms}.",
    Terms: "Términos",
    "Privacy Policy": "Política de privacidad",
    Color: "Color del auto",
    Close: "Cerrar",
    "Message…": "Mensaje…",
  },
};

test("translatePage: in English the page is left exactly as it is", () => {
  I.load(null);
  const save = el("button", { "data-t": "" }, "\n  Save\n");
  const page = el("body", {}, save);
  I.translatePage(page);
  assert.equal(save.text, "\n  Save\n");
});

test("translatePage: words, a context, slots moved as the language orders them (the same links)", () => {
  const terms = el("a", { href: "/terms", "data-t": "", "data-t-slot": "terms" }, "Terms");
  const privacy = el("a", { href: "/privacy", "data-t": "", "data-t-slot": "privacy" }, "Privacy Policy");
  const fine = el("p", { "data-t": "" }, "By continuing, you agree to our ", terms, " and ", privacy, ".");
  const save = el("button", { "data-t": "" }, "Save");
  const change = el("button", { "data-t": "nav" }, "Change");
  const page = el("body", {}, fine, save, change);
  I.load(PAGE_ES);
  try {
    I.translatePage(page);
    assert.equal(save.text, "Guardar");
    assert.equal(change.text, "Cambiar");
    assert.equal(fine.text, "Al continuar, aceptas nuestra <a>Política de privacidad</a> y nuestros <a>Términos</a>.");
    assert.equal(fine.childNodes[1], privacy, "the same link element, moved");
    assert.equal(privacy.attrs.href, "/privacy");
  } finally {
    I.load(null);
  }
});

// (round 39) {brand} and {site} as the PAGE's slots: the server's own name
// and address, kept — not the text's own filling (the browser's address,
// another host than the server's: www., a preview host), which dropped the
// slot's element in every language but English
test("translatePage: the page's {brand} and {site} slots stay the page's elements", () => {
  const hadLocation = "location" in globalThis;
  const before = globalThis.location;
  globalThis.location = { host: "www.elsewhere.example" };
  const site = el("span", { "data-t-slot": "site" }, "hoodride.app");
  const brand = el("span", { "data-t-slot": "brand" }, "Southside Rides");
  const line = el("p", { "data-t": "" }, "or go to ", site, " on your phone");
  const title = el("p", { "data-t": "" }, brand, " works on your phone");
  const page = el("body", {}, line, title);
  I.load({
    lang: "es",
    messages: {
      "or go to {site} on your phone": "o ve a {site} en tu teléfono",
      "{brand} works on your phone": "{brand} funciona en tu teléfono",
    },
  });
  try {
    I.translatePage(page);
    assert.equal(line.text, "o ve a <span>hoodride.app</span> en tu teléfono");
    assert.equal(line.childNodes[1], site, "the same element");
    assert.equal(title.text, "<span>Southside Rides</span> funciona en tu teléfono");
    assert.equal(title.childNodes[0], brand, "the same element");
    // (the text's own filling still there for code: t() with no page slot)
    assert.equal(I.t("or go to {site} on your phone"), "o ve a www.elsewhere.example en tu teléfono");
  } finally {
    I.load(null);
    if (hadLocation) globalThis.location = before;
    else delete globalThis.location;
  }
});

test("translatePage: an icon before and a field after stay; labels; untranslated stays English; twice is the same", () => {
  const icon = el("img", { src: "car.png" });
  const drive = el("button", { "data-t": "" }, icon, "Drive");
  const select = el("select", {}, el("option", { "data-t": "" }, "Choose…"));
  const color = el("label", { "data-t": "" }, "Color\n  ", select, "\n");
  const close = el("button", { "aria-label": "Close", title: "Close", "data-t-attr": "aria-label" }, "✕");
  const input = el("input", { placeholder: "Message…", "data-t-attr": "placeholder" });
  const page = el("body", {}, drive, color, close, input);
  I.load(PAGE_ES);
  try {
    I.translatePage(page);
    I.translatePage(page);
    assert.equal(drive.childNodes[0], icon);
    assert.equal(drive.text, "<img></img>Drive", "no translation: the English");
    assert.equal(color.childNodes[0].nodeValue, "Color del auto");
    assert.equal(color.childNodes[1], select);
    assert.equal(close.attrs["aria-label"], "Cerrar");
    assert.equal(close.attrs.title, "Close", "only the attributes named");
    assert.equal(input.attrs.placeholder, "Mensaje…");
  } finally {
    I.load(null);
  }
});

test("translatePage: an element between the words is left alone (the collector refuses it too)", () => {
  const b = el("b", {}, "here");
  const p = el("p", { "data-t": "" }, "Tap ", b, " now");
  I.load({ lang: "es", messages: { "Tap here now": "x", "Tap {x} now": "x" } });
  try {
    I.translatePage(el("body", {}, p));
    assert.equal(p.text, "Tap <b>here</b> now");
  } finally {
    I.load(null);
  }
});

// (thirteenth review, 2026-11-19) Element.replaceChildren — the app's and
// this file's — came in Chrome 86 / Safari 14, newer than our minimum
// (chrome 80, safari 13.1): added where missing, by the page's first
// shared file (i18n.js), never replacing a browser's own
test("replaceChildren, where the browser lacks it: added — and it does the same", async () => {
  const { readFileSync } = await import("node:fs");
  const vm = await import("node:vm");
  class Node0 {
    constructor() {
      this.kids = [];
    }
    get firstChild() {
      return this.kids[0] || null;
    }
    get lastChild() {
      return this.kids[this.kids.length - 1] || null;
    }
    removeChild(k) {
      this.kids.splice(this.kids.indexOf(k), 1);
    }
    append(...ns) {
      this.kids.push(...ns);
    }
  }
  const ctx = { Element: Node0 };
  ctx.self = ctx;
  vm.runInNewContext(readFileSync(new URL("../priv/static/i18n.js", import.meta.url), "utf8"), vm.createContext(ctx));
  const el = new Node0();
  el.append("a", "b");
  assert.equal(typeof Node0.prototype.replaceChildren, "function");
  el.replaceChildren("c", "d");
  assert.deepEqual(el.kids, ["c", "d"]);
  el.replaceChildren();
  assert.deepEqual(el.kids, []);
  // a browser's own: kept
  const own = function own() {};
  class Node1 {}
  Node1.prototype.replaceChildren = own;
  const ctx1 = { Element: Node1 };
  ctx1.self = ctx1;
  vm.runInNewContext(readFileSync(new URL("../priv/static/i18n.js", import.meta.url), "utf8"), vm.createContext(ctx1));
  assert.equal(Node1.prototype.replaceChildren, own);
});

// (round 64) the app's name in a right-to-left page: isolated (W3C's
// inline bidi: inserted text in U+2068/U+2069) — "Go!" read "!Go" there;
// left-to-right pages untouched
test("{brand} in a right-to-left page: isolated; left to right: as it is", () => {
  const page = (dir) => ({ documentElement: { dir }, querySelector: () => ({ content: "Go!" }) });
  try {
    globalThis.document = page("rtl");
    assert.equal(I.t("Welcome to {brand}"), "Welcome to \u2068Go!\u2069");
    globalThis.document = page("ltr");
    assert.equal(I.t("Welcome to {brand}"), "Welcome to Go!");
    globalThis.document = page("");
    assert.equal(I.t("Welcome to {brand}"), "Welcome to Go!");
    // (round 65) the mirror: right-to-left letters in the name, a
    // left-to-right page — isolated too
    globalThis.document = { documentElement: { dir: "ltr" }, querySelector: () => ({ content: "רכב!" }) };
    assert.equal(I.t("Welcome to {brand}"), "Welcome to \u2068רכב!\u2069");
  } finally {
    delete globalThis.document;
  }
});

// (owner, 2026-12-31) a short message on its own: no period at the end, in
// any language's mark; anything else as it is
test("short: the final mark gone, nothing else", () => {
  for (const [said, shown] of [
    ["Report sent.", "Report sent"],
    ["ブロックしました。", "ブロックしました"],
    ["मंज़ूर किया गया।", "मंज़ूर किया गया"],
    ["ጸድቋል።", "ጸድቋል"],
    ["منظور کر لیا گیا۔", "منظور کر لیا گیا"],
    ["อนุมัติแล้ว", "อนุมัติแล้ว"],
    ["One. Two.", "One. Two"],
    ["Really?", "Really?"],
  ])
    assert.equal(I.short(said), shown);
});
