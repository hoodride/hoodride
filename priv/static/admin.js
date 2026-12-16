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
  window.addEventListener("pageshow", function (e) {
    if (e.persisted && a.dataset.leaving === "1") {
      delete a.dataset.leaving;
      waiting(false);
    }
  });
  // (on its way to Google, the trip stopped — the browser's Stop, a dead
  // link: the Navigation API's navigateerror (MDN) — ready again; older
  // browsers: a reload, as before: round 50)
  if (window.navigation) {
    navigation.addEventListener("navigateerror", function () {
      if (a.dataset.leaving === "1") {
        delete a.dataset.leaving;
        waiting(false);
      }
    });
  }
  a.addEventListener("click", function (e) {
    e.preventDefault();
    if (busy) return;
    waiting(true);
    document.getElementById("admin-blocked").hidden = true;
    document.getElementById("admin-failed").hidden = true;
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
    return { code: c, label: name + " \u2068(" + c + ")" + sign(c) + "\u2069", find: (name + " " + c).toLowerCase() };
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

// Dates in the page's language AND the reader's own time zone (the server
// writes the exact moment, 2026-12-12T02:30:00Z, in a <time datetime>; its
// text the UTC day, labeled): the browser's own Intl.DateTimeFormat (MDN) —
// "Dec 11, 2026" in California for that moment. (It was the UTC day,
// unlabeled: an evening ban there read as tomorrow — owner, 2026-12-12.)
// A language the browser has no dates for — it falls back to its own
// (English month names on a Somali page) or a bare pattern ("2026 M12 11"
// in Punjabi): the local day in numbers, 2026-12-11 (round 62; ECMA-402's
// locale negotiation, MDN Intl). A browser without Intl: the labeled UTC day.
function hoodAdminDay(lang, d) {
  var pad = function (n) {
    return (n < 10 ? "0" : "") + n;
  };
  var numbers = d.getFullYear() + "-" + pad(d.getMonth() + 1) + "-" + pad(d.getDate());
  try {
    if (!Intl.DateTimeFormat.supportedLocalesOf([lang]).length) return numbers;
    var fmt = new Intl.DateTimeFormat(lang, { year: "numeric", month: "short", day: "numeric" });
    var month = (fmt.formatToParts ? fmt.formatToParts(d) : []).filter(function (p) {
      return p.type === "month";
    })[0];
    if (month && /^M\d+$/.test(month.value)) return numbers;
    return fmt.format(d);
  } catch (_) {
    return numbers;
  }
}
(function () {
  "use strict";
  if (typeof Intl === "undefined" || typeof Intl.DateTimeFormat !== "function") return;
  var lang = document.documentElement.lang || "en";
  var times = document.querySelectorAll("time[datetime]");
  for (var i = 0; i < times.length; i++) {
    var d = new Date(times[i].getAttribute("datetime"));
    if (!isNaN(d.getTime())) times[i].textContent = hoodAdminDay(lang, d);
  }
})();

// The logo and the link preview's picture (Hoodride.BrandFiles — admin
// batch 2): the picture the admin picks is drawn here at each size the
// app needs — no image library on the server — and sent as one form (the
// token in the x-csrf-token header, Phoenix's protect_from_forgery). The
// logo: squares of the sizes on its box (BrandFiles.sizes: 512, 192, 180
// and 32 px), the picture fitted inside, its
// shape kept (a square one fills them); the preview: 1200 × 630, the
// picture cut to fill it (Open Graph's recommended size). The server
// checks each by its bytes.
(function () {
  "use strict";
  var box = document.getElementById("logo-box");
  if (!box) return;
  // (a browser that can't draw pictures — no createImageBitmap, Safari before
  // 15: the pickers not offered, never a pick that does nothing; the
  // "Back to the default" forms still work: round 35)
  if (typeof createImageBitmap !== "function" || !HTMLCanvasElement.prototype.toBlob) {
    box.hidden = true;
    var pv = document.getElementById("preview-box");
    if (pv) pv.hidden = true;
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
  }
  // both pictures' pickers on or off: off from a pick until its answer — two
  // sent at once, either could be kept, "Saved." said for the first (round
  // 23); a save moves to the next page, so only a failure turns them on
  function pickers(on) {
    ["logo-file", "preview-file"].forEach(function (id) {
      var el = document.getElementById(id);
      if (el) el.disabled = !on;
    });
    // (…and the pictures' "Back to the default": a reset racing the upload
    // — the upload landing after it brought the picture back: round 34)
    document.querySelectorAll('form[action="/admin/look/reset"]').forEach(function (f) {
      var what = f.querySelector('input[name="what"]');
      var b = f.querySelector("button");
      if (b && what && (what.value === "logo" || what.value === "preview")) b.disabled = !on;
    });
  }
  // (Back to this page after a save: the browser's back/forward cache gives
  // it as it was left, the pickers off — on again: round 24)
  window.addEventListener("pageshow", function (e) {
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
    navigation.addEventListener("navigateerror", function () {
      if (box.dataset.leaving === "1") {
        delete box.dataset.leaving;
        pickers(true);
      }
    });
  }
  function leave(url) {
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
        if (r.redirected) leave(r.url);
        else if (r.ok) leave("/admin?saved=look");
        else fail(error, r.status === 422 ? "picture" : "save");
      },
      function () {
        fail(error, "reach");
      }
    );
  }
  function onPick(input, error, make) {
    input.addEventListener("change", function () {
      var file = input.files && input.files[0];
      if (!file) return;
      // (cleared: the same file picked again after a failure fires again —
      // round 7)
      input.value = "";
      document.getElementById(error).hidden = true;
      // (the card's "Saved." from the last save: not this pick's — gone, so
      // it never reads as this picture's: round 35)
      var saved = box.parentNode && box.parentNode.querySelector(".admin-ok");
      if (saved) saved.hidden = true;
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
    // (its quality the server's too — Limits.preview_jpeg_quality: round 38)
    return blob(draw(img, w, h, true), "image/jpeg", Number(pbox.getAttribute("data-quality"))).then(function (b) {
      var form = new FormData();
      form.append("image", b, "preview.jpg");
      return send("/admin/look/preview", form, "preview-error");
    });
  });
})();

// The Today card refreshes itself (owner, 2026-12-12; Shopify's reports: every
// 60 s): its numbers from GET /admin/stats every Limits.admin_stats_refresh_ms
// (the card's data-refresh-ms), ±20% — only while the tab is seen (MDN's Page
// Visibility example: a dashboard), and at once when it's seen again; "Updated"
// with the time of the last answer, and Refresh to ask now. A failed ask
// changes nothing: the numbers and their time stay as they were.
(function () {
  "use strict";
  var card = document.getElementById("today-card");
  if (!card) return;
  var every = Number(card.getAttribute("data-refresh-ms"));
  var spread = Number(card.getAttribute("data-spread")) || 0;
  if (!(every > 0)) return;
  var updated = document.getElementById("stats-updated");
  var refreshBtn = document.getElementById("stats-refresh");
  var template = updated.getAttribute("data-template") || "{time}";
  // (its zone said: the card's day is UTC's, the time this computer's —
  // never a bare 20:05 under "Today (UTC)": round 37)
  var timeFormat;
  var timeParts = { hour: "numeric", minute: "2-digit", timeZoneName: "short" };
  try {
    timeFormat = new Intl.DateTimeFormat(document.documentElement.lang || undefined, timeParts);
  } catch (_) {
    timeFormat = new Intl.DateTimeFormat(undefined, timeParts);
  }
  var timer = null;
  var asking = false;

  function stamp() {
    updated.textContent = template.replace("{time}", timeFormat.format(new Date()));
  }
  function show(stats) {
    card.querySelectorAll("[data-stat]").forEach(function (el) {
      var n = stats[el.getAttribute("data-stat")];
      if (typeof n === "number") el.textContent = String(n);
    });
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
    if (document.hidden) return;
    // (give or take the page's share — Limits.admin_stats_spread: round 38)
    timer = setTimeout(function () {
      ask().then(schedule);
    }, every * (1 - spread + Math.random() * 2 * spread));
  }
  document.addEventListener("visibilitychange", function () {
    if (document.hidden) {
      clearTimeout(timer);
      timer = null;
    } else {
      ask().then(schedule);
    }
  });
  refreshBtn.hidden = false;
  refreshBtn.addEventListener("click", function () {
    ask().then(schedule);
  });
  // (the page's own numbers are as of its load)
  stamp();
  schedule();
})();

// "Roughly how a shared link looks" follows the name and the line as they're
// typed, before saving (Ghost: "as you enter your metadata… a preview") —
// spaces as the server keeps them (Hoodride.Brand: trimmed, runs as one); a
// blank line, the app's own (as a save keeps it)
(function () {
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
    if (input) input.addEventListener("input", function () {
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
  window.addEventListener("pageshow", sync);
})();

// One send at a time (web.dev: a form off while it submits — the standard
// against a double submit). A double-click on Ban sent two: the second
// answered "Already banned", the page shown — "Banned." never said; Lift,
// Keep, Dismiss lost their "done" the same way: round 53. Every POST form
// on the admin pages: a second submit while one is on its way, stopped.
// Ready again when the send didn't leave the page — back to it from the
// back/forward cache (pageshow persisted, web.dev), or the trip stopped
// (the browser's Stop: the Navigation API's navigateerror, MDN)
(function () {
  "use strict";
  var sending = null;
  document.addEventListener("submit", function (e) {
    var f = e.target;
    if (!(f instanceof HTMLFormElement) || f.method !== "post" || e.defaultPrevented) return;
    if (sending) {
      e.preventDefault();
      return;
    }
    sending = f;
    f.setAttribute("aria-busy", "true");
  });
  function ready() {
    if (!sending) return;
    sending.removeAttribute("aria-busy");
    sending = null;
  }
  window.addEventListener("pageshow", function (e) {
    if (e.persisted) ready();
  });
  if (window.navigation) navigation.addEventListener("navigateerror", ready);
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
(function () {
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

  // a place's badge: shown with its count, gone at none
  function badge(place, n) {
    var a = nav.querySelector('a[href="' + place + '"]');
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
  function show(state) {
    var badges = (state && state.badges) || {};
    Object.keys(badges).forEach(function (place) {
      if (typeof badges[place] === "number") badge(place, badges[place]);
    });
    if (bar && state && state.markers) {
      var m = state.markers[bar.getAttribute("data-list")];
      // (once shown it stays — until the admin refreshes)
      if (m != null && String(m) !== bar.getAttribute("data-marker")) bar.hidden = false;
    }
  }
  function ask() {
    if (asking) return Promise.resolve();
    asking = true;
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
      .then(show)
      .catch(function () {})
      .then(function () {
        asking = false;
      });
  }
  function schedule() {
    clearTimeout(timer);
    if (document.hidden) return;
    timer = setTimeout(function () {
      ask().then(schedule);
    }, every * (1 - spread + Math.random() * 2 * spread));
  }
  document.addEventListener("visibilitychange", function () {
    if (document.hidden) {
      clearTimeout(timer);
      timer = null;
    } else {
      ask().then(schedule);
    }
  });
  if (bar) {
    // (round 66) the list as it is now — without the last action's note
    // ("Dismissed.", "Couldn't save…"): said once, never again on Refresh
    bar.querySelector("button").addEventListener("click", function () {
      var u = new URL(location.href);
      u.searchParams.delete("done");
      u.searchParams.delete("error");
      location.replace(u.href);
    });
  }
  schedule();
})();
