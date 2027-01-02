// Hood Ride's words in the reader's language (owner, 2026-11-04). Every
// visible message goes through t("…") with its ENGLISH text as the key (as
// gettext does): with no translation loaded — English, or a message not
// translated yet — the English shows, never a blank or a key.
//
// The translations come from gettext's standard .po files
// (priv/gettext/<lang>/LC_MESSAGES/default.po), turned into one small JSON
// catalog per language at build time:
//
//   { "lang": "es",
//     "messages": { "Need a ride": "Necesito un viaje",
//                   "Drive\u0004…": "…",                        (a context)
//                   "{count} car\u0000{count} cars": { "one": "…", "other": "…" } } }
//
// Plurals by the browser's own rules (Intl.PluralRules): a category the
// catalog lacks — Spanish's "many" (exact millions, CLDR) when its .po has
// only two forms — falls back to "other", then to the English.
// Shared by the browser (HoodI18n) and test_js/i18n.test.mjs.

// Element.replaceChildren — used here and by app.js — came in Chrome 86 /
// Safari 14, newer than our minimum (chrome 80, safari 13.1: config
// :esbuild): where missing, the same from older parts (append: Chrome 54,
// Safari 10). Here, the first shared file that uses it, before app.js; a
// browser's own never replaced (thirteenth review, 2026-11-19: Chrome 83
// or iOS 13.5 crashed drawing the app's buttons, no word)
(function (scope) {
  const E = scope && scope.Element;
  if (!E || typeof E.prototype.replaceChildren === "function") return;
  E.prototype.replaceChildren = function (...nodes) {
    while (this.lastChild) this.removeChild(this.lastChild);
    this.append(...nodes);
  };
})(typeof self !== "undefined" ? self : this);

(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.HoodI18n = factory();
})(typeof self !== "undefined" ? self : this, function () {
  // gettext's own separators: context, then message (EOT); singular, then
  // plural (NUL)
  const CTX = "\u0004";
  const PLURAL = "\u0000";

  let lang = "en";
  let messages = {};
  let rules = null;

  function pluralRules(l) {
    try {
      return new Intl.PluralRules(l);
    } catch (_) {
      return new Intl.PluralRules("en");
    }
  }

  // {name} → vars.name; a placeholder with no value stays as written (a
  // visible mistake beats a silent "undefined")
  // The app's name (the admin's — Hoodride.Brand; the page's
  // hoodride-brand meta) and this site's address: every text's {brand} and
  // {site}, unless the caller gives its own (admin batch 2 — the 50
  // languages keep the name in Latin letters, so each has the same slot)
  // (no page — Node's tests: the default name, as a page without the meta)
  const own = (key) => {
    if (key === "site") return typeof location !== "undefined" ? location.host : null;
    if (key !== "brand") return null;
    if (typeof document === "undefined") return "Hood Ride";
    const m = document.querySelector('meta[name="hoodride-brand"]');
    return (m && m.content) || "Hood Ride";
  };
  function fill(text, vars) {
    return text.replace(/\{(\w+)\}/g, (whole, key) => {
      if (vars && Object.prototype.hasOwnProperty.call(vars, key) && vars[key] != null) return String(vars[key]);
      const mine = key === "brand" || key === "site" ? own(key) : null;
      // (a right-to-left page: the app's name isolated — W3C inline bidi,
      // U+2068/U+2069 around inserted text; "Go!" read "!Go": round 64)
      // (…or a name with right-to-left letters on a left-to-right page — the
      // mirror case: round 65)
      if (mine != null && key === "brand" && ((typeof document !== "undefined" && document.documentElement && document.documentElement.dir === "rtl") || /[\u0590-\u08FF\uFB1D-\uFDFF\uFE70-\uFEFF]/.test(mine))) return "\u2068" + mine + "\u2069";
      return mine != null ? mine : whole;
    });
  }

  // a catalog (see above), or null for English
  function load(catalog) {
    if (catalog && typeof catalog.lang === "string" && catalog.messages && typeof catalog.messages === "object") {
      lang = catalog.lang;
      messages = catalog.messages;
    } else {
      lang = "en";
      messages = {};
    }
    rules = pluralRules(lang);
    return lang;
  }

  // a translation, or "" / null — the callers' `||` turns either into
  // the English
  function lookup(key) {
    const found = messages[key];
    return typeof found === "string" ? found : null;
  }

  // t("Need a ride"), t("Hi {name}", { name })
  function t(msgid, vars) {
    return fill(lookup(msgid) || msgid, vars);
  }

  // the same English meaning two things: tc("button", "Drive")
  function tc(context, msgid, vars) {
    return fill(lookup(context + CTX + msgid) || msgid, vars);
  }

  // tn("{count} car", "{count} cars", n) — `count` is filled in for you
  function tn(singular, plural, n, vars) {
    const all = Object.assign({ count: n }, vars || {});
    const forms = messages[singular + PLURAL + plural];
    if (forms && typeof forms === "object") {
      if (!rules) rules = pluralRules(lang);
      const chosen = forms[rules.select(n)] || forms.other;
      if (typeof chosen === "string" && chosen !== "") return fill(chosen, all);
    }
    return fill(n === 1 ? singular : plural, all);
  }

  // ----- the page's own words (index.html): marked, not wrapped -----
  //   <button data-t>Save</button>          data-t="context": tc
  //   <p data-t>By continuing, you agree to our
  //     <a data-t data-t-slot="terms">Terms</a> and <a … data-t-slot="privacy">…</a>.</p>
  //   → one message: "By continuing, you agree to our {terms} and {privacy}."
  //     (the links stay the same elements, wherever the language puts them)
  //   data-t-attr="aria-label title": those attributes' English is a message
  // An element that isn't a slot (an icon, a <select>) may stand before or
  // after the words, never between them. The collector (Hoodride.I18n.Extract
  // scan_html) reads the same marks by the same rules. English changes
  // nothing on the page; a language read at start-up (switching reloads).
  const SPACE = /[ \t\n\r\f]+/g;
  const tidy = (s) => s.replace(SPACE, " ").trim();
  const isWords = (n) => (n.nodeType === 1 ? n.hasAttribute("data-t-slot") : n.nodeType === 3 && tidy(n.nodeValue) !== "");

  // { lead, tail, slots, msgid, ctx }, or null (no words, or something in
  // the way) — read once: the English, before any language replaced it
  function readMarked(el) {
    const kids = Array.from(el.childNodes).filter((n) => n.nodeType === 1 || n.nodeType === 3);
    const first = kids.findIndex(isWords);
    if (first < 0) return null;
    let last = kids.length - 1;
    while (!isWords(kids[last])) last--;
    const slots = {};
    let text = "";
    for (const n of kids.slice(first, last + 1)) {
      if (n.nodeType === 3) text += n.nodeValue;
      else if (n.hasAttribute("data-t-slot")) {
        const name = n.getAttribute("data-t-slot");
        slots[name] = n;
        text += `{${name}}`;
      } else return null;
    }
    return { lead: kids.slice(0, first), tail: kids.slice(last + 1), slots, msgid: tidy(text), ctx: el.getAttribute("data-t") || "" };
  }

  const marked = new WeakMap();
  const markedAttrs = new WeakMap();

  function translatePage(root) {
    if (lang === "en") return;
    root.querySelectorAll("[data-t]").forEach((el) => {
      if (!marked.has(el)) marked.set(el, readMarked(el));
      const m = marked.get(el);
      if (!m) return;
      // (the page's slots stay slots: {brand} and {site} are the page's own
      // elements there — the server's name and address — never the text's
      // own filling, the browser's address: round 39)
      const keep = {};
      Object.keys(m.slots).forEach((name) => (keep[name] = "{" + name + "}"));
      const text = m.ctx ? tc(m.ctx, m.msgid, keep) : t(m.msgid, keep);
      const doc = el.ownerDocument;
      const words = [];
      text.split(/(\{\w+\})/).forEach((part) => {
        const slot = /^\{(\w+)\}$/.exec(part);
        if (slot && m.slots[slot[1]]) words.push(m.slots[slot[1]]);
        else if (part) words.push(doc.createTextNode(part));
      });
      el.replaceChildren(...m.lead, ...words, ...m.tail);
    });
    root.querySelectorAll("[data-t-attr]").forEach((el) => {
      if (!markedAttrs.has(el)) {
        const english = {};
        el.getAttribute("data-t-attr")
          .split(SPACE)
          .filter(Boolean)
          .forEach((name) => {
            if (el.hasAttribute(name)) english[name] = el.getAttribute(name);
          });
        markedAttrs.set(el, english);
      }
      const english = markedAttrs.get(el);
      Object.keys(english).forEach((name) => el.setAttribute(name, t(english[name])));
    });
  }

  load(null);
  // a short message shown on its own ("Report sent"): without the period its
  // text ends in — as the server's Hoodride.I18n.short, which says why
  const short = (text) => text.replace(/\s*[.。।።۔]$/u, "");

  return { load, t, tc, tn, short, fill, translatePage, lang: () => lang, CTX, PLURAL };
});
