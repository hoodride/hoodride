// The panel's script in parts, each started once the page is in — and
// again when a save puts the page back in place (the swap, below): the
// last start's page-wide listeners and timers stopped first, through one
// AbortController (MDN: addEventListener's "signal"), its elements gone
// with the page they were on.
var hoodAdmin = (function () {
  "use strict";
  var parts = [];
  var ctl = null;
  var still = { aborted: false, addEventListener: function () {} };
  return {
    // the address's one-time words: what came of the last action, said once
    // (the server's redirects: done, error, saved, removed, which, confirm…)
    once: ["done", "error", "saved", "removed", "which", "confirmed", "confirm", "who", "checked", "started", "newer"],
    part: function (f) {
      parts.push(f);
    },
    start: function () {
      if (ctl) ctl.abort();
      ctl = typeof AbortController === "function" ? new AbortController() : null;
      parts.forEach(function (f) {
        // (one part failing never stops the others — said, as any error)
        try {
          f();
        } catch (e) {
          setTimeout(function () {
            throw e;
          });
        }
      });
    },
    signal: function () {
      return ctl ? ctl.signal : still;
    },
    listen: function (target, type, fn) {
      target.addEventListener(type, fn, ctl ? { signal: ctl.signal } : false);
    },
    // (the swap's, below: a browser without it goes there itself)
    go: function (href) {
      location.assign(href);
    },
    begin: function () {
      return true;
    },
    hush: function () {},
    leaving: function () {},
    end: function () {}
  };
})();

// What another account left saved in this browser (others.js)
if (typeof HoodOthers !== "undefined")
  try {
    HoodOthers.forget(window.localStorage, document.body.getAttribute("data-user"));
  } catch (_) {}

// The admin's sign-in from a computer (owner, 2026-12-11 — the app itself
// is phone-only): signed out, the button runs Cloudflare's check first, as
// the app's own sign-in does (HoodTurnstile, turnstile.js: the pass POSTed
// to /auth/start, never in the address), then goes to Google marked as the
// admin's sign-in. No check on the page (it's off, or signed in): the
// button is a plain link.
hoodAdmin.part(function () {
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
  // (while it waits, it looks it — grayed, a wait cursor, as the app's own
  // sign-in button; it looked ready and taps did nothing: round 45)
  var waiting = function (on) {
    busy = on;
    if (on) a.setAttribute("aria-disabled", "true");
    else a.removeAttribute("aria-disabled");
  };
  // (back to this page from Google — the back/forward cache: ready again;
  // only once it has left for Google — data-leaving, set as it goes: back
  // from another page mid-check, it still runs: round 48)
  hoodAdmin.listen(window, "pageshow", function (e) {
    if (e.persisted && a.dataset.leaving === "1") {
      delete a.dataset.leaving;
      waiting(false);
    }
  });
  // (on its way to Google, the trip stopped — the browser's Stop, a dead
  // link: the Navigation API's navigateerror (MDN) — ready again; older
  // browsers: a reload, as before: round 50)
  if (window.navigation) {
    hoodAdmin.listen(navigation, "navigateerror", function () {
      if (a.dataset.leaving === "1") {
        delete a.dataset.leaving;
        waiting(false);
      }
    });
  }
  // (owner, 2026-12-31) signed in meanwhile — in another tab, this page from
  // before: it ran the check for nobody and said "didn't work". The page
  // asked again: "in" (its button needs no check now), "open" (the panel
  // itself), else null — as it was
  var since = function () {
    // (no answer in 3 s: the check, as before)
    var stop = new AbortController();
    var giveUp = setTimeout(function () {
      stop.abort();
    }, 3000);
    return fetch("/admin", { credentials: "same-origin", headers: { accept: "text/html" }, signal: stop.signal })
      .then(function (r) {
        return r.ok ? r.text() : "";
      })
      .finally(function () {
        clearTimeout(giveUp);
      })
      .then(function (html) {
        var doc = new DOMParser().parseFromString(html, "text/html");
        if (doc.querySelector("main.admin-menu")) return "open";
        var b = doc.getElementById("admin-google");
        return b && !b.hasAttribute("data-turnstile") ? "in" : null;
      })
      .catch(function () {
        return null;
      });
  };
  // back to this tab: the page as it is now (nothing typed on it)
  hoodAdmin.listen(document, "visibilitychange", function () {
    if (document.hidden || busy) return;
    since().then(function (now) {
      if (now && !busy) location.reload();
    });
  });
  hoodAdmin.listen(a, "click", function (e) {
    e.preventDefault();
    if (busy) return;
    waiting(true);
    document.getElementById("admin-blocked").hidden = true;
    document.getElementById("admin-failed").hidden = true;
    document.getElementById("admin-unavailable").hidden = true;
    // (signed in already: straight there. Asked first, THEN the check —
    // never both: the check's late answer could write over the cookie of the
    // sign-in just begun — review, 2027-01-01)
    since().then(function (now) {
      if (now) {
        a.dataset.leaving = "1";
        if (now === "open") location.assign("/admin");
        else location.href = a.href;
        return;
      }
      check();
    });
  });
  function check() {
    HoodTurnstile.start("google", {
      siteKey: key,
      getTurnstile: function () {
        return HoodTurnstile.load(document, window);
      },
      container: document.getElementById("turnstile-box"),
      lang: a.getAttribute("data-lang") || "en",
      // (given up after the page's limit — Limits.admin_start_wait_ms —
      // the answer's body included: a POST that never answered left the
      // button busy for good, every tap doing nothing: round 40. Given up,
      // turnstile.js says "Sign-in didn't work — try again")
      post: function (body) {
        var stop = new AbortController();
        var giveUp = setTimeout(function () {
          stop.abort();
        }, Number(a.getAttribute("data-wait-ms")) || 15000);
        return fetch("/auth/start", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(body),
          signal: stop.signal,
        })
          .then(function (r) {
            return r.json();
          })
          .finally(function () {
            clearTimeout(giveUp);
          });
      },
    }).then(function (go) {
      if (go.url) {
        // (still busy while the page leaves for Google — as the app's own
        // sign-in: a second tap meanwhile started a second check and a
        // second leave: round 46)
        a.dataset.leaving = "1";
        location.href = go.url + (go.url.indexOf("?") < 0 ? "?" : "&") + "admin=1";
        return;
      }
      waiting(false);
      document.getElementById(
        go.error === "blocked" ? "admin-blocked" : go.error === "unavailable" ? "admin-unavailable" : "admin-failed"
      ).hidden = false;
    });
  }
});

// The admin panel's currency picker (AdminController): the browser's own
// list of currencies and their names in the page's language —
// Intl.supportedValuesOf("currency") and Intl.DisplayNames (MDN; Safari
// 15.4+, every current browser) — as a list to pick from, with a search
// box. Saved as the ISO code ("USD"). A browser without them keeps the plain
// three-letter box the page came with.
hoodAdmin.part(function () {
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

  // (the saved code: what the server wrote — the box's default; what's in
  // the box may be an unsaved pick carried across a save in place: review
  // round 5)
  var current = (code.defaultValue || code.value).toUpperCase();
  var picked = code.value.toUpperCase();
  var codes = Intl.supportedValuesOf("currency");
  if (codes.indexOf(current) < 0) codes.push(current);
  // (the code and sign isolated — U+2068…U+2069: "(PLN) zł" keeps its order
  // inside a right-to-left name — review round 1)
  var items = codes.map(function (c) {
    var name = names.of(c) || c;
    return { code: c, label: name + " \u2068(" + c + ")" + sign(c) + "\u2069", find: (name + " " + c).toLowerCase() };
  });
  items.sort(function (a, b) {
    return a.label.localeCompare(b.label, lang);
  });

  var select = document.createElement("select");
  select.name = "currency";
  // (its saved choice — a search can leave that one off the list)
  select.setAttribute("data-saved", current);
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
    var chosen = select.value || picked;
    while (select.firstChild) select.removeChild(select.firstChild);
    items.forEach(function (it) {
      if (q !== "" && it.find.indexOf(q) < 0 && it.code !== chosen) return;
      var o = document.createElement("option");
      o.value = it.code;
      o.textContent = it.label;
      if (it.code === chosen) o.selected = true;
      if (it.code === current) o.defaultSelected = true;
      select.appendChild(o);
    });
    // (an option added already selected — the saved one, as its default —
    // unselects the others: HTML's select; the choice put back)
    select.value = chosen;
  }
  fill("");

  // the search: by name or code, in this language (never by country — the
  // euro is many countries')
  hoodAdmin.listen(search, "input", function () {
    fill(search.value.trim().toLowerCase());
  });
});

// The time zone the counts go by (owner, 2026-12-19 — one for the app, as
// Google Analytics' reporting time zone): the browser's own list of zones —
// Intl.supportedValuesOf("timeZone") (MDN) — each with its offset now
// ("GMT-8"), with a search box, as the currency picker. Never saved yet: this
// computer's own zone suggested, picked but not saved (Save saves it). A
// browser without the list keeps the plain box the page came with.
hoodAdmin.part(function () {
  "use strict";
  var box = document.getElementById("zone-name");
  var search = document.getElementById("zone-search");
  if (!box || !search) return;
  if (typeof Intl.supportedValuesOf !== "function") return;
  var lang = box.getAttribute("data-lang") || "en";
  var zones;
  try {
    zones = Intl.supportedValuesOf("timeZone");
  } catch (_) {
    return;
  }
  // (browsers still list a few zones by their old names — CLDR's: Chrome's
  // "Asia/Calcutta", "Asia/Katmandu": searched for as Kolkata, Kathmandu,
  // they weren't found. The current IANA name, shown and saved — the
  // server knows both)
  var renamed = {
    "Asia/Calcutta": "Asia/Kolkata",
    "Asia/Katmandu": "Asia/Kathmandu",
    "Asia/Saigon": "Asia/Ho_Chi_Minh",
    "Asia/Rangoon": "Asia/Yangon",
    "Europe/Kiev": "Europe/Kyiv",
    "America/Godthab": "America/Nuuk",
    "Atlantic/Faeroe": "Atlantic/Faroe",
    "Africa/Asmera": "Africa/Asmara",
    "Pacific/Truk": "Pacific/Chuuk",
    "Pacific/Ponape": "Pacific/Pohnpei",
    "Pacific/Enderbury": "Pacific/Kanton",
    "America/Coral_Harbour": "America/Atikokan",
    "America/Buenos_Aires": "America/Argentina/Buenos_Aires",
    "America/Catamarca": "America/Argentina/Catamarca",
    "America/Cordoba": "America/Argentina/Cordoba",
    "America/Jujuy": "America/Argentina/Jujuy",
    "America/Mendoza": "America/Argentina/Mendoza",
    "America/Indianapolis": "America/Indiana/Indianapolis",
    "America/Louisville": "America/Kentucky/Louisville",
    // (UTC once — the server's default is Etc/UTC, browsers list "UTC":
    // round B1)
    "Etc/UTC": "UTC"
  };
  var now = function (z) {
    return renamed[z] || z;
  };
  var current = now(box.defaultValue || box.value);
  var picked = now(box.value);
  var mine = "";
  try {
    mine = now(Intl.DateTimeFormat().resolvedOptions().timeZone || "");
  } catch (_) {}
  var suggest = box.hasAttribute("data-unset") && !!mine;
  if (suggest && picked === current && !box.hasAttribute("data-chosen")) picked = mine;
  // (Etc/GMT+5 is five hours BEHIND — IANA's signs read backwards: picked
  // for "GMT+5", counts ten hours off. Places only, unless already chosen —
  // round B1)
  zones = zones
    .map(function (z) {
      return renamed[z] || z;
    })
    .filter(function (z, i, all) {
      // (and Firefox's bare old names — EST, MST, HST: no daylight saving,
      // a New York pick an hour off all summer: round B2; each once — "UTC"
      // and "Etc/UTC" both listed came out as UTC twice: round B3)
      return !/^(Etc\/|GMT)/.test(z) && (z.indexOf("/") > 0 || z === "UTC") && all.indexOf(z) === i;
    });
  [current, picked, "UTC"].forEach(function (z) {
    if (z && zones.indexOf(z) < 0) zones.push(z);
  });
  var offset = function (z) {
    try {
      var p = new Intl.DateTimeFormat(lang, { timeZone: z, timeZoneName: "shortOffset" }).formatToParts(new Date());
      for (var i = 0; i < p.length; i++) if (p[i].type === "timeZoneName") return p[i].value;
    } catch (_) {}
    return "";
  };
  // ("America/Los_Angeles" → "Los Angeles — America (GMT-8)": the place
  // first, as people look for it; the name and offset isolated —
  // U+2068…U+2069, as the currency's)
  var items = zones.map(function (z) {
    var at = z.split("/");
    var place = at[at.length - 1].replace(/_/g, " ");
    var region = at.length > 1 ? at.slice(0, -1).join("/").replace(/_/g, " ") : "";
    var off = offset(z);
    var label = "\u2068" + place + (region ? " — " + region : "") + "\u2069" + (off ? " \u2068(" + off + ")\u2069" : "");
    return { zone: z, label: label, find: (z + " " + place + " " + off).toLowerCase() };
  });
  items.sort(function (a, b) {
    return a.label.localeCompare(b.label, lang);
  });
  var select = document.createElement("select");
  select.name = "zone";
  select.setAttribute("data-saved", current);
  if (suggest) select.setAttribute("data-suggested", mine);
  select.id = "zone-name";
  select.className = "admin-input";
  select.size = 8;
  select.setAttribute("aria-label", box.getAttribute("aria-label") || "");
  box.parentNode.replaceChild(select, box);
  search.hidden = false;
  function fill(q) {
    var chosen = select.value || picked;
    while (select.firstChild) select.removeChild(select.firstChild);
    items.forEach(function (it) {
      if (q !== "" && it.find.indexOf(q) < 0 && it.zone !== chosen) return;
      var o = document.createElement("option");
      o.value = it.zone;
      o.textContent = it.label;
      if (it.zone === chosen) o.selected = true;
      if (it.zone === current) o.defaultSelected = true;
      select.appendChild(o);
    });
    select.value = chosen;
  }
  fill("");
  hoodAdmin.listen(search, "input", function () {
    fill(search.value.trim().toLowerCase());
  });
});

// Dates in the page's language AND the reader's own time zone (the server
// writes the exact moment, 2026-12-12T02:30:00Z, in a <time datetime>; its
// text the UTC day, labeled): the browser's own Intl.DateTimeFormat (MDN) —
// "Dec 11, 2026" in California for that moment. (It was the UTC day,
// unlabeled: an evening ban there read as tomorrow — owner, 2026-12-12.)
// A language the browser has no dates for — it falls back to its own
// (English month names on a Somali page) or a bare pattern ("2026 M12 11"
// in Punjabi): the local day in numbers, 2026-12-11 (round 62; ECMA-402's
// locale negotiation, MDN Intl). A browser without Intl: the labeled UTC day.
// `clock`: the time of day too (a report's chat, <time data-clock> — round
// 6: the day alone made every message of a day the same).
function hoodAdminDay(lang, d, clock) {
  var pad = function (n) {
    return (n < 10 ? "0" : "") + n;
  };
  var numbers = d.getFullYear() + "-" + pad(d.getMonth() + 1) + "-" + pad(d.getDate()) + (clock ? " " + pad(d.getHours()) + ":" + pad(d.getMinutes()) : "");
  try {
    if (!Intl.DateTimeFormat.supportedLocalesOf([lang]).length) return numbers;
    var opts = { year: "numeric", month: "short", day: "numeric" };
    if (clock) {
      opts.hour = "numeric";
      opts.minute = "2-digit";
    }
    var fmt = new Intl.DateTimeFormat(lang, opts);
    var month = (fmt.formatToParts ? fmt.formatToParts(d) : []).filter(function (p) {
      return p.type === "month";
    })[0];
    if (month && /^M\d+$/.test(month.value)) return numbers;
    return fmt.format(d);
  } catch (_) {
    return numbers;
  }
}
hoodAdmin.part(function () {
  "use strict";
  if (typeof Intl === "undefined" || typeof Intl.DateTimeFormat !== "function") return;
  var lang = document.documentElement.lang || "en";
  var times = document.querySelectorAll("time[datetime]");
  for (var i = 0; i < times.length; i++) {
    var d = new Date(times[i].getAttribute("datetime"));
    if (!isNaN(d.getTime())) times[i].textContent = hoodAdminDay(lang, d, times[i].hasAttribute("data-clock"));
  }
});

// The logo and the link preview's picture (Hoodride.BrandFiles — admin
// batch 2): the picture the admin picks is drawn here at each size the
// app needs — no image library on the server — and sent as one form (the
// token in the x-csrf-token header, Phoenix's protect_from_forgery). The
// logo: squares of the sizes on its box (BrandFiles.sizes: 512, 192, 180
// and 32 px), the picture fitted inside, its
// shape kept (a square one fills them); the preview: 1200 × 630, the
// picture cut to fill it (Open Graph's recommended size). The server
// checks each by its bytes.
hoodAdmin.part(function () {
  "use strict";
  var box = document.getElementById("logo-box");
  if (!box) return;
  // (a browser that can't draw pictures — no createImageBitmap, Safari before
  // 15: the pickers not offered, never a pick that does nothing; the
  // "Back to the default" forms still work: round 35)
  if (typeof createImageBitmap !== "function" || !HTMLCanvasElement.prototype.toBlob) {
    box.hidden = true;
    ["preview-box", "car-box", "hand-box"].forEach(function (id) {
      var el = document.getElementById(id);
      if (el) el.hidden = true;
    });
    return;
  }
  var csrf = box.getAttribute("data-csrf");

  function draw(img, w, h, cover, opaque) {
    var c = document.createElement("canvas");
    c.width = w;
    c.height = h;
    var x = c.getContext("2d");
    var scale = cover ? Math.max(w / img.width, h / img.height) : Math.min(w / img.width, h / img.height);
    var dw = img.width * scale;
    var dh = img.height * scale;
    x.imageSmoothingQuality = "high";
    // (the preview — a JPEG, no transparency: on white, never black — a
    // see-through logo came out on black: round 12; and the logo's
    // home-screen size, which iOS shows see-through as black: round 40)
    if (cover || opaque) {
      x.fillStyle = "#fff";
      x.fillRect(0, 0, w, h);
    }
    x.drawImage(img, (w - dw) / 2, (h - dh) / 2, dw, dh);
    return c;
  }
  function blob(canvas, type, quality) {
    return new Promise(function (ok, fail) {
      canvas.toBlob(function (b) {
        b ? ok(b) : fail(new Error("no picture"));
      }, type, quality);
    });
  }
  // a failure said as what it was: the picture refused (422), the server
  // refusing otherwise, or not reached — "try another picture" only when the
  // server said the picture was the trouble (round 14)
  function fail(error, why) {
    var p = document.getElementById(error);
    p.textContent = p.getAttribute("data-" + why) || p.textContent;
    p.hidden = false;
    pickers(true);
    hoodAdmin.end();
  }
  // both pictures' pickers on or off: off from a pick until its answer — two
  // sent at once, either could be kept, "Saved." said for the first (round
  // 23); a save moves to the next page, so only a failure turns them on
  function pickers(on) {
    ["logo-file", "preview-file", "car-file", "hand-file"].forEach(function (id) {
      var el = document.getElementById(id);
      if (el) el.disabled = !on;
    });
    // (…and the pictures' "Back to the default": a reset racing the upload
    // — the upload landing after it brought the picture back: round 34)
    document.querySelectorAll('form[action="/admin/look/reset"]').forEach(function (f) {
      var what = f.querySelector('input[name="what"]');
      var b = f.querySelector("button");
      if (b && what && ["logo", "preview", "car", "hand"].indexOf(what.value) >= 0) b.disabled = !on;
    });
  }
  // (Back to this page after a save: the browser's back/forward cache gives
  // it as it was left, the pickers off — on again: round 24)
  hoodAdmin.listen(window, "pageshow", function (e) {
    if (e.persisted) {
      delete box.dataset.leaving;
      pickers(true);
    }
  });
  // (on its way to the next page after a save, the trip stopped — the
  // browser's Stop: the page stays, the pickers off for good. The
  // Navigation API's navigateerror (MDN): on again — only while this
  // page is leaving after a save (data-leaving); older browsers: a reload,
  // as before: round 51)
  if (window.navigation) {
    hoodAdmin.listen(navigation, "navigateerror", function () {
      if (box.dataset.leaving === "1") {
        delete box.dataset.leaving;
        pickers(true);
      }
    });
  }
  function leave(url) {
    hoodAdmin.leaving();
    box.dataset.leaving = "1";
    location.href = url;
  }
  function send(path, form, error) {
    // (given up after the page's limit — Hoodride.Limits admin_upload_ms: a
    // stalled connection never answered, the pickers stayed off: round 25)
    var stop = new AbortController();
    var timer = setTimeout(function () {
      stop.abort();
    }, Number(box.getAttribute("data-upload-ms")) || 60000);
    return fetch(path, { method: "POST", headers: { "x-csrf-token": csrf }, body: form, credentials: "same-origin", signal: stop.signal }).finally(function () {
      clearTimeout(timer);
    }).then(
      function (r) {
        // (sent elsewhere — her admin time over: the panel's page, which
        // says what to do; never "Saved." for a picture kept nowhere —
        // round 15)
        // (a 401: the same, to a script — AdminAuth)
        if (r.redirected) leave(r.url);
        else if (r.status === 401) leave("/admin");
        // (the page in place, as a save — owner, 2026-12-15)
        else if (r.ok) {
          hoodAdmin.end();
          hoodAdmin.go("/admin?saved=look");
        }
        // (413: over the limit — the same one again never saves)
        else fail(error, r.status === 422 || r.status === 413 ? "picture" : "save");
      },
      function () {
        fail(error, "reach");
      }
    );
  }
  function onPick(input, error, make) {
    hoodAdmin.listen(input, "change", function () {
      var file = input.files && input.files[0];
      if (!file) return;
      // (cleared: the same file picked again after a failure fires again —
      // round 7)
      input.value = "";
      // (one send at a time, the forms' too: picked while a save is on its
      // way — not sent; picked again, it is: review round 1)
      if (!hoodAdmin.begin()) return;
      document.getElementById(error).hidden = true;
      // (the card's "Saved." from the last save: not this pick's — gone, so
      // it never reads as this picture's: round 35)
      var saved = box.parentNode && box.parentNode.querySelector(".admin-ok");
      if (saved) saved.hidden = true;
      // (…and in its corner: "Saved." said there now — owner, 2026-12-15)
      hoodAdmin.hush();
      pickers(false);
      createImageBitmap(file)
        .then(make)
        .catch(function () {
          fail(error, "picture");
        });
    });
  }

  onPick(document.getElementById("logo-file"), "logo-error", function (img) {
    // (the server's list, on its box — BrandFiles.sizes: round 38)
    var sizes = box.getAttribute("data-sizes").split(" ").map(Number);
    var opaque = Number(box.getAttribute("data-opaque"));
    return Promise.all(
      sizes.map(function (s) {
        return blob(draw(img, s, s, false, s === opaque), "image/png");
      })
    ).then(function (blobs) {
      var form = new FormData();
      sizes.forEach(function (s, i) {
        form.append("i" + s, blobs[i], "icon-" + s + ".png");
      });
      return send("/admin/look/logo", form, "logo-error");
    });
  });

  onPick(document.getElementById("preview-file"), "preview-error", function (img) {
    // (its size the server's — Limits.preview_width/height, on its box)
    var pbox = document.getElementById("preview-box");
    var w = Number(pbox.getAttribute("data-w"));
    var h = Number(pbox.getAttribute("data-h"));
    // (its quality the server's too — Limits.preview_jpeg_quality: round 38;
    // stepped down to fit its target — next batch, owner OK 2026-12-20)
    var canvas = draw(img, w, h, true);
    var make = function (q) {
      return blob(canvas, "image/jpeg", q);
    };
    var num = function (a) {
      return Number(pbox.getAttribute(a));
    };
    return hoodAdminSmallEnough(make, num("data-quality"), num("data-min-quality"), num("data-step"), num("data-target")).then(function (b) {
      var form = new FormData();
      form.append("image", b, "preview.jpg");
      return send("/admin/look/preview", form, "preview-error");
    });
  });

  // The admin's own car and raised hand (BrandFiles.app_icon — next batch,
  // owner OK 2026-12-20): one picture each, its shape kept — the longest
  // side the server's (data-px), the other at least half of it (a picture
  // wider or taller than 2:1 sits in the middle, the rest see-through), a
  // see-through PNG
  document.querySelectorAll(".admin-icon-box[data-kind]").forEach(function (ibox) {
    var kind = ibox.getAttribute("data-kind");
    onPick(document.getElementById(kind + "-file"), kind + "-error", function (img) {
      var px = Number(ibox.getAttribute("data-px"));
      var s = hoodAdminIconSize(img.width, img.height, px);
      return blob(draw(img, s.w, s.h, false), "image/png").then(function (b) {
        var form = new FormData();
        form.append("kind", kind);
        form.append("image", b, kind + ".png");
        return send("/admin/look/icon", form, kind + "-error");
      });
    });
  });
});

// The link preview's JPEG, small enough (WhatsApp reportedly shows no
// picture past ~300 KB — Limits.preview_target_bytes): made at quality q0,
// then stepped down by `step` until within `target` bytes — never below
// qmin (the smallest made then; the Look card says its size)
function hoodAdminSmallEnough(make, q0, qmin, step, target) {
  function at(q) {
    return make(q).then(function (b) {
      if (b.size <= target || !(q > qmin) || !(step > 0)) return b;
      var next = Math.max(qmin, Math.round((q - step) * 100) / 100);
      // (a step too small to change the quality at its rounding: the one
      // made — never a loop that never ends: review round N2)
      return next < q ? at(next) : b;
    });
  }
  return at(q0);
}

// a car or raised hand's canvas (w × h) for a picture of iw × ih: the
// longest side px, the other the picture's own at that scale — at least
// half of px (Limits.brand_icon_px; the server's own rule)
function hoodAdminIconSize(iw, ih, px) {
  var half = Math.ceil(px / 2);
  if (!(iw > 0 && ih > 0)) return { w: px, h: px };
  if (iw >= ih) return { w: px, h: Math.min(px, Math.max(half, Math.round((ih * px) / iw))) };
  return { w: Math.min(px, Math.max(half, Math.round((iw * px) / ih))), h: px };
}

// The tabs longer than a small phone's screen (15 languages at 320 px): the
// open one in sight (Material's scrollable tabs) — the row alone scrolled,
// and only when it's out of sight
// — the tabs and a list's filters, a row each
hoodAdmin.openInSight = function () {
  document.querySelectorAll("nav.admin-tabs").forEach(function (tabs) {
    var open = tabs.querySelector('[aria-current="page"]');
    if (!open) return;
    var box = tabs.getBoundingClientRect();
    var at = open.getBoundingClientRect();
    if (at.right > box.right) tabs.scrollLeft += Math.ceil(at.right - box.right);
    else if (at.left < box.left) tabs.scrollLeft += Math.floor(at.left - box.left);
  });
};
hoodAdmin.part(hoodAdmin.openInSight);

// The app updated while this page stayed open (owner, 2026-12-31): every
// link loads a page whole, but one left open kept the old script, its saves
// put in place by it. Google's pattern (Chrome for Developers, "Handling
// service worker updates"): said, with a tap to reload — never forced,
// something may be typed. The Updates page, nothing typed: by itself, once
// its run has ended — once per version (sessionStorage), never a loop.
(function () {
  var shownAt = -1e9;
  function nav() {
    return document.querySelector("nav.admin-nav[data-version]");
  }
  // (a save or a picture on its way: leaving could cut it off)
  function sending() {
    return document.documentElement.classList.contains("admin-sending");
  }
  function reload() {
    var u = new URL(location.href);
    hoodAdmin.once.forEach(function (k) {
      u.searchParams.delete(k);
    });
    u.hash = "";
    location.replace(u.href);
  }
  // typed, picked or ticked and not saved — in any form but `sent`
  hoodAdmin.unsaved = function (sent) {
    return [].some.call(document.querySelectorAll("main.admin-menu form"), function (f) {
      if (f === sent) return false;
      // (a search: words typed it hasn't asked yet)
      if (f.classList.contains("admin-search")) {
        var q = f.querySelector('input[name="q"]');
        return !!q && q.value.trim() !== (new URL(location.href).searchParams.get("q") || "").trim();
      }
      return [].some.call(f.elements, function (el) {
        if (!el.name || /^(hidden|submit|button)$/.test(el.type) || el.tagName === "BUTTON") return false;
        if (el.type === "file") return el.files && el.files.length > 0;
        if (el.type === "checkbox" || el.type === "radio") return el.checked !== el.defaultChecked;
        // (a list: its saved choice, or its first — and never the one the
        // page suggests itself, a new server's time zone)
        if (el.tagName === "SELECT") {
          var was = [].filter.call(el.options, function (o) {
            return o.defaultSelected;
          })[0];
          var kept = el.hasAttribute("data-saved") ? el.getAttribute("data-saved") : (was || el.options[0] || el).value;
          return el.value !== (el.getAttribute("data-suggested") || kept);
        }
        // (a colour's own value is lower case, whatever was saved)
        if (el.type === "color") return el.value.toLowerCase() !== el.defaultValue.toLowerCase();
        return el.value !== el.defaultValue;
      });
    });
  };
  hoodAdmin.newer = function (version) {
    var n = nav();
    var b = document.getElementById("admin-new");
    if (!n || !b) return;
    var other = version !== n.getAttribute("data-version");
    // (switched back: this page is the running one again)
    if (other && b.hidden) shownAt = performance.now();
    b.hidden = !other;
    document.documentElement.classList.toggle("admin-newer", other);
    if (!other || location.pathname !== "/admin/update" || hoodAdmin.unsaved()) return;
    var box = document.getElementById("update");
    if (!box || box.hasAttribute("data-watch")) return;
    // (never over what the page just said — refused, "Continue with Google" —
    // nor while it's asking: the next poll looks again)
    if (document.querySelector("main.admin-menu [data-result], main.admin-menu [data-asks]") || sending()) return;
    try {
      if (sessionStorage.getItem("hood-admin-newer") === version) return;
      sessionStorage.setItem("hood-admin-newer", version);
    } catch (_) {
      return;
    }
    reload();
  };
  document.addEventListener("click", function (e) {
    if (!e.target.closest || !e.target.closest("#admin-new") || sending()) return;
    // (a tap as it came up was for what was there before it — Chromium's
    // InputEventActivationProtector: what's typed would be lost)
    var n = nav();
    if (e.isTrusted && performance.now() - shownAt < (Number(n && n.getAttribute("data-settle-ms")) || 500)) return;
    reload();
  });
})();

// An update running (the Updates tab — wizard part 2, owner 2026-12-25):
// the updater's steps asked for (GET /admin/update/status) — every
// data-every-ms at first, then less often while nothing changes (×1.5, at
// most data-max-ms: Google's polling guidance — back off), a "busy" answer
// (429) waited out as its Retry-After says. The run moved on — a new step,
// its end — this card drawn again as the server has it (every step marked
// there): fetched here, and put in place ONLY if it is this page (an OK
// HTML answer holding #update — web.dev: check the answer before using
// it); anything else — an error page while the app restarts, no answer —
// never taken for the result: "No answer — still asking" said, and it asks on. Just
// asked for: a NEW run waited for (data-before: the one before); none
// within data-start-ms, said. (Round P2) Sent to sign in instead (a
// redirect — the update restarts the app, which ends every admin session):
// said, and it stops asking — a login answer during polling is "signed
// out", never "restarting". A 503 "busy" waited out as a 429 (RFC 9110:
// Retry-After goes with both).
hoodAdmin.part(function () {
  "use strict";
  var box = document.getElementById("update");
  if (!box || !box.hasAttribute("data-watch")) return;
  var first = Number(box.getAttribute("data-every-ms")) || 1000;
  var most = Number(box.getAttribute("data-max-ms")) || 5000;
  var startMs = Number(box.getAttribute("data-start-ms")) || 60000;
  var before = box.getAttribute("data-before") || "";
  var shown = box.getAttribute("data-shown") || "";
  var restarting = document.getElementById("update-restarting");
  var erred = document.getElementById("update-error");
  var nostart = document.getElementById("update-nostart");
  var unreadable = document.getElementById("update-unreadable");
  var waiting = document.getElementById("update-waiting");
  var signedOut = document.getElementById("update-signedout");
  var asked = Date.now();
  var every = first;
  var timer = null;
  var live = hoodAdmin.signal();
  live.addEventListener("abort", function () {
    clearTimeout(timer);
  });

  function next(ms) {
    if (live.aborted) return;
    timer = setTimeout(ask, ms || every);
    every = Math.min(Math.round(every * 1.5), most);
  }
  // an ask given up after a few rounds' time: a stalled connection never
  // answered, and it was asking for good
  function get(url, accept) {
    var stop = new AbortController();
    var giveUp = setTimeout(function () {
      stop.abort();
    }, most * 2);
    return fetch(url, { credentials: "same-origin", headers: { accept: accept }, signal: stop.signal }).finally(function () {
      clearTimeout(giveUp);
    });
  }
  // "No answer" or (the 80-item check, C9 — RFC 9110) the server's own
  // error, a 500 — at most one said; an answer takes both down
  function restart(on) {
    if (restarting) restarting.hidden = !on;
    if (erred) erred.hidden = true;
  }
  function failed() {
    if (restarting) restarting.hidden = true;
    if (erred) erred.hidden = false;
  }
  // signed out: said, nothing more asked
  function out() {
    restart(false);
    if (waiting) waiting.hidden = true;
    // (round P13 — nothing more asked: "still asking" no longer true)
    if (unreadable) unreadable.hidden = true;
    if (signedOut) signedOut.hidden = false;
  }
  // a "busy" answer: its wait in seconds (Retry-After), else nothing
  function busyFor(r) {
    return r.status === 429 || r.status === 503 ? Number(r.headers.get("retry-after")) || 2 : 0;
  }
  // this card again, as the server has it — only a real Updates page
  function redraw() {
    return get("/admin/update/card", "text/html")
      .then(function (r) {
        if (r.redirected || r.status === 401) return { out: true };
        var busy = busyFor(r);
        if (busy) return { busy: busy };
        if (r.status === 500) return { error: true };
        var type = r.headers.get("content-type") || "";
        if (!r.ok || type.indexOf("text/html") !== 0) return null;
        return r.text();
      })
      .then(function (html) {
        if (live.aborted) return;
        if (html && html.out) return out();
        if (html && html.busy) return next(Math.max(html.busy * 1000, every));
        if (html && html.error) {
          failed();
          return next();
        }
        var fresh = typeof html === "string" && new DOMParser().parseFromString(html, "text/html").getElementById("update");
        if (!fresh) {
          restart(true);
          return next();
        }
        box.replaceWith(document.importNode(fresh, true));
        // (the card's own parts — this one among them — begun again on it)
        hoodAdmin.start();
        // (ended: the app running now may be a newer one than this page's)
        if (!fresh.hasAttribute("data-watch") && hoodAdmin.askWaiting) hoodAdmin.askWaiting();
      })
      .catch(function () {
        if (live.aborted) return;
        restart(true);
        next();
      });
  }
  function ask() {
    get("/admin/update/status", "application/json")
      .then(function (r) {
        // (a 401, or sent to sign in: signed out — round P2)
        if (r.redirected || r.status === 401) return { out: true };
        // (a "busy": waited out as told — never "No answer — still asking")
        var busy = busyFor(r);
        if (busy) return { busy: busy };
        if (r.status === 500) return { error: true };
        var type = r.headers.get("content-type") || "";
        return r.ok && type.indexOf("application/json") === 0 ? r.json() : null;
      })
      .catch(function () {
        return null;
      })
      .then(function (answer) {
        if (live.aborted) return;
        if (answer && answer.out) return out();
        // (round P11 — RFC 9110: a Retry-After is the server answering:
        // "no answer" taken down)
        if (answer && answer.busy) {
          restart(false);
          return next(Math.max(answer.busy * 1000, every));
        }
        if (answer && answer.error) {
          failed();
          return next();
        }
        if (!answer || typeof answer !== "object" || !("status" in answer)) {
          restart(true);
          return next();
        }
        restart(false);
        // (round P11) its status there but unreadable: asked on, whatever
        // the page — never "didn't start", never redrawn to "no run"
        // (round P12: said as it happens, taken down once readable again)
        if (unreadable) unreadable.hidden = !answer.unreadable;
        if (answer.unreadable) return next();
        var s = answer.status;
        // (round P10 — an unknown or unreadable status is not an ending:
        // asked on, nothing guessed, nothing redrawn — only a known state
        // moves the page (Azure's asynchronous request-reply: a client
        // treats an unknown status as still going). A run watched or asked
        // for: its status unreadable now — the page stays as it is)
        if (!s && (shown || before)) return next();
        // (asked for, not begun: no run ever, or the run before still the last)
        if (!s || (before && s.id === before)) {
          if (Date.now() - asked > startMs) {
            if (waiting) waiting.hidden = true;
            if (nostart) nostart.hidden = false;
            return;
          }
          return next();
        }
        if ([s.id, s.step, s.state].join(" ") !== shown) return redraw();
        next();
      });
  }
  next(first);
});

// The Today card refreshes itself (owner, 2026-12-12; Shopify's reports: every
// 60 s): its numbers from GET /admin/stats every Limits.admin_stats_refresh_ms
// (the card's data-refresh-ms), ±20% — only while the tab is seen (MDN's Page
// Visibility example: a dashboard), and at once when it's seen again; "Updated"
// with the time of the last answer, and Refresh to ask now. A failed ask
// changes nothing: the numbers and their time stay as they were.
hoodAdmin.part(function () {
  "use strict";
  var card = document.getElementById("today-card");
  if (!card) return;
  var every = Number(card.getAttribute("data-refresh-ms"));
  var spread = Number(card.getAttribute("data-spread")) || 0;
  if (!(every > 0)) return;
  var updated = document.getElementById("stats-updated");
  var refreshBtn = document.getElementById("stats-refresh");
  var template = updated.getAttribute("data-template") || "{time}";
  // (its zone said: the card's day is the counts' zone's, the time this
  // computer's — never a bare 20:05 under "Today (PST)": round 37)
  var timeFormat;
  var timeParts = { hour: "numeric", minute: "2-digit", timeZoneName: "short" };
  try {
    timeFormat = new Intl.DateTimeFormat(document.documentElement.lang || undefined, timeParts);
  } catch (_) {
    timeFormat = new Intl.DateTimeFormat(undefined, timeParts);
  }
  var timer = null;
  var asking = false;
  // (stopped when this page is put back in place after a save — hoodAdmin)
  var live = hoodAdmin.signal();
  live.addEventListener("abort", function () {
    clearTimeout(timer);
  });

  function stamp() {
    updated.textContent = template.replace("{time}", timeFormat.format(new Date()));
  }
  function show(stats) {
    card.querySelectorAll("[data-stat]").forEach(function (el) {
      var n = stats[el.getAttribute("data-stat")];
      if (typeof n === "number") el.textContent = String(n);
    });
    // (the counts' zone — another admin's change, a daylight-saving one:
    // the title as the numbers — round B1)
    var title = card.querySelector("h2");
    var template = card.getAttribute("data-title");
    if (template && typeof stats.zone === "string") title.textContent = template.replace("{zone}", "\u2068" + stats.zone + "\u2069");
    stamp();
  }
  function ask() {
    if (asking) return Promise.resolve();
    asking = true;
    // (given up after the page's limit — Limits.admin_stats_wait_ms: a
    // stalled connection never answered, and it was asking for good, every
    // tick and Refresh doing nothing — round 37; as the uploads' limit)
    var stop = new AbortController();
    var giveUp = setTimeout(function () {
      stop.abort();
    }, Number(card.getAttribute("data-wait-ms")) || every / 4);
    // (the limit covers the body's read too — its head can come and the
    // rest never; aborting rejects the read: MDN AbortSignal — round 38)
    return fetch("/admin/stats", { credentials: "same-origin", headers: { accept: "application/json" }, signal: stop.signal })
      .then(function (r) {
        // (signed out of the panel meanwhile: sent elsewhere — nothing shown)
        return r.ok && !r.redirected ? r.json() : null;
      })
      .finally(function () {
        clearTimeout(giveUp);
      })
      .then(function (stats) {
        if (stats) show(stats);
      })
      .catch(function () {})
      .then(function () {
        asking = false;
      });
  }
  function schedule() {
    clearTimeout(timer);
    if (document.hidden || live.aborted) return;
    // (give or take the page's share — Limits.admin_stats_spread: round 38)
    timer = setTimeout(function () {
      ask().then(schedule);
    }, every * (1 - spread + Math.random() * 2 * spread));
  }
  hoodAdmin.listen(document, "visibilitychange", function () {
    if (document.hidden) {
      clearTimeout(timer);
      timer = null;
    } else {
      ask().then(schedule);
    }
  });
  refreshBtn.hidden = false;
  hoodAdmin.listen(refreshBtn, "click", function () {
    ask().then(schedule);
  });
  // (the page's own numbers are as of its load)
  stamp();
  schedule();
});

// "Roughly how a shared link looks" follows the name and the line as they're
// typed, before saving (Ghost: "as you enter your metadata… a preview") —
// spaces as the server keeps them (Hoodride.Brand: trimmed, runs as one); a
// blank line, the app's own (as a save keeps it)
hoodAdmin.part(function () {
  "use strict";
  var title = document.getElementById("share-title");
  var line = document.getElementById("share-line");
  if (!title || !line) return;
  // (the server's spaces exactly — Elixir squeezes \s with the u flag,
  // then trims: Unicode's White_Space, so U+0085 is one and U+FEFF isn't;
  // and PCRE's \s takes U+180E too, so it's squeezed to a space and then
  // trimmed — JS's own \s and trim() differ on all three: rounds 37, 38)
  var SPACE = "[\t\n\v\f\r \u0085\u00a0\u1680\u180e\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]";
  var EDGES = new RegExp("^" + SPACE + "+|" + SPACE + "+$", "g");
  var RUNS = new RegExp(SPACE + "+", "g");
  function tidy(v) {
    return v.replace(EDGES, "").replace(RUNS, " ");
  }
  function follow(sel, show) {
    var input = document.querySelector(sel);
    if (input)
      hoodAdmin.listen(input, "input", function () {
        show(tidy(input.value));
      });
  }
  // (a blank name is refused, the saved one kept: shown so — round 39)
  follow('form[action="/admin/look/name"] input[name="name"]', function (v) {
    (title.querySelector("bdi") || title).textContent = v || title.getAttribute("data-saved");
  });
  follow('form[action="/admin/look/preview-line"] input[name="line"]', function (v) {
    line.textContent = v || line.getAttribute("data-default");
  });
  // (the boxes as they are, not only as typed: a browser puts unsaved
  // typing back — after back/forward, or a reload — with no input event:
  // round 37)
  function sync() {
    ["name", "line"].forEach(function (n) {
      var input = document.querySelector('form[action="/admin/look/' + (n === "name" ? "name" : "preview-line") + '"] input[name="' + n + '"]');
      if (input) input.dispatchEvent(new Event("input"));
    });
  }
  sync();
  hoodAdmin.listen(window, "pageshow", sync);
});

// People's search as the admin types (owner, 2026-12-19 — the usual
// search-as-you-type: asked once they pause, Limits.admin_search_wait_ms;
// the newest typing always wins: an earlier search on its way is stopped,
// its answer never shown). Only what's under the box is put in place — the
// box itself never replaced (round B1: Korean's syllables, Japanese and
// Chinese, Android's keyboard composing every word — a box swapped under an
// input method lost or doubled what was typed; iPhone's keyboard kept up).
// Asked on every change, a word still being composed too (Android composes
// each English word until a space — never waiting for one). A save on its
// way: the search after it. Signed out, or the page in another language
// meanwhile: the browser goes there itself. Search and Enter as before (no
// script, or no swap: the browser's own). Clearing it: everyone again.
(function () {
  "use strict";
  // (across the part's restarts — a save landing restarts it: the search
  // on its way is still the one to stop, or to show)
  var asking = null;
  // (round B3) a word still being composed — across the part's restarts too:
  // a save landing mid-syllable restarted it, the wait forgotten, half a
  // syllable asked for
  var composingWords = false;
  // (round B4) Latin letters composed on a Chinese, Japanese or Korean
  // page: asked after a longer pause — across restarts too (round B5)
  var slowLatin = false;
  // (round B2) for the saves' tap guard: a press begun while a search is
  // on its way is the old list's — and a save starting stops the search
  hoodAdmin.searching = function () {
    return !!asking;
  };
  hoodAdmin.stopSearch = function () {
    if (asking) asking.abort();
    asking = null;
  };
  hoodAdmin.part(function () {
    var form = document.querySelector("form.admin-search");
    if (!form || !hoodAdmin.inPlace) return;
    var input = form.querySelector('input[name="q"]');
    var card = form.parentNode;
    if (!input || !card) return;
    var root = document.documentElement;
    var wait = Number(form.getAttribute("data-wait-ms")) || 300;
    var timer = null;
    // (what the page shows: the address's — the box may hold newer typing)
    var shows = function () {
      return (new URL(location.href).searchParams.get("q") || "").trim();
    };
    // (round B2) a word an input method is composing in Korean, Japanese
    // or Chinese: asked once it's put in (compositionend) — half a syllable
    // ("한ㄱ", "たなk") finds no one, the list blinking; Latin letters
    // composed (Android's keyboard, every word): asked as they come
    // (round B3: Zhuyin — Bopomofo — and full-width letters too; and on a
    // Chinese, Japanese or Korean page every composition — pinyin and romaji
    // compose LATIN letters before converting: Vue's default, hold while
    // composing)
    var holdFor = /[\u1100-\u11ff\u3040-\u30ff\u3100-\u312f\u3130-\u318f\u31a0-\u31bf\u3400-\u9fff\uac00-\ud7af\uf900-\ufaff\uff21-\uff5a\uff66-\uff9f]/;
    var cjkPage = /^(zh|ja|ko)\b/i.test(root.lang || "");
    var later = function () {
      clearTimeout(timer);
      if (composingWords) return;
      timer = setTimeout(run, slowLatin ? wait * 3 : wait);
    };
    // the card's other parts from the answer — its own form left where it
    // is, never replaced
    var put = function (doc, url) {
      // (a save's page landed meanwhile: this card is gone — the restarted
      // part searches again if the box still differs: round B2)
      if (!form.isConnected) return true;
      var got = doc.querySelector("form.admin-search");
      if (!got || doc.documentElement.lang !== root.lang) return false;
      // (morphed, idiomorph — the rows that stay are the same elements: a
      // fold the admin opened stays open, what they typed in it stays —
      // the server knows neither: owner, 2026-12-19, round B2. The box
      // itself: never set while it's focused)
      var keepOwn = function (el) {
        var tag = el.tagName;
        if (tag === "TEXTAREA") return el.value !== el.defaultValue;
        if (tag === "INPUT" && !/^(hidden|file|submit|button)$/.test(el.type))
          return el.type === "checkbox" || el.type === "radio" ? el.checked !== el.defaultChecked : el.value !== el.defaultValue;
        return false;
      };
      if (typeof Idiomorph !== "undefined")
        // (its CHILDREN — an element given whole is morphed in as one new
        // child: a card inside the card, the form moved and, without
        // Element.moveBefore (Safari), blurred: round B3; Turbo 8's
        // morphChildren does the same)
        Idiomorph.morph(card, got.parentNode.childNodes, {
          morphStyle: "innerHTML",
          ignoreActiveValue: true,
          callbacks: {
            beforeNodeMorphed: function (old) {
              return !(old.nodeType === 1 && (old === form || keepOwn(old)));
            },
            beforeAttributeUpdated: function (name, el, how) {
              return !(name === "open" && el.tagName === "DETAILS" && how === "remove");
            }
          }
        });
      else {
        var kids = [].slice.call(got.parentNode.childNodes);
        [].slice.call(card.childNodes).forEach(function (n) {
          if (n !== form) n.remove();
        });
        var at = kids.indexOf(got);
        kids.forEach(function (n, k) {
          if (n === got) return;
          var copy = document.importNode(n, true);
          if (k < at) card.insertBefore(copy, form);
          else card.appendChild(copy);
        });
      }
      var u = new URL(url);
      hoodAdmin.once.forEach(function (k) {
        u.searchParams.delete(k);
      });
      history.replaceState(history.state, "", u.href);
      root.setAttribute("data-swaps", String((Number(root.getAttribute("data-swaps")) || 0) + 1));
      // (the rows under a pointer changed: a tap now is the old list's —
      // never another person's Stop or Lift ban: round B2, as a save's)
      if (hoodAdmin.landed) hoodAdmin.landed();
      hoodAdmin.start();
      return true;
    };
    var run = function () {
      clearTimeout(timer);
      timer = null;
      if (!input.isConnected) return;
      var q = input.value.trim();
      // (back to what's shown: a search still on its way stopped — its
      // list never drawn under these words: round B2)
      if (q === shows()) return hoodAdmin.stopSearch();
      // (a save on its way: its page lands first — then this, typed since)
      if (root.classList.contains("admin-sending")) return later();
      if (asking) asking.abort();
      var stop = new AbortController();
      asking = stop;
      if (hoodAdmin.stopMore) hoodAdmin.stopMore();
      var u = new URL(form.getAttribute("action"), location.href);
      if (q) u.searchParams.set("q", q);
      // (a filter shown — People's Approved, Turned down: kept as you type)
      var view = form.querySelector('input[name="view"]');
      if (view && view.value) u.searchParams.set("view", view.value);
      var tooLong = setTimeout(function () {
        stop.abort();
      }, 30000);
      fetch(u.href, { credentials: "same-origin", headers: { accept: "text/html" }, signal: stop.signal })
        .then(function (r) {
          if (r.redirected && new URL(r.url).pathname !== location.pathname) {
            location.assign(r.url);
            throw new Error("left");
          }
          // (signed out: the browser goes to the page itself — AdminAuth)
          if (r.status === 401) {
            location.assign(u.href);
            throw new Error("left");
          }
          // (busy, or too many at once — 503, 429: the page and the typing
          // kept; the next change asks again: round B2)
          if (!r.ok) {
            if (asking === stop) asking = null;
            return;
          }
          return r.text().then(function (html) {
            if (asking !== stop) return;
            asking = null;
            if (!put(new DOMParser().parseFromString(html, "text/html"), r.url)) location.assign(r.url);
          });
        })
        .catch(function () {
          if (asking === stop) asking = null;
        })
        .then(function () {
          clearTimeout(tooLong);
        });
    };
    // (round B4: a composition the browser never ended — old Safari, a
    // focus moved mid-word: an input not composing, or leaving the box,
    // ends it here too — Vue's vModel; MDN InputEvent.isComposing)
    hoodAdmin.listen(input, "input", function (e) {
      if (e && e.isComposing === false) {
        composingWords = false;
        slowLatin = false;
      }
      later();
    });
    hoodAdmin.listen(input, "blur", function () {
      composingWords = false;
      slowLatin = false;
    });
    hoodAdmin.listen(input, "compositionupdate", function (e) {
      var cjkText = holdFor.test(e.data || "");
      composingWords = cjkText;
      slowLatin = cjkPage && !cjkText;
      if (composingWords) clearTimeout(timer);
    });
    hoodAdmin.listen(input, "compositionend", function () {
      composingWords = false;
      slowLatin = false;
      later();
    });
    hoodAdmin.listen(form, "submit", function () {
      clearTimeout(timer);
      timer = null;
      if (asking) asking.abort();
      asking = null;
    });
    hoodAdmin.signal().addEventListener("abort", function () {
      clearTimeout(timer);
    });
    // (typed while the last search was on its way: this one now)
    if (input.value.trim() !== shows()) later();
  });
})();

// The People and Reports lists a batch at a time (owner, 2026-12-19 —
// NN/g's load-more for lookup lists). The standard pattern (htmx's infinite
// scroll, Turbo's lazy frames): "Show more" is the next batch's address and
// is replaced by the batch's own; one declared policy for requests that
// overlap (htmx's hx-sync): one batch at a time ("drop" a second), a save or
// a Refresh wins over a batch on its way ("replace": stopped — its rows
// never shown and taken away), and one look after anything ends (htmx's
// afterRequest): a batch, a save that worked or failed, the link coming
// into reach — `check()` loads the next when the link is within reach,
// nothing is on its way and no save is. A failed batch waits for the link to
// come into reach again, a tap, or a save ending (never a loop against a
// server that's down). A batch's rows: one already here never twice; a
// greyed row of a person back on the list gives way to their live row;
// dates in the admin's own; the address says how many show (`shown`, a
// page after a place keeps `after` — a reload or Back draws the same:
// Google's infinite-scroll guidance). Its answer having left the panel
// (signed out): followed; in another language: this page again, in it;
// without the list: failed. A save or a Refresh draws the page again with
// as many as were showing (the swap, below)
hoodAdmin.part(function () {
  "use strict";
  var list = document.querySelector("ul[data-paged]");
  if (!list) return;
  var signal = hoodAdmin.signal();
  var root = document.documentElement;
  var lang = root.lang || "en";
  var inFlight = null;
  var near = false;
  var failed = false;
  var link = function () {
    return document.querySelector("p.admin-more a[data-more]");
  };
  var saving = function () {
    return root.classList.contains("admin-sending");
  };
  var key = function (li) {
    var seen = [];
    [].forEach.call(li.querySelectorAll('input[type="hidden"]'), function (i) {
      if (/^(user_id|id|identity)$/.test(i.name)) seen.push(i.name + "=" + i.value);
    });
    return seen
      .sort()
      .filter(function (v, i, a) {
        return a.indexOf(v) === i;
      })
      .join("&");
  };
  var check = function () {
    var a = link();
    // (a search on its way: this list is about to go — round B2)
    var searching = hoodAdmin.searching && hoodAdmin.searching();
    if (a && near && !failed && !inFlight && !saving() && !searching) load(a);
  };
  var add = function (doc, a) {
    var got = doc.querySelector("ul[data-paged]");
    if (!got) throw new Error("no list");
    var live = {};
    var greyed = {};
    [].forEach.call(list.children, function (li) {
      if (li.classList.contains("admin-row-done")) greyed[li.getAttribute("data-row")] = li;
      else live[key(li)] = true;
    });
    [].slice.call(got.children).forEach(function (li) {
      var k = key(li);
      if (k && live[k]) return;
      if (k && greyed[k]) greyed[k].remove();
      var row = document.importNode(li, true);
      if (typeof Intl !== "undefined" && typeof Intl.DateTimeFormat === "function")
        [].forEach.call(row.querySelectorAll("time[datetime]"), function (when) {
          var d = new Date(when.getAttribute("datetime"));
          if (!isNaN(d.getTime())) when.textContent = hoodAdminDay(lang, d, when.hasAttribute("data-clock"));
        });
      list.appendChild(row);
      if (k) live[k] = true;
    });
    var here = a.closest("p.admin-more");
    var next = doc.querySelector("p.admin-more");
    if (next) here.replaceWith(document.importNode(next, true));
    else here.remove();
    var u = new URL(location.href);
    u.searchParams.set("shown", String(list.querySelectorAll(":scope > li:not(.admin-row-done)").length));
    history.replaceState(history.state, "", u.href);
  };
  var load = function (a) {
    var stop = typeof AbortController === "function" ? new AbortController() : null;
    var mine = { stop: stop };
    inFlight = mine;
    failed = false;
    a.setAttribute("aria-busy", "true");
    var limit = setTimeout(function () {
      if (stop) stop.abort();
    }, 30000);
    // (x-hood-batch: nothing left after the place answers an empty list —
    // the page itself goes back to the list's start)
    var options = { credentials: "same-origin", headers: { accept: "text/html", "x-hood-batch": "1" } };
    if (stop) options.signal = stop.signal;
    fetch(a.href, options)
      .then(function (r) {
        if (r.redirected) {
          location.assign(r.url);
          throw new Error("left");
        }
        // (signed out: the page itself asked for again — AdminAuth)
        if (r.status === 401) {
          location.reload();
          throw new Error("left");
        }
        if (!r.ok) throw new Error("not ok");
        return r.text();
      })
      .then(function (html) {
        if (inFlight !== mine || !list.isConnected || !a.isConnected) return;
        var doc = new DOMParser().parseFromString(html, "text/html");
        if (doc.documentElement.lang && doc.documentElement.lang !== root.lang) {
          location.assign(location.href);
          throw new Error("left");
        }
        add(doc, a);
      })
      .catch(function () {
        // (stopped for a save: not a failure — looked at again once it ends)
        if (inFlight === mine && !(stop && stop.signal.aborted && mine.forSave)) failed = true;
      })
      .then(function () {
        clearTimeout(limit);
        if (a.isConnected) a.removeAttribute("aria-busy");
        if (inFlight === mine) inFlight = null;
        // (the link — new or the same — watched again: its observer's first
        // word says where it is, and looks — the one way a batch leads on)
        watch();
      });
  };
  // a save or a Refresh wins: the batch on its way stopped
  hoodAdmin.stopMore = function () {
    if (!inFlight) return;
    inFlight.forSave = true;
    if (inFlight.stop) inFlight.stop.abort();
  };
  var seen = null;
  var watch = function () {
    if (seen) seen.disconnect();
    var a = link();
    if (!a || typeof IntersectionObserver !== "function") return;
    seen = new IntersectionObserver(
      function (entries) {
        entries.forEach(function (en) {
          if (en.isIntersecting && !near) failed = false;
          near = en.isIntersecting;
        });
        check();
      },
      { rootMargin: "0px 0px 600px 0px" }
    );
    seen.observe(a);
  };
  // a save or a Refresh ended (its page put in place restarts this part;
  // one that failed redraws nothing): look again
  if (typeof MutationObserver === "function") {
    var ended = new MutationObserver(function () {
      if (!saving()) {
        failed = false;
        check();
      }
    });
    ended.observe(root, { attributes: true, attributeFilter: ["class"] });
    signal.addEventListener("abort", function () {
      ended.disconnect();
    });
  }
  signal.addEventListener("abort", function () {
    if (seen) seen.disconnect();
    if (inFlight && inFlight.stop) inFlight.stop.abort();
  });
  // a tap: now (a save on its way: its page comes back with the list);
  // Ctrl/Cmd/Shift or another button: the link's own way (a new tab)
  hoodAdmin.listen(document, "click", function (e) {
    var a = e.target && e.target.closest ? e.target.closest("a[data-more]") : null;
    if (!a || e.button !== 0 || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    if (!inFlight && !saving()) load(a);
  });
  watch();
});

// A person's row's forms, as the server drew them, after a reload or a Back
// (round 21): a browser puts unsaved form state back then by the control's
// PLACE on the page (Chromium's FormController, Firefox's state keys) —
// never by whom the form is about: a list changed meanwhile put a tick, an
// untick or a half-typed ban reason on another person's form. Only for
// those navigations; a page from the back/forward cache comes back as it
// was left (persisted: nothing done). Undone at `pageshow` — Chromium puts
// its state back only after DOMContentLoaded (a task it posts then; round
// 23: done as the script ran, Chromium's state landed after it) — and only
// on the page's own first fields the admin hasn't touched since (round 22:
// at `pageshow`, after every picture, it wiped what the admin did meanwhile;
// a save in place's new fields, its carried typing, never touched). Hidden
// fields never written (round 22: Firefox remembers a hidden field once a
// script writes it — one person's id put back into another's row); a field
// only written when it differs
(function () {
  var nav = window.performance && performance.getEntriesByType ? performance.getEntriesByType("navigation")[0] : null;
  if (!nav || (nav.type !== "reload" && nav.type !== "back_forward")) return;
  var first = [];
  document.querySelectorAll("ul.admin-people form").forEach(function (f) {
    [].forEach.call(f.elements, function (el) {
      if (el.type === "checkbox" || el.type === "radio" || el.tagName === "TEXTAREA" || el.type === "text") first.push(el);
    });
  });
  var touched = new Set();
  var mark = function (e) {
    touched.add(e.target);
  };
  document.addEventListener("input", mark, true);
  document.addEventListener("change", mark, true);
  window.addEventListener(
    "pageshow",
    function (e) {
      document.removeEventListener("input", mark, true);
      document.removeEventListener("change", mark, true);
      if (e.persisted) return;
      first.forEach(function (el) {
        if (touched.has(el) || !el.isConnected) return;
        if (el.type === "checkbox" || el.type === "radio") {
          if (el.checked !== el.defaultChecked) el.checked = el.defaultChecked;
        } else if (el.value !== el.defaultValue) el.value = el.defaultValue;
      });
    },
    { once: true }
  );
})();

// A save in place (owner, 2026-12-15: every Save reloaded the page and
// jumped to its top). The standard: progressive enhancement — the form as
// it is, sent from the page (Turbo Drive, Remix); the server's answer as
// before (Post/Redirect/Get — MDN, Remix: Back never sends it again), its
// page put in place of this one — the admin's scroll untouched (the page
// never leaves, nothing moves it), the
// address the page's own with its one-time words gone ("done=banned": said
// once, never again on a reload). What came of it in its corner — "Saved."
// fading (4–10 s: Material; Limits.admin_toast_ms); what didn't happen
// staying in the page too (errors aren't toast-only: Polaris, Elastic).
// Morphed (idiomorph, as Turbo 8 — owner, 2026-12-19): the page's elements
// updated in place, what the admin has open or typed kept. Another page
// (signed out, sent elsewhere), or a browser without it: the browser's own,
// as before. One send at a time throughout (web.dev: a form off while it
// submits — the standard against a double submit: round 53); ready again
// when the send didn't leave the page — back from the back/forward cache
// (pageshow persisted), or the trip stopped (navigateerror, MDN).
(function () {
  "use strict";
  var once = hoodAdmin.once;
  // (addEventListener's "signal" — the parts' restart needs it: MDN's
  // feature check, an options object that says when it's read)
  var signals = false;
  try {
    window.addEventListener(
      "hoodprobe",
      null,
      Object.defineProperty({}, "signal", {
        get: function () {
          signals = true;
          return undefined;
        }
      })
    );
  } catch (_) {}
  var can =
    signals &&
    typeof fetch === "function" &&
    typeof DOMParser === "function" &&
    typeof AbortController === "function" &&
    typeof URL === "function" &&
    !!(window.history && history.replaceState);
  var sending = null;
  var caret = null;
  var landedAt = -1e9;
  // (round B6) when each confirm fold was last opened or shut by a click
  var foldToggledAt = typeof WeakMap === "function" ? new WeakMap() : { get: function () {}, set: function () {} };
  var pressedAt = -1e9;
  // (the press began while a save was on its way — round 7)
  var pressedSending = false;
  var shelf = null;
  var fade = null;

  function menu() {
    return document.querySelector("nav.admin-nav[data-save-ms]");
  }
  function said(name) {
    var n = menu();
    return (n && n.getAttribute(name)) || "";
  }
  // one at a time, in its corner (admin.css): "Saved." fades; an error a
  // while longer, the page keeping it; a tap puts it away
  function toast(text, error) {
    if (!text) return;
    if (!shelf || !shelf.isConnected) {
      shelf = document.createElement("div");
      shelf.className = "admin-toasts";
      document.body.appendChild(shelf);
    }
    clearTimeout(fade);
    shelf.textContent = "";
    var card = document.createElement("p");
    card.className = error ? "admin-toast admin-toast-error" : "admin-toast";
    card.setAttribute("role", error ? "alert" : "status");
    card.textContent = text;
    card.addEventListener("click", function () {
      card.remove();
    });
    shelf.appendChild(card);
    // (on a phone, just above the menu's bar as it is — its labels may wrap
    // in two lines: review round 1; on a computer the CSS's corner)
    var bar = menu();
    var box = bar && bar.getBoundingClientRect();
    var gap = box && box.top > window.innerHeight / 2 ? window.innerHeight - box.top + 12 : 0;
    shelf.style.setProperty("--admin-toast-bottom", gap > 0 && gap < window.innerHeight / 2 ? gap + "px" : "");
    var field = document.activeElement;
    var typing = !!field && (field.tagName === "TEXTAREA" || (field.tagName === "INPUT" && !/^(button|submit|reset|checkbox|radio|file|color|hidden)$/.test(field.type)));
    shelf.classList.toggle("admin-toasts-top", typing);
    var ms = Number(said("data-toast-ms")) || 5000;
    fade = setTimeout(function () {
      card.remove();
    }, error ? 2 * ms : ms);
  }
  function clean(href) {
    var u = new URL(href, location.href);
    once.forEach(function (k) {
      u.searchParams.delete(k);
    });
    return u;
  }
  // what came of the last action, in its corner: "Saved." moved there, an
  // error said there and kept in the page (nothing: the last one put away —
  // never "Saved." standing for a save that said nothing: review round 1)
  function announce(saving) {
    var main = document.querySelector("main.admin-menu");
    var bad = main && main.querySelector("[data-result]");
    var ok = main && main.querySelector(".admin-ok");
    if (bad) {
      toast(bad.textContent, true);
    } else if (ok) {
      toast(ok.textContent, false);
      ok.remove();
    } else if (saving && shelf) {
      clearTimeout(fade);
      shelf.textContent = "";
    }
  }
  // what the admin has under their hands elsewhere on the page — a reason
  // half typed, a Ban opened, the field they're in — carried into the page
  // put in place (Turbo's permanent elements; review round 3: a slow save
  // wiped it). A form is known by where it goes and what it's about (its
  // hidden fields); the form that was sent: the server's page shows it
  // (who or what it's about — identity(), below — never the stale-page
  // guards beside them: `ride`, `upto`, `dismiss_upto`, `ban_at`, `undo`, `at`, `seen` change while the page is
  // open, and a Ban reason half typed went when the person's ride began:
  // round 7. AdminInplaceTest keeps every hidden field one or the other)
  function formKey(f) {
    return identity(f);
  }
  // a field's saved value as the page came (its default), and whether the
  // admin changed it since
  function saved(el) {
    if (el.tagName === "SELECT") {
      if (el.hasAttribute("data-saved")) return el.getAttribute("data-saved");
      var d = [].filter.call(el.options, function (o) {
        return o.defaultSelected;
      })[0];
      return d ? d.value : el.options.length ? el.options[0].value : "";
    }
    // (a radio: its group's saved choice — another admin's change moves
    // the group, not this one button)
    if (el.type === "radio") {
      var on = [].filter.call(el.form.elements, function (x) {
        return x.name === el.name && x.type === "radio" && x.defaultChecked;
      })[0];
      return on ? on.value : "";
    }
    if (el.type === "checkbox") return el.defaultChecked;
    return el.defaultValue;
  }
  function changed(el) {
    if (el.tagName === "SELECT") return el.value !== (el.getAttribute("data-suggested") || saved(el));
    if (el.type === "radio" || el.type === "checkbox") return el.checked !== el.defaultChecked;
    return el.value !== el.defaultValue;
  }
  function identity(f) {
    var about = [].map.call(f.querySelectorAll('input[type="hidden"]'), function (i) {
      // (an appeal's Lift and Keep: one appeal, two forms — told apart by
      // their decision, never one's open fold carried to the other: round B3)
      return /^(user_id|what|identity|id|from|q|decision)$/.test(i.name) ? i.name + "=" + i.value : "";
    });
    return f.getAttribute("action") + "?" + about.join("&");
  }
  function keepWork(from, to, sent, refused) {
    var focus = document.activeElement;
    var refocus = null;
    caret = null;
    var mates = {};
    to.querySelectorAll("form").forEach(function (g) {
      mates[formKey(g)] = g;
    });
    // ("Back to the default" for a field: that field's typing goes too —
    // the reset is what was asked)
    var reset = null;
    if (sent && /\/reset$/.test(sent.getAttribute("action") || "")) {
      var what = sent.querySelector('input[name="what"]');
      if (what) reset = sent.getAttribute("action").replace(/reset$/, what.value);
    }
    // (a refused send's own form: found by what it's about)
    var sentMate = null;
    if (sent && refused) {
      var id = identity(sent);
      to.querySelectorAll("form").forEach(function (g) {
        if (!sentMate && identity(g) === id) sentMate = g;
      });
    }
    from.querySelectorAll("form").forEach(function (f) {
      var g = f === sent ? sentMate : f.getAttribute("action") === reset ? null : mates[formKey(f)];
      if (!g) return;
      var d = f.closest("details");
      var dg = g.closest("details");
      if (d && dg && d.open) dg.open = true;
      [].forEach.call(f.elements, function (el) {
        if (!el.name || el.tagName === "BUTTON" || /^(hidden|file|submit|button)$/.test(el.type)) return;
        var check = el.type === "radio" || el.type === "checkbox";
        var same = [].filter.call(g.elements, function (x) {
          return x.name === el.name && (!check || x.value === el.value);
        })[0];
        if (!same) return;
        if (el === focus) {
          refocus = same;
          try {
            caret = [el.selectionStart, el.selectionEnd, el.selectionDirection];
          } catch (_) {}
        }
        // (the field as the server has it now: never under the admin's
        // unsaved change if what it stood on moved — but a field marked
        // data-keep, People's search: always the admin's, what they typed
        // while its list was on its way: owner, 2026-12-19)
        if (!el.hasAttribute("data-keep") && (!changed(el) || saved(el) !== saved(same))) return;
        if (check) same.checked = el.checked;
        else same.value = el.value;
        // (the admin's own choice: the page's suggestion never over it)
        if (el.hasAttribute("data-suggested")) same.setAttribute("data-chosen", "");
      });
    });
    return refocus;
  }
  // The row acted on stays where it was, greyed, saying what came of it
  // (owner, 2026-12-16 — as the app's Requests list: "the rows below never
  // slide up under a thumb"; Reddit's mod queue: a handled item keeps its
  // place, its status shown): a save that took a row off its list puts it
  // back at its place, its buttons gone, the server's own words in it; rows
  // done before stay too, so nothing moves while the admin works down the
  // list. A Refresh, or the page again, shows the list as it is. A row the
  // new page still has (a ban on People: its Lift row) is the server's.
  // (each name and value once: a row's forms change with its state — Ban
  // and Stop their reports, then Lift ban alone — and the person is the
  // same: round 6, a banned person shown twice)
  function rowKey(li) {
    var seen = {};
    [].forEach.call(li.querySelectorAll('input[type="hidden"]'), function (i) {
      if (/^(user_id|id|identity)$/.test(i.name)) seen[i.name + "=" + i.value] = true;
    });
    return Object.keys(seen).sort().join("&");
  }
  // (its height as it was: the note taller or shorter than the buttons it
  // replaces moved every row below — journey adminapprove, two in a row.
  // Set through the CSSOM, never a style attribute: the CSP)
  function stillRow(li, words, sent, to) {
    var row = li.cloneNode(true);
    row.style.boxSizing = "border-box";
    row.style.height = li.getBoundingClientRect().height + "px";
    row.classList.add("admin-row-done");
    // (whom it's about, kept: its forms — their hidden fields — go below)
    row.setAttribute("data-row", rowKey(li));
    row.querySelectorAll("form, details, button").forEach(function (x) {
      x.remove();
    });
    var note = document.createElement("p");
    note.className = "admin-done";
    note.textContent = words;
    row.appendChild(note);
    // (Approve's undo — owner, 2026-12-19, NN/g/Gmail: one tap, so the row
    // it greyed says "Approved." with Undo. Round B6: the server's answer
    // brings the Undo for that very approval — its stamp, Fowler's lock —
    // and it stays until the next save or leaving the page: no clock
    // (Flutter/Material 3: a message with an action stays until acted on).
    // People's "Take back approval" for a change of mind later)
    var who = sent && sent.querySelector('input[name="user_id"]');
    var undo = to && who && to.querySelector('template.admin-undo[data-user="' + who.value + '"]');
    if (undo && /\/admin\/approvals\/approve$/.test(sent.getAttribute("action") || "")) {
      row.appendChild(document.importNode(undo.content, true));
    }
    return row;
  }
  // the folds opened that hold no form — a report's chat — still open (a
  // form's own fold goes with its form, keepWork): known by their row and
  // their kind. Shut, all below them moved up under the admin's thumb
  // (round 8)
  function keepOpen(from, to) {
    // (and which of its kind in the row: one person's reports each have
    // their own chat — one opened opened them all: round 9)
    // (a report's chat: known by ITS report — by its place, a newer report
    // first in the row after a Dismiss opened as if the admin had: round 10)
    var key = function (d, root) {
      if (d.hasAttribute("data-report")) return "report|" + d.getAttribute("data-report");
      var li = d.closest("ul.admin-people > li");
      var same = [].filter.call((li || root).querySelectorAll("details"), function (x) {
        return x.className === d.className;
      });
      return (li ? rowKey(li) : "") + "|" + d.className + "|" + same.indexOf(d);
    };
    var open = {};
    from.querySelectorAll("details[open]").forEach(function (d) {
      if (!d.querySelector("form")) open[key(d, from)] = true;
    });
    to.querySelectorAll("details").forEach(function (d) {
      if (!d.querySelector("form") && open[key(d, to)]) d.open = true;
    });
  }
  function keepRows(from, to, sent, words) {
    var old = from.querySelector("ul.admin-people");
    var list = to.querySelector("ul.admin-people");
    if (!old) return;
    // (the last row gone: the new page says the list is empty — its rows
    // kept all the same, the list put back above that note; round 6: every
    // greyed row vanished with the last one)
    var empty = !list && to.querySelector("[data-empty]");
    if (empty) list = old.cloneNode(false);
    if (!list) return;
    var present = {};
    [].forEach.call(list.children, function (li) {
      present[rowKey(li)] = true;
    });
    var kept = [];
    [].forEach.call(old.children, function (li, i) {
      if (li.classList.contains("admin-row-done")) {
        // (the person on the list again — reported, applied again: their
        // live row is the server's, never the greyed one beside it: round 8)
        if (present[li.getAttribute("data-row")]) return;
        var again = li.cloneNode(true);
        // (round B4: an Undo lasts until the next save — never pressed later
        // on a page drawn again)
        again.querySelectorAll(".admin-undo-form").forEach(function (f) {
          f.remove();
        });
        again.style.boxSizing = "border-box";
        again.style.height = li.style.height;
        kept.push([i, again]);
        return;
      }
      var k = rowKey(li);
      if (words && sent && li.contains(sent) && k && !present[k]) kept.push([i, stillRow(li, words, sent, to)]);
    });
    kept.forEach(function (p) {
      list.insertBefore(p[1], list.children[p[0]] || null);
    });
    if (empty && list.children.length) empty.parentNode.insertBefore(list, empty);
  }
  // (round D1) when the admin last scrolled — a save landing mid-scroll
  // holds nothing still (put, below)
  var SCROLLING_MS = 150;
  var lastScrollAt = -1e9;
  window.addEventListener(
    "scroll",
    function () {
      lastScrollAt = performance.now();
    },
    { passive: true }
  );
  // the server's page put in place of this one — a panel page in the same
  // language only (else false: the browser goes there itself)
  function put(html, address, saving, sent) {
    var doc = new DOMParser().parseFromString(html, "text/html");
    var next = doc.querySelector("main.admin-menu");
    var now = document.querySelector("main.admin-menu");
    if (!next || !now || doc.documentElement.lang !== document.documentElement.lang) return false;
    document.title = doc.title;
    // (the app's color and icon, from a Look save: the head's own links)
    ["link[rel=icon]", 'link[rel=stylesheet][href^="/brand.css"]'].forEach(function (sel) {
      var a = document.head.querySelector(sel);
      var b = doc.head.querySelector(sel);
      if (a && b && a.getAttribute("href") !== b.getAttribute("href")) a.setAttribute("href", b.getAttribute("href"));
    });
    var fresh = document.importNode(next, true);
    // (cleanup batch — CSS Scroll Anchoring: what's in view kept still when
    // something above it changes; the browsers' own does nothing at the
    // page's very top) where the sent form's row sat on screen, before
    // (round D1: the pressed form's own place — in a tall row, an open
    // fold, its top can be off screen while the button is under the thumb;
    // held by its offset from its row's top)
    var anchorRow = saving && sent && sent.closest ? sent.closest("ul.admin-people > li") : null;
    var anchorKey = anchorRow ? rowKey(anchorRow) : "";
    var sentBox = anchorRow ? sent.getBoundingClientRect() : null;
    var anchorTop = sentBox ? sentBox.top : 0;
    var anchorOffset = anchorRow ? sentBox.top - anchorRow.getBoundingClientRect().top : 0;
    var anchorSeen = !!sentBox && sentBox.bottom > 0 && sentBox.top < window.innerHeight;
    var refused = !!fresh.querySelector("[data-result]");
    // (the app updated meanwhile — its page isn't this script's: the browser
    // loads it whole, as Turbo's data-turbo-track="reload". Not when that
    // would lose something: refused, its words still in the form, or typed in
    // another — put in place as ever, still this page's version, the bar up)
    var navNow = now.querySelector("nav[data-version]");
    var navNext = fresh.querySelector("nav[data-version]");
    var updated = navNow && navNext && navNow.getAttribute("data-version") !== navNext.getAttribute("data-version");
    if (updated) {
      if (!refused && !hoodAdmin.unsaved(saving ? sent : null)) return false;
      var running = navNext.getAttribute("data-version");
      navNext.setAttribute("data-version", navNow.getAttribute("data-version"));
    }
    var refocus = keepWork(now, fresh, sent, refused);
    keepOpen(now, fresh);
    // (the languages open just then: as they are, what's typed included — the
    // "open" mark taken off by the morph left the page behind it locked)
    var sheet = now.querySelector("dialog[open]");
    var freshSheet = sheet && sheet.id && fresh.querySelector("#" + sheet.id);
    if (freshSheet) {
      freshSheet.replaceWith(sheet.cloneNode(true));
      // (the morph goes by the mark-up: a box without `value` is emptied)
      fresh.querySelectorAll("#" + sheet.id + " input").forEach(function (box) {
        box.setAttribute("value", box.value);
      });
    }
    // (a save's own: what it said, its row kept in place — a Refresh, the
    // list as it is)
    var done = fresh.querySelector(".admin-ok");
    // (round C1 — web.dev: hold the space when a server's answer changes the
    // page) a refused save whose row left the list kept greyed too — only a
    // refusal saying what became of THAT row (data-row-said: Approve
    // refused, turned down meanwhile); any other ("Couldn't save right
    // now", a reason too long) is no fact about it: round C2
    var rowSaid = fresh.querySelector("[data-result][data-row-said]");
    // (round D4: never `said` — the helper of that name, hoisted over)
    var rowWords = refused ? (rowSaid ? rowSaid.textContent : "") : done ? done.textContent : "";
    if (saving) keepRows(now, fresh, sent, rowWords);
    // (in place — morphed, idiomorph: the page's elements updated, never
    // replaced: the box being typed in kept, an input method's composition
    // carried on — owner, 2026-12-19, round B2: a save landing mid-syllable
    // doubled it. What each field and fold should show: decided above, in
    // `fresh`. A browser without it: replaced, as before)
    if (typeof Idiomorph !== "undefined") Idiomorph.morph(now, fresh, { morphStyle: "outerHTML" });
    else now.replaceWith(fresh);
    if (address) history.replaceState(history.state, "", address.href);
    // (the whole page again, its menu too — a search only its list)
    hoodAdmin.pages = (hoodAdmin.pages || 0) + 1;
    hoodAdmin.start();
    if (updated) hoodAdmin.newer(running);
    // (switched back meanwhile: this page is the running one — no bar, nor
    // its room)
    else document.documentElement.classList.remove("admin-newer");
    // (a field the script rebuilt — the currency list: found again by its id)
    if (refocus && !refocus.isConnected && refocus.id) refocus = document.getElementById(refocus.id);
    // (the field still the one being typed in — morphed, never replaced: left
    // alone; a caret set by script mid-composition can force it to commit —
    // Mozilla 1895643: round B3)
    if (refocus && refocus.isConnected && refocus !== document.activeElement) {
      refocus.focus({ preventScroll: true });
      if (caret && caret[0] != null) {
        try {
          refocus.setSelectionRange(caret[0], caret[1], caret[2] || "none");
        } catch (_) {}
      }
    }
    // (the moment it landed: a second click of a double-click, the next row
    // now under the pointer, never acts — review round 5)
    landedAt = performance.now();
    announce(saving);
    // (that row — live, or kept greyed — back where it was on screen, if
    // it was in view: a note drawn above it moves nothing under the thumb.
    // Measured once announce() has taken a done note to its corner — round
    // D: measured before, a note about to go moved every row. Never when
    // the answer asks something of the admin — `data-asks`, "Continue with
    // Google": that must be seen, NN/g's errors easy to find)
    // (round D1) never while the admin is scrolling — a scroll in the last
    // moments: nothing sits still under the thumb then, and on an iPhone a
    // script's scroll during a flick was ignored, jittering (WebKit 187449,
    // fixed 2026-03; WebKit 310358 still open). The scroll position
    // read first: the browser's own pending adjustment made before
    // measuring (CSS Scroll Anchoring; Chromium applies it on that read)
    // (Firefox likewise. Safari, which anchors since 27: its timing on that
    // read unverified — round D10; a real iPhone check is the owner's)
    void window.scrollY;
    var scrolling = performance.now() - lastScrollAt < SCROLLING_MS;
    if (anchorKey && anchorSeen && !scrolling && !document.querySelector("main.admin-menu [data-asks]")) {
      var again = [].filter.call(document.querySelectorAll("ul.admin-people > li"), function (li) {
        return (li.getAttribute("data-row") || rowKey(li)) === anchorKey;
      })[0];
      var moved = again ? again.getBoundingClientRect().top + anchorOffset - anchorTop : 0;
      if (Math.abs(moved) >= 1) window.scrollBy(0, moved);
    }
    // (for the browser journeys: one more page put in place)
    var root = document.documentElement;
    root.setAttribute("data-swaps", String((Number(root.getAttribute("data-swaps")) || 0) + 1));
    return true;
  }
  // the browser's own way there (the page as the server has it now) —
  // without its #part: the same address with one is only a jump within the
  // page, never asked of the server (HTML "navigate": a fragment navigation),
  // and every Save stayed greyed (review, 2026-12-31)
  function leave(href) {
    native = true;
    location.assign(String(href).split("#")[0]);
    return "left";
  }
  // its answer read: in place, or the browser's own — "left" when it goes.
  // Not a panel page: a save refused for too many at once (429) or the
  // server busy (503) wasn't made — said so; anything else (signed out, its
  // session gone — a 403: review round 1), and every page asked again, the
  // browser goes there itself and shows what is
  function land(r, html, saving, url, sent) {
    var to = r.redirected ? new URL(r.url) : null;
    if (to && (to.origin !== location.origin || to.pathname !== location.pathname)) return leave(r.url);
    if (put(html, clean(to ? r.url : location.href), saving, sent)) return "done";
    if (saving && !to && (r.status === 429 || r.status === 503)) {
      toast(said("data-failed"), true);
      return "failed";
    }
    return leave(to ? r.url : saving ? clean(location.href).href : url);
  }
  // → "done" | "failed" | "left"; given up after the menu's limit (the body's
  // read too — MDN AbortSignal): the save may have been made all the same —
  // the page as the server has it now, never "Couldn't reach" for an answer
  // that was only slow (review round 1). No answer at all: "Couldn't reach".
  function ask(url, options, saving, sent) {
    var stop = new AbortController();
    var late = false;
    var limit = setTimeout(function () {
      late = true;
      stop.abort();
    }, Number(said("data-save-ms")) || 30000);
    options.signal = stop.signal;
    options.credentials = "same-origin";
    options.headers = { accept: "text/html" };
    var came = false;
    return fetch(url, options)
      .then(function (r) {
        came = true;
        return r.text().then(function (html) {
          return land(r, html, saving, url, sent);
        });
      })
      .finally(function () {
        clearTimeout(limit);
      })
      .catch(function (e) {
        if (late || came || !saving || !(e instanceof TypeError)) return leave(saving ? clean(location.href).href : url);
        toast(said("data-reach"), true);
        return "failed";
      });
  }
  // a paged list's rows showing (owner, 2026-12-19): the page drawn again
  // with as many — a save or a Refresh never back to the first batch
  function shown() {
    var list = document.querySelector("ul[data-paged]");
    // (the live rows only — round 29: the greyed ones counted, each Dismiss
    // drew more rows than were showing)
    return list ? String(list.querySelectorAll(":scope > li:not(.admin-row-done)").length) : null;
  }
  function send(f, submitter) {
    var body = new URLSearchParams(new FormData(f));
    if (submitter && submitter.name) body.append(submitter.name, submitter.value);
    // (round B7 — an undo puts things back as they were, in place: an Undo
    // brings its person back into the list, one row more than are live —
    // never drawn one short, the last row left greyed "Approved." for
    // someone waiting again)
    if (shown()) body.set("shown", String(Number(shown()) + (f.classList.contains("admin-undo-form") ? 1 : 0)));
    // (a page after a place keeps it — round 30)
    var after = new URL(location.href).searchParams.get("after");
    if (shown() && after) body.set("after", after);
    if (hoodAdmin.stopMore) hoodAdmin.stopMore();
    if (hoodAdmin.stopSearch) hoodAdmin.stopSearch();
    return ask(f.action, { method: "POST", body: body }, true, f);
  }
  var next = null;
  var native = false;
  // the page's saves and pickers off while one is on its way (CSS: the
  // buttons; the pickers disabled — a label opens no file box then)
  function busy(on) {
    document.documentElement.classList.toggle("admin-sending", on);
    document.querySelectorAll('main.admin-menu input[type="file"]').forEach(function (i) {
      i.disabled = on;
    });
  }
  function hold(what) {
    sending = what;
    busy(true);
  }
  function ready() {
    if (!sending) return;
    if (sending.removeAttribute) sending.removeAttribute("aria-busy");
    sending = null;
    native = false;
    busy(false);
    // (a picture saved, or the list's Refresh, while a save was on its way:
    // asked now — never dropped: review round 1)
    if (next) {
      var href = next;
      next = null;
      hoodAdmin.go(href);
    }
  }

  // (round B12) was the control pressed — or clicked — still a moment
  // before? (set below, once the page's controls are watched)
  var unsteady = function () {
    return false;
  };
  var CONTROLS = "button, summary, a[href], input[type=submit]";
  var pressedUnsteady = false;
  var clickedUnsteady = false;
  document.addEventListener(
    "pointerdown",
    function (e) {
      pressedAt = performance.now();
      pressedSending = !!sending || !!(hoodAdmin.searching && hoodAdmin.searching());
      pressedUnsteady = unsteady(e.target && e.target.closest ? e.target.closest(CONTROLS) : null);
    },
    true
  );
  // a pointer's click, on its way to the submit it makes (the same task):
  // the guard below is ITS — a key's Enter or Go, a script's submit, have
  // no press of their own, and an older press (one that became a scroll)
  // never stopped them (round 8). A key's click is detail 0 (UI Events)
  var clicked = false;
  // (round B8) when that click came — its press may have begun before
  var clickedAt = -1e9;
  document.addEventListener(
    "click",
    function (e) {
      if (!(e.detail > 0)) return;
      clicked = true;
      clickedAt = performance.now();
      clickedUnsteady = unsteady(e.target && e.target.closest ? e.target.closest(CONTROLS) : null);
      setTimeout(function () {
        clicked = false;
      }, 0);
    },
    true
  );
  document.addEventListener("submit", function (e) {
    var f = e.target;
    if (!(f instanceof HTMLFormElement) || f.method !== "post" || e.defaultPrevented) return;
    // (a press of the mouse or a finger landing within a double-click's
    // time of the page put in place — the row under it just changed: CLS's
    // harm, web.dev — taken as the old page's: nothing sent.
    // Limits.admin_settle_ms; a script's submit has no press)
    var settle = Number(said("data-settle-ms")) || 500;
    // (…or a press begun while a save was on its way, lifted once the page
    // had landed: a finger's click comes at its lift, on whatever is there
    // then — the same Save sent twice, a Lift ban where Ban was. Round 7)
    // (pressed during a save that then FAILED — nothing put in place, the
    // page as it was: the tap is the admin's, sent: round 9)
    // (round B8 — Chromium's InputEventActivationProtector judges the click
    // by when it COMPLETES: a press begun before the page moved, lifted
    // just after it — a second finger's — is the old layout's too)
    // (round B12, owner — Chromium's InputEventActivationProtector,
    // IntersectionObserver v2's click check: the control itself) the one
    // pressed, or the one the click landed on, moved on screen in the
    // settle time before — the old layout's tap
    var pressed =
      clicked &&
      ((pressedSending && landedAt > pressedAt) ||
        (pressedAt >= landedAt && pressedAt - landedAt < settle) ||
        (pressedAt < landedAt && clickedAt - landedAt < settle) ||
        pressedUnsteady ||
        clickedUnsteady);
    if (sending || pressed) {
      e.preventDefault();
      return;
    }
    hold(f);
    f.setAttribute("aria-busy", "true");
    var to = new URL(f.action, location.href);
    var here =
      can &&
      to.origin === location.origin &&
      to.pathname.indexOf("/admin/") === 0 &&
      to.pathname !== "/admin/sign-out" &&
      f.enctype !== "multipart/form-data" &&
      !!document.querySelector("main.admin-menu") &&
      // (a form whose buttons say what to do — Appeals' Lift / Keep — and a
      // browser that doesn't say which was tapped (Safari 15.0–15.3: MDN
      // SubmitEvent.submitter): sent the browser's own way, its value in it)
      !(!e.submitter && f.querySelector("button[name], input[type=submit][name]"));
    if (!here) {
      native = true;
      return;
    }
    e.preventDefault();
    send(f, e.submitter).then(function (how) {
      if (how !== "left") ready();
    });
  });
  window.addEventListener("pageshow", function (e) {
    if (e.persisted) ready();
  });
  // a greyed row's height is the one it had for the width it had: the
  // window turned or narrowed (zoom too), its words wrapped past it and
  // over the next row's buttons — the heights let go then, everything moves
  // with the window anyway (round 6). Its WIDTH only: a phone's address bar
  // going away as the admin scrolls is a resize too — of the height — and
  // let every row go under the thumb (round 7; Chrome's URL bar resizing,
  // WebKit bug 170595)
  // (the page's own width — the layout's: Safari's and Firefox's
  // window.innerWidth is the part on screen, which a pinch-zoom changes:
  // round 8; bokand's viewports explainer)
  var wide = document.documentElement.clientWidth;
  window.addEventListener("resize", function () {
    if (document.documentElement.clientWidth === wide) return;
    wide = document.documentElement.clientWidth;
    document.querySelectorAll(".admin-row-done").forEach(function (li) {
      li.style.height = "";
    });
  });
  // (a send in place is the page's own: another trip stopped — a menu link,
  // the browser's Stop — never releases it: review round 2)
  if (window.navigation)
    navigation.addEventListener("navigateerror", function () {
      if (native) ready();
    });

  // a page of the panel asked again (the list's Refresh, a picture saved):
  // in place too
  if (can) {
    hoodAdmin.inPlace = true;
    hoodAdmin.go = function (href) {
      // (this page again — a Refresh: as many as are showing)
      var u = new URL(href, location.href);
      if (shown() && u.pathname === location.pathname) {
        u.searchParams.set("shown", shown());
        // (a page after a place keeps it — round 30)
        var after = new URL(location.href).searchParams.get("after");
        if (after) u.searchParams.set("after", after);
        href = u.href;
      }
      if (hoodAdmin.stopMore) hoodAdmin.stopMore();
      if (sending) {
        next = href;
        return;
      }
      hold({});
      ask(href, { method: "GET" }, false).then(function (how) {
        if (how !== "left") ready();
      });
    };
  }
  // a send not made by a form (a picture's upload): one at a time with the
  // forms — nothing put in place under it (review round 1: the swap's fresh
  // pickers let a second upload, or "Back to the default", race it — rounds
  // 23, 34)
  hoodAdmin.begin = function () {
    if (sending) return false;
    hold({});
    return true;
  };
  hoodAdmin.end = ready;
  // a list put in place by another part (People's search): a tap within
  // the settle time, or begun before it landed, taken as the old page's
  // (round B2)
  hoodAdmin.landed = function () {
    landedAt = performance.now();
  };
  // a confirm fold opening (Dismiss, Lift ban, Keep ban, Ban, Reject…): its
  // button appears where the opener was — a double-click's second click, a
  // double tap's second tap, lands on it. Taken as the old page's, as a
  // page landing (round B3 — Chromium's InputEventActivationProtector:
  // input ignored for a double-click's time after a confirm control shows)
  // (on the opener's own click — before the fold opens: the `toggle` event
  // comes a task later, a quick second click could beat it)
  document.addEventListener(
    "click",
    function (e) {
      // (owner, 2026-12-29 — Material's confirmation: Cancel beside the
      // named action) a confirm fold's Cancel shuts it: as its opener does,
      // under the same guard — a click within the settle time of the fold's
      // last open or shut dropped; the page moved under the pointer after.
      // Focus back on the opener (the Cancel hidden with the fold)
      var no = e.target && e.target.closest ? e.target.closest("[data-fold-cancel]") : null;
      var shut = no && no.closest("details.admin-confirm");
      if (shut) {
        var at = performance.now();
        if (at - (foldToggledAt.get(shut) || -1e9) < (Number(said("data-settle-ms")) || 500)) {
          e.preventDefault();
          return;
        }
        foldToggledAt.set(shut, at);
        landedAt = at;
        shut.open = false;
        var opener = shut.querySelector("summary");
        if (opener) opener.focus({ preventScroll: true });
        return;
      }
      var sum = e.target && e.target.closest ? e.target.closest("summary") : null;
      var d = sum && sum.parentNode;
      if (!d || d.tagName !== "DETAILS") return;
      // (round B14) ANY fold opened or shut moves what's below it — a
      // report's chat too, never a confirm fold: the next press is the old
      // layout's (Chromium's protector: input just after the UI changed)
      // (review round N1: kept page-wide — narrowed to the controls a fold
      // showed or moved, a confirm fold's own button went unguarded (its
      // box kept while closed: ::details-content's content-visibility) and
      // rows the browser pulled down under the finger, a fold shut at the
      // page's end, read as the admin's own scroll)
      if (!d.classList.contains("admin-confirm")) {
        if (!e.defaultPrevented) landedAt = performance.now();
        return;
      }
      var now = performance.now();
      // (round B6 — one rule, the leading-edge guard against double clicks:
      // the first click acts at once; any other within the settle time of
      // the last open or shut is dropped, either way — a double-click's or
      // an iPhone double tap's second click (WebKit: every tap says detail
      // 1), opening or shutting. As Chromium's
      // InputEventActivationProtector, by time; a cancelled click doesn't
      // toggle — HTML <summary>)
      if (now - (foldToggledAt.get(d) || -1e9) < (Number(said("data-settle-ms")) || 500)) {
        e.preventDefault();
        return;
      }
      foldToggledAt.set(d, now);
      // (round B7: opened OR shut, the page moved under the pointer — a
      // fold shut at the bottom of a page brings the rows above down under
      // it: the next press is the old layout's either way. Chromium's
      // InputEventActivationProtector: input just after the UI changed)
      landedAt = now;
    },
    true
  );
  // (GOV.UK's progressive enhancement: the page marked once by the script
  // that makes them work, the CSS showing the script-only buttons under it)
  // the folds' Cancel shown from here on — on rows loaded later too; never
  // a dead button without this handler
  if (Element.prototype.closest) document.documentElement.classList.add("admin-js");
  // (rounds B8–B12 — the backstop; round B12, owner: Chromium's
  // InputEventActivationProtector and web.dev's IntersectionObserver v2
  // click check judge THE CONTROL — a press counts only on one that has
  // been still on screen a moment, never because something elsewhere moved)
  // Each control on screen: where it was, and since when it's been there.
  // Moved = its place on screen changed in a way the admin's own scroll
  // doesn't explain, and the browser's scroll anchoring didn't keep (W3C
  // Layout Instability); just put on the page = not still yet. Checked at
  // most once a frame (the page's size or content changing, a scroll, a
  // pinch-zoomed view panned) and at once when pressed or clicked — never a
  // frame late. Without WeakMap, IntersectionObserver or ResizeObserver:
  // the landing guards above alone
  // (its own scope: its names never replace this part's own — a `shown`
  // here once replaced the rows-shown count every save sends)
  (function () {
  if (typeof WeakMap !== "function" || typeof IntersectionObserver !== "function" || typeof ResizeObserver !== "function") return;
  {
    var place = new WeakMap();
    var onScreen = [];
    // (rounds B13/B14 — W3C Layout Instability: a shift is a move from the
    // previous frame, counted when the control is on screen in either
    // frame) watched from a screen's height away (rootMargin, as Show
    // more's loader): a control pushed INTO view by the page is caught —
    // its place one frame earlier known. Coming within that margin (the
    // admin scrolling far), its place is taken afresh — never judged
    // against where it was long before, nor against the empty box of one
    // not laid out yet (a closed fold's button) — when it moved last kept
    var shown = new IntersectionObserver(function (entries) {
      entries.forEach(function (en) {
        var c = en.target;
        var k = onScreen.indexOf(c);
        if (en.isIntersecting && k < 0) {
          onScreen.push(c);
          var p = place.get(c);
          var r = c.getBoundingClientRect();
          if (p) {
            p.top = r.top;
            p.left = r.left;
            p.scroll = window.pageYOffset;
            p.scrollX = window.pageXOffset;
            p.laidOut = r.width > 0 || r.height > 0;
          }
        }
        if (!en.isIntersecting && k >= 0) onScreen.splice(k, 1);
      });
      soon();
    }, { rootMargin: "100% 0px" });
    var watch = function (c, fresh) {
      if (place.has(c)) return;
      var r = c.getBoundingClientRect();
      place.set(c, { top: r.top, left: r.left, scroll: window.pageYOffset, scrollX: window.pageXOffset, laidOut: r.width > 0 || r.height > 0, since: fresh ? performance.now() : -1e9 });
      shown.observe(c);
    };
    var check = function () {
      var now = performance.now();
      var y = window.pageYOffset;
      var x = window.pageXOffset;
      for (var k = onScreen.length - 1; k >= 0; k--) {
        var c = onScreen[k];
        if (!c.isConnected) {
          onScreen.splice(k, 1);
          continue;
        }
        var p = place.get(c);
        var r = c.getBoundingClientRect();
        var scrolled = y - p.scroll;
        var kept = Math.abs(r.top - p.top) <= 1 || Math.abs(r.top - (p.top - scrolled)) <= 1;
        // (sideways the same — round B13: a sideways scroll is the admin's)
        var keptX = Math.abs(r.left - p.left) <= 1 || Math.abs(r.left - (p.left - (x - p.scrollX))) <= 1;
        // (a box not laid out — a closed fold's — is no place to move from)
        var laidOut = r.width > 0 || r.height > 0;
        // (on screen in either frame — a move wholly off screen, a row
        // below shifting while unseen, is no shift: W3C Layout Instability)
        // (next batch: the layout viewport's height, as the boxes' own —
        // innerHeight is the pinch-zoomed part on screen in Safari and
        // Firefox: MDN's viewport concepts, Firefox bug 1598487 — and, as
        // its toolbars hide, a phone's screen is taller than that layout
        // height: Chrome keeps it as if they showed (Chrome's URL bar
        // resizing). The larger: never a part on screen taken for off it —
        // review round N1)
        var h = Math.max(document.documentElement.clientHeight, window.innerHeight);
        var seenNow = r.bottom > 0 && r.top < h;
        var seenBefore = p.top + r.height > 0 && p.top < h;
        if (laidOut && p.laidOut && (seenNow || seenBefore) && (!kept || !keptX)) p.since = now;
        p.laidOut = laidOut;
        p.top = r.top;
        p.left = r.left;
        p.scroll = y;
        p.scrollX = x;
      }
    };
    var queued = false;
    var soon = function () {
      if (queued) return;
      queued = true;
      requestAnimationFrame(function () {
        if (!queued) return;
        queued = false;
        check();
      });
    };
    // (round B14 — Chromium's protector decides at the input itself:
    // measured at every press and click, never only when a check waits)
    unsteady = function (c) {
      if (!c || !place.has(c)) return false;
      queued = false;
      check();
      return performance.now() - place.get(c).since < (Number(said("data-settle-ms")) || 500);
    };
    [].forEach.call(document.querySelectorAll(CONTROLS), function (c) {
      watch(c, false);
    });
    new ResizeObserver(soon).observe(document.body);
    new MutationObserver(function (records) {
      records.forEach(function (rec) {
        [].forEach.call(rec.addedNodes, function (n) {
          if (n.nodeType !== 1) return;
          if (n.matches(CONTROLS)) watch(n, true);
          [].forEach.call(n.querySelectorAll(CONTROLS), function (c) {
            watch(c, true);
          });
        });
        // (round B13 — MDN: unobserve what's no longer needed) a control
        // taken off the page: no longer watched
        [].forEach.call(rec.removedNodes, function (n) {
          if (n.nodeType !== 1 || n.isConnected) return;
          var gone = n.matches(CONTROLS) ? [n] : [];
          [].push.apply(gone, n.querySelectorAll(CONTROLS));
          gone.forEach(function (c) {
            shown.unobserve(c);
            place.delete(c);
          });
        });
      });
      soon();
      // (round B13) a fold opened or shut, something hidden or shown — the
      // page's size perhaps the same (one appeal's Lift for its Keep):
      // checked too
    }).observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ["open", "hidden"] });
    window.addEventListener("scroll", soon, { passive: true });
    if (window.visualViewport) {
      window.visualViewport.addEventListener("scroll", soon, { passive: true });
      window.visualViewport.addEventListener("resize", soon, { passive: true });
    }
  }
  })();
  hoodAdmin.leaving = function () {
    native = true;
  };
  // the last word in its corner put away (a picture picked: "Saved." from
  // before never reads as this one's — round 35)
  hoodAdmin.hush = function () {
    clearTimeout(fade);
    if (shelf) shelf.textContent = "";
  };

  // a panel page come by the browser's own way (another page's answer, a
  // sign-in, a fallback): what came of it said as a swap says it, its
  // address without the one-time words — a reload never says it again
  if (can && document.querySelector("main.admin-menu")) {
    var here = clean(location.href);
    if (here.href !== location.href) {
      history.replaceState(history.state, "", here.href);
      announce(true);
    }
  }
})();

// The admin's lists kept honest while a page is open (owner, 2026-12-13 —
// as the app's own update bar, update.js): every admin page asks
// /admin/waiting now and then — as the Today card: the menu's settings
// (Limits.admin_stats_refresh_ms, give or take its spread), paused while
// the tab is hidden and asked at once when it's back (the Page Visibility
// API, MDN); a stalled answer given up after its own limit. The menu's
// badges follow; on Reports, Appeals and Approvals, a list changed since
// the page was drawn shows its bar — "This list has changed." and Refresh
// — never a reload under the admin's hands (a reason half typed, a tap
// landing on another row). HoodrideWeb.AdminLists.
hoodAdmin.part(function () {
  "use strict";
  var nav = document.querySelector("nav.admin-nav[data-refresh-ms]");
  if (!nav || typeof fetch !== "function") return;
  var every = Number(nav.getAttribute("data-refresh-ms"));
  var spread = Number(nav.getAttribute("data-spread")) || 0;
  var waitMs = Number(nav.getAttribute("data-wait-ms")) || every / 4;
  if (!(every > 0)) return;
  var bar = document.querySelector(".admin-changed[data-list]");
  var timer = null;
  var asking = false;
  // (stopped when this page is put back in place after a save — hoodAdmin)
  var live = hoodAdmin.signal();
  live.addEventListener("abort", function () {
    clearTimeout(timer);
  });

  // a place's (or a tab's) badge: shown with its count, gone at none
  function badge(within, place, n) {
    var a = within && within.querySelector('a[href="' + place + '"]');
    if (!a) return;
    var b = a.querySelector(".admin-badge");
    if (n > 0) {
      if (!b) {
        b = document.createElement("span");
        b.className = "admin-badge";
        a.appendChild(document.createTextNode(" "));
        a.appendChild(b);
      }
      b.textContent = String(n);
    } else if (b) {
      b.remove();
    }
  }
  function show(state, pages) {
    // (asked before a save put the page again: its counts are newer. A
    // search landing changes only the list: round 2)
    if (pages !== hoodAdmin.pages) return;
    var all = function (within, counts) {
      Object.keys(counts || {}).forEach(function (place) {
        if (typeof counts[place] === "number") badge(within, place, counts[place]);
      });
    };
    all(nav, state && state.badges);
    var tabs = document.querySelector("nav.admin-tabs");
    var wide = tabs && tabs.scrollWidth;
    all(tabs, state && state.tabs);
    // (a number come: the open tab still in sight)
    if (tabs && tabs.scrollWidth !== wide) hoodAdmin.openInSight();
    if (state && state.version) hoodAdmin.newer(state.version);
    if (bar && state && state.markers) {
      var m = state.markers[bar.getAttribute("data-list")];
      // (once shown it stays — until the admin refreshes)
      if (m != null && String(m) !== bar.getAttribute("data-marker")) bar.hidden = false;
    }
  }
  function ask() {
    if (asking) return Promise.resolve();
    asking = true;
    var pages = hoodAdmin.pages;
    var stop = new AbortController();
    var giveUp = setTimeout(function () {
      stop.abort();
    }, waitMs);
    return fetch("/admin/waiting", { credentials: "same-origin", headers: { accept: "application/json" }, signal: stop.signal })
      .then(function (r) {
        // (signed out of the panel meanwhile: sent elsewhere — nothing shown)
        return r.ok && !r.redirected ? r.json() : null;
      })
      .finally(function () {
        clearTimeout(giveUp);
      })
      .then(function (state) {
        show(state, pages);
      })
      .catch(function () {})
      .then(function () {
        asking = false;
      });
  }
  // (its next ask kept across the parts' restarts — a search, a save: the
  // badges never waiting on an admin who keeps typing: round B2)
  function schedule(fresh) {
    clearTimeout(timer);
    if (document.hidden || live.aborted) return;
    var now = Date.now();
    if (fresh === true || !(hoodAdmin.waitingDue > now)) hoodAdmin.waitingDue = now + every * (1 - spread + Math.random() * 2 * spread);
    timer = setTimeout(function () {
      ask().then(function () {
        schedule(true);
      });
    }, hoodAdmin.waitingDue - now);
  }
  hoodAdmin.listen(document, "visibilitychange", function () {
    if (document.hidden) {
      clearTimeout(timer);
      timer = null;
    } else {
      ask().then(function () {
        schedule(true);
      });
    }
  });
  // (asked at once: an update just ended — the Updates card; Back to a page
  // the browser kept whole — bfcache, web.dev)
  hoodAdmin.askWaiting = ask;
  hoodAdmin.listen(window, "pageshow", function (e) {
    if (e.persisted) ask();
  });
  if (bar) {
    // (round 66) the list as it is now — without the last action's note
    // ("Dismissed.", "Couldn't save…"): said once, never again on Refresh
    hoodAdmin.listen(bar.querySelector("button"), "click", function () {
      // (in place, as a save — owner, 2026-12-15 — and without the address's
      // one-time words, as round 66: "Approved." said once, never again)
      var u = new URL(location.href);
      hoodAdmin.once.forEach(function (k) {
        u.searchParams.delete(k);
      });
      hoodAdmin.go(u.href);
    });
  }
  schedule();
});

// The languages (AdminPage.languages: the bar's sheet; SetupController: a new
// server's first question): the list in the app's own order, searched as the
// app's (HoodLang: own names, English, others; no accents or capitals needed)
hoodAdmin.part(function () {
  var list = document.getElementById("lang-list");
  var search = document.getElementById("lang-search");
  if (!list || !search || typeof HoodLang === "undefined") return;
  var none = document.getElementById("lang-none");
  var sheet = document.getElementById("lang-sheet");
  var go = sheet ? null : list.closest("form").querySelector("button");
  var rows = {};
  Array.from(list.children).forEach(function (row) {
    rows[row.dataset.tag] = row;
  });
  // (no :has() here: an older browser throws at it, and nothing below ran)
  function current() {
    var now = list.querySelector('[aria-current="true"], input:checked');
    return now ? now.closest("[data-tag]") : null;
  }
  var chosen = current() ? current().dataset.tag : "";
  function show() {
    var found = HoodLang.search(Object.keys(rows), search.value, document.documentElement.lang);
    Object.keys(rows).forEach(function (tag) {
      rows[tag].hidden = true;
    });
    found.forEach(function (x) {
      rows[x.tag].hidden = false;
      list.appendChild(rows[x.tag]);
    });
    none.hidden = found.length > 0;
    list.hidden = found.length === 0;
    list.scrollTop = 0;
    if (go) tick(found);
  }
  // the setup question: what Continue takes is always one in sight — the
  // pick, or the only one found; neither: it waits
  function tick(found) {
    var tags = found.map(function (x) {
      return x.tag;
    });
    var one = tags.indexOf(chosen) >= 0 ? chosen : tags.length === 1 ? tags[0] : "";
    Object.keys(rows).forEach(function (tag) {
      rows[tag].querySelector("input").checked = tag === one;
    });
    go.disabled = !one;
  }
  // the one in use in view, in the middle, others either side (as the app's)
  function middle() {
    var now = current();
    if (now) list.scrollTop = now.offsetTop - list.offsetTop - (list.clientHeight - now.offsetHeight) / 2;
  }
  search.hidden = false;
  // (the setup question's list keeps its full height: Continue moved up as
  // the list grew shorter, and a press right after typing didn't count)
  var room = go && document.getElementById("lang-room");
  if (room) room.style.minHeight = "min(50vh, " + list.scrollHeight + "px)";
  // (open as the page's parts start again — a save or a search landed: left
  // as it is)
  if (!sheet || !sheet.hasAttribute("open")) {
    show();
    middle();
  }
  hoodAdmin.listen(search, "input", function () {
    show();
    if (!search.value) middle();
  });
  // the Search key puts a phone's keyboard down; never sends the form
  hoodAdmin.listen(search, "keydown", function (e) {
    if (e.key !== "Enter" || e.isComposing) return;
    e.preventDefault();
    search.blur();
  });
  // (a click too: the one the search ticked, tapped, is no "change")
  if (go)
    ["change", "click"].forEach(function (type) {
      hoodAdmin.listen(list, type, function (e) {
        var row = e.target.closest("[data-tag]");
        if (!row) return;
        chosen = row.dataset.tag;
        go.disabled = false;
      });
    });

  var open = document.getElementById("admin-lang");
  if (!open || !sheet) return;
  // (a browser without <dialog>: shown in the page, at its top)
  // (a second press of a double one, on what was behind it: sends nothing)
  function shut() {
    if (hoodAdmin.landed) hoodAdmin.landed();
    if (sheet.close) sheet.close();
    else sheet.removeAttribute("open");
  }
  // (a double press's second, wherever it lands: neither shuts nor picks)
  var opened = -1e9;
  function settled() {
    var nav = document.querySelector("nav[data-settle-ms]");
    return performance.now() - opened >= (Number(nav && nav.dataset.settleMs) || 500);
  }
  hoodAdmin.listen(open, "click", function () {
    search.value = "";
    show();
    if (sheet.showModal) sheet.showModal();
    else sheet.setAttribute("open", "");
    opened = performance.now();
    middle();
  });
  hoodAdmin.listen(document.getElementById("lang-cancel"), "click", shut);
  // a press beside the sheet closes it — begun there too: never one between
  // its parts, nor words selected with the mouse let go outside
  var began = false;
  function beside(e) {
    var b = sheet.getBoundingClientRect();
    return e.target === sheet && (e.clientX < b.left || e.clientX > b.right || e.clientY < b.top || e.clientY > b.bottom);
  }
  hoodAdmin.listen(sheet, "pointerdown", function (e) {
    began = beside(e);
  });
  hoodAdmin.listen(sheet, "click", function (e) {
    if (began && beside(e) && settled()) shut();
  });
  // a pick kept in the app's cookie (HoodrideWeb.Lang), the page then loaded
  // again in it (the same one: kept too — another tab may have changed it)
  hoodAdmin.listen(list, "click", function (e) {
    var row = e.target.closest("button[data-tag]");
    if (!row || (e.detail > 1 && !settled())) return;
    document.cookie = HoodLang.cookie(row.dataset.tag, location.protocol === "https:");
    if (row.dataset.tag === document.documentElement.lang) shut();
    else location.reload();
  });
});

// A new server's setup page (SetupController): the address copied for
// Google's page (no clipboard here: it's selected, to copy by hand)
hoodAdmin.part(function () {
  var b = document.getElementById("setup-copy");
  if (!b) return;
  hoodAdmin.listen(b, "click", function () {
    var from = document.getElementById("setup-address");
    function byHand() {
      getSelection().selectAllChildren(from);
    }
    if (!navigator.clipboard) return byHand();
    navigator.clipboard.writeText(from.textContent).then(function () {
      b.textContent = b.dataset.copied;
    }, byHand);
  });
});

// …the keys being saved, the app restarting: asked every 2 seconds until the
// page says something else (an answer missing, or not ours, while it
// restarts: asked again)
hoodAdmin.part(function () {
  if (!document.getElementById("setup-wait")) return;
  var live = hoodAdmin.signal();
  var began = Date.now();
  function look() {
    if (live.aborted) return;
    fetch("/admin/setup?saving=1", { credentials: "same-origin", cache: "no-store" })
      .then(function (r) {
        return r.ok ? r.text() : "";
      })
      .catch(function () {
        return "";
      })
      .then(function (html) {
        if (live.aborted) return;
        if (html.indexOf('class="admin') > 0 && html.indexOf('id="setup-wait"') < 0) return location.replace("/admin/setup");
        if (Date.now() - began > 90000) document.getElementById("setup-slow").hidden = false;
        setTimeout(look, 2000);
      });
  }
  look();
});

hoodAdmin.start();
