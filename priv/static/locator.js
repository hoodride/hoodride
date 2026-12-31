// Your location: when to ask, when GPS runs, what each reading and error
// means. Shared by the browser (HoodLocator) and test_js/locator.test.mjs.
//
// web.dev "User Location": asked only on a tap (◎, GO ONLINE, ✋, Request
// ride, "Share your location") — never on open; a live watch only while
// rules.gpsNeeded says so, cleared otherwise (battery); every error
// handled. Only a GOOD reading (error ≤ one block, rules.readingQuality)
// is trusted for sending; any reading moves your blue dot.
//
// Everything outside is passed in — the browser's geolocation, the
// permission check, the clock, and `app`, the screen side:
//   state()            → { mode, online, ride, handRaised }
//   onReading(pos, { first, centre })   any reading: the blue dot
//   onGood(pos)        a trusted reading: your position, and the sends
//   onTrustLost()      blocked: nothing may be sent from the old reading
//   setOnline(on), setHand(up)          a waiting tap completing
//   message(text)      a message that stays up a while
//   redrawBanner()     the normal banner again
//   refresh()          the buttons
//   showShare(text), hideShare()        the one-tap "Share your location"
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.HoodLocator = factory();
})(typeof self !== "undefined" ? self : this, function () {
  // the words in the reader's language (i18n.js): HoodI18n in the page,
  // the file itself in the Node tests
  const I18n = typeof HoodI18n !== "undefined" ? HoodI18n : require("./i18n.js");
  const { t } = I18n;
  const WATCH_OPTIONS = { enableHighAccuracy: true, maximumAge: 5000, timeout: 15000 };

  // how long the browser gets to say whether location is allowed
  const PERMISSION_WAIT_MS = 2000;
  // iPhone/iPad: a reading older than this by its own time is a remembered
  // one (Apple's own sample throws away events over 15 s old:
  // https://developer.apple.com/library/archive/documentation/UserExperience/Conceptual/LocationAwarenessPG/CoreLocation/CoreLocation.html)
  const APPLE_FRESH_MS = 15_000;

  function create({
    geolocation,
    queryPermission,
    now,
    h3,
    rules,
    platform,
    // iPhone/iPad: Core Location's remembered readings (onFix) — an iPad
    // says it's a Mac, so app.js tells (device.js's touchscreen test)
    appleLocation = platform === "ios",
    browser = null,
    standalone,
    // iPhone/iPad: did location get a "no" in this tab? (reconcile)
    saidNo = { get: () => false, set: () => {} },
    app,
    setTimer = (fn, ms) => setTimeout(fn, ms),
    clearTimer = (id) => clearTimeout(id),
  }) {
    const s = {
      status: "idle", // idle | watching | denied | unavailable
      watchId: null,
      watchStartedAt: 0,
      askedAt: 0,
      best: null, // the latest reading of ANY quality
      quality: null,
      goodAt: 0,
      trusted: false, // a good reading since the last block
      wantsCentre: false,
      permission: "unknown", // the browser's answer so far
      reconciling: false,
      resuming: false, // inside resumeAtLoad: a shift/ride under way at page load
      // "blocked" said for what needs location now (a shift, a ride): once
      // each, not once ever — an earlier ◎ doesn't tell a rider about a ride
      toldBlocked: false,
      // the browser's check right after a "denied" (recheckDenied)
      deniedPerm: null,
      rechecking: false,
      // the newest reading's own time; readings up to this are remembered
      // ones once the page hid, on a phone (onFix)
      lastStamp: null,
      staleUpTo: null,
    };
    // taps waiting for a good reading: they complete by themselves
    const pending = { online: false, hand: false };

    // A check that never answers (reported on some iPhones) used to wait
    // for ever — and every later check was skipped while it "ran": a shift
    // or ride resumed after a reload never started GPS. Past
    // PERMISSION_WAIT_MS it's "unknown", which starts the watch, as when a
    // browser has no check at all (leftovers review, 2026-11-13).
    async function permission() {
      let timer;
      try {
        return await Promise.race([
          queryPermission(),
          new Promise((r) => (timer = setTimer(() => r("unknown"), PERMISSION_WAIT_MS))),
        ]);
      } catch (_) {
        return "unknown";
      } finally {
        clearTimer(timer);
      }
    }
    function notePermission() {
      permission().then((p) => (s.permission = p));
    }

    // which tap or situation needs location (for the wording)
    function context() {
      if (pending.online) return "drive";
      if (pending.hand) return "hand";
      const a = app.state();
      if (a.ride) return "ride";
      if (a.mode === "driver" && a.online) return "drive";
      return "locate";
    }

    function message(fields) {
      return rules.locationMessage({ platform, app: browser, standalone, ...fields });
    }

    // a good reading from the CURRENT watch: what ride positions and
    // arrival may use (an older one can be minutes old — e.g. from ✋)
    function liveFix() {
      return s.trusted && s.watchId !== null && s.goodAt >= s.watchStartedAt;
    }

    // `complete`: may this reading complete a waiting tap (GO ONLINE, ✋)?
    // Only one taken for it — the live watch's — never a one-shot lookup's
    // (◎, the quiet one at open), which may hand back a remembered answer up
    // to 60 s old: a car put a block behind where the driver is (owner,
    // 2026-11-10)
    function onFix(fix, { complete = true } = {}) {
      const pos = { lat: fix.coords.latitude, lng: fix.coords.longitude, accuracy: fix.coords.accuracy };
      const quality = rules.readingQuality(pos.accuracy, h3);
      const first = !s.best;
      s.best = pos;
      s.quality = quality;
      if (s.status !== "watching") s.status = s.watchId !== null ? "watching" : "idle";
      const centre = s.wantsCentre;
      s.wantsCentre = false;
      if (appleLocation) saidNo.set(false);
      // a reading means location is allowed: the Share button has done its job
      app.hideShare();
      app.onReading(pos, { first, centre });
      // a REMEMBERED reading handed back — not where you are now; it still
      // moves the dot. iPhone/iPad: Apple — Core Location "sometimes
      // returns cached events … check the timestamp", its sample throwing
      // away events over 15 s old; WebKit passes CLLocation's own time, the
      // phone's clock, as Date.now is (round AZ2 review, 2026-12-07: a
      // form opened after unlocking sent home as her pickup). Android: one
      // no newer than the last before the page hid (round AY). No time
      // given: taken as before
      const stamp = typeof fix.timestamp === "number" ? fix.timestamp : null;
      const remembered =
        stamp !== null &&
        (appleLocation ? now() - stamp > APPLE_FRESH_MS : s.staleUpTo !== null && stamp <= s.staleUpTo);
      if (stamp !== null && (s.lastStamp === null || stamp > s.lastStamp)) s.lastStamp = stamp;
      const live = complete && !remembered;
      if (quality === "good") {
        s.trusted = true;
        // (live: the watch's own readings only — a one-time lookup may hand
        // back one up to 60 s old, and arriving after the watch started it
        // passed as live: round AR1/AR4 review, 2026-12-07)
        if (live) s.goodAt = now();
        // (…nor, once the watch has answered, replace where you are: a
        // lookup's may be remembered — the request's exact pickup is the
        // watch's: round AU2 review, 2026-12-07)
        if (live || (!remembered && !liveFix())) app.onGood(pos);
        if (live) completePending();
      }
      app.redrawBanner();
      app.refresh();
    }

    function onError(err, ctx = context()) {
      if (err.code === 1) {
        // blocked: nothing is ever coming. Trust is revoked (nothing is
        // sent: the server drops a silent car within 3 min), waiting taps
        // are cancelled, and the steps to allow it again are shown.
        s.status = "denied";
        if (appleLocation) saidNo.set(true);
        s.trusted = false;
        app.onTrustLost();
        stop();
        // no tap can ask again: the "Share your location" button goes (it
        // stayed beside these steps in a ride — owner, 2026-10-30)
        app.hideShare();
        pending.online = pending.hand = false;
        if (needed()) s.toldBlocked = true;
        app.message(message({ status: "denied", context: ctx }));
        // what the browser's check says now: if it later turns "allowed",
        // the phone's Location was switched back on (recheckDenied)
        s.deniedPerm = null;
        permission().then((p) => {
          s.permission = p;
          if (s.status === "denied") s.deniedPerm = p;
        });
      } else if (err.code === 2) {
        // location off for the whole device, or no signal at all
        s.status = "unavailable";
        if (pending.online || pending.hand || ctx !== "locate" || s.wantsCentre)
          app.message(message({ status: "unavailable", context: ctx }));
      }
      // 3 (timeout): no reading YET — a watch keeps trying by itself. (A
      // message shown above stays up: no redraw over it.)
      else app.redrawBanner();
      app.refresh();
    }

    function startWatch() {
      if (s.watchId !== null || !geolocation) return;
      s.status = "watching";
      s.watchStartedAt = now();
      s.askedAt = now();
      // (what this watch knows starts empty: an earlier watch's poor reading
      // made "only approximate" 15 s on with nothing since — a question
      // left unanswered; review round 3, 2026-12-10)
      s.quality = null;
      notePermission();
      s.watchId = geolocation.watchPosition(onFix, (e) => onError(e), WATCH_OPTIONS);
    }

    function stop() {
      if (s.watchId !== null) geolocation.clearWatch(s.watchId);
      s.watchId = null;
      if (s.status === "watching") s.status = "idle";
    }

    // a one-time lookup: ◎, and the check at "Request ride" (asks on the
    // tap, so a ride that starts later — a server message, not a tap —
    // finds location already allowed)
    function locateOnce(ctx, { quiet = false } = {}) {
      if (!geolocation) return;
      // the live watch already knows — a ◎ tap answered at once: over
      // (round SJ review: the app holds "blocked / off" while a request
      // waits unless it answers a tap still out)
      if (s.watchId !== null && s.best) {
        if (ctx === "locate" && !quiet && app.tapAnswered) app.tapAnswered();
        return;
      }
      s.askedAt = s.askedAt || now();
      geolocation.getCurrentPosition(
        (fix) => {
          onFix(fix, { complete: false });
          if (ctx !== "locate" && s.quality === "approximate")
            app.message(message({ status: "searching", quality: "approximate", context: ctx }));
        },
        (e) => {
          // (the request form's check, "no signal yet" (code 2): nothing said
          // — its live GPS keeps searching and its Send waits, saying so; a
          // "Location is off on this device" banner was false indoors:
          // round AU4 review, 2026-12-07)
          if (ctx === "request" && e.code === 2) return;
          if (!quiet) onError(e, ctx);
          // the ◎ tap's OWN request failed (refused, timed out, location off): the
          // tap is over — a reading coming later (✋ up, going online, a
          // watch) is not its answer, so it isn't centred as one (owner,
          // 2026-11-10). (The live watch timing out meanwhile — every 15 s
          // indoors — is not this tap failing: it keeps waiting.)
          if (ctx === "locate" && (e.code === 1 || e.code === 2 || e.code === 3)) s.wantsCentre = false;
          // (…and the app told the tap is over — after any message it said:
          // app.message is queued, so this goes after it: round SJ review)
          // (the quiet look at the app's opening is no tap: its end leaves a
          // tap made meanwhile waiting for its own — round SK review)
          if (ctx === "locate" && !quiet && app.tapAnswered) queueMicrotask(() => app.tapAnswered());
        },
        { enableHighAccuracy: ctx !== "locate", maximumAge: 60000, timeout: 15000 }
      );
    }

    function needed() {
      const a = app.state();
      return rules.gpsNeeded({ mode: a.mode, online: a.online, ride: a.ride, pending, form: !!a.reqGps });
    }

    // keep the live watch running exactly while something needs it. NOT a
    // tap, so it never prompts: if location isn't known to be allowed, it
    // offers the one-tap "Share your location" — except for a shift or ride
    // already under way when the page loaded (resumeAtLoad): that starts at
    // once, button too (iPhones forget an "allow" on reload; a browser may
    // still hold its question for a tap). Not after a "no" on an iPhone: its
    // check says "ask" even then, and every refused try starts WebKit's 24
    // hours of refusing again — the button's tap asks (2026-12-30)
    async function reconcile() {
      // (a check already under way when resumeAtLoad comes: it takes the
      // resume with it — the flag lasts until a check DECIDES)
      if (s.reconciling) return;
      if (!needed()) {
        s.resuming = false;
        stop();
        app.hideShare();
        s.toldBlocked = false;
        return;
      }
      if (s.watchId !== null) return void (s.resuming = false);
      if (s.status === "denied") {
        s.resuming = false;
        return tellBlocked();
      }
      s.reconciling = true;
      const perm = await permission();
      s.reconciling = false;
      s.permission = perm;
      const resume = s.resuming;
      s.resuming = false;
      if (!needed() || s.watchId !== null) return; // moved on while asking
      const refused = appleLocation && perm !== "granted" && saidNo.get();
      if (perm === "granted" || (perm === "unknown" && !refused)) startWatch();
      else if (perm === "denied") {
        s.status = "denied";
        // (the check's own "denied" counts too: recheckDenied — round AW)
        s.deniedPerm = "denied";
        tellBlocked();
      } else {
        if (resume && !refused) startWatch();
        app.showShare(
          app.state().ride ? t("📍 Share your location so your ride partner can find you") : t("📍 Share your location")
        );
      }
    }

    // blocked already (no tap can prompt again): say so once for what
    // needs location now
    function tellBlocked() {
      // no tap can ask again: the "Share your location" button goes — also
      // when a re-check finds it blocked in Settings (owner, 2026-10-30)
      app.hideShare();
      if (s.toldBlocked) return;
      s.toldBlocked = true;
      app.message(message({ status: "denied", context: context() }));
    }

    // after "denied" while something needs GPS: Android Chrome says it also
    // when the PHONE's Location is off — its check "ask"/"blocked" until
    // the switch is back on (from the swipe-down panel: the page never
    // hides, so onVisible doesn't run). Once the check turns "allowed",
    // GPS starts again by itself. Not when it said "allowed" all along
    // (iPhone's Safari Websites: Never) — that would only fail again.
    // (round AV4 review, 2026-12-07)
    async function recheckDenied() {
      if (s.status !== "denied" || s.rechecking || !needed()) return;
      if (s.deniedPerm !== "prompt" && s.deniedPerm !== "denied") return;
      s.rechecking = true;
      const p = await permission();
      s.rechecking = false;
      s.permission = p;
      if (p !== "granted" || s.status !== "denied") return;
      s.deniedPerm = null;
      s.status = s.watchId !== null ? "watching" : "idle";
      s.toldBlocked = false;
      await reconcile();
      app.refresh();
    }

    function completePending() {
      if (pending.online) {
        pending.online = false;
        app.setOnline(true);
      }
      if (pending.hand) {
        pending.hand = false;
        app.setHand(true);
      }
    }

    // GO ONLINE / ✋: the tap is the intent. With a good live reading it
    // happens now; otherwise location starts and the tap completes on the
    // first good reading. A second tap while waiting cancels; turning OFF
    // never waits.
    function tap(which) {
      const a = app.state();
      const on = which === "online" ? a.online : a.handRaised;
      const set = which === "online" ? app.setOnline : app.setHand;
      if (pending[which]) {
        pending[which] = false;
        app.redrawBanner();
        app.refresh();
        return;
      }
      if (on) return set(false);
      if (liveFix()) return set(true);
      pending[which] = true;
      // the tap retries: "watching" if a watch still runs (location off keeps
      // one going, to catch the signal coming back), else "idle" — found by a
      // mutation sweep: it said "idle" with GPS still on (owner, 2026-11-05)
      if (s.status === "denied" || s.status === "unavailable") s.status = s.watchId !== null ? "watching" : "idle";
      startWatch();
      app.redrawBanner();
      app.refresh();
    }

    return {
      // open: no prompt. A returning user who already allowed it is
      // centred quietly — no prompt can appear for an allowed permission.
      async start() {
        if ((await permission()) === "granted") locateOnce("locate", { quiet: true });
      },
      tapOnline: () => tap("online"),
      tapHand: () => tap("hand"),
      // ◎: → true if it could centre right away (else it centres when the
      // reading arrives)
      tapLocate() {
        const now_ = !!s.best;
        if (!now_) s.wantsCentre = true;
        // the tap retries: "watching" if a watch still runs (location off keeps
        // one going, to catch the signal coming back), else "idle" — found by a
        // mutation sweep: it said "idle" with GPS still on (owner, 2026-11-05)
        if (s.status === "denied" || s.status === "unavailable") s.status = s.watchId !== null ? "watching" : "idle";
        locateOnce("locate");
        return now_;
      },
      // the map moved by YOU (a drag, a pinch) since a ◎ tap still waiting:
      // its reading, when it comes, isn't centred as the tap's answer
      cancelCentre() {
        s.wantsCentre = false;
      },
      // at "Request ride": checks location on the tap, never holds it up
      requestCheck: () => locateOnce("request"),
      // a tap that needs a live reading now (the request form's Send): GPS
      // on, the browser asking if it must — as GO ONLINE (round AR2, 2026-12-07)
      watchFromTap() {
        if (s.status === "denied" || s.status === "unavailable") s.status = s.watchId !== null ? "watching" : "idle";
        startWatch();
      },
      // a fresh ask INSIDE the tap: a watch started at page load may sit
      // unanswered where a browser holds its question for a tap
      shareTapped() {
        app.hideShare();
        stop();
        startWatch();
      },
      // the first load of the account's state after a page load: a shift
      // or ride already under way starts GPS at once (see reconcile)
      resumeAtLoad() {
        s.resuming = true;
        return reconcile();
      },
      cancelPending() {
        pending.online = pending.hand = false;
      },
      reconcile,
      // leaving the app while location is blocked: likely off to Settings
      onHidden() {
        s.reloadOnReturn = s.status === "denied";
        // (the watch itself stays: the browsers pause it while hidden and
        // resume it on return — WebKit's GeolocationController ("Toggle GPS
        // based on page visibility"), Chromium's visibility observer, Firefox
        // keeps it. A fresh one asked for on return made Firefox Android ask
        // again (its allow without "Remember decision" is cleared): not done —
        // owner, 2026-12-07, round BB)
        // a hidden page gets no readings (browsers pause the watch): the
        // last one stops being "where you are now" — a new one after the
        // return is live again (round AX2 review, 2026-12-07: Send sent a
        // spot 500 m back as her exact pickup)
        if (s.watchId !== null) {
          s.watchStartedAt = now() + 1;
          // (Android: a computer that hasn't moved may only hand back the
          // one it has, and it's true; iPhone/iPad: Apple's 15 s, onFix)
          if (platform === "android" && !appleLocation) s.staleUpTo = s.lastStamp;
        }
      },
      // coming back to the app: if location was blocked/off and is
      // allowed now, it just works — a quiet retry, never a prompt.
      // Back from a trip away after "blocked": the browser keeps its "no"
      // for the open page even once Settings allow it (owner's iPhone,
      // 2026-10-29) — reload once, unless something typed would go with it.
      async onVisible() {
        if (s.reloadOnReturn) {
          s.reloadOnReturn = false;
          if (app.reload && !(app.typing && app.typing())) return app.reload();
        }
        if (s.status !== "denied" && s.status !== "unavailable") return;
        if ((await permission()) !== "granted") return;
        s.status = "idle";
        app.refresh();
      },
      // every app tick: keep a waiting tap's banner current (5 s / 15 s)
      tick() {
        recheckDenied();
        if (!pending.online && !pending.hand) return;
        notePermission();
        app.redrawBanner();
      },
      // the banner while a tap waits, or null
      banner() {
        if (!pending.online && !pending.hand) return null;
        const status = s.status === "denied" || s.status === "unavailable" ? s.status : "searching";
        return (
          message({ status, quality: s.quality, waitedMs: now() - s.askedAt, context: pending.online ? "drive" : "hand" }) ||
          t("📍 Finding your location…")
        );
      },
      // on duty without a trusted reading: riders can't see you (and why)
      noFixBanner: (a) => rules.noFixBanner({ ...a, geoStatus: s.status, platform, app: browser, standalone }),
      liveFix,
      stop,
      pending,
      get best() {
        return s.best;
      },
      get status() {
        return s.status;
      },
      // the latest reading's quality: "good" | "approximate" | … | null
      get quality() {
        return s.quality;
      },
      // only rough readings (Precise Location off / Android "Approximate"):
      // what to change, for a screen that waits on a good one — else null
      // (round BD4/BC2 review, 2026-12-07: the request form said "try
      // again", which could never work)
      approximateMessage(context) {
        return s.quality === "approximate" ? message({ status: "searching", quality: "approximate", waitedMs: 0, context }) : null;
      },
      // the browser's own answer, as last read: "denied" is a real block; a
      // code 1 with "prompt" is a question only dismissed (round AU2)
      get permission() {
        return s.permission;
      },
    };
  }

  return { create, WATCH_OPTIONS };
});
