// The admin's sign-in from a computer (owner, 2026-12-11 — the app itself
// is phone-only): signed out, the button runs Cloudflare's check first, as
// the app's own sign-in does (HoodTurnstile, turnstile.js: the pass POSTed
// to /auth/start, never in the address), then goes to Google marked as the
// admin's sign-in. No check on the page (it's off, or signed in): the
// button is a plain link.
(function () {
  "use strict";
  var a = document.getElementById("admin-google");
  var key = a && a.getAttribute("data-turnstile");
  if (!key || typeof HoodTurnstile === "undefined") return;
  // run now, ready by the tap (Cloudflare's default and recommendation)
  HoodTurnstile.warm(document, window, {
    siteKey: key,
    container: document.getElementById("turnstile-box"),
    lang: a.getAttribute("data-lang") || "en",
  });
  var busy = false;
  a.addEventListener("click", function (e) {
    e.preventDefault();
    if (busy) return;
    busy = true;
    document.getElementById("admin-blocked").hidden = true;
    document.getElementById("admin-failed").hidden = true;
    HoodTurnstile.start("google", {
      siteKey: key,
      getTurnstile: function () {
        return HoodTurnstile.load(document, window);
      },
      container: document.getElementById("turnstile-box"),
      lang: a.getAttribute("data-lang") || "en",
      post: function (body) {
        return fetch("/auth/start", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(body),
        }).then(function (r) {
          return r.json();
        });
      },
    }).then(function (go) {
      busy = false;
      if (go.url) {
        location.href = go.url + (go.url.indexOf("?") < 0 ? "?" : "&") + "admin=1";
        return;
      }
      document.getElementById(go.error === "blocked" ? "admin-blocked" : "admin-failed").hidden = false;
    });
  });
})();

// The admin panel's currency picker (AdminController): the browser's own
// list of currencies and their names in the page's language —
// Intl.supportedValuesOf("currency") and Intl.DisplayNames (MDN; Safari
// 15.4+, every current browser) — as a list to pick from, with a search
// box. Saved as the ISO code ("USD"). A browser without them keeps the plain
// three-letter box the page came with.
(function () {
  "use strict";
  var code = document.getElementById("currency-code");
  var search = document.getElementById("currency-search");
  if (!code || !search) return;
  if (typeof Intl.supportedValuesOf !== "function" || typeof Intl.DisplayNames !== "function") return;

  var lang = code.getAttribute("data-lang") || "en";
  var names;
  try {
    names = new Intl.DisplayNames([lang], { type: "currency" });
  } catch (_) {
    return;
  }

  // "$", "€", "₹"… — the short sign, if the language has one
  function sign(c) {
    try {
      var parts = new Intl.NumberFormat(lang, { style: "currency", currency: c, currencyDisplay: "narrowSymbol" }).formatToParts(0);
      for (var i = 0; i < parts.length; i++) if (parts[i].type === "currency" && parts[i].value !== c) return " " + parts[i].value;
    } catch (_) {}
    return "";
  }

  var current = code.value.toUpperCase();
  var codes = Intl.supportedValuesOf("currency");
  if (codes.indexOf(current) < 0) codes.push(current);
  // (the code and sign isolated — U+2068…U+2069: "(PLN) zł" keeps its order
  // inside a right-to-left name — review round 1)
  var items = codes.map(function (c) {
    var name = names.of(c) || c;
    return { code: c, label: name + " ⁨(" + c + ")" + sign(c) + "⁩", find: (name + " " + c).toLowerCase() };
  });
  items.sort(function (a, b) {
    return a.label.localeCompare(b.label, lang);
  });

  var select = document.createElement("select");
  select.name = "currency";
  select.id = "currency-code";
  select.className = "admin-input";
  select.size = 8;
  select.setAttribute("aria-label", code.getAttribute("aria-label") || "");
  code.parentNode.replaceChild(select, code);
  search.hidden = false;

  // the list: the items matching `q` (all when empty) — the current choice
  // always kept. Built anew each time: iPhone's Safari shows hidden options
  // all the same (WebKit 255335 — review round 1)
  function fill(q) {
    var chosen = select.value || current;
    while (select.firstChild) select.removeChild(select.firstChild);
    items.forEach(function (it) {
      if (q !== "" && it.find.indexOf(q) < 0 && it.code !== chosen) return;
      var o = document.createElement("option");
      o.value = it.code;
      o.textContent = it.label;
      if (it.code === chosen) o.selected = true;
      select.appendChild(o);
    });
  }
  fill("");

  // the search: by name or code, in this language (never by country — the
  // euro is many countries')
  search.addEventListener("input", function () {
    fill(search.value.trim().toLowerCase());
  });
})();
