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
    once: ["done", "error", "saved", "removed", "which", "confirmed", "confirm"],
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
  search.addEventListener("input", function () {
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
    hoodAdmin.end();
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
        if (r.redirected) leave(r.url);
        // (the page in place, as a save — owner, 2026-12-15)
        else if (r.ok) {
          hoodAdmin.end();
          hoodAdmin.go("/admin?saved=look");
        }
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
    // (its quality the server's too — Limits.preview_jpeg_quality: round 38)
    return blob(draw(img, w, h, true), "image/jpeg", Number(pbox.getAttribute("data-quality"))).then(function (b) {
      var form = new FormData();
      form.append("image", b, "preview.jpg");
      return send("/admin/look/preview", form, "preview-error");
    });
  });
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
  refreshBtn.addEventListener("click", function () {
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
  hoodAdmin.listen(window, "pageshow", sync);
});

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
  var list = document.querySelector("ul.admin-people[data-paged]");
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
    if (a && near && !failed && !inFlight && !saving()) load(a);
  };
  var add = function (doc, a) {
    var got = doc.querySelector("ul.admin-people[data-paged]");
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
// Swapped, not morphed (Turbo's default; morphing needs a library): what
// was open elsewhere on the page closes, as the reload did. Another page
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
  // guards beside them: `ride`, `upto`, `dismiss_upto`, `ban_at` change while the page is
  // open, and a Ban reason half typed went when the person's ride began:
  // round 7. AdminInplaceTest keeps every hidden field one or the other)
  function formKey(f) {
    return identity(f);
  }
  // a field's saved value as the page came (its default), and whether the
  // admin changed it since
  function saved(el) {
    if (el.tagName === "SELECT") {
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
    if (el.tagName === "SELECT") return el.value !== saved(el);
    if (el.type === "radio" || el.type === "checkbox") return el.checked !== el.defaultChecked;
    return el.value !== el.defaultValue;
  }
  function identity(f) {
    var about = [].map.call(f.querySelectorAll('input[type="hidden"]'), function (i) {
      return /^(user_id|what|identity|id|from|q)$/.test(i.name) ? i.name + "=" + i.value : "";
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
        // unsaved change if what it stood on moved)
        if (!changed(el) || saved(el) !== saved(same)) return;
        if (check) same.checked = el.checked;
        else same.value = el.value;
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
  function stillRow(li, words) {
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
        again.style.boxSizing = "border-box";
        again.style.height = li.style.height;
        kept.push([i, again]);
        return;
      }
      var k = rowKey(li);
      if (words && sent && li.contains(sent) && k && !present[k]) kept.push([i, stillRow(li, words)]);
    });
    kept.forEach(function (p) {
      list.insertBefore(p[1], list.children[p[0]] || null);
    });
    if (empty && list.children.length) empty.parentNode.insertBefore(list, empty);
  }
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
    var refused = !!fresh.querySelector("[data-result]");
    var refocus = keepWork(now, fresh, sent, refused);
    keepOpen(now, fresh);
    // (a save's own: what it said, its row kept in place — a Refresh, the
    // list as it is)
    var done = fresh.querySelector(".admin-ok");
    if (saving) keepRows(now, fresh, sent, !refused && done ? done.textContent : "");
    now.replaceWith(fresh);
    if (address) history.replaceState(history.state, "", address.href);
    hoodAdmin.start();
    // (a field the script rebuilt — the currency list: found again by its id)
    if (refocus && !refocus.isConnected && refocus.id) refocus = document.getElementById(refocus.id);
    if (refocus && refocus.isConnected) {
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
    // (for the browser journeys: one more page put in place)
    var root = document.documentElement;
    root.setAttribute("data-swaps", String((Number(root.getAttribute("data-swaps")) || 0) + 1));
    return true;
  }
  // the browser's own way there (the page as the server has it now)
  function leave(href) {
    native = true;
    location.assign(href);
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
    var list = document.querySelector("ul.admin-people[data-paged]");
    // (the live rows only — round 29: the greyed ones counted, each Dismiss
    // drew more rows than were showing)
    return list ? String(list.querySelectorAll(":scope > li:not(.admin-row-done)").length) : null;
  }
  function send(f, submitter) {
    var body = new URLSearchParams(new FormData(f));
    if (submitter && submitter.name) body.append(submitter.name, submitter.value);
    if (shown()) body.set("shown", shown());
    // (a page after a place keeps it — round 30)
    var after = new URL(location.href).searchParams.get("after");
    if (shown() && after) body.set("after", after);
    if (hoodAdmin.stopMore) hoodAdmin.stopMore();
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

  document.addEventListener(
    "pointerdown",
    function () {
      pressedAt = performance.now();
      pressedSending = !!sending;
    },
    true
  );
  // a pointer's click, on its way to the submit it makes (the same task):
  // the guard below is ITS — a key's Enter or Go, a script's submit, have
  // no press of their own, and an older press (one that became a scroll)
  // never stopped them (round 8). A key's click is detail 0 (UI Events)
  var clicked = false;
  document.addEventListener(
    "click",
    function (e) {
      if (!(e.detail > 0)) return;
      clicked = true;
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
    var pressed = clicked && ((pressedSending && landedAt > pressedAt) || (pressedAt >= landedAt && pressedAt - landedAt < settle));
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
    if (document.hidden || live.aborted) return;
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
  if (bar) {
    // (round 66) the list as it is now — without the last action's note
    // ("Dismissed.", "Couldn't save…"): said once, never again on Refresh
    bar.querySelector("button").addEventListener("click", function () {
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

hoodAdmin.start();
