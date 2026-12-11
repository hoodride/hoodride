// Cloudflare Turnstile on sign-in (review 2026-11-14; the server's side:
// HoodrideWeb.Turnstile). Off — no site key on the page — sign-in goes
// straight to Google, as before. On: when the sign-in button is tapped, the
// check runs (invisible for nearly everyone; at most one checkbox, in the
// reader's language), its pass is POSTed — never in the address, which
// ends up in logs — and the server, having checked it with Cloudflare,
// says where to go. Shared by the browser (HoodTurnstile) and
// test_js/turnstile.test.mjs.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.HoodTurnstile = factory();
})(typeof self !== "undefined" ? self : this, function () {
  const SCRIPT = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";
  // the check's own wait at most (then: couldn't check — the person is told)
  const WAIT_MS = 30000;

  // Cloudflare's script, once — fetched when the sign-in screen shows
  // (preload), so a tap doesn't wait for it (owner, 2026-11-14: sign-in got
  // slower). A failed fetch is tried again on the tap.
  let loading = null;
  function load(doc, win) {
    if (win.turnstile) return Promise.resolve(win.turnstile);
    if (loading) return loading;
    loading = new Promise((ok, fail) => {
      const s = doc.createElement("script");
      s.src = SCRIPT;
      s.async = true;
      s.onload = () => (win.turnstile ? ok(win.turnstile) : fail(new Error("no turnstile")));
      s.onerror = () => fail(new Error("blocked"));
      doc.head.appendChild(s);
    }).catch((e) => {
      loading = null;
      throw e;
    });
    return loading;
  }

  // ahead of the tap, quietly: a blocker is only said on the tap. Only once
  // the page has loaded — a script added before that holds up the page's
  // own load event until Cloudflare answers (a journey caught it)
  const preload = (doc, win) =>
    new Promise((ok) => (doc.readyState === "complete" ? ok() : win.addEventListener("load", () => ok(), { once: true })))
      .then(() => load(doc, win))
      .catch(() => null);

  // The widget, run as the sign-in screen shows — Cloudflare's default
  // ("execution: render") and recommendation: "execute the Turnstile script
  // as early upon the visitor's page entry as possible, so that the
  // verification is complete … once the visitor attempts an action"
  // (developers.cloudflare.com/turnstile/get-started/client-side-rendering/;
  // owner, 2026-12-11: the tap waited for the check). A pass lasts 5 minutes
  // and works once: Cloudflare renews it ("refresh-expired: auto"), a used
  // or failed one is asked for afresh on the next tap (turnstile.reset).
  // Shown only if it needs a click ("interaction-only"); the action the
  // server expects. One per page.
  let w = null;

  function warmWith({ turnstile, siteKey, container, lang }) {
    const language = lang || "auto";
    if (w && w.turnstile === turnstile && w.container === container && w.siteKey === siteKey && w.language === language) return w;
    if (w) {
      try {
        w.turnstile.remove(w.id);
      } catch (_) {}
    }
    const me = { turnstile, container, siteKey, language, id: null, token: null, state: "pending", waiters: [] };
    // the box takes room only while Cloudflare needs a click (Turnstile's
    // before/after-interactive callbacks) — invisible, nothing on the
    // screen moves (owner, 2026-11-14: the button jumped down and back)
    const shown = (on) => container && container.classList && container.classList[on ? "add" : "remove"]("shown");
    const tell = (good) => me.waiters.splice(0).forEach((f) => f(good));
    const failed = () => {
      me.token = null;
      me.state = "error";
      shown(false);
      tell(false);
    };
    w = me;
    me.id = turnstile.render(container, {
      sitekey: siteKey,
      action: "signin",
      appearance: "interaction-only",
      "refresh-expired": "auto",
      language,
      callback: (token) => {
        me.token = token;
        me.state = "ready";
        shown(false);
        tell(true);
      },
      "before-interactive-callback": () => shown(true),
      "after-interactive-callback": () => shown(false),
      "error-callback": failed,
      "timeout-callback": failed,
      // gone: never sent; Cloudflare brings a new one (refresh-expired)
      "expired-callback": () => {
        me.token = null;
        me.state = "pending";
      },
    });
    return me;
  }

  // the pass for this tap: the ready one, or the next one (at most WAIT_MS)
  function take(me, setTimer) {
    const use = () => {
      const t = me.token;
      me.token = null;
      me.state = "used";
      return t;
    };
    if (me.state === "ready") return Promise.resolve(use());
    if (me.state === "error" || me.state === "used") {
      me.state = "pending";
      me.token = null;
      try {
        me.turnstile.reset(me.id);
      } catch (_) {}
    }
    return new Promise((ok, fail) => {
      let over = false;
      const settle = (good) => {
        if (over) return;
        over = true;
        if (good && me.state === "ready") ok(use());
        else fail(new Error("check"));
      };
      me.waiters.push(settle);
      setTimer(() => {
        if (over) return;
        if (me.state === "pending") me.state = "error";
        settle(false);
      }, WAIT_MS);
    });
  }

  // as the sign-in screen shows: Cloudflare's script, then the check — quiet
  // (a blocker is only said on the tap)
  const warm = (doc, win, { siteKey, container, lang }) =>
    preload(doc, win)
      .then((turnstile) => (turnstile && siteKey ? (warmWith({ turnstile, siteKey, container, lang }), turnstile) : null))
      .catch(() => null);

  // → { url } where to go, or { error: "blocked" | "failed" }
  async function start(provider, { siteKey, getTurnstile, container, lang, post, setTimer = setTimeout }) {
    const fallback = `/auth/${provider === "facebook" ? "facebook" : "google"}`;
    if (!siteKey) return { url: fallback };
    let token;
    try {
      token = await take(warmWith({ turnstile: await getTurnstile(), siteKey, container, lang }), setTimer);
    } catch (_) {
      // the check couldn't run here (a blocker, a privacy setting) — said so
      return { error: "blocked" };
    }
    try {
      const r = await post({ provider, token });
      if (r && r.go) return { url: r.go };
    } catch (_) {}
    return { error: "failed" };
  }

  return { start, warm, load, preload, SCRIPT };
});
