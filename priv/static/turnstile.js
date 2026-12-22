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
  // the check's own wait at most (then: couldn't check — the person is
  // told); Cloudflare's script gets the same, before it (start)
  const WAIT_MS = 30000;

  // Cloudflare's script, once — fetched when the sign-in screen shows
  // (preload), so a tap doesn't wait for it (owner, 2026-11-14: sign-in got
  // slower). A failed fetch is tried again on the tap.
  let loading = null;
  let loadingScript = null;
  function load(doc, win) {
    if (win.turnstile) return Promise.resolve(win.turnstile);
    if (loading) return loading;
    // (a given-up load — abandonLoad — answering late: ignored, and never
    // the undoing of the newer one in flight: round 48. A removed script
    // still runs once fetched — the HTML spec — Cloudflare's then only warns)
    const mine = new Promise((ok, fail) => {
      const s = doc.createElement("script");
      loadingScript = s;
      s.src = SCRIPT;
      s.async = true;
      s.onload = () => (s.abandoned ? null : win.turnstile ? ok(win.turnstile) : fail(new Error("no turnstile")));
      s.onerror = () => (s.abandoned ? null : fail(new Error("blocked")));
      doc.head.appendChild(s);
    }).catch((e) => {
      if (loading === mine) loading = null;
      throw e;
    });
    loading = mine;
    return mine;
  }

  // a load given up (start: no answer within WAIT_MS — a stalled proxy, no
  // error ever fired): forgotten, its <script> taken out, so the next tap
  // fetches afresh — the dead one was handed to every tap (round 47)
  function abandonLoad() {
    loading = null;
    const s = loadingScript;
    loadingScript = null;
    if (s) {
      s.abandoned = true;
      if (s.parentNode) s.parentNode.removeChild(s);
    }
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

  // the pass for this tap: the ready one, or the next one (at most WAIT_MS —
  // after the script's own wait, if it was still loading: start)
  function take(me, setTimer) {
    const use = () => {
      const tok = me.token;
      me.token = null;
      me.state = "used";
      return tok;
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

  // → { url } where to go, or { error: "blocked" | "unavailable" | "failed" }
  // — "blocked": Cloudflare's script couldn't load; "unavailable": the
  // server couldn't reach Cloudflare to check the pass (refused — owner,
  // 2026-12-20); "failed": anything else after that
  async function start(provider, { siteKey, getTurnstile, container, lang, post, setTimer = setTimeout }) {
    const fallback = `/auth/${provider === "facebook" ? "facebook" : "google"}`;
    if (!siteKey) return { url: fallback };
    let turnstile, token;
    try {
      // (Cloudflare's script given the check's own wait: one that never
      // finished loading — a stalled proxy — held the tap for good: round 46.
      // Given up, forgotten: the next tap fetches it again — round 47. A tap
      // waits at most WAIT_MS for the script, then WAIT_MS for the check)
      turnstile = await new Promise((ok, fail) => {
        let done = false;
        setTimer(() => {
          if (done) return;
          done = true;
          abandonLoad();
          fail(new Error("load"));
        }, WAIT_MS);
        Promise.resolve()
          .then(getTurnstile)
          .then(
            (ts) => ((done = true), ok(ts)),
            (e) => ((done = true), fail(e))
          );
      });
    } catch (_) {
      // Cloudflare's script couldn't load here (a blocker, a privacy
      // setting, no answer) — that much is known, and said so
      return { error: "blocked" };
    }
    try {
      token = await take(warmWith({ turnstile, siteKey, container, lang }), setTimer);
    } catch (_) {
      // the check ran but didn't pass, or timed out: "didn't work" — never a
      // cause nobody knows (owner, 2026-12-12: facts, not reasons)
      return { error: "failed" };
    }
    try {
      const r = await post({ provider, token });
      if (r && r.go) return { url: r.go };
      if (r && r.error === "check_unavailable") return { error: "unavailable" };
    } catch (_) {}
    return { error: "failed" };
  }

  return { start, warm, load, preload, SCRIPT, WAIT_MS };
});
