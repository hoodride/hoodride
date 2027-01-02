# Hood Ride — Architecture

> Neighborhood p2p rides as a PWA. Chat-first, $0-cost-first, privacy-first.
> This doc captures every design decision made during initial design (Oct 2026).
> The frontend (mock-driven) is built; the backend described here is not yet.

## Product model

- **One account, two modes:** 🚶 Riding / 🚗 Driving — a toggle, not separate account types.
  Mode switching locks during an active ride/request.
- **Chat-first:** the conversation replaces Uber's machinery. Destination, pickup detail,
  negotiation — humans typing, not forms. No geocoding, no routing engine, no fare engine,
  no destination field, no phone verification. Deliberately cut, keep it that way.
- **Deliberate cost ceiling:** no service that charges per use, ever.
  - Map tiles: OpenFreeMap (free, no key) + MapLibre GL JS
  - Turn-by-turn: Google Maps **deep link** (just a URL, driver's own app does the nav)
  - Login: Google/Facebook OAuth (free to register)
  - Name and photo come ONLY from the sign-in provider (owner's choice,
    2026-10-26): not changeable in Hood Ride — Google/Facebook own and
    moderate them; a change there arrives at the next sign-in. Strangers see
    a FIRST name only (`Accounts.first_name/2`: Google `given_name`, else the
    full name's first word, else "Neighbor" — never the email; controls and
    format characters dropped, NFC, ≤ 30 graphemes); the full name isn't
    stored. No photo → 🙂. Settings: your photo top left opens a drawer from
    the left (sign out at its bottom, blocked during a ride or request).
  - **Privacy** (2026-10-26, owner: operator "Hood Ride", USA, 18+,
    contact@hoodride.app): `/privacy` (priv/static/privacy.html, public, linked
    from the login screen — Google's "home page" — and the drawer; CalOPPA's
    Do Not Track + no third-party tracking; effective date). COLLECT LESS: no
    email (Google `openid profile`; column dropped); prod logs no request
    lines (`:request_log false`); journald 14 days at most, in daily files
    (MaxRetentionSec=13day: a daily file goes once its oldest line is over
    13 days old, and the cleanup runs at least daily, at each rotation — no
    line stays much past 14 days: review rounds 20/22)
    (deploy/journald-hoodride.conf — MaxRetentionSec is off by default and
    files span a month). **Delete account** (`Hoodride.AccountDeletion`,
    `POST /api/account/delete {confirm}`; a small link under Sign out, beside
    Privacy Policy, then a confirm step — Sign out itself has none, owner's
    choice: reversible):
    refused (409) in a ride or with your own request waiting; else SHUT
    DOWN first (2026-11-19): signed out (its sign-ins deleted), its
    connections closed and waited for, off the map (waited for, up to 5 s
    — going offline declines incoming requests, riders told); THEN the
    account's row deleted (its blocks with it); then shut down again (a
    sign-in made just before), its blocks forgotten in memory, chats closed
    (partner told), presence + session stamp forgotten, every device
    disconnected, session dropped. A failed erase leaves the account intact
    but signed out and offline (owner's choice: before, the row went first
    and someone it blocked could see its car in between). Signing in
    again = a new account. 12 + 8 tests, 16 mutants; Chrome by measurement;
    systemd test 26/26 (journald settings live, no request lines). A
    lawyer's review before a public launch.
  - Hosting: one small VPS (~$5/mo) is the only recurring cost

## Stack

- **Frontend:** plain HTML/CSS/JS PWA. No framework, no build step. Files: `index.html`,
  `styles.css`, `app.js`, `manifest.json`, `sw.js`, `icon.svg`.
- **Backend (to build):** Elixir / Phoenix. Channels for realtime, Presence for who's-online,
  ETS for all live state, **SQLite for users only** (via Ecto / `ecto_sqlite3`;
  Postgres migration = adapter swap if ever needed). DECIDED 2026-10-21:
  successor is Postgres (not Mongo — Ecto first-class, data is relational).
  Triggers, not timeline: deploy friction, a write-bearing durable feature
  (e.g. ratings), or observed lock contention. Until then SQLite's whole-file
  write lock is irrelevant by design: the pen comes out only at login (upsert);
  rehydration and all profile traffic are WAL snapshot READS (lock-free);
  every hot path lives in ETS and never touches the database at all.
- Pure web app — **no app stores, no Capacitor** (owner's call). Consequence: no background
  GPS. Mitigations: wake lock on the map screen (dash-mount pattern), honest stale markers
  ("last seen Xm ago"), chat covers the gaps. Browser WONTFIX — not solvable in pure web.

## Core flows

```
rider:   browse → (optional ✋ broadcast) → chat → REQUEST → wait → ride → end
driver:  offline → GO ONLINE → see demand (cells) → chat → ACCEPT/DECLINE → ride → end
```

- Rider-initiated: tap a driver's car on the map → card → message → request.
- Driver-initiated: tap a ✋ on the map → card → message → rider answers *by requesting*.
- **The rider always creates the request; the driver only answers it.** A driver can invite,
  never commit a rider. (Symmetric powers, asymmetric commitment.)
- Pickup point = rider's live GPS dot, **or the 📍 pin if set** (pin wins, including for the
  Navigate deep link). Pin is set after connecting, optional, movable, and removable:
  tapping your own pin clears it (SHIPPED 2026-10-21 — the clear_pin wire event the
  protocol cross-check found orphaned), reverting the driver to your live dot.
  Rider-only authority both ways (set and clear), server-enforced.
- **TLS terminates at the reverse proxy** (deploy decision, not an omission —
  Sobelow's Config.HTTPS finding is this pattern): the app serves HTTP behind
  Caddy/nginx on the VPS; prod.exs already has the matching force_ssl +
  x_forwarded_proto rewrite + HSTS.
- Driver navigation: `google.com/maps/dir/?api=1&destination=lat,lng` deep link.
  While the driver is in Google Maps their socket is dead — this is normal, see Presence.

## Request lifecycle (the one real state machine)

```
requested ──→ accepted   (becomes the ride)
          ──→ declined   (by driver)
          ──→ cancelled  (by rider)
          ──→ ended      (sweeper: the rider gone past the presence grace)
```

- **No timer (owner, 2026-12-04).** A request ends the way a chat does:
  answered, cancelled, a block, End chat (owner, 2026-12-08 —
  `Requests.end_with_chat`: the driver ending it declines it, the rider told
  as by his Decline — ended before the chat, as a block's. The rider's app
  shows no End chat while her request waits: Cancel withdraws it, one button
  (owner (a), 2026-12-09); the server's rider half — withdrawn, he's told as
  by her Cancel — is a safeguard for an older app; journey `requestblocked`
  checks End chat shown before the request and hidden while it waits), a
  sign-out, or either person gone past the 5-minute presence grace — the
  driver's side by the grace-reap below, the rider's by
  `Sweeper.end_requests_of_gone_riders` (asked again just before each one
  ends: they may be back). Until then a request unanswered for 5
  minutes expired, however long both people were still there. The rider is
  told the fact ("Your ride request ended"), never "expired".
  (`request_repair_after_ms` is only the repair pass's patience with a
  request's leftovers.)
- **End chat's order on the server** (rounds SL–SR, 2026-12-09;
  UserChannel `end_chat`, `cancel_accept_race_test.exs`): ride partners →
  "in_ride"; no chat on the server → "none" (nothing ended, a request left
  alone); else any request between the two ended first (no Accept can take
  it after); then a wait — `Requests.accepts_settled?/2`, up to the
  Cancel's `accept_wait_ms` (5 s) — for an Accept between THESE two that
  took it already (the Accept's mark carries its driver: one with someone
  else isn't waited for); a ride started → "in_ride" (the app says nothing:
  the ride arrives, its chat kept); still at work after the wait → "busy"
  (the app: "Couldn't end the chat — try again"); else the request ended
  once more (a failed Accept puts it back) and the chat ended → ok, or
  "none" if the chat was gone meanwhile. The driver ending it with her
  request waiting: she's told "Driver can't take this one — try another"
  (the decline, sent first) and the chat's close right after says nothing
  over it (round SQ) — only End chat's own decline (the server's
  `with_chat_end: true`); a Decline he tapped, then End chat: "{name}
  ended the chat" said (round SR; journey `endchatdecline`, both).

- **Details (owner, 2026-12-04; `Hoodride.RequestDetails`).** A request
  carries a pickup — a spot picked on the map, or "Current location": her
  exact live reading at Send (`live: true`, owner 2026-12-07) with her map
  block and its centre (`area`, the trip's length before Accept measured
  from it), the driver given only the block until Accept (a pickup
  address typed with no pin: the words are the pickup — only her block
  is sent, `live: false`; owner 2026-12-08) —
  an optional typed pickup address, the destination's typed address
  (required — its pin optional), a note (100, counted as X counts) and an
  optional amount (empty or 0: a free ride; no geocoding anywhere). Kept in
  memory only (`:request_details`, keyed by the exact request
  `{rider, driver, ts}`, written first-come before the request row — a
  refused second request never touches the waiting one's). Before Accept
  the driver gets the preview: the typed addresses, the pickup's block
  (~170 m) and the destination's (when its pin was set), the trip's
  straight-line length rounded to 100 m, note and amount — never an exact
  point. Each typed address has a "Copy" beside it, in sight (owner,
  2026-12-09 — the standard: a copy control next to the text; the phone
  number's own "Copy" look, accent text; it says "Copied ✓" itself; a tap
  on the address copies too) — in the request card, the ride's card and
  Trips (`copyableAddress`). On Accept the exact details go to the
  ride (`Rides` state `:trip`); a chosen pickup becomes the 📍 meeting
  pin. Navigate to pickup: the pin → the rider's live position → where she
  was at Send ("Current location", `live`; said so — her phone locked, no
  live position yet: owner, 2026-12-07) → the typed pickup address as a map
  search; after "I'm here": the destination (pin,
  else its address as a search). Protocol 6; a page from before sends no
  details and is taken as before, for one release. Each page's protocol is
  noted on its user-channel join by the page that stays (`Requests.note_protocol`,
  `:client_protocols`; no version sent: noted as an old page). Kept through a
  dropped socket; gone when that page is told it moved (its own note only)
  or once the person is gone past the grace (the sweeper's
  `forget_gone_protocols`). A request WITH details to a driver whose
  page is older than 6 is refused as "unavailable" — it couldn't show them,
  and the rider's form says the driver sees them (owner, 2026-12-05).

- State lives **on the request object**, never on a person. Driver has no "request_pending"
  state — requests pile up independently in the inbox; one resolving touches nothing else.
- Driver states: `offline → online → in-ride`. Rider is bound 1:1 to their single open
  request (no double-booking — enforced server-side: one non-terminal request per rider).
- Every transition is precondition-checked (race: rider-cancel vs driver-accept):
  in-memory equivalent of `UPDATE ... WHERE status='requested'`, or a per-ride
  GenServer serializing all mutations. First action wins, the loser gets told.
- **Chats survive requests.** Cancel/decline resolves the request; the conversation and its
  history remain, and the Request/Accept buttons simply reflect current request state.
  The other way round, no: a request never outlives its chat — End chat ends it too
  (owner, 2026-12-08).
  Re-requesting after decline is allowed (anti-pester cooldown only if real usage demands;
  block/mute is the real abuse lever, future).
- Every state has an exit, for both people: ✋ toggle-off, Cancel request (rider),
  Decline (driver), End ride (either).
- **Unavailable driver = nobody waits (SHIPPED 2026-10-21).** A driver who goes
  offline, is grace-reaped, or enters a ride instantly declines ALL pending
  requests aimed at them (single choke point: `Geo.driver_offline`, which ride
  start already routes through). The `:busy` accept paths decline-with-notice
  instead of reinserting, so no request can race back in. `driver_busy` blocks
  new requests; this rule clears pre-existing ones. Riders are notified via the
  normal `request_declined` and re-shop immediately — no one waits on a
  driver who can't come.
- Arrival is driver-declared (auto when their GPS nears the pin/rider, or the
  "I'm here" button), announced to both phones, survives rehydration.
- **Ending a ride (any path: End ride, abandonment) leaves the driver OFFLINE.**
  Reappearing on the browse map is an explicit GO ONLINE tap once the actual
  trip is over — the app never guesses when the drive finished. (The "ride" in
  Hood Ride is pickup coordination; the app's job ends at the curb.)

## Visibility & privacy model

1. **Invisible by default.** Browsing broadcasts nothing, for anyone.
2. **Visibility follows intent.** Driver: GO ONLINE = car visible to riders.
   Rider: ✋ Need a ride = anonymous demand marker visible to online drivers.
   Both instantly revocable.
3. **Staged disclosure**, matched to commitment:
   - ✋ on map → ALL online drivers see: approximate location only (cell-fuzzed), no identity
   - 🚗 on map → ALL riders watching see the same: its block (spot) only, no identity
     (since 2026-10-24; before, every car carried name, photo and exact GPS)
   - tap a marker → THAT person sees: name + photo (card)
   - accepted ride → YOUR ride partner only: exact live GPS + pin
4. **Live tracking is mutual and ride-scoped only.** Never ambient. Exact positions travel
   only inside an accepted ride's private channel. The ride keeps each person's LAST
   position — in its own process's memory, for the ride only — so a partner whose app
   reloads sees them at once; never on disk, never in `Rides.get`/`/api/state`, hidden
   from crash reports, filtered from every log line, gone when the ride ends (the app
   drops it then too). Retention to state in the privacy policy: "until the ride ends".
5. **Nothing is remembered** (see Ephemerality). No trip history, no chat archive,
   no movement logs. Only accounts persist.
6. **The server enforces all of it** (SHIPPED 2026-10-23, below). Hiding
   something in the app is not privacy: anything on the wire can be read.

### Who receives what (server-enforced, 2026-10-23)

Before this, every map watcher received BOTH layers (cars with name, photo
and exact position, AND raised hands) and both counts; the app only hid what
the user's mode shouldn't show. Anyone reading their own websocket saw other
riders' hands and rival drivers' positions. Now the server sends each client
only what its **server-derived role** (`Hoodride.Roles`) allows:

| Role (precedence top-down) | How the server knows | Receives from the map |
|---|---|---|
| **in a ride** (any seat, even `:pending`) | a row in `rides_by_user` | nothing |
| **online driver** | their car row in `geo_drivers` | raised hands + hand counts |
| **viewer** (everyone else) | — | cars + car counts |

- **One topic per layer.** `geo:d:<cell>` (cars), `geo:h:<cell>` (hands),
  `agg:d:<cell>` (car counts), `agg:h:<cell>` (hand counts). The client still
  sends cells; the WorldChannel decides which layer's topics it holds.
- **Snapshots carry one layer**: a viewer's cell snapshot has `drivers` only
  (no `hands` key at all), an online driver's `hands` only; counts likewise.
- **A count update carries only the side that changed.** Sending the other
  side too, even unchanged, would tell riders WHEN hands come and go (a
  timing leak). `shift_agg` knows which side moved; the recount's heal
  compares sides; an emptied hex publishes 0 to the side that emptied.
- **Role changes**: every change point pings `role:<user>` AFTER its write —
  a car's first row, a car leaving (`offline_core`: the button, a mode flip,
  a driver raising a hand, a sweep reap, a ride start), a seat claim and its
  error path, freed seats, the sweeper's orphan-seat reclaim. The ping
  carries nothing; the WorldChannel re-derives, drops every topic the new
  role may not hold, and pushes `role`. It subscribes nothing itself: the
  app clears the layer it lost (its `*_left` events will never come) and
  resyncs the same wish, and the ordinary reconcile, under the ordinary
  sync budget, brings the new layer. (A server-pushed snapshot would bypass
  that budget: ~2x the abuse cost of a sync.)
- **The live role is checked on every forwarded message** (two ETS
  lookups), so a broadcast queued in the mailbox before a role ping is still
  dropped. Every sync re-derives the role too, so a lost ping heals on the
  next sync (the app resyncs at least every ~60 s). The join reply carries
  the role, so the app can re-send a `driver_offline` the rate limit dropped.
- **Reveal**: a ✋ and a 🚗 are anonymous (id, cell, spot). Who it is comes
  from the WorldChannel's `reveal`, answered only for the role that receives
  that marker (an online driver for hands, a viewer for cars), and only
  while its channel is receiving that marker's hex (it's on their screen).
  Everything else gets the same `unavailable`. There is no profile lookup by
  id anywhere (`/api/users/:id` was deleted: it answered any id for any
  logged-in user, OWASP API1). Unknown `/api/` paths answer a JSON 404.
- **Cold contact** (no chat, no open request): you can only reach someone on
  YOUR screen, a car in a hex your map receives cars for, or (as an online
  driver) a hand in a hex it receives hands for. One rule for messages and
  requests (`HoodrideWeb.Reach`): the user channel asks the map channel on the
  SAME socket (one call, only for cold contacts; no answer → refused). Every
  refusal is `unavailable`, a missing id included (no existence oracle);
  `out_of_view` only when a viewer tries a car that is online but off
  screen. So drivers can't cold-contact drivers, and mid-ride nobody new.
  Before: message any id → a conversation exists → reload → `/api/state`
  returned that stranger's name and photo.
- **Ride chat at ride start**: `Ride.init` opens the pair's conversation
  (empty) before `ride_started` is broadcast, so the first mid-ride message
  is never a cold contact and a silent ride stays reachable afterwards
  (until the room empties, like any chat: both offline past grace means
  gone, by the owner's call). The app keeps server-backed empty chats.
- **Positions only while the ride lives**: the ride channel relays `pos`
  only from a user still holding a seat in that ride, and closes itself
  after pushing `ended`. A ride that crashes says `ended` from `terminate`
  (not on normal stops, which already said it); a killed one gets it from
  the sweeper's seat reclaim, once per ride. **A join racing the end:**
  Phoenix subscribes a channel only after `join/3` returns, so an `ended`
  in between reached nobody and the join succeeded onto a dead ride (found
  by the monster test). Every end frees the seats before it broadcasts, so
  the ride channel re-checks the seat once subscribed (`:confirm_seat`):
  still this ride → `ended` is still to come; otherwise it says `ended`
  itself. Tests: `ride_join_race_test.exs` (incl. a real race that fails on
  the old code; 4 mutants).
  **A position racing the end (2026-10-25):** the sender's seat check and
  the end aren't ordered, and Phoenix delivers a plain broadcast straight to
  the connection while `ended` goes through the channel, so a position sent
  at the moment of the end could land after `ended` (the mega monster). The
  ride channel intercepts `peer_pos` and pushes it only while the RECEIVER
  still holds a seat in this ride. `ride_pos_after_end_test.exs`, 4 mutants.
  **The last position, handed to a partner who rejoins (2026-10-25).** Positions
  were only relayed: a partner whose app reloaded saw nobody until the other
  phone's next send (up to ~24 s standing still at the pickup), and Navigate
  had no exact target. Now (the late-joiner last-value pattern: MQTT retained
  messages, RTI's last-value cache): `pos` is STORED in the ride process
  (`Rides.position/3`, synchronous) THEN relayed, and `:confirm_seat` — after
  the subscribe — pushes the partner's last one with `age_ms` (server steady
  clock). Stored before relayed + handed over after subscribing = never an
  older one after a newer one. Privacy, each tested: kept in a
  `Hoodride.Rides.Positions` wrapper that inspects as `#Positions<redacted>`
  (a crash report printed the WHOLE state in a stack trace — `format_status`
  can't reach it, and the sensitive flag didn't hide it: found by the test);
  `format_status/1` redacts state, message and sys log; the process turns
  sensitive at the end of start-up (positions never exist before, and
  start-up stays traceable); catch-all callbacks, so no message can crash it
  with its arguments printed; `config :phoenix, :filter_parameters` adds
  lat/lng (Phoenix logs every channel message's params at :debug — positions
  were in the dev log). App (`ridepos.js`): a position is FRESH under 2 × the
  longest heartbeat (48 s; presence systems call someone gone after ~two
  missed beats, PubNub heartbeat = timeout/2 − 1); stale → "last seen N min
  ago" in the banner, the peer card and on Navigate, and auto-arrival only
  aims at the pin or a FRESH exact position; every ride (re)join resets the
  send rule. Tests: ride_position_memory_test (15), ridepos.test (6), 17
  mutants; the monster checks every (re)join gets the hand-over first and
  within a tick (202 in a small run); Chrome: reload → marker in 0.8 s with
  the driver silent, "last seen 1 min ago" past 48 s, nothing exact after
  the end, `[FILTERED]` in the dev log.
  **Known limit — Navigate freezes the driver:** opening Google Maps puts
  Hood Ride in the background, and a backgrounded web app gets no GPS (iOS
  has no background location for web apps; W3C discussions confirm), so the
  rider's map holds the driver's last position — now honestly "last seen".
  Only a native app could keep sending.
- **Random user ids** (`Accounts.random_id`): every map payload carries an
  id, and sequential ids told anyone how many users exist and how fast that
  grows. Random integers in (2^32, 2^53): JS-exact, never meeting small test
  fixture ids. A taken id retries; a parallel first login of the same
  person returns that person (that race used to crash dev_login with a 500).
- **The service worker caches only our own files**, never `/api/` or
  `/auth/` (`/api/state` held every message text and the email — now
  previews, with the texts in `/api/chat`; cached, it
  outlived logout). The address is read as the server reads it — each part
  percent-decoded, doubled slashes squashed — so `/%61pi/state` or
  `//api/state` is `/api/` too (round 40). And whatever the address, an
  answer marked `no-store` is never saved (RFC 9111 §5.2.2.5): every `/api`
  answer is (the Router's `:no_store`, first in `:api` and `:chat_api`, so
  a refusal carries it too — OWASP REST Security cheat sheet). `private`
  is NOT skipped: it keeps an answer out of shared caches only (§5.2.2.7)
  — this copy is the person's own — and every page carries it (Plug's
  default), so skipping it kept the app from opening offline (round 41). Other sites (map tiles, style) are left to the browser's
  HTTP cache. MapLibre is vendored (npm sha512 verified) so the offline
  shell is complete without a CDN.
- **Versioned file addresses (2026-10-28, deploy day).** Behind Cloudflare,
  Plug.Static's plain `public` became "keep 4 hours" (edge and browser), so a
  new page could run old scripts. Now the standard cache busting (MDN, web.dev):
  `PageController` stamps the page and `sw.js` with `app.js?vsn=<sha256 of the
  file, 12 hex>` (`HoodrideWeb.StaticVersions`, fixed at boot in prod) — a
  year, `immutable` (Plug.Static's `?vsn=` answer); an unchanged file keeps
  its address across deploys. Anything unversioned is `no-cache` + ETag (a
  304). A `vsn` that isn't the file's current one (an old page after a
  deploy) is answered as unversioned, never kept a year under that name.
  The offline cache stores the same versioned addresses (offline, only an
  exact match is found). Tests: `static_versions_test.exs` (4 mutants).
- **Content-Security-Policy (2026-10-28).** The second lock against injected
  code (OWASP CSP cheat sheet, web.dev "strict CSP"): `HoodrideWeb.CSP` —
  scripts and styles `'self'` only (the pages have NO inline scripts, styles
  or handlers, `csp_test.exs` keeps it so; Google's nonces are for pages with
  inline or other sites' scripts, so `'self'` is OWASP's tighter baseline
  here) — plus `https://static.cloudflareinsights.com`, Cloudflare Web
  Analytics' beacon, which Cloudflare injects (owner's pick: visit counts, no
  cookies; named in the privacy policy; its data goes to our own
  `/cdn-cgi/rum`), connections to Hood Ride + its socket by name + tiles.openfreemap.org,
  pictures `'self' data: blob:`, workers `'self' blob:` (the offline service
  worker AND MapLibre's — `'self'` was missing at first; Chrome refused sw.js),
  no plugins, no `<base>`, forms to us, never framed. The privacy page's
  `<style>` moved to `privacy.css`. Rollout: prod REPORT-ONLY first
  (`config :hoodride, :csp_report_only` in prod.exs; `frame-ancestors`
  enforced throughout), violations to `/api/csp-report`, logged as rule +
  site only (`journalctl -u hoodride | grep csp:`), then delete the line to
  enforce. Dev and tests enforce. 5 mutants. ENFORCED in prod since
  2026-10-28. REPORTING OFF since 2026-10-29 (`config :hoodride,
  :csp_reporting`, default false: no report lines, `/api/csp-report` 404):
  ~30 reports per page from Brave Shields' injected styles, and the
  receiver's body read answered on the stale conn — Bandit then drained
  the "unread" body from the tunnel connection, eating the next request
  (fixed; `keepalive_test.exs`, a real Bandit socket). Its one real catch,
  Cloudflare injecting scripts, is now `deploy/cloudflare_check.sh` (run by
  deploy.sh: our page via the socket vs Cloudflare's copy; known additions
  in `cloudflare_expected.txt`). Back on only with flood protection.
- **Update after deploy (2026-10-25).** A single-page app never navigates,
  so a page left open keeps running old code after a deploy. The server
  fingerprints the app files at boot (`HoodrideWeb.Build`: names + contents
  of everything served, sha256 → 12 hex) — nobody bumps it, and a restart
  with nothing changed is the same build. `PageController` serves the page
  stamped with it (`<meta name="hoodride-build">`, for `/` and `/index.html`)
  and `sw.js` with its cache named after it (no hand-bumped "hoodride-vNN";
  `no-cache` so the browser finds updates). The world join reply carries
  `build`; on every (re)join, `visibilitychange` and a back/forward-cache
  `pageshow`, the app compares (rules: `update.js`): hidden and idle →
  reload silently; on screen, or busy (ride, request, ✋, shift, a typed
  message) → "Update available — tap to reload". Best practice per
  Chrome's Workbox guide, LiveView static tracking and common SPA practice:
  never yank a page someone is using. The wire `PROTOCOL` stays hand-set (a
  judgement: "old apps can no longer talk to this server"); a test holds
  app.js and `WorldChannel.protocol()` equal. `Plug.Static`'s dev-only
  `raise_on_missing_only` is off (it raised on the stamped files); a file
  missing from `static_paths` is caught by `static_files_test.exs`.
  Chrome-verified with real restarts: on screen → button, page untouched;
  hidden → silent reload onto the new build, old cache wiped.
  **A second way to hear of a new build (2026-10-25):** the build came only
  through the socket, so a tab that CAN'T connect never learned of one and
  retried forever — exactly the deploys that change how connecting works
  (the login lockdown refused pre-lockdown tokens; such tabs needed a manual
  reload). `/api/socket_token`, which the app calls after a failed connect
  (≤ once a minute), now returns `build` too, and the app runs the same
  `checkForUpdate`. Test: the reply's build equals the join reply's (one
  mutant). Chrome: a tab whose socket could never connect showed "Update
  available" within 35 s of a build change; the tap reloaded it onto it.
  Tabs from before this change still need one manual reload.
  **Prod prepares the stamped page, sw.js, the not-found page and the
  manifest's base (round 46) once, at start-up**
  (`config :hoodride, :prepare_pages_at_boot` in prod.exs →
  `PageController.prepare/1` from `Application.start`, kept in
  `persistent_term` beside the build): the running server serves exactly the
  version it started with — files changed under it (a deploy copying files
  before the restart) could otherwise go out as NEW code under the OLD build
  tag. Dev keeps reading per request, so edits to index.html/sw.js show on a
  reload. Tests: prepared copy served (with the build), disk path when off,
  the config switch; 4 mutants. The start-up call itself can't be unit-tested
  (the app starts once per run, switch off) — proven live instead: `elixir
  --erl "-hoodride prepare_pages_at_boot true" -S mix run -e …` reports it
  prepared; with the call removed it doesn't.
- **Cars travel like hands (2026-10-24).** On the browse map a car is
  `{id, cell, spot}`: `spot` is the res-9 hex (~block) its driver's app
  chose, the same fuzz as a ✋. No exact position and no name or photo
  reach the server's car row or any rider; the name comes only from
  `reveal`, and exact GPS only on the ride channel. Before: every update
  carried name, photo and exact GPS to everyone watching the hex, so a
  script could log faces and routines (the NDSS 2019 nearby-cars study
  found drivers' homes on 20 ride-hailing apps this way).
  - **Snapped, never jittered.** Random noise averages out over many
    updates; a fixed grid gives nothing to average.
  - **Sticky spot (hysteresis), in the app** (`sendfilter.js`
    `stickySpot`). A plain "the hex I'm in" leaks at edges: a phone parked
    on a border flip-flops and pins itself to the line (to a corner,
    between three). The spot moves only when the new hex's centre is closer
    than the current one's by more than 2 × the fix's accuracy (a fix off
    by r can shift that difference by 2r), r capped at half H3's average
    edge so a poor indoor fix can't freeze a moving car. The last spot is
    remembered on the device per user (cleared on logout; storage access
    guarded), so a home on an edge shows in the same block every day. Only
    the spot is sent: the SERVER derives the cell and count parents from it
    (Hoodride.H3 — one chain, so none of them can flap at its own edges, and
    nobody can claim areas they aren't in; step 5, 2026-11-13).
  - **Announced only on change.** A car's update is broadcast only when its
    spot or cell changes; a parked car's ~20 s heartbeat just refreshes
    `vouched_at` (the frozen-driver reap still works) and tells nobody
    anything. Far fewer broadcasts, too.
  - **"Location is blocked" (2026-10-29, owner's iPhone in Brave).** Every
    phone has two layers — the phone lets the BROWSER APP use location
    (iPhone: Settings › Privacy & Security › Location Services › the app;
    Android: Settings › Apps › the app › Permissions › Location), then the
    browser lets the SITE. With layer 1 at "Never" no prompt can appear: the
    page gets an instant "denied". So the banner names THE browser
    (`HoodSendFilter.browserOf`: CriOS/FxiOS/EdgiOS/"Brave"/navigator.brave,
    Instagram, Facebook; SamsungBrowser/EdgA/Firefox; named only when it
    says so — a Safari-looking iPhone gets "Safari Websites (or your
    browser's name…)"), adds Precise Location (one block needs it; Chrome
    on Android asks Precise/Approximate per site since May 2026 — undone
    with Reset permissions), and WRAPS (it was one line, cut with "…"
    exactly where the steps were). The browser keeps its "no" for the open
    page even after Settings allow it, so coming back after a "blocked"
    reloads once, quietly (`locator.js` onHidden/onVisible). Never while
    something typed would go with it (a form open, a place being picked —
    unsent chat text no longer holds it: it crosses the reload, round AM4).
    Her KEPT trip (the request form closed) doesn't hold it: it crosses the
    reload in this tab (`HoodSession.noteTrip`/`takeTrip`, sessionStorage),
    read and deleted the moment the page starts (owner "C", 2026-12-06 —
    held for her trip, location stayed blocked; then a pill offering the
    reload kept breaking: gone on the next screen update, over the form's
    Send — rounds AB/AC/AD). The reload that asks for new Terms
    (`refusedReload("terms")`) hands it across the same way (round AI4),
    with her unsent chat text (by person — she can't send it before
    agreeing), and so does her tap on "Update available"; all through ONE
    helper, `reloadKeepingTrip` (round AJ2 listed every reload). A
    signed-out reload never does — not into another sign-in. Each hand-over
    carries her account and is put back only into it (a second tab signed
    in as someone else: round AL); a chat draft carries the person's name
    (a first message's chat is only on her phone: unknown after the
    reload), waits until her chats are known — counted as in progress
    meanwhile — and goes back as a chat the server may have (its page, or
    its opening, brings its history; one the server hasn't becomes a new
    chat — round AM2; with every chat already here, a missing one is made
    as her phone's own). The chat on screen (or the chat list) crosses
    too and opens again after (`HoodSession.noteOpenChat`/`takeOpenChat`
    — Chrome's Page Lifecycle guide: save the view state in
    sessionStorage when hidden, restore it after; later list #15,
    2026-12-10; journey formsupdate). The first load asks for that chat
    in full (`open_peer`, as a reconnect does), so one past the first
    page of chats comes back with its person; one that ended meanwhile
    isn't in the answer and stays ended. The demo never takes them. The car,
    payment and phone forms all count as "a form open" for the quiet
    reloads (busyView, typing). No link can open Settings: iOS refuses
    prefs:/App-Prefs: from the web, Chrome refuses non-BROWSABLE intents.
  - **A website's "Don't Allow" on an iPhone (2026-12-30, owner's iPhone in
    Brave).** WebKit remembers the answer per website: after two "Don't
    Allow" it refuses without asking until 24 hours after the last try
    (`WKWebGeolocationPolicyDeciderIOS.mm`; Brave and Chrome leave the
    question to it), its permission check still saying "ask". The phone's
    switch doesn't undo it, and only Safari has a switch for one website. So
    the iPhone steps name Safari's (Page Menu › Website Settings, first) or,
    in any other browser and the home-screen app, end with "open in Safari".
    And after a "no" nothing asks without a tap: `saidNo` (sessionStorage
    `hoodride_loc_no`, this tab only, cleared by any reading) makes a resumed
    shift or ride show the "Share your location" button — an ask at every
    page load would start the 24 hours again. The 24 hours aren't shown: read
    in WebKit's code, not promised by Apple. A "blocked" message stays until
    closed (✕, any phone or computer) instead of 12 s, only while the banner
    has nothing else to say; a line to show (a shift, a ride,
    "Reconnecting…") takes its place at once (`onLocMessage`,
    `refreshSituation`). Too long for the screen, its text scrolls and the ✕
    stays (Material's dialogs do the same): never down over ◎ and the bottom
    button. (`test_browser/iphoneno.mjs`, `test_browser/blockedstays.mjs`,
    `test_browser/blockedstays2.mjs`)
  - **Navigate is a real link (2026-10-29, owner's iPhone).** It was
    `window.open(…, "_blank")`: iOS made a new tab, handed it to the Google
    Maps app, and left the tab behind blank. Now an `<a>` styled as the
    button (`navlink.js`): the tap fills in the directions address
    (Google's Maps URLs, `api=1`, comma as `%2C`) and the target — phones
    the SAME tab (Google's apple-app-site-association registers
    `/maps/dir/*` for `com.google.Maps`, so the app takes it and Hood Ride
    stays; with no app, Maps' site opens and Back returns), computers a new
    tab. A tapped link is what hands off to an app (script navigation is
    "untrusted"). Caveats: Brave's "Allow universal links to open in
    external apps" off keeps links in Brave; iOS remembers a per-domain
    "open in browser" choice. Tests: `navlink.test.mjs`,
    `navigate_link_test.exs`.
  - **Chat scroll and the meetup pin (2026-10-29, owner).** A new message
    scrolled the chat to the bottom always — yanking a reader away from
    older messages. Now (`chatscroll.js`, as iMessage/WhatsApp/Slack): it
    follows only if you were at the bottom (within 60 px) or it's your own;
    scrolled up, it holds and shows "↓ New message" (a tap goes down;
    reaching the bottom yourself clears it). Meet here / Move pin centre on
    you / the pin at `PIN_ZOOM = 16` (side streets named; a fingertip ≈ one
    corner), only ever zooming in. Tests: `chatscroll.test.mjs`,
    `chat_and_pin_test.exs`. (The close buttons were tried at 44 × 44 and
    reverted at the owner's word: they match the rest as they are.)
  - **Where the map opens (2026-10-29, owner).** It always opened on the
    Manhattan placeholder, and a quiet location reading at load didn't move
    it. Now: the area you last used on this device (`viewstore.js`, per
    account, ~10 m rounding; cleared on sign-out, account deletion and a
    signed-out start — the privacy page's "Signing out removes them"); the
    first location reading centres the map on you at `INTENT_ZOOM` unless
    you moved it first (`movestart` with an `originalEvent`); first visit
    without location: the placeholder. Tests: `viewstore.test.mjs`,
    `map_start_test.exs`.
  - **A shift or ride under way at page load resumes GPS at once
    (2026-10-29, owner).** iPhones forget an "allow" on reload, so a driver
    who refreshed got "riders can't see you" and had to find the Share
    button. Now the boot's first state load calls `loc.resumeAtLoad()`: with
    the browser at "ask", GPS starts straight away (its question, if any,
    comes at once) AND the Share button shows, in case a browser holds the
    question for a tap; a reading hides the button; the button asks afresh
    inside the tap. Only for what was under way at load — a ride the
    server starts later still asks only on a tap (web.dev; Lighthouse
    flags location asked on a plain page load). The resume flag lasts
    until a check decides (hydrate's own check may already be running).
  - **The page never zooms on the map screen (2026-10-29, owner's iPhone).**
    A pinch on the top bar zoomed the whole page; the pinch back out landed
    on the map, so the page stayed big. The standard fix (MDN touch-action;
    caniuse: iOS 13+, all Android; the viewport lock `user-scalable=no` is
    ignored by modern iOS): `.screen-map, .screen-map * { touch-action:
    pan-x pan-y }` — on everything inside, as WebKit reads it only up to the
    nearest scrolling area; MapLibre's more specific canvas rule (`none`)
    still wins, so the map keeps its pinch. Text boxes ≥ 16px (the chat box
    was 15: iPhones zoom the page into smaller ones on tap and don't zoom
    back). The sign-in screen and the privacy page stay zoomable (low
    vision). `zoom_css.test.mjs`.
  - **The camera at Go online and Need a ride (2026-10-29, owner).** Both
    centre on you at ONE zoom, `INTENT_ZOOM = 14` in app.js (about 3 km
    across on a phone): drivers see the ✋s around them, riders the cars
    around them. Need a ride used to go to "at least 15" (a quarter of the
    area — often no car in sight). `intent_zoom_test.exs` keeps the two
    on the shared constant.
  - **No good GPS reading → nothing on.** (Since 2026-10-24, following
    web.dev "User Location".) No location prompt on open: the map starts at
    the placeholder (Manhattan) with no blue dot; location is asked for only
    on a tap (◎, GO ONLINE, ✋, Request ride, "📍 Share your location").
    A live watch runs only while `gpsNeeded` (online driver, a GO ONLINE/✋
    waiting, a ride under way, or the request form open with "Current
    location") and is cleared otherwise. A reading is
    GOOD only if its accuracy ≤ one res-9 edge (~201 m); only good readings
    place a car, a ✋ or a ride position — coarser ones (warming up, or the
    phone's approximate mode, ≥1 km) move only the blue dot. GO ONLINE/✋
    wait for the first good reading ("Finding your location… ✕", tap to
    cancel); at 5 s with no good reading "📍 Finding your location… If your
    browser asks, allow it", Precise Location steps 15 s on with readings
    come but none good, or at once for an approximate one (never with no reading at
    all — see below). Blocked (error 1) cancels a waiting tap and, mid-
    shift, stops sending (the server reaps the car in 3 min; the banner says
    why); off/no signal (2) and timeout (3) keep the last block. A ride
    that starts (a server message, no tap) or a shift resumed after a
    reload starts GPS by itself if allowed, else offers "Share your
    location". Coming back to the app retries quietly if it's allowed now.
    Ride positions and auto-arrival use only a good reading from the
    current watch, aimed only at the pin or an exact ride position.
    The logic lives in `priv/static/locator.js` (GPS, permission check and
    clock passed in; tested with fakes in `test_js/locator.test.mjs`); the
    wording rules in `sendfilter.js`. "Blocked" is said once per thing that
    needs location (a shift, a ride), not once ever. No good reading at 5 s
    — banner and request form alike — says "📍 Finding your location… If
    your browser asks, allow it": web.dev's nudge ("5 seconds is a good
    value"), one line true whatever the reason. A question left
    unanswered sends nothing (Firefox "Not now": Mozilla bugs 650247,
    675533; the spec's `timeout` counts only after permission), so our
    timer is the only signal — and the browser's permission check is
    never used to tell the reasons apart: iPhone's says "prompt" even
    once allowed (WebKit bugs 275479, 258726). Owner, 2026-12-10, after a
    per-browser version was reviewed: the simplest true line. With no
    reading at all the Precise Location hint never shows (it was false
    after "Not now"); the request form's 15 s "Still finding… or tap 📍"
    stays. An installed app gets settings steps
    (it has no web address bar).
  - **Piles.** Markers in one block sit on exactly the same point (zoom
    never separates identical points), so the app draws one marker per
    (type, spot): a visible stack of up to three icons, then +N, and a tap
    opens a list. Its names load like any rate-limited per-row data
    (`priv/static/reveal_queue.js`): only rows on screen
    (IntersectionObserver), the rows of one moment in ONE `reveal`
    `{ids}` (the DataLoader pattern, ≤ the sync burst), and on "not yet"
    one timer with the server's exact `retry_ms`, refused rows first.
    Each name still costs one allowance (a batch must not make scraping
    cheaper); the answer is `{users, unavailable, later, retry_ms}`. A tap
    on a row asks at once. Before, every row asked alone and the refused
    ones all retried on a flat 2 s, mostly refused again (a tapped ⏳ row
    opened at once — its own fresh ask fitted). Research basis: NN/G found numbered cluster icons
    confusing and lists easier than crowded pins on phones; spiderfied
    pins are small touch targets. Markers are 44 px (Apple HIG).
  - **Protocol version** in the world join reply (`v`); a long-open tab
    whose app speaks an older protocol offers "Update available".
  - An older app that sends no spot is shown at its cell; its lat/lng is
    ignored, never stored.
- **Still not covered (owner deferred):** hiding where a shift starts and
  ends (a car appearing in its home block), blocking, a photo proxy (a
  Google photo URL is a stable id, revealed on tap). A fake driver (anyone
  can go online anywhere) can still reveal the hands it watches, paced by
  the sync budget; the real wall is real accounts (Google login) and blocks.
- Tests: `role_privacy_test.exs` and `contact_privacy_test.exs` (every leak
  written FAILING first against the old code), on `Hoodride.TestClient`:
  each simulated app runs in its own process, because Phoenix.ChannelTest
  delivers every channel's pushes to the joining process and two map
  clients in one process can't be told apart. Invariant #14 (every live
  ride has its conversation). `role_privacy_fuzz_test.exs`: five apps under
  300 random steps (online/offline, hands, rides started, ended, killed and
  failed, strangers' traffic, some of it in a hex nobody watches), with
  eight laws checked after EVERY step: no forbidden-layer frame, one side
  per count, no unchanged count, every role change announced, held topics
  only of the live role, one-layer snapshots, PubSub delivering exactly what
  is held, and every marker exactly {id, cell, spot} ({id} for a
  departure: never a position, name or photo; the storm checks the same).
  `car_privacy_test.exs`: the car payload, snapshot and row, announce-on-
  change, car reveal, the ghost-✋ fix, the protocol version. Seeded; the
  seed is in any failure.
  On its own it kills every map-privacy mutant; the mailbox race and
  two-map-channels cases have their own tests. `contact_fuzz_test.exs`:
  every message checked against a small MODEL of the cold-contact rule
  (ride partner / chat or request / car on screen / hand on screen /
  out_of_view / unavailable), with the apps resyncing on a role push as the
  real app does, chats dying only as the sweeper lets them, and a
  guaranteed tour that stages every case three times (coverage never
  depends on the seed). `role_privacy_storm_test.exs`: 1,500 operations
  from 8 processes at once; sentinels whose role never changes must never
  see a forbidden layer, and every churning app settles to its live role.
  `hostile_input_test.exs`: garbage ids, topic-shaped cell names, garbage
  targets: never a crash, never a leak, never an existence oracle. Mutants:
  28 Elixir (scratchpad `mutate_privacy.exs`; `ONLY_TEST=<file>` checks one
  test file alone) + 35 JS (`mutate.mjs`, incl. resync and browse.js).

## Threat model (adversarial sweep, 2026-10-21)

**Walls that exist (all tested):** channel ownership (user/ride topics refuse
non-members), ride authority (rider-only pin, driver-only arrival, participant-only
end), payload validation everywhere (coords, real block ids — every area derived server-side, msg ≤500),
signed sessions + 1-day socket tokens (unforgeable, verified), OAuth state
anti-CSRF (tested incl. forged state), prod dev_login explicitly off, self-action
guards (message/request/ride yourself: impossible), no profile lookup by id
at all (2026-10-23: `/api/users/:id` deleted; it was session-gated but let
any logged-in user list everyone; a hand's owner is named only by `reveal`),
role-filtered map data and the cold-contact rule (see "Who receives what"),
first-action-wins atomics (no double-booking, mutation-verified).

**Abuse controls (SHIPPED 2026-10-21, parts 1-3; blocks next).**

| Limit | Budget | Where it lives | Reply when over |
|---|---|---|---|
| user-channel events | 120/min, burst 30 | **per account** (`Hoodride.RateBudget` `:events`, since 2026-10-24) | `rate_limited`; fire-and-forget updates silently dropped |
| ride-channel events | 120/min, burst 30 | per account (`:ride`) — all connections' ride channels spend one budget | same |
| world sync + `reveal` taps | 60/min, burst 20 | per account (`:sync`) | `rate_limited` + exact `retry_ms` |
| channel joins (user, map, ride) | 30/min, burst 30 | per account (`:join`, `HoodrideWeb.JoinBudget`), checked FIRST in every join | `rate_limited` + `retry_ms`; Phoenix's client retries a refused join itself |
| socket connects | 20/min, burst 20 | per account (`:connect`), checked before anything else at connect | connect refused; the client retries with backoff |
| sockets | **1 per account at CONNECT** (2026-10-24); **the device chosen last wins** (session stamps, 2026-10-25: an automatic reconnect never takes over from a newer choice) | Phoenix's per-socket topic (`id/1` = `user_socket:<id>`) | an older socket holding a user channel gets the hand-over (`session_moved`, then its channel closes it); one without is closed directly |
| a socket that never joins its user channel | closed after **10 s** (`:join_deadline_ms`) | a token per latest connect (`:socket_slots`) | plain close |
| messages, total | 30/min | per account (`Hoodride.Throttle` → Hammer) | `rate_limited` |
| messages to one person | 15/min | per pair | `rate_limited` |
| cold contact (first message OR request to someone with no conversation and no open request) | 20/hour | per account | `too_many_new_chats` |
| re-asking a driver after a decline or cancel | 60 s from the moment of the "no" (or the cancel) | per rider→driver pair | `request_cooldown` + `retry_ms` |
| user-channel sessions | **1 per account, newest wins** — at JOIN (since 2026-11-14; a connect only closes sockets that never joined) | presence Registry | old app told `session_moved`, then its socket closes |
| map channels | **1 per account, the device chosen last** (2026-10-23; by stamp since 2026-11-08) | `Hoodride.WorldChannels` Registry + the sockets' stamps | an OLDER device's map join is refused (`session_moved`); an older device's map already there goes with its whole connection (a map closed under a live connection never comes back); equal or unknown stamps are left alone. "Newest map join wins" let an older device's LATE join shut down the newer device's map (server review). Without a limit, world-only sockets multiplied the per-connection sync and reveal budgets |

Design notes:
- Budgets = honest maximum × margin (a moving driver sends ~40 updates/min;
  fast chat ~10-15 msgs/min), all judgement calls — tune from real usage.
- **No hang-ups anywhere.** Refusals cost microseconds and spend nothing.
- **Flow budgets are per ACCOUNT (2026-10-24).** They lived in each channel's
  assigns (`Hoodride.Lane`), so leaving and rejoining refilled them — a probe
  got 210 syncs through in 15 ms against 60/min — and a ride channel opened
  on several connections had a budget on each. `Hoodride.RateBudget` keeps
  one row per {budget, user} in a shared ETS table (`:rate_budgets`): same
  GCRA, same limits, exact `retry_ms`. Every spend first tries `insert_new`
  (creating a row is one atomic step), else a compare-and-swap
  (`select_replace`), so two connections spending at once are both
  counted. (A "look, then insert" first spend let two first spends both
  pass: measured 164 of 500 rounds under contention; insert_new-first
  removes that window instead of racing it.) Hammer's buckets were
  rejected for this: their
  leaky/token buckets read then write (racing spends both pass) and work in
  whole seconds and whole tokens per second (30/min can't be said). Full
  allowances are dropped by the sweeper (a full one = no row). OWASP
  API4:2023 ("limit how often a single client/user can execute an
  operation") and the usual WebSocket guidance (key limits to identity, not
  the socket; cap connections per identity) are the basis.
- **One socket per account, at connect.** A client can connect and never
  join anything; newest wins used to act only on a user-channel JOIN, so
  such sockets (idle, or a script's) piled up without limit. Now connect/3
  finds the account's older sockets through Phoenix's own per-socket topic
  (it runs before the new socket subscribes) and replaces them: a real tab
  through its user channel (the hand-over, so it stops reconnecting — no
  ping-pong), an idle one by a plain close. Plus the join deadline (Socket.IO
  does the same by default; 5–10 s is the usual "identify or be closed"
  convention), which also settles two tabs loading in the same instant.
  What's left per account is one socket; the number of accounts is the
  login lockdown's job (real Google accounts instead of `dev_login`).
  **Changed 2026-11-14:** a connect closes only the account's sockets that
  never joined a user channel. A device IN USE is handed over when the new
  socket JOINS (`UserChannel.hand_over`), and the new socket's stamp counts
  only then (`SessionStamp.saw` at join). Phoenix runs connect/3 before it
  checks the WebSocket upgrade request is complete, so a request a broken
  proxy stripped got through connect, kicked the other device, then failed
  — and the app retried: a "Use here" ping-pong between your own devices.
  A join can only come over a connection that really opened; the join
  deadline (above) still closes the ones that never do
  (SessionStampTest "a connect that never joins").
- **A refused ride join doesn't end the ride**: the app ends it only for
  `gone`/`not_yours` (`HoodRehydrate.rideJoinLost`); `rate_limited` is
  retried by Phoenix.
- **The login lockdown (2026-10-25)** — before anyone outside this machine
  can reach the app:
  - **Sign-in was never real.** "Continue with Google" called the dev login
    and, when it failed (prod), silently entered a FAKE demo profile. Now it
    goes to `/auth/google` everywhere but this machine (`HoodSession.loginRoute`);
    demo mode is `?demo=1` only; the unbuilt Facebook button is hidden.
  - **dev_login only from a genuinely local request**: loopback address AND a
    local host name AND no forwarding header (a tunnel forwards from
    127.0.0.1 — the address alone isn't enough). Off in prod.
  - **Sign-in tokens — Phoenix's own design (phx.gen.auth), since 2026-11-08**
    (`Hoodride.SessionTokens`; OWASP: timeouts and logout "must be enforced
    server-side"): signing in makes a random 32-byte token; the session
    cookie holds it, the `user_tokens` table its SHA-256 (a row per sign-in;
    a device's replaced ones stay until they expire or the per-account cap
    needs room). Valid 30 days; while the app is in use (/api/state,
    /api/socket_token) a week-old token is REPLACED (the standard's reissue),
    so you're signed out 23 to 30 days after you last open the app (30 from
    the last replacement). The old token is replaced ONCE and never renews
    again. The replacement is DERIVED (HMAC-SHA256 under a key from
    secret_key_base, of a random value drawn at the swap and kept only in
    the database — `renewal_salt` — and the old token): for 5 minutes after
    the swap, while it's unused, the
    old token is handed the SAME replacement again — a lost reply rescued by
    the phone's next try, requests sent together all agreeing, the
    replacement itself stored nowhere (the table: hashes and that random
    value), across restarts too (`lost_reply_window_ms`; as Supabase: the
    parent of the active token gets the active token; windows: Okta 30 s by
    default, Cognito ≤ 60 s, Ory ≤ 5 min). Until the sign-in review of 2026-12-05/06 the rescue had
    no end (an old cookie could take the phone's sign-in away days later)
    and waited a minute first (the phone's own quick retry was refused). A
    stolen copy of an old cookie dies within 30 days even while you keep
    using the app. A year at most from the real sign-in
    (`authenticated_at`, carried over). Read from MEMORY (`:session_tokens`):
    each person's sign-ins read in ONE query when first needed, dropped by
    the Sweeper once they're not around (since 2026-11-17; the people around
    at a polite stop preloaded at start — `Hoodride.WarmStart`), so no
    database read per request for anyone in use; the database unable to
    answer is "try again" (503; on the live connection `busy` at a join,
    `try_again` to an action), never
    "signed out". Every change takes the
    account's lock (`:global.trans`), database first, then memory — a
    replacement can't slip in between a sign-out's two steps (race test).
    Signing in again from the same browser replaces its token (a Google
    refresh does), and its unused replacement goes too; the token it had
    replaced never renews again. Everyone signed in once more at
    the switch (owner: 3 accounts; it removed a whole changeover layer the
    reviews kept finding races in).
  - **The sign-out bug it closed**: a connection pass made DURING a sign-out
    carried a later time than the sign-out and stayed valid for a day. A
    pass now names its sign-in (the token's SHA-256 — the cookie's own value
    never reaches page scripts); the sign-out deletes it. Checked at connect
    AND at every join (`HoodrideWeb.SessionGate`: Phoenix subscribes a
    socket to its "disconnect" only after connect/3, so a connect racing the
    sign-out could miss it) AND before every user-channel action (a ✋
    queued meanwhile left a ghost hand) AND again inside the map writer when
    a car or ✋ is placed (`Geo.driver_update`/`hand_up` take the
    connection's `still_signed_in`: an update past the channel's check,
    placed after the sign-out took the car off, put it back — a ghost car
    for ~5 min; closed 2026-11-20, SignInTokensTest). The app, refused `signed_out`,
    asks the server: really signed out → the sign-in screen; else a fresh
    pass. Only Hood Ride's own JSON 401/403 reloads (not a proxy's page).
    The first failed reconnect after being connected asks for a pass at once
    (signed out elsewhere → the sign-in screen in seconds), later ones once a
    minute. A Google refresh finishing after a sign-out everywhere doesn't
    sign that device back in.
  - **Logout signs out everywhere**: every sign-in token of the account
    deleted (no sign-out record is kept since 2026-11-12: a pass names its
    sign-in, so deleting the sign-ins refuses everything — the old
    `sign_outs` denylist had no reader left, and a sign-in/delete loop
    piled its rows up; the table stays, empty, for the release before),
    every socket of the account closed (92 ms, live). One live session per
    account already, so "everywhere" is right.
    Off the map at once too (owner, 2026-10-31): the car offline (riders
    waiting on it declined, each told) and the ✋ down, before the sockets
    close — they used to stay up until the sweeper's ~5 min grace. Refused
    (409 `in_ride` / `request_waiting`) during a ride or while your own
    request waits, as deleting the account is: the app's disabled button is
    only the first guard (another tab, an old app, a tap racing an accept).
    `LogoutOfflineTest`; the `signout` journey.
  - **Requests that change something come from Hood Ride's own pages only**
    (`HoodrideWeb.CrossOrigin`, 2026-11-08 — Go's net/http
    CrossOriginProtection rule, which OWASP points to): sign out, delete
    account, agree to the Terms, save car, dev login. The browser's
    `Sec-Fetch-Site` must be `same-origin` or `none`; without it, an
    `Origin` must be the request's own scheme, host and port (hoodride.app
    behind the tunnel — `force_ssl` rewrites to https/443 — and a phone on
    home Wi-Fi alike); `null`, malformed or repeated: refused; neither:
    allowed (not a modern browser). 403 `cross_site`, a warning by kind only.
    Before, only the cookie's SameSite stood between another site and these.
    Not the CSP reports (Safari sends them with `Origin: null`; they change
    nothing). The `crosssite` journey: a hidden form on another page.
  - **Only small JSON is read** (`Plug.Parsers [:json]`, 64 KB, counted as it
    arrives — 413 past it): forms and file uploads up to 8 MB used to be read
    on any address before any limit. Any body nothing reads is never read by
    the server either (`HoodrideWeb.BodyGate`): declared over the limit, 413
    at once; otherwise answered and the connection closed, so Bandit doesn't
    read the rest after (up to 8 MB, chunked). Kept open only for a body that
    will be read: JSON on POST/PUT/PATCH/DELETE (the parser's methods) with
    its size declared, never at the sockets' addresses (they answer before
    any parser; read as Phoenix does, `//socket` too — rounds 44, 45), and
    the browser's CSP reports at `POST /api/csp-report` with a declared size
    while reporting is on. A Content-Length is read as Bandit reads it (an
    agreeing list is its number); one it can't read: 413 (round 42: JSON on a GET, or a "CSP report"
    anywhere, kept it open). It runs first of all in the endpoint, before
    the sockets' and the static files' answers, which came before it (round
    43: a POST to `/socket/websocket` with a body). The admin panel's forms:
    read by its own pipeline, up to `Limits.admin_form_bytes`, and closed
    after like any other non-JSON body; its picture uploads (`/admin/look/logo`,
    `/admin/look/preview`, `/admin/look/icon` — matched by their path segments, as the router
    reads them: a trailing or doubled slash too, round 46) up to
    `Limits.brand_upload_bytes`, read only after
    the admin check, and always closed after (round 41: refused at 64 KB, a
    real photo never saved). Delete account and save car take JSON
    only (415) and their fields from the BODY only (`HoodrideWeb.JsonBody` —
    `?confirm=DELETE` used to count whatever the body said).
  - **Socket tokens in the WebSocket protocol header** (Phoenix `auth_token`),
    not the URL: never in a proxy's access log. A TOP-LEVEL socket option —
    set inside `websocket:` Phoenix overwrote it with nil and every header
    connect was refused (caught live: ChannelTest skips the transport; now a
    test checks how the endpoint mounts it). `?token=` still works for scripts
    (the monster, fixtures), same rules. Tokens name their sign-in, live a
    day, die at sign-out; the app refetches after a failed connect.
  - **Out of the logs**: `token` (Phoenix logs every socket connect WITH its
    params at :info — prod's level; it was in the dev log) and chat `text`,
    with `lat`/`lng`.
  - **Google**: PKCE S256 with the client secret (RFC 9700 recommends it;
    Google's discovery document lists S256); the redirect URI from the
    configured URL in prod (behind HTTPS the request says http://…:4000).
  - **Per-address HTTP budget** on `/api/*` and `/auth/*` (`HoodrideWeb.HttpBudget`,
    RateBudget: 120 at once, then 1 a second — a café on one IPv4 fits): IPv4
    per address, **IPv6 per /64** (a home gets a whole /64; per address is
    dodged by rotating — CVE-2026-45364); 429 + `Retry-After` (RFC 6585). The
    client address: `HoodrideWeb.ClientIp` reads `X-Forwarded-For` RIGHT to
    left, only from `TRUSTED_PROXIES` (Plug.RewriteOn trusts the leftmost,
    which a client writes — MDN). Off in dev (the monster is one address).
  - **Signed in, the HTTP budget is per ACCOUNT** (2026-10-25): many people
    share one address (a carrier's CGNAT, a café's Wi-Fi), so a per-IP budget
    on signed-in calls punished neighbours; per address only before sign-in
    (`/auth/*`, signed-out calls — rare). The budget runs after the sign-in
    check. The socket reads its address with the same reader
    (`ClientIp.from_headers`): Phoenix dispatches sockets BEFORE the endpoint's
    plugs (`plug :socket_dispatch`), so they get `peer_data` + `x_headers`;
    Cloudflare's `X-Forwarded-For` (equal to CF-Connecting-IP, or appended)
    serves both. Prod listens on 127.0.0.1 (`BIND_IP` overrides): behind the
    tunnel, reachable only through it. Deploy: SELF_HOSTING.md (Cloudflare
    Tunnel, one server, deploy-day checks).
  - **Or on a Unix socket** (2026-10-26, `SOCKET_PATH`, e.g.
    `/run/hoodride/app.sock`; cloudflared `service: unix:<path>` in a NAMED
    tunnel's config — quick tunnels can't target a socket): no temporary
    port per connection (127.0.0.1 caps near 28k concurrent), and only who
    the file's permissions allow can connect. A socket connection has no
    address (Bandit: `{:local, ""}`), so SOCKET_PATH also puts `:local` in the
    trusted list — one setting, "socket on, trust forgotten" can't happen; an
    IP list never covers a socket peer. No usable X-Forwarded-For over the
    socket (a local curl, a broken setup; Cloudflare always sends it): ONE
    shared budget key `:no_address`, never a crash (budget_key only knew
    IPs), and a warning once per boot. 13 tests, 10 mutants. Proven on Linux
    (WSL, the prod release): no TCP listener; page/sw.js stamped; visitor
    from XFF with a forged left ignored; 121 then 429 for one visitor, 200
    for the next; one warning; WebSocket 101 (forged token 403), handshake
    keyed per visitor. Found there: a stopped app leaves the socket file,
    and the next start failed ("port 0 already in use") → **fixed by
    `HoodrideWeb.SocketFile`** at boot: a socket nobody answers on is deleted;
    one that answers (another copy) → refuse; not a socket (a mistyped path)
    or no folder → refuse, never delete. 13 tests (one `:unix_socket`, Linux
    only: `mix test --only unix_socket` in WSL), 9 mutants; live in WSL:
    restart after stop and after `kill -9`, second copy refused, a regular
    file untouched, and without the boot call the restart fails again. Quick
    tunnel (TCP 127.0.0.1): the app keyed on the real public IP Cloudflare saw
    (forged XFF ignored); 3 WebSockets 101 end to end.
  - **Deploy files** (2026-10-26, `deploy/`, steps in SELF_HOSTING.md): `hoodride.service` (own user, `/run/hoodride` fresh each start, socket
    `srwxrwx---` for the hoodride group, database folder 0700, LimitNOFILE
    1048576, ProtectSystem=strict), `cloudflared.service` (own user in the
    hoodride group — not root as Cloudflare's installer does; LimitNOFILE
    1048576 too: one socket connection per person, and a service's default
    soft limit is 1024), `setup.sh`, `deploy.sh` (health check as the
    cloudflared user, switch back on failure, keep 3), `env.example`,
    `install_beam.sh`. **Connection limits** (owner's choice: "a very high
    number"): open files and Erlang's ports (`+Q`; files aren't ports since
    OTP 21) both 1,048,576 — the kernel's per-program maximum (`fs.nr_open`)
    and systemd's ceiling; +Q reserves memory at boot, measured: 65536 → 31
    MB, 1048576 → 46 MB, 16M → 286 MB. Memory/CPU are the real ceiling. Hitting
    a limit is NOT logged by the app today (Thousand Island only emits
    `[:thousand_island, :acceptor, :emfile]`; +Q exhaustion raises "Unexpected
    error in accept"); cloudflared logs ERR and visitors get 502. `rel/`:
    and, until round B10, **Erlang's node ports on 127.0.0.1** — a default
    release listened on `0.0.0.0` (epmd 4369 + the node). Since round B10 the
    app runs no distribution at all (`RELEASE_DISTRIBUTION=none`): no node
    port, no epmd, `rpc`/`remote` gone on purpose. The cookie lives in the
    env file; the release's world-readable `COOKIE` is deleted on deploy.
    (The WSL check below, 2026-10, predates it — its "rpc via the env
    cookie" no longer applies.) Tested under
    systemd in WSL Ubuntu 24.04: 24/24 checks, both limits at 1048576 (cloudflared reaches the
    socket, others and the admin can't; cloudflared can't read the database;
    only 127.0.0.1/::1 listeners; rpc via the env cookie; visitor IP as the
    budget key; kill -9 → restarted; stop removes the socket folder; a
    broken release → switched back; 3 releases kept), then uninstalled.
    `plug_crypto` 2.2.0 → 2.2.1 (EEF-CVE-2026-105963: secret key base in
    stack traces).
  - **A per-address budget on every WebSocket handshake** (owner's choice,
    2026-10-25, "option 3"). **Changed 2026-11-14:** the token is checked
    FIRST (a signature and a memory lookup — a database read only for
    someone whose sign-ins aren't in memory, since loading on demand,
    2026-11-17) and only FAILED attempts count against the address: counting
    every attempt let one person on a café's Wi-Fi drain the address and
    lock every signed-in person there out (LoginLockdownTest). As built in
    2026-10-25: counted BEFORE the token is checked, every
    attempt (valid or not), IPv6 per /64, at the signed-out HTTP budget's
    numbers — 120 at once, then 1 a second (`:ws_budget`; off in dev, the
    monster is one address). Basis: OWASP's WebSocket cheat sheet (per-user
    limits first, per-IP "where user identification isn't available"), OWASP
    API4 (tune to real use: a person connects ~once per page load, so a café
    on one Wi-Fi fits), Hammer's own plug pattern; Cloudflare counts per data
    center, this one server sees every attempt. Measured first: a garbage
    token costs ~0.9 µs to refuse, a forged signature ~6.5 µs, a replayed
    revoked one a database read (~140 µs) — the budget caps all three. Rejected:
    refusing only FAILED-heavy addresses before checking (can't tell real
    neighbours from attackers without checking). The account's connect budget
    still applies after. Live: valid 101 → 6 fakes → the same valid 403 → 11 s
    later 101 (a 4-burst test setting). A mutant showed `nil >= 100` is true in
    Elixir's term order — the config test now reads the prod-side value.
  - **Open sign-up, no caps** (owner's call: if it goes viral, nobody is
    turned away); every account still needs a Google account, and keeps the
    per-account budgets.
  - **Origin**: dev checks the socket's origin against the request's own host
    (`check_origin: :conn`); prod against the configured host. Secure cookie
    in prod. `GOOGLE_SETUP.md`: Testing mode (≤100 listed accounts) for the
    friend beta; publish + domain + privacy policy to open to anyone.
  - Tests: login_lockdown_test (35), session.test (+1), 24 mutants;
    test_load/newest_wins (+5 live); Chrome: sign-in, header socket (no token in the
    URL), real Sign out, a tunnel-like dev_login refused.
- Hammer algorithm `fix_window_per_key`, chosen from its source: O(1)
  direct-key lookups, atomic counters, windows anchored at a key's first
  hit (= a cooldown). Rejected `token_bucket` (whole tokens per second
  only) and `sliding_window` (counts via a guard → full-table scan per hit).
  Accepted: up to 2x a budget across one key's window boundary.
- Newest wins (not "cap N, refuse"): refusing would lock out a reload on bad
  signal, because the old socket lingers ~60 s until its heartbeat times
  out. Kicking the old one also cleans that stale socket immediately. The app
  disconnects itself on `session_moved` (no auto-reconnect → no two devices
  kicking each other) and offers "Use here".
- **The device you chose last wins (session stamps, 2026-10-25).** Newest
  CONNECTION winning had a hole: a phone that never heard `session_moved`
  (a tunnel; or the ~1-in-18k drop the monster hunt pinned BELOW the
  server — Bandit wrote the frame, the close frame and the FIN, each `:ok`,
  and Node's WebSocket client still saw 1006 with no data) reconnected by
  itself and kicked the laptop in use. Now (`Hoodride.SessionStamp`): a
  CHOICE (page load, refresh, "Use here": `takeover=true`) gets a new stamp
  and takes over; an AUTOMATIC reconnect (and the silent update reload,
  which hands its stamp over in a one-time sessionStorage note) carries its
  tab's stamp and gets in only if no higher stamp is known — the server's
  in-memory highest-per-account since boot, or a live socket's. Otherwise
  the socket is MOVED: every join answers `session_moved`
  (`HoodrideWeb.SessionGate`, checked before the join budget, so it costs
  nothing) and the server closes it (Phoenix's client retries refused joins
  while connected). No params = an old app = a choice, as before.
  - Basis: fencing tokens (Kleppmann: "a number that increases"; the
    checker keeps the highest and refuses lower), Kafka's producer epoch
    fencing zombies, WhatsApp Web's "Use here" (taking over is a click).
  - Stamps: µs of `System.system_time`, never below last+1 (`:atomics`
    CAS). This runtime is in multi time warp mode (the OTP 26+ default,
    checked on our OTP 29), so the clock CAN step back; the guard is what
    keeps stamps rising (the hybrid-logical-clock rule).
  - The stamp lives in page memory, never in sessionStorage: "Duplicate
    tab" copies sessionStorage, and two tabs with one stamp would both pass.
  - **Known cost of no database:** a restart wipes the server's memory, so
    a zombie that reconnects BEFORE the chosen device gets in for those
    seconds — until the chosen device's higher stamp arrives and moves it.
    Telling "zombie, laptop on its way" from "the only device left" needs
    memory that survives a restart.
  - Proof: a throwaway exhaustive model checker (3 devices, every order of
    choose / drop / lost "you moved" / timeout / auto-reconnect / quiet
    reload / restart, 12 steps, 25,759 states): this rule keeps all five
    promises; newest-wins breaks "auto never kicks the chosen device"; a
    live-only tab id breaks it after a restart; stamps without the server's
    memory let a zombie in during a blip. Then session_stamp_test (19) +
    session.test.mjs (7), 18 mutants all killed, test_load/newest_wins (13 new
    checks on real sockets), and the monster's "stale tab returns" chaos (a
    replaced tab reconnects with its old stamp: must be refused, the live
    tab undisturbed). The monster counts an old tab's 1006 loss of the
    message apart (client side, proven); any other miss still fails L4.
- **The monster's L6 "missed ride_started while connected" was the test's
  own error** (hunted 2026-10-25). It took the ride's start to be the first
  moment any party heard of it; when the parties it could see were away
  (a reload or blip) and learned from `/api/state` after reconnecting, that
  moment is AFTER the reconnect, so they were judged connected at a start
  they missed. Every case had a reconnect ending 200–500 ms before. The
  monster now records each accept's send→reply window (the server starts
  the ride inside it) and judges against that; rides whose driver is a
  browser fixture (start unseen) are judged apart. Proof: the fixtures
  logged their accept times, and each such ride's accept fell in its
  rider's reconnect gap (2/2, 0 real misses); then a clean 8/8 mega run.
- Order in send_msg/request_ride: free checks (self, length), then
  reachable? (a relation, or on your screen: HoodrideWeb.Reach), then the
  budgets are LOOKED AT, then the request or message — and only once it has
  gone are they charged: a refused contact spends nothing. (Until
  2026-11-08 they were charged before the cooldown and the request's own
  refusals: Request tapped during a cooldown, or while waiting on another
  driver, used up the hour's new contacts; a message refused by the
  per-person limit used up the total. Looking and charging are two steps:
  two sessions of one account at the same instant — a hand-over — can pass
  the limit by one.) (Until 2026-10-23 a "user
  exists" check ran first and answered `no_such_user`, which told anyone,
  unthrottled, which ids are real; a missing id is now simply unreachable.) The re-request cooldown is STARTED in
  Requests when a request ends with a decline or cancel (Hammer `set`, which
  opens the window at that moment) and only READ at request time. Starting
  it at request time instead was a real bug: a driver who took >60 s to
  decline gave the rider no cooldown at all (caught in discussion; the
  slow-decline test was written failing first). Going offline (decline-all)
  starts no cooldown — an offline driver can't be requested anyway.
- Tests: 16 in abuse_limits_test (budget math with an injected clock, every
  boundary, cross-session counting, cold-contact rules both orders,
  slow-decline cooldown, newest wins written failing-first); 9 mutants all
  killed. Plus `test_load/newest_wins.mjs` (real websockets, run against a live
  server): an old client that IGNORES session_moved is still closed by the
  server, in under 1 ms, with session_moved delivered first — ChannelTest
  can't prove this (its transport is the test process), and the browser
  check can't either (the app disconnects itself).

**Deploy-day settings (no release/proxy exists yet — apply then):**
- per-IP connection limit at the reverse proxy (e.g. Caddy/nginx ~10/IP);
- web server max connections (`thousand_island_options: [num_connections:
  ...]` in prod `http:` config), sized to the box;
- raise the BEAM process limit in the release's `vm.args` (`+P 2000000`).
Each socket costs ~3 processes. Its CHANNELS are 1 per account under newest
wins (the user channel since 2026-10-21; the map channel only since
2026-10-23: before that, world-only sockets escaped it). A bare socket with
no channel joined is bounded only by the per-IP proxy limit above, so the
process-table attack needs that limit plus mass account creation, which
OAuth makes costly.

**Remaining exposures:**
- *Join bombing:* **MITIGATED (Option B):** one WorldChannel per client,
  ≤120 held subscriptions (why 120: comment on `@max_watch`), sync budget.
- *Stale app versions fighting newest wins:* a tab running an app version
  from before the `session_moved` handler auto-reconnects when kicked and
  steals the session back (seen in dev with old localhost tabs). Phones get
  the new version via the service worker, so this is mostly a dev nuisance.
  Since 2026-10-25 an open app also learns of a new build on reconnect
  (update after deploy, above) and reloads when hidden.
- *Unwanted contact from one determined person:* blocks — designed, next.
- *Inbox raids* (many accounts × one message each): per-sender limits can't
  see it; future remedy is a "message requests" folder for strangers.
- *The scraper:* any member can subscribe to all cells and harvest every
  on-duty driver's name/photo/live GPS citywide. This is the product's own
  visibility rule weaponized; mitigations if ever needed: per-socket cell
  caps, join-rate limits, visibility radius.
- *Position honesty:* drivers self-report GPS (teleporting possible) — p2p
  trust by design; ratings (deferred) are the social correction.

**Trigger for the brake family:** before any launch beyond known neighbors.

## Ephemerality (owner's call: no stored chat/trip data)

Everything live is in ETS / process state. **Every piece of state has a death rule:**

| State                     | Lives in            | Dies when |
|---------------------------|---------------------|-----------|
| GPS positions             | ETS (geo tables)    | disconnect (instant) |
| Driver availability       | ETS + Presence      | explicit GO OFFLINE (instant) or grace expiry (~5 min after socket loss) |
| Requests (and their details) | memory           | resolution (accepted/declined/cancelled/ended — no timer since 2026-12-04) — deleted, not archived; the details go on with the ride (a resolved request's details row lingers until the repair pass, ~6 min, sent to no one) |
| Active rides              | GenServer per ride  | End ride, or abandoned sweep (both silent ~30 min) |
| Conversations             | ETS                 | EITHER party offline past grace (5 min, checked each minute), unless the two share a ride or a request is open between them — the same rule that takes a car or hand off the map (owner's call 2026-10-23; until then it took BOTH gone, no open request, no ride). Both sides are told (`chat_closed`); a message sent to someone away 5+ min is lost with the chat (accepted) |
| Aggregate counts          | ETS (derived)       | recomputed each tick from fine table |
| A message, on the server  | ETS                 | its recipient's phone says it has it ("got") — or the chat ends. Store and forward (4b, 2026-11-30): see "Chat: store and forward" |
| A chat's history, on the phone | the browser's storage (HoodChatStore, per account and chat) | you end it (End chat, Remove); ended any other way, `ended_chat_keep_ms` (14 days) after; sign-out, account deletion; beyond its newest 20 |
| An open chat's messages, on the phone | the page's memory | beyond the newest 20 (the server's `chat_history`; `CHAT_KEEP` in app.js, LimitsTest keeps them equal) — the oldest dropped as new ones come (2026-11-19: an open chat kept every message) |
| A person's record, on the phone (name, photo, car, last block) | the page's memory (`realPeersById`) | nothing points at it — not on the map, no chat, not the open chat or card, no ride or request, not the banner's or block sheet's (`peerInUse`) — for a quiet minute (`forgetUnusedPeers`, every 30 s; the minute: a reply on its way still finds the same record). Kept until a reload before 2026-11-19. A new holder of a person must join `peerInUse` — AppPeerHoldersTest finds them by name and fails until it does |
| **User accounts**         | **SQLite**          | account deletion (the only durable data; block-list joins it later) |

- "Open states are held, terminal states are deleted."
- Accepted trade-off: a server restart/deploy drops live rides & chats. Acceptable at
  neighborhood scale (deploy off-hours; both parties have chat memory + each other's dot).
- App restart on a phone is fine: server memory is the truth; client rehydrates via
  `GET /api/state` → { user, ride?, conversations, open_request?, pending_requests,
  hand?, on_map } — hand/on_map SHIPPED 2026-10-21: a reload RESUMES a raised ✋
  or an on-duty shift (previously the row was orphaned: an immortal ghost hand,
  and a ghost car until the frozen-reap; now both resume seamlessly) — and
  Phoenix channel rejoin delivers current state. Client is a mirror, not an owner.
- **A reconnect is a reload (2026-10-23).** Before, a rejoin re-synced only
  the map: after a server restart the app still showed a raised ✋ no driver
  could see (reproduced in Chrome: "Looking for a ride…" with
  `/api/state.hand == null`), a request waited forever, an online driver
  looked online without a car. Now every join of the user channel runs
  `softReload` (app.js) — the FIRST one too (2026-10-25): the page load's
  `/api/state` was fetched before the channel listened, so anything in
  between was never heard. It fetches through `HoodRehydrate.freshState`: a
  snapshot that live news (user/ride frames, `countsAsLive`) overtook
  while in flight is fetched again — applying it would wipe what the news
  showed (the mega monster: an app forgot a ride that had just started).
  One reload at a time. Then: CLEAR the
  mirror (chats, pending flags, ride + its channel and pin, hand, shift) —
  hydrate only adds what the server has, it never removes what the server
  lost — then the same `hydrate` as a page load. The map, its position, the
  socket and the map sync are kept (they resync themselves). A short wifi
  blip loses nothing, and messages sent while disconnected now appear (they
  come back as what still waits for this phone — store and forward, 4b). After a restart the user gets ONE
  banner for the most important thing lost (`HoodRehydrate`, rehydrate.js:
  ride > request > hand > shift); the ride channel's refused rejoin (which
  runs first) says it for a ride. Chrome-verified across 6 restarts (hand,
  request, ride ×2, shift) and blips (hand, ride, a message missed while
  offline). A deploy still drops live rides and chats — now visibly.
- **Light reload (2026-11-08/09).** A reload or reconnect used to bring
  every chat's every message. Now the app asks for the chat LIST
  (`/api/state?chats=list`): each chat as a summary (`Chat.summary/2`) — the
  last message's preview (whole characters, at most 100 and 400 bytes) and
  the partner's message ids for unread, no texts — plus the chat on screen
  in full (`open_peer`), so a reconnect keeps your place. A chat's messages
  load when it's opened (`GET /api/chat?peer=`, your own chats only, its own
  budget, no database read): "Loading…", Send waits (it looks as always, the
  text stays), "Couldn't load messages — try again" after a failure or 20 s.
  What arrives meanwhile is held in the chat and put in place by
  `HoodChatMerge` (chatmerge.js): the answer's messages, held ones newer than
  its newest, this app's notes after what they came after. Every answer is
  for that chat OBJECT or dropped (a reload or a closed chat makes a new
  one). A chat left before it loads stays unread. Without `chats=list` the
  server answers in full, as before (older app copies, a rollback). Journeys:
  lightreload.mjs, lightreload2.mjs. **Since store and forward (4b,
  2026-11-30)** there are no summaries: the history is on the phone, and
  every chat in a page comes with only what WAITS for this phone (at most
  its box) — kept, then confirmed. A chat loads when opened (or written
  to) only when that happens before its page of the list came.
- Conversations are created on **first message**, not on opening a chat window
  (no empty-chat rows — bug found and fixed in the mock, applies to backend too),
  or at **ride start** (2026-10-23), empty, so the ride's own chat is a
  relationship from its first second (see "Who receives what").

## Presence & disconnect grace

**Never equate socket-drop with "person left."** Mobile kills sockets constantly
(app switch, screen lock, and the driver's main legit activity: Google Maps navigation).

- Socket drops → start grace timer, state unchanged, marker goes honest-stale
  ("last seen Xm ago"). Reconnect cancels silently.
- Grace tiers:
  - Browse availability: stale immediately, removed from map after ~5 min no reconnect.
  - Active ride: NEVER auto-offline mid-ride. Only the abandoned-ride sweep (~30 min
    of both-silent) ends it. Going offline stops new demand, never an active ride.
  - Conversations: survive disconnects entirely; cleaned only by the empty-room rule above.
- Law: **state changes from absence of signal are slow and forgiving; state changes from
  explicit action are instant.**
- Phoenix Presence provides join/leave/heartbeat detection; we add only the grace policy.

## The sweeper

**Presence is DERIVED, not stored (SHIPPED 2026-10-21):** "online" means "a live
user channel exists right now", answered by a duplicate-key Registry that channel
processes register into at join — the Registry cannot lie, because dead processes
(clean close, crash, dirty socket death) vanish from it automatically. The stored
presence row only supplies the grace clock once no channel remains. The prior
last-writer design fell to two proven races (presence_proof_test was born failing):
a spare tab closing overwrote :online for a still-connected user, and a dirty
reload's heartbeat-timeout terminate landed after the new tab's join. Same lesson
as cookie-vs-bans: signatures/events carry claims; live questions need live sources.

A GenServer that wakes every ~60s, scans ETS, enforces every time-based death rule
**and reconciles race residue** (SHIPPED 2026-10-21): each heal restores its
invariant within one tick, with normal notices (losing cars decline their waiters).

**GeoWriter (SHIPPED 2026-10-21): the single serialized writer.** Every multi-table
geo mutation (driver_update / hand_up / hand_down / driver_offline / reindex)
funnels through one GenServer, making the cross-table checks atomic:
car+hand races, mid-ride ghosts (ride check runs INSIDE the serialized section)
and altitude orphans are now *impossible* per user, not just healed.
**CAS reconciler (SHIPPED 2026-10-21):** the recompute heals per-cell via atomic
compare-and-swap — it writes a cell ONLY if the row is provably unchanged since
its snapshot; any concurrent shift makes the CAS refuse and the cell heals at
its first quiet tick. Clobbering a live arrival is impossible by construction
(two prior designs fell to this race: snapshot-overwrite clobbered directly,
found by asking "can the counter go negative?"; diff-apply mis-measured when a
shift landed between its two snapshot reads — caught by the reconciler-duel
test, 50 short rounds of point-blank heals vs. a toggling driver).
**Torn reads: seqlock (2026-10-21) → REPLACED by pause-and-recount
(2026-10-22).** Even CAS couldn't see a TORN two-table read (parents written,
count not yet shifted — a nanosecond gap scheduler load can stretch; the
"1-in-20 flaky test" was the duel catching a real double count). The first
fix was a seqlock: one global version bumped entering and leaving every write,
the recount trusting only two identical EVEN reads (plus a 5 s time-lease
rescue for a counter wedged odd by a dead writer).
*Why it was replaced:*
- **It was unsound with sharded writers.** A seqlock requires writers to
  be serialized: the Linux kernel docs say the raw counter "does not protect
  against multiple writers" and must be paired with a writer lock; FreeBSD's
  `seqc(9)` allows "zero or one writer". Our 8 GeoWriter shards shared one
  counter with no lock, so two writers mid-op left it EVEN. Proof test, born
  failing: two entered writers plus the torn moment made the recount count
  one driver as two.
- **It starves under load.** Every driver position update bumped the
  version, even same-cell ones that change no count. At 10k drivers a clean
  snapshot window would almost never occur (FreeBSD's seqc(9) warns readers
  can starve under frequent writes).

*Now (the kernel's locking-reader form, `read_seqlock_excl`):*
`Geo.recompute_aggregates` (run by the sweeper, in the caller, never inside a
shard) pauses every shard via `Geo.with_writers_held`:
- It sends each shard a `{:hold, ...}` message. A GenServer handles one
  message at a time, so a shard can only pause BETWEEN ops: the op before
  has fully finished, and the ops after wait in its mailbox.
- Once all 8 reply "held", it copies the parents and tally tables and
  deletes altitude orphans (a parents row with no map row: crash residue),
  then releases the shards.
- The tally arithmetic and heals run after the release. Heals stay per-cell
  CAS, so a shift landing since makes a heal refuse, never clobber.

Safety:
- **A cap on how long the map can stall.** `@max_pause_ms` is 250. Each
  shard frees itself on release, on the holder's death (monitor), or at the
  cap. The holder trusts its copy only if the time since it SENT the holds
  is still under the cap (every shard's own timer started later), and the
  shard pids are unchanged (a restarted shard's fresh process was never
  held). Otherwise the result is `:skipped` and the next tick retries.
- **One recount at a time,** via `:global.trans`: two holders each pausing
  half the shards would only wait each other out.

The seqlock, `:geo_version`, every version bump and the lease rescue are
deleted.

Measured pause (bench/recount_pause_bench.exs, 8 schedulers): 0.6 ms at 1k
people, 4 ms at 10k, 28 ms at 50k. Map writes are delayed by that much, once
a minute.

Tests:
- The torn moment with a suspended (mid-op) shard: the recount must skip,
  then count once.
- Writes during a pause queue and apply in order.
- Prompt release; release on holder death; release at the cap for a wedged
  holder.
- A pause past its cap is discarded; a shard restarted mid-pause voids the
  pause.
- Orphan pruning; the sweeper ignoring a late reply.
- The duel and the storm: 20/20 repeat runs clean.
- Ten mutants, one per safety piece, all killed.

**Batched recount (SHIPPED 2026-10-23), replacing the single pause.** The
single pause grew with the world (27.6 ms at 50k). Now: many short pauses,
one batch of hexes each.

*How it works:*
- **`:geo_members`** `{{parent_cell, user_id}, role}` is the parents table
  keyed by cell (ordered_set).
  - It is written only by `set_parents/5`, the single place a parents row
    changes. There the row, the count shift and the membership rows move
    together, inside the user's own shard.
  - An unchanged role and cells (the common position update) write nothing,
    and cell lists are deduplicated on write.
- **Each pause** counts its hexes in place (`select_count` over each hex's
  key range, nothing copied), reads the stored counts, releases, then heals
  by per-cell CAS. A value CAS is sound because each batch's read is
  consistent.
- **If a pause can't be taken** (a writer stuck mid-op), the recount stops
  for that sweep.
- **Orphans** are removed through the user's OWN shard (row, membership and
  count together).
- **The sweeper runs `member_drift`** (index → parents pass plus an
  equal-count proof, like `cell_index_drift`) and per-user
  `rebuild_members` BEFORE the recount, because the recount trusts
  membership.
- **Holds are sent as PRIORITY messages** (OTP 28+, EEP 76): each GeoWriter
  creates `alias([priority])` at init, published in `:geo_writer_aliases`.

*Batch sizing — the safeguarded EWMA at a 250 µs target:*
- Predict the batch as target ÷ smoothed per-hex cost. This is
  pt-table-checksum's `--chunk-time` sizing; the EWMA estimator is the one
  TCP uses for RTT (RFC 6298).
- Never more than double the last batch (Percona's production lesson:
  unbounded growth once overloaded a cluster).
- The clock stops each pause at the target regardless.
- **Proven bound:** every pause is ≤ target + one hex. Every pause but the
  last does ≥ target of counting, so for total work W it takes ≤ W/target + 1
  pauses: within ONE pause of any algorithm (even a clairvoyant one) with
  the same per-pause cap. That is the standard greedy argument. Plain EWMA
  has no such bound.
- **The target is a requirement, not a law:**
  - Metronome uses 500 µs slices; ZGC targets < 1 ms; pt-table-checksum
    0.5 s.
  - Measured: 150–500 µs is a flat plateau, 250 the steadiest.
  - Writers take ~0.1–0.3 ms just to stop, so far smaller targets only
    multiply pauses.

*How it was chosen — all on a faithful model (`test/support/recount_model*.ex`,
38 tests incl. a writer stopped mid-op, crashes, orphans, duel, storm; same
writer code for every mode):*
- **Single pause vs versioned vs hybrid vs batched:**
  - versioned (Silo-style per-row stamps, optimistic, no pause) costs
    2.3–2.8× the recount time and 3× the memory, +17% per crossing, and
    STARVES the big cells under load (0/50 healed);
  - hybrid (optimistic, then pause) paused 10/10 at 50k anyway;
  - batched won on pause length and healing.
- **ABA bug found in the textbook versioned design** (storm 4/100 failures):
  a user passing THROUGH a cell inside the read window, then a newcomer,
  fools a value CAS. Proven by a deterministic hook test; fixed the Silo
  way (count rows carry a monotonic version, CAS on the version). Our pause
  designs can't have it: their reads are consistent.
- **Batch-size sweep** (`bench/batch_sweep_bench.exs`, realistic load at 50k,
  interleaved): every size 1–30 step 1 plus a coarse sweep to "all". Best
  fixed size 5–7, but world-specific.
- **Nine sizing rules compared:** fixed, clock budget, EWMA, safeguarded
  EWMA, AIMD, self-tuning (counting time = stop cost, my derivation — it
  LOST: 1,200+ pauses, slowest recount).
  - Safeguarded EWMA 250 µs: the steadiest across 3 runs — p99 0.51 ms
    every run, p99.9 1.2–1.6 ms, worst writer delay 2.7–3.8 ms.
  - The single pause: writers' p99.9 30–70 ms.
- **Priority holds:** no difference under realistic load (mailboxes almost
  empty — the ~1 ms "floor" was scheduling and the counting target, not
  queueing). Under a FLOOD (400 unpaced writers, queues 0–380):
  - 2–8× less waiting for writers;
  - 35–45% faster recounts;
  - batched pauses 9–14 ms vs 61–109 ms for the single pause.
  Kept.
- **High process priority:** rejected. It halves the recount's own wait but
  made users' p99 up to 4× worse (starvation, as the docs warn).

*Measured in the app* (`bench/recount_pause_bench.exs`, quiet machine, two
runs):

| People | Longest pause, old → new | Whole recount, old → new |
|---|---|---|
| 1k | 0.6 → **0.41 ms** | 2.5 → 6.5–7.4 ms |
| 10k | 4.0 → **0.61 ms** | 16 → 28–29 ms |
| 50k | 27.6 → **0.82 ms** | 80 → 70–72 ms |

- 15–198 pauses per recount.
- Writer cost: ~15 µs per crossing, ~4 µs per same-cell update (inside the
  shard). There is no pre-change measurement for comparison; the model
  predicted +55% per crossing.
- A disturbed first run read 4× worse on everything, writer cost included.
  The adaptive sizing learns from what it measures, so a noisy machine means
  smaller batches.

*Measured in the app under LIVE traffic* (`bench/recount_live_bench.exs`, two
runs). Every driver goes through the real write path; 8 paced writers send a
crossing per driver every ~2 min and a position every 5 s; there are 10
recounts 300 ms apart; then drift is planted in all 100 big hexes and one
recount runs under traffic.

| | 10k drivers | 50k drivers |
|---|---|---|
| longest pause per recount, median / worst | 1.0–1.3 / 5.1–5.8 ms | 1.3–1.5 / 6.4–6.5 ms |
| pauses per recount | 185–213 | 397–447 |
| whole recount | 90–100 ms | 165–213 ms |
| writer p99, no recount → recounting | 1.0 → 1.2–1.3 ms | 0.72 → 1.0–1.1 ms |
| writer p99.9, no recount → recounting | 5.4–9.6 → 5.2–5.4 ms | 1.4–2.8 → 2.5–2.6 ms |
| big hexes fixed by ONE recount | 100/100 | 100/100 |

- **Recounts barely touch writers:** p99 rises 0.2–0.4 ms; p99.9 stays
  within the no-recount noise of this desktop.
- **Under traffic the sizing takes 2–3× more, smaller batches** (hexes count
  slower while writers are busy). The whole recount grows but each pause
  stays ~1 ms: the trade the design is meant to make.
- **One 31.6 ms max writer update** (50k, run 2) in ~54k updates, not
  repeated. That recount's own longest pause was 6.35 ms, so it was most
  likely machine noise.
- **For contrast**, the single pause in the model under the same load:
  32–68 ms pauses, writer p99.9 30–70 ms, 53–86/100 big hexes fixed.
- **Not yet measured:** the total time paused per recount (estimated
  ~100–200 ms at 50k, in ~1 ms slices). It belongs in the planned
  sweep-timing telemetry on the production server, where the number is
  meaningful.

*Tests* (`batched_recount_test.exs` plus the aggregate, storm and fuzzer
suites):
- membership through join, crossing, mode flip, hand down and offline;
- deduplicated cells;
- a same-cell update writes no parents, membership or counts (traced ETS
  calls, non-vacuous);
- 350 hexes over many pauses;
- a stuck writer stops the recount after ONE pause;
- the hold jumps 3,000 queued messages (answered with > 2,500 still
  waiting);
- the growth cap (first batch ≤ 2 under a huge prediction);
- the clock check (no batch takes 3,000 hexes);
- drift: missing, stray, wrong-role and wrong-cell rows, plus a lone missing
  row caught by the count;
- the sweep repairs, then recounts;
- invariant #13 (membership ≡ parents) after every fuzzer op and at storm
  quiesce;
- 20/20 repeat runs clean.

Mutants: 14 killed, 2 equivalent:
- a role change not re-filed: a role change always passes through "no role"
  first (mode flips go offline first);
- the orphan check ignoring role: the shard's prune re-checks.

Decrements
also floor at 0 (ETS threshold form) and the client never renders count ≤ 0 —
belt and suspenders against any impossible number reaching pixels. Reads stay
direct-ETS and parallel. Cost: µs-scale ETS work per op, ~99% idle at 1k drivers.
**SHARDED (SHIPPED 2026-10-21):** PartitionSupervisor runs one writer per
scheduler, routed by user id — same user ⇒ same shard ⇒ same-account ops stay
strictly serialized (the only atomicity the races needed) while throughput
scales with cores. Cross-shard same-hex safety: shift_agg's emptied-cell delete
is an atomic compare-and-delete (select_delete on {cell,0,0}), so a concurrent
increment from another shard can never be lost. The sweeper heals REMAIN as the
unconditional repair layer: cross-system races (a create racing a driver_offline
lives outside the writer's walls → heal_unlawful_requests), crashes, future bugs.
Proven by the concurrency storm test: 24 parallel processes × 40 racing ops →
geo invariants (5–8) hold at quiesce BEFORE any sweep; one sweep → all 8 hold
(invariants shared with the sequential fuzzer via TestHelpers — one world-law).
(requests of riders gone past grace, abandoned rides, empty-room chat cleanup, count reconciliation), sleeps.
~40 lines. Supervised → restarts on crash, resumes next tick.

- **Naive first (decided):** full scan each tick. At hood scale: sub-ms. Honest math:
  at 100k entries with per-entry presence lookups it's ~0.5–1 s/sweep — still fine
  (own process, BEAM preemption, nothing blocks), but at that scale upgrade to a
  deadline-indexed `ordered_set` (sweep only what's due) or per-conversation
  self-deleting processes. Known, mechanical, later.

## Geo discovery: H3 cells (decided: cell-shaped from day one, real implementation)

- **Res 8** (~0.7 km² hexes) is the marker/hailing resolution.
- Client (`h3-js`): computes viewport cells and sends its COMPLETE wanted
  set as ONE `sync` message (`{"geo": [...], "agg": [...]}`) to its single
  `world` channel (Option B, SHIPPED 2026-10-21). The WorldChannel holds the
  client's watched topics as Phoenix.PubSub
  registry entries and RECONCILES each sync against what it holds: cap
  checked on the wanted set first (over 120 → `watch_limit`, nothing
  changes), unsubscribe dropped cells, subscribe new ones (never twice),
  snapshot only the new cells after subscribing, forward every watched
  broadcast down the wire. Same set twice = no-op. Since 2026-10-23 the
  topics are per LAYER (`geo:d:`/`geo:h:`/`agg:d:`/`agg:h:` + cell) and the
  user's server-derived role picks which layer a wished cell maps to (see
  "Who receives what").
- **Why full sets, not diffs (desync fix, 2026-10-21).** The first version
  sent diffs and the client tracked what the server held; a refused or lost
  sync left the two out of step permanently (reproduced in the browser:
  after a `rate_limited` refusal, home stayed blank until reload). Now the
  client keeps NO record of server state, so there is nothing to drift — the
  next sync to land carries the whole truth. Level-triggered reconciliation
  (Kubernetes controllers; full-set re-subscribe in Socket.io, Photon Fusion
  interest cells, geOps vehicle maps); diff/CRDT protocols only pay off for
  large state, ours is ≤120 short ids. Client scheduler: 250 ms settle, one
  sync in flight with latest-wins follow-up, `rate_limited` → retry at the
  server's exact `retry_ms`, timeout/error → backoff 1 s→30 s, (re)join →
  immediate sync, 60 s safety resync; snapshots/updates for cells no longer
  wanted are ignored. Verified in Chrome: the old repro heals in ~1.1 s,
  40 frantic moves → 1 sync, no ghosts, network drop → back in ~150 ms.
- **View margin = PADDED RECTANGLE with hysteresis (SHIPPED 2026-10-21,
  replaced the first "visible cells + gridDisk ring" version).** The client
  watches every cell touching a rectangle ~one cell width (√3 × average edge
  of the tier's resolution) larger than the screen on each side, at the
  marker tier and the count tiers, and remembers that rectangle + zoom
  (`plannedArea`). On each map move:
  - screen still inside the remembered rectangle AND same zoom → **no work
    at all** (4 comparisons, ~0 ms). Safe by the definition of overlap: any
    cell touching the screen touches a rectangle containing the screen, so
    it is already watched — no hex geometry, edge lengths or distortion
    assumed (H3 cell areas vary ~2× within a resolution, edge lengths at
    res 7–8 are extrapolated; a ring-based skip would have depended on them);
  - otherwise (left the rectangle, any zoom change, ride end) → recompute.
  Exact rectangle comparison relies on the map being flat and north-up
  (`maxPitch: 0`, rotation disabled in `initMap`); resizes and phone rotation
  fire `moveend` (tested), so a wider screen is always re-checked.
  **Choosing the level (2026-10-21, final):** ONE budget,
  `MAX_WATCHED_CELLS = 110` (app.js), on what is actually watched (screen +
  padding). Pick the finest ladder level whose padded rectangle is
  ESTIMATED (area ÷ `getHexagonAreaAvg`) to fit, list it once, and step one
  level coarser only if the EXACT count exceeds 110. The estimate only
  steers which level gets listed; the exact check guarantees the cap. This
  is the standard level-of-detail pattern — choose the level from a cheap
  scale measure, then load it (deck.gl TileLayer: target `tileSize`; Cesium
  3D Tiles: screen-space error; CARTO's H3 layer: zoom → resolution) — and
  it replaced an earlier two-budget version (80 visible / 110 padded) whose
  call order was steered by a tuned `MAX_CELLS / 2` threshold. Measured on
  the same 1,000 screens: old p95 8.8 ms → 5.4 ms, 1.04 H3 listings per
  recompute, no tuned thresholds left. Markers → counts on desktop at
  ~zoom 13.3–13.5 (was 13.2), coarse counts from ~11.75, floor at ~9.
  Same-zoom pans keep their tier (hysteresis); because the tier now comes
  from area, not position, that almost never differs from a fresh choice.
  **Verified (6,000 random moves: 2 desktop seeds + phone 390×844):** visible
  cells missed 0 (incl. on every skipped move), never > 110, recompute tier
  ≠ independent fresh computation 0 times; ~70% of moves skipped at ~0 ms;
  recomputes median 3.3–3.5 ms, p95 6.4–7.0 ms, p99 8.4–9.4 ms.
  Real app: car + hand at zoom 18; small pans 0 syncs, big pan 1; floor 0;
  desync repro heals in ~1.1 s; ghost ignored; ride clears and restores the
  plan; zero console errors.
  **Why:** fewer syncs (and fewer snapshots) for everyday small pans, and
  no pop-in at the edges — cars just off-screen are already loaded.
  **Cost:** ~30–100% more cells watched, so the phone also receives updates
  for cars just out of view (bounded by the 110 ceiling).
  **Prior art (researched 2026-10-21):** geOps realtime vehicle-map API
  ("a bounding box bigger than what the user actually sees", resend only
  when the view leaves it, to reduce communication load); Leaflet
  `keepBuffer` (2 rows/columns of tiles kept around the view, default) and
  `updateWhenIdle` (mobile loads only when panning ends — same idea as our
  250 ms settle); Bing Maps `SetTileBuffer` (rings of tiles outside the
  view); Flet pan buffer ("typically 0 or 1", warns larger hurts
  performance); Mirror hex spatial hashing (vis range ~10% beyond the camera
  so objects spawn just before they're visible); MMO interest-management
  hysteresis (subscribe at one range, unsubscribe at a larger one, so edge
  objects don't flicker). All agree: small margin, two boundaries.
  For the padded-rectangle skip specifically: geOps (resend only when the
  view leaves the bigger box), Leaflet `keepBuffer`, OpenLayers
  `renderBuffer` (100 px around the view; `updateWhileInteracting: false`).
  deck.gl/CARTO's H3 tile layer hit the same centre-containment problem
  ("tiles vanish prematurely") and oversamples; h3o-wasm (Rust→WASM) is
  experimental and "might be slower than h3-js", and h3-js is plain
  Emscripten JS (no WASM) — so fewer H3 calls, not a faster engine, is the
  available speed-up.
- **Browser sweep 2026-10-21 — verified:** floor + mid-ride pans send 0
  syncs (fixed a regression where every pan resent an identical empty
  set); ride tears down / rebuilds the browse layer; request-cooldown and
  too-many-new-chats banners show the right text in the real UI; 60 s
  safety resync heals a server wiped behind the app's back (~22 s, next
  tick); timeouts back off 1.1 s → 2.1 s then succeed; ghost filter for
  car/hand/count; live count updates 1→2→1; newest wins with two real tabs
  + "Use here" click; phone-size cell counts (390×844) well under limits.
- **Two pre-existing bugs found by the sweep — FIXED 2026-10-21:**
  1. *Street-level zoom showed nothing.* Plain `polygonToCells` counts a
     cell only if its CENTRE is in view ("containment is determined by
     centroids", H3 docs); zoomed in, the view often contains no centre →
     0 cells watched → empty map with a car mid-screen (old code: 278/1000
     random screens empty, 159/173 at z17; reproduced at z18).
     **Fix:** `viewportCellsAt` uses `polygonToCellsExperimental(…,
     containmentOverlapping)`. H3 source (polyfill.c) includes a cell if its
     centre is inside, the polygon's first vertex lies in it (screen inside
     one cell), or their boundaries cross — every overlap case. Fallback if
     it ever throws/is missing: centres + cells under corners and centre
     (StarRocks ships the same pinned-4.5.0-plus-fallback pattern).
     Verified before switching, 1000 random phone/desktop screens z12–18:
     never empty; ⊇ old result; contains the centre cell; all 441 grid
     sample points covered; no non-touching cells; old/new versions agree
     on centre mode. Cost: median 1.5–4.6 ms, p95 ≤ 7.5 ms per call (fixed
     per-call overhead of H3's compact walk — ClickHouse measured the same),
     one call per settled map move.
  2. *Zoomed-out freeze.* Listing every cell THEN checking the budget cost
     ×4 per zoom level out (z9 287 ms, z8.3 867 ms, z5 over a minute) per
     map move. **Fix:** estimate first — spherical screen area ÷
     `getHexagonAreaAvg(res)`; a rung estimated > 2× budget is skipped
     unlisted (area estimate is a lower bound on the overlap count: 101
     sampled skip decisions, 0 wrong). Now z8 0.1 ms, z5 0.2 ms, worst
     8.6 ms (z12).
  Side effect (expected): edge cells now count, so markers → counts moved
  slightly earlier at the time (~z13.2 instead of ~z13.0 on desktop). The
  separate 80-cell screen budget has since been removed — see "Choosing the
  level" above for the single 110 budget.
- **Viewport logic lives in `priv/static/viewport.js` (2026-10-21)** — pure
  functions (`planWatch`, `cellsInRect`, `padRect`, `estimatedCells`,
  `rectContains`), `h3` passed in, loaded by the browser as `HoodViewport`
  and by Node as a module. **`test_js/viewport.test.mjs`** (Node's built-in
  runner, no npm deps; part of `mix precommit`, a failure fails precommit)
  runs it against the same pinned `h3-js.umd.js`: NYC coverage, wrapped
  world copies, the 180° line, street zoom on 300 random phone/desktop
  screens with a 21×21 point grid, budget at zooms 3–18.5, three 2,000-move
  random walks replaying the app's skip rule against H3's exact answer, the
  overlap-mode-throws fallback, and the zoomed-out world. 5 mutants (no
  padding, skip always true, centre containment, no budget, no wraparound)
  all fail the suite. ~5 s.
- **Sync scheduler lives in `priv/static/sync.js` (2026-10-21)** — the
  "Humble Object" split (Meszaros, *xUnit Test Patterns*; Fowler's bliki):
  every rule (full wanted sets, change check, 250 ms settle, one sync in
  flight with latest-wins follow-up, retry at `retry_ms` + 50 ms slack,
  backoff 1→30 s reset on success, immediate sync on (re)join, 60 s safety
  resync, replies filtered to cells still wanted) is in `createWorldSync`,
  with the channel and timers injected; `app.js` keeps only glue (markers,
  counts layer, channel events). Injected timers rather than Node's
  `mock.timers` (described as experimental; can't intercept destructured
  imports). **`test_js/sync.test.mjs`** — 14 tests on a manual clock and
  fake channel, incl. the original desync repro and a 300-run chaos test
  (random wishes, refusals, lost replies with/without server apply,
  disconnects) that must always converge to server = wish. 10 mutants all
  caught. **Bug found by the suite and fixed:** the 60 s safety resync
  fired during a 30 s backoff wait (sending ~1 s early, defeating the
  backoff); it now stays quiet while a retry is scheduled.
  **Retry & timing policy (2026-10-21).** Phoenix's JS client has fixed
  retry tables and NO jitter (source: `socket.js` reconnect
  `[10…2000][tries-1] || 5000`, rejoin `[1000,2000,5000][tries-1] || 10000`,
  no `Math.random`), so after a deploy every phone would retry in
  lockstep. Now, all in `sync.js`:
  | Timer | Policy |
  |---|---|
  | socket reconnect / channel rejoin (`reconnectAfterMs`/`rejoinAfterMs`) | full jitter: rand·min(10 s, 1 s·2^(attempt−1)) |
  | sync retry after timeout/unknown error | full jitter, cap 30 s, reset on success |
  | `rate_limited` | `retry_ms` + 50 ms + rand·250 ms — never earlier |
  | permanent refusals (`watch_limit`, `read_only`) | not retried until the wish changes; retried once per rejoin |
  | driver/ride position heartbeat | 20 s ±20% (16–24 s, far inside the 3 min reap) |
  | safety resync | 60 s ±20%, rescheduled each run |
  Sources: AWS "Exponential Backoff And Jitter" (full jitter; no-jitter
  backoff "the clear loser"), Brooker 2022 (jitter smooths spikes; needs a
  retry policy — ours: server sync budget 60/min, one sync in flight, capped
  backoff), Google SRE ch. 22 (randomized exponential backoff; don't retry
  permanent errors; don't nest retry layers — ours are sequential: a sync
  retries only while joined, a channel rejoins only while connected),
  Retry-After guidance (honour as a floor + small jitter). The ±20% on the
  heartbeat and safety resync is a judgement call, not a standard: SCTP
  (RFC 9260 §8.3) jitters only the ~1 s RTO part of its 30 s heartbeat
  (≈ ±2% effective) — an earlier note here wrongly said "SCTP ±50%". Any
  ~10–50% meets our needs (spread fast, stay far inside the 3 min reap,
  keep the average). Verified in Phoenix's source that our functions are called fresh
  per attempt (counting from 1), reset on open, and that channels use the
  socket's `rejoinAfterMs`. Tests: 21 scheduler tests (ranges, caps,
  first-attempt, permanent refusals) + 19 mutants all caught; Chrome: 200
  draws per attempt in range, 5 back-to-back drops reconnect in 0.15–0.8 s.
  **Position send rule lives in `priv/static/sendfilter.js` (2026-10-21)** —
  distance filter (15 m browse / 10 m ride) + cell/parent change + jittered
  heartbeat (16–24 s), plus the reload seed and the haversine `metersBetween`
  the whole app uses. `test_js/sendfilter.test.mjs` (11 tests): wobble
  swallowed, 15 m N/S **and E/W**, cell and parent changes, heartbeat due at
  its drawn time, 5,000 draws in range, a simulated 10-minute parked driver
  never silent long enough for the server's 3-minute reap, reload seed,
  ride threshold. 7 mutants caught — one (dropping the longitude term of
  the distance) first SURVIVED because every test moved north; east–west
  cases were added. Chrome: a parked online driver heartbeats at 22.3 s and
  18.0 s gaps; ride positions too. JS suites: 42 tests, 26 mutants.
  **Known web-app limitation (accepted 2026-10-21, owner's call):** mobile
  browsers pause geolocation when the app leaves the screen — e.g. the
  driver taps 🧭 (opens Google Maps directions in a new tab). The ride
  survives (rides end as abandoned only after BOTH sides are silent 30 min;
  drivers are off the browse map mid-ride, so the 3 min frozen reap doesn't
  apply), and the app catches up the moment it's visible again (Phoenix
  reconnects on visibility; the next 1.5 s tick sends the overdue
  heartbeat). Two UX gaps left as-is: (1) the peer's marker/banner freeze
  with no "location paused" indication; (2) a party who reopens the app
  mid-ride sees no peer marker until the next update, because the ride
  process doesn't keep last positions. Ready design if wanted later: stale
  after ~36 s without an update (1.5 × the 24 s max heartbeat), banner
  "· location paused N min ago" + greyed marker, receiver's own clock;
  ride process stores last pos + time per party and returns the peer's in
  the join reply. Speed-scaled send cadence was also considered and
  skipped: no marker animation, and updates stop in the background anyway.
  **PubSub subscription layout — `group_by: :key` (owner's choice, 2026-10-22).**
  Phoenix.PubSub keeps subscriptions in an Elixir `Registry`, split into
  partitions (default ceil(cores/4): 1 on a small VPS, 2 on the 8-core dev
  box; each partition = its own ETS tables + one cleanup process linked to
  its subscribers). Two layouts:
  - default `:pid` — partition chosen by subscriber; `duplicate_bag` hash
    table (fixed lock striping). Adds O(1); removing from a cell scans that
    cell's watchers, O(k); a broadcast checks every partition, O(P + k);
    a disconnect's rows all sit in one partition.
  - `:key` (Elixir 1.19+, phoenix_pubsub 2.3+) — partition chosen by topic;
    `ordered_set` with write_concurrency = a contention-adapting tree (CA
    tree; Sagonas & Winblad, Uppsala; in ETS since OTP 22): AVL trees under
    a routing layer that splits/merges locks where contention appears.
    Every add/remove O(log n); a broadcast reads one partition, O(log n + k);
    a disconnect's rows are scattered over all partitions.
  Measured (`bench/pubsub_layout_bench.exs`, `bench/pubsub_stress_bench.exs`:
  1,000 simulated phones × 80 cells, mixed load ~10k pans/s, disconnect/
  reconnect storms, a "stadium" cell with every phone, 1–16 partitions):
  for sparse cells (4–16 watchers) on small servers the default was faster
  at broadcasts (~1.5× throughput under load), pans and mass disconnects
  (1.4–2.6×); `:key` was 2–5× faster at leaving a crowded cell and overtook
  on broadcast throughput at 16 partitions. All differences are µs per
  operation (~0.1–0.2 s for 1,000 simultaneous disconnects). Chosen for
  predictable behaviour as users concentrate (at ~10k users in one city a
  busy cell has hundreds of watchers, the O(k) case). Note `write_concurrency:
  :auto` wouldn't fix the default's crowded-cell cost: one cell = one key =
  one bucket and lock, and the O(k) scan is independent of locking.
  **To switch back:** swap the two marked lines in `application.ex`
  (no data to migrate; takes effect on restart). Before a large launch,
  rerun the stress benchmark on the production machine at realistic scale.
  Community experience with `:key` was nil at the time (option released
  Aug 2026; no published benchmarks), so our own numbers are the evidence.
  **`mix precommit` now needs Node 22+ on PATH** (it runs
  `node --test "test_js/*.test.mjs"`; no npm packages). The `app.js` glue
  (marker/counts hooks, channel event filters, join order) is deliberately
  thin and verified in Chrome, not by saved tests — automating it would
  need a browser runner (e.g. Playwright, ~150 MB download).
  The zoomed-out viewport test now asserts ZERO cell listings instead of a
  wall-clock limit (timing assertions flake under load; counting is
  deterministic — cf. Rust perf's instruction counts).
- **Wraparound bug — FIXED 2026-10-21 (pre-existing).** MapLibre longitudes
  are continuous (pan around the globe and NYC reads −434 or 286); H3 needs
  −180…180 and can't take a polygon spanning 180° (H3 `polygonAlgos.h`;
  deck.gl's CARTO H3 layer splits wide boxes for the same reason). Before:
  NYC on a neighbouring world copy watched 0 cells (empty map, "zoom in"
  floor), and screens straddling 180° missed the far side. `cellsInRect`
  now shifts the rect into range and splits it at 180°; the skip check
  keeps using MapLibre's continuous longitudes, which stay self-consistent.
  Tests written first and failed (wrapped copy: different cells; straddle:
  11 visible cells unwatched). Verified in Chrome: NYC at lng −434 watches
  the same 63 cells and draws the car correctly.
- **h3-js pinned at 4.5.0** (`priv/static/h3-js.umd.js`, 216,070 bytes,
  Apache-2.0, no deps). Taken from the official npm tarball
  `registry.npmjs.org/h3-js/-/h3-js-4.5.0.tgz`, verified against npm's
  integrity `sha512-uKmdPc+DuarnR+XqZxEuWOMw7KzzKROrx3MLeJpFnMOs78S9M5eZ+X5RieS9UcSFQqbeXzbfWuX/W9Pyajinqw==`
  before use. Don't bump casually: `polygonToCellsExperimental` is still
  labelled experimental upstream — revalidate (the 1000-screen check) on
  any upgrade. Sources: H3 region docs, H3 polyfill-modes RFC, polyfill.c,
  h3-js CHANGELOG, StarRocks PR #80396, ClickHouse PR #123911, h3-go PR #151.
- **Cell index (SHIPPED 2026-10-21).** `:geo_by_cell`, an ETS `ordered_set`
  (now `write_concurrency: :auto`, like every table) keyed `{cell, user_id}` → `:driver | :hand`, one
  row per membership. `cell_snapshot` reads a cell by bound-prefix match —
  O(log n + k) — and confirms every hit against the main table (an index row
  caught mid-update can't produce a ghost). Maintained only in the four
  `*_now` write bodies; same-cell position updates
  never touch it. Invariant #10 (index ≡ tables exactly) runs after every
  fuzzer op and at storm quiesce; 6 mutants (each maintenance line removed)
  all killed; the sweeper finds drift read-only, then re-derives each
  suspect user inside that user's own writer shard.
  Measured (bench/cell_index_bench.exs): 80-cell sync at 10,000 drivers
  59 ms → 0.3 ms (199×); empty cell 591 µs → 1.5 µs; +1.2 µs per cell
  crossing. Known loss: a cell holding most of everyone online (200 of 300)
  is 2× slower (k lookups vs one scan) — 0.2 ms, irrelevant. Rule, verified
  (bench/prefix_vs_guard.exs): the cell MUST sit inside the key pattern; the
  same query as a guard returns identical results 341× slower.
  Rejected: `set` {cell,user} (listing = full scan), `bag` by cell (O(k) per
  key; docs warn), cell→MapSet value (O(k) copy per change + CAS with the
  map-pattern-is-subset trap).
- **Per-user indexes (SHIPPED 2026-10-22).** The same pattern applied to the
  per-request lookups that copied whole tables.
  - **What was slow:**
    - `Chat.conversations_for` ran on every `GET /api/state` (each app load).
    - `Requests.pending_for_driver` ran on every `GET /api/state` too.
    - `Requests.decline_all_for_driver` ran on every offline, ride start or
      reap, INSIDE a GeoWriter shard.
    Each copied the entire table to find one user's rows. Proof tests were
    born failing: one conversation among 10k cost 2.5 MB of copying.
  - **`:chat_by_user`** `{{user_id, pair_key}}`: two rows per conversation.
    Write order: a send writes the conversation THEN its index rows; a delete
    removes the index rows THEN the conversation. So no interleaving can
    leave a conversation without its index rows.
  - **`:requests_by_driver`** `{{driver_id, rider_id}, ts}`, ts = the
    request's own. A create writes the index row before `insert_new`; a
    losing create undoes its row, or restores the standing request's ts.
    Every consuming path (cancel, decline, accept, a gone rider's end, decline-all)
    deletes exactly `{{d, r}, ts}` after its `take`, so a newer request
    between the same pair keeps its row. The main table's atomic `take`
    stays the only arbiter.
  - **Reads:** every index hit is confirmed against the main table, so a
    leftover row never shows a ghost.
  - **Sweeper heals:**
    - `Chat.heal_index` and `Requests.heal_index` re-add missing rows and drop
      stale ones (row by row via `foldl`, no table copy).
    - Stale request rows are dropped only past `request_repair_after_ms` (no
      timer on a request now): a younger one may be a create in flight.
    - The one possible gap (a same-pair re-request inside one second, which
      the 60 s cooldown nearly rules out) is closed by the next sweep.
    - **Request stamps (owner's call, 2026-12-05).** A request's stamp
      (`req`, what the driver's app and Accept go by) is the SECOND it was
      made. A request cancelled and made again in the same second gets the
      SAME stamp, and the driver's app drops it as the withdrawn one
      (`withdrawnReq`). Only the cooldown after a cancel or decline
      (`request_cooldown_ms`, 60 s) keeps people from that — a journey that
      switched it off hit it. If the cooldown ever becomes settable to under
      1 s (the admin panel), first make stamps unique: a serial number per
      request beside its time (stored with the row, sent as `req`, Accept
      by it), or millisecond stamps throughout. RequestsEdgeTest fails if the
      cooldown drops under 1 s.
  - **Invariants:** #11 (every request indexed, scope :all) and #12 (every
    conversation indexed from both sides, always).
  - **Tests:**
    - memory guards (lookup growth < 1/10 of the table's own size);
    - every end path and put-back;
    - the newer-row-survives case;
    - lost creates;
    - ghost and missing-row heals;
    - a send-vs-delete race;
    - write-order contracts checked deterministically by tracing the ETS
      calls (stress tests can't reliably hit a ~100 ns window);
    - 19 mutants, all killed.
  - **Measured** (bench/user_lookup_bench.exs), with 50k unrelated rows:
    - `conversations_for` 21 ms → 11 µs;
    - `pending_for_driver` 17 ms → 4 µs;
    - memory per 100 calls 12 MB → 137 KB, flat in N.
- **Every table `write_concurrency: :auto` (SHIPPED 2026-10-23).** All 14
  app tables are created through `Hoodride.ETS.new/2`, which always applies
  `write_concurrency: :auto` (OTP 25+: the runtime adjusts lock granularity
  to contention) and records the table.
  - **Before:** most tables had no write concurrency at all (one lock for the
    whole table); only the three index tables used `true`.
  - **Measured** (bench/ets_concurrency_bench.exs, our access patterns, 8
    schedulers, two runs):
    - driver rows (8 writers + 8 readers): 0.30–0.32M → 2.36–2.91M ops/s;
    - shared hot count rows (8 writers, `update_counter`): 0.11–0.14M →
      1.29–1.30M ops/s;
    - presence (200 processes): 0.40–0.52M → 3.88M ops/s.

    That is 8–10× the old setting. `:auto` beat `true` on every workload,
    most on the hot count rows (1.8×).
  - **Its one cost:** `:ets.info(t, :size)` at ~3.9 µs instead of ~0.1 µs
    (decentralized counters). Only the sweeper's few count-proof size reads
    per sweep use it: no hot path does.
  - **Enforced** (ets_tables_test.exs):
    - no raw `:ets.new` anywhere in `lib/` outside the helper;
    - every recorded table reports `:auto`;
    - one recorded table per call site;
    - a caller's own setting is overridden.

    Mutants: 3 killed, 1 equivalent. ETS uses the last occurrence of an
    option, so the explicit removal of the caller's setting is defensive.
    It is kept so correctness doesn't rest on that ordering.
- **Sweeper reads through `Hoodride.ETS.each_match`/`fold_match` (SHIPPED
  2026-10-22).** Every sweeper pass used to copy its whole table
  (`tab2list`), profile maps included.
  - **How it reads now:** each pass is an ETS `select` whose match spec
    holds the condition (expiry age, `ride_id =/= :pending`) and the
    projection (only the fields used: `{id, ts}`, ids, key pairs). Matches
    are paged 500 at a time under `safe_fixtable`. That is the Erlang
    efficiency guide's advice and Cachex's janitor pattern, plus paging.
  - **Cell index drift** is three row-by-row passes, collecting only
    suspects, instead of building sets of both map tables and the index.
  - **Ending a request deletes the exact row it read** (`select_delete` on
    the row), so a fresh re-request that landed since is never ended.
  - **Orphan-seat reclaim deletes the exact `{user, ride}`,** never a newer
    seat.
  - **Proof test, born failing:** a 10k-driver healthy world, where one sweep
    grew 4.7 MB. Now the guard is < 1/10 of the bytes scanned.
  - **Edge tests:** expiry at the TTL vs one second past it; frozen at 3:00
    vs 3:01; grace at 5:00 vs 5:01; `:pending` seats never active; every
    drift kind (missing row, stray row, wrong role, wrong cell, car+hand in
    one cell); dead-ride seats reclaimed; more than two pages of matches.
    10 mutants, all killed.
  - **Measured** (bench/sweeper_select_bench.exs), one sweep of a healthy
    world at 50k drivers (+50k requests, conversations and seats):
    - memory 32 MB → 671 KB, and the new figure is flat in N;
    - time 554 → 541 ms, barely changed: copying was never the cost.
  - **Sweep optimized by measurement (2026-10-23), whole sweep 708 → 304 ms**
    at 50k (healthy world: every driver counted at altitude, everyone online
    in the UserChannels registry).
  - **Method:** tprof call_time for call counts per function
    (bench/sweeper_tprof.exs, after `Mix.ensure_application!(:tools)`); the
    real pass functions timed one by one (bench/sweeper_profile_bench.exs);
    every change A/B'd in interleaved rounds, min and median, because
    background load swung single runs 2× (bench/drift_ab_bench.exs,
    heal_ab_bench.exs, recount_parts_bench.exs). Two earlier explanations
    (presence checks dominate; foldl is the cost) were guesses from totals,
    and the profile disproved both.

    | Phase | Before | After | What changed |
    |---|---|---|---|
    | cell index drift | 130 | 27 | `lookup_element/4` reads one field (no row/profile copy). The default check is index → map rows (hash lookups) plus an equal-count proof; the map → index passes (tree lookups) run only when counts disagree. |
    | chat index heal | 139 | 43 | One pass over index rows: owner ∈ pair, conversation exists (hash), and an equal-count proof. The re-add/stale passes run only on failure. |
    | request index heal | 57 | 16 | One pass over index rows (one-field lookup of the rider's driver) plus an equal-count proof. |
    | hex recount | 83 | 49 | Tallies via `update_counter` on a private scratch table: 2× faster than a map of tuples; `Enum.frequencies` was slowest. |
    | stale drivers | 53 | 36 | `Geo.connected?`/`grace_since` with `now` read once per pass; `presence_of` read the clock per user even when online (100k clock reads per sweep). |
    | empty-room chats | 61 | 43 | Lazy checks, most decisive first; the old code computed ride and request checks for every conversation before the `if`. |
    | unlawful requests | 53 | 44 | `:ets.member` for "has a seat" (no row copy). |
    | `each_match` | — | — | Own loop, one call per row instead of two (~250k rows per sweep). |

  - **Count proofs are sound only because of check order:**
    - the index heals verify (or re-add) rows before counting, so only
      stale rows can make counts differ;
    - the drift check skips only when the index pass found nothing.
    Under concurrent writes the counts simply disagree and the full check
    runs.
  - **Tests for each skip:**
    - a missing+stale pair that would balance the count;
    - lone wrong-cell rows, driver and hand separately (counts equal);
    - a lone stray row;
    - a stray row on a later page;
    - a row under a user outside the pair;
    - an index row naming the wrong driver;
    - exact tallies per role;
    - a connected user with an ancient stored clock;
    - no presence row means long gone.
    18 sweeper mutants (filters plus each optimization) and 19 index mutants,
    all killed.
  - **What remains is the floor of "check every row every minute":** ~9 ms
    to page 50k rows, plus one ETS read per row per check (0.15–0.6 µs).
    Presence costs a `Registry.lookup`, two ETS reads, kept because the
    registry is the race-free source of truth. Lower would mean checking
    less: dirty tracking / incremental audits, at the cost of heal latency
    — an owner decision, not taken.
  - **Measurement trap found:** a `Registry.lookup` miss raises and catches
    `badarg` inside Registry. That costs ~0.2 µs in the sweep's shape, but
    grows roughly quadratically when many happen inside one loop that
    collects a big result list (1,000 → 2 ms, 50,000 → 1.6 s). It was not
    stack depth, live old-generation heap, or GC count — the exact VM
    mechanism is unconfirmed. No app code calls it in that shape (checked);
    probes that do, measure the probe.
  - **Cost in context:** ~0.5% of one core per minute at 50k, in the
    sweeper's own process; the writers pause only for the recount's copy
    (~31 ms at 50k).
- **Send-filter + heartbeat (SHIPPED 2026-10-21):** client tick runs every 1.5s
  but SENDS only when it matters — moved ≥15m (swallows parked GPS jitter), any
  H3 cell/parent changed (instant crossings preserved), or 20s since last send
  (the heartbeat: every marker is vouched-for within ~20s; parked drivers drop
  from 40 sends/min to 3). Same filter on the mid-ride stream; the auto-arrival
  distance check still runs every tick. Industry pattern ("distance filter +
  stationary heartbeat", researched: Uber ~4s + client interpolation; we trade
  a faster moving-cadence for no interpolation code). Driver rows carry a
  last-vouched timestamp; the sweeper reaps FROZEN drivers (silent >3 min with
  a live socket — wedged app) with full decline semantics. Hands are one-shot
  by design: grace-reaped only, never staleness-reaped.
- Server: **treats cells as opaque strings — no H3 math server-side** (built this way:
  avoids the `:h3` C NIF, which is painful to compile on Windows; the server never
  actually needs cell math — clients compute cells, centroids, and viewport coverage
  via h3-js). ETS `geo_drivers: user_id → {cell, lat, lng, profile}` +
  `geo_hands: user_id → cell`. Movement across a cell boundary = "left"/"update"
  events to the two topics. (Server-side H3 math only becomes necessary for the
  aggregate-counts tier — add the NIF then, or compute parents client-side too.)
  **Superseded 2026-11-13 (step 5):** the client-computed parents were believed —
  one car could count in 4 areas anywhere. The server now does the little H3 it
  needs itself, without the NIF: `Hoodride.H3` (bit math on the 64-bit id —
  validity, parent) checks the block id and derives the cell and the parents;
  the app sends only `{spot}`. Held to the app's own h3-js by
  `test/fixtures/h3_cases.json` (605 places incl. all 12 pentagons, 1,800 bad ids).
  Going online also needs a car on file (`Accounts.has_car?`, asked once per
  appearance, not per update).
- Drivers subscribe to own cell + k-ring (demand near them, not where they scrolled).
- **✋ demand is published at cell granularity (centroid)** — fuzzing is structural;
  the server never shares a rider's exact point pre-accept.
- **Dual-cell hands (decided after research):** topic/registration cell at res 8,
  but the hand's *displayed* position is a finer res-9 cell ("spot" in the payload,
  ~174 m edge — the location-privacy literature's ~200 m sweet spot). Deterministic
  cell-snapping deliberately chosen over random noise: snapping resists
  repeated-observation home-inference attacks (noise averages out; a snap never
  sharpens). Server treats both cells as opaque strings. (2026-11-13: it now
  derives the res-8 cell from the res-9 spot itself — see above.)
- Edge cases to handle: boundary jitter (only change cells on meaningful GPS movement),
  screen-edge demand (k-ring, not strict viewport).

### Zoom-out: resolution ladder + aggregates — FINAL DESIGN (research-confirmed,
### awaiting build go-ahead)

Validated against Uber's published pattern (hex-bucketed supply/demand; driver
heatmaps refresh on ~10 min cadence — our 60 s tick is 10× fresher), H3 4.x
official cell tables, and client-rendering benchmarks (MapLibre GeoJSON fills:
we draw 20–80 polygons; benchmarks run ~10k cells/tile — 3 orders of margin;
deck.gl unnecessary). No industry zoom→res lookup exists; the confirmed general
principle is budget-driven selection, which we already own:

- **Resolution selection = the existing 80-cell budget, applied down-ladder:**
  viewport res-8 cells ≤ 80 → live markers (today's behavior). Else try res 7
  (~5.2 km², Uber's reported surge unit) → aggregate hexes with counts. Else
  res 5 → same. Else the floor ("zoom in" hint). Screen-size-agnostic like the
  guard itself; no hardcoded zoom table.
- **Server stays H3-free:** driver_update/hand_up payloads grow a client-computed
  parent chain {cell8, cell7, cell5} — opaque strings; `agg_counts` ETS tallies
  per id. V1 = full recompute on the sweeper tick, broadcast changed cells to
  `agg7:<cell>` / `agg5:<cell>` topics (zero drift by construction). V2
  incremental stays shelved — freshness is already 10× industry.
- **Rendering:** MapLibre fill layers from client `cellToBoundary` (proven in the
  res-comparison demo), color ramp by count; tap a hex → zoom into it.
- Privacy: zoomed-out observers see only counts — strictly less than today.

(Original pre-research sketch follows for history:)

- Tie H3 resolution to zoom so cells-per-screen stays ~constant (a few dozen at any zoom).
- Zoomed in (res 8): individual markers. Zoomed out (coarse res, e.g. 6/4): **counts**
  per cell ("4 drivers, 2 hands") rendered as bubbles/heat — individuals would be
  meaningless and less private. Hard floor below ~res 4: no live layer, "zoom in" hint.
- One message shape from day one: `{cell, res, markers | counts}`.
- V1 scope: markers at res 8 + hard floor. Aggregate middle tier when there's more than
  one neighborhood of supply.

### Counts design

- `agg_counts (ETS): {res, cell} → {drivers, hands}` — a derived cache; `geo_fine` is truth.
- **V1 (shipped): periodic recompute.** Sweeper-tick scans the parents table, tallies,
  overwrites `agg_counts`, broadcasts only changed cells. Zero drift by construction.
- **V2 (SHIPPED 2026-10-21): incremental hot path on top.** `shift_agg` in Geo:
  on every parents-row write (driver_update / hand_up / driver_offline / hand_down —
  the only four write paths; sweeper + ride/request code all route through them),
  diff old vs new parent cells, apply net deltas via atomic `ets:update_counter`,
  broadcast only touched cells. Within-coarse-cell movement nets to zero → no churn.
  Crossings/arrivals/departures are visible to count viewers in <2s ("living
  organism"). The V1 recompute stays on every sweeper tick as the reconciler —
  it rebuilds from truth and heals any missed shift within 60s (verified by test:
  corrupt the counter, sweep, healed). Browser-verified live both directions.
- ETS (not process state) because many channel processes read counts concurrently on join.
- **One sender per hex: `Hoodride.AggAnnouncer` (2026-11-23).** The writers
  run in parallel (one per core, by user id), so two can change one hex's
  count at the same moment. The count never goes wrong (atomic
  `update_counter`), but when each writer also READ the count and SENT it,
  two sends could cross: one read 17, another changed it to 16 and sent
  "16", the first one's "17" arrived last — watchers left on a stale count
  until the hex next changed. A re-read after sending (`reconfirm_agg`, 3
  tries, 2026-11-10) narrowed it; under a rush its tries ran out and a stale
  number still landed last (AggregatesTest's stress test failed 1 run in ~3
  on a many-core PC; never live — the 1-core server has one writer). Now a
  writer only changes the count and leaves the hex's announcer a note
  (`settle_and_broadcast`: a cast, "this hex, these sides moved"); the
  announcer reads the count WHEN it handles the note and sends the named
  sides (`announce_now`; no row = 0). An emptied hex's row is still deleted
  by the writer as it changes it (atomic compare-and-delete of exactly
  0/0) — left to the announcer, a `{hex, 0, 0}` row lingered while its note
  waited (InvariantFuzzTest), and rows vanished under the recount. One sender per
  hex — Erlang delivers one process's messages to another in the order
  sent — and the last note arrives after the last change, so the last
  count heard is the truth; no retries, no bound, no memory. Only the
  named sides are sent (the privacy law: never a side because the other
  moved). Partitioned like the writers, by HEX (`PartitionSupervisor`,
  one per scheduler). The recount's corrections go through the same
  notes. A note handled takes the notes already waiting WITH it (at most
  1,000), merged per hex — the sides any named — so a rush in one hex is
  one read and one count per side, the true one (30 cars at once were 30
  identical counts); other hexes in the batch get their own. Tests: the
  stress tests (45 repeats clean, where it failed ~1 run in 3 before;
  spreading one hex's notes over several announcers brings the failure
  back), a pin that notes queued while the announcer is busy are read
  when handled (merged: one count, the true one), a merge test (30 cars
  at once: one count, 30; another hex in the same queue its own), an
  emptied hex's row gone before its announcer runs, and the two privacy
  tests (per car change pair: 1, 0 or 0, 0 — or one merged 0; never a
  third, never ending on 1).
  `Geo.flush_announcements/0` waits for every note sent so far (tests).

## Capacity (measured 2026-10-26)

**How it's measured:** the prod build (`MIX_ENV=loadtest`: prod + dev_login +
no per-IP budgets, config/loadtest.exs) as a release in WSL Ubuntu, the
server PINNED to N cores (`taskset`; Erlang starts one scheduler per core it
may use — unpinned, a VPS uses all of them), the crowd on the other cores:
`test_load/capacity.mjs` (shards of Node processes, a WebSocket client on
`node:http` — Node 20's experimental one lost connections and hid HTTP 500s).
20% drivers driving non-stop at ~36 km/h (car updates through the app's own
send filter: a new spot or the 20 s heartbeat), 80% riders panning every
30–90 s, everyone in ONE 4 km-radius area (~50 km²) watching 7 res-8 cells
(~5 km², ~10% of it) — a DENSE, pessimistic scenario. Runner and restart
scripts: the session scratchpad (wsl_capacity.sh, wsl_restart.sh).
**CPU is "% of ONE core"** (200% = 2 cores full).

| People | 2 cores: CPU · sync p99 | 4 cores: CPU · sync p99 | Memory |
|---|---|---|---|
| 1,000 | 11% · 10 ms | — | ~310 MB |
| 2,000 | 31–37% · 13–114 ms | 34–52% · 4–9 ms | ~400–500 MB |
| 4,000 | 102–113% · 123–167 ms | 123–148% · 124–328 ms | ~780 MB |
| 5,000 | **199% (full)** · 499 ms, joins time out | — | ~1.1 GB |
| 6,000 | — | 294–327% · 355–664 ms | ~1.3 GB |

**Ceilings, this dense scenario:** 2 cores ~4,000 comfortable (limit
4,500–5,000); 4 cores ~6,000 held (one run timed joins out when 2,000
arrived at once at ~82%). ~160–210 KB per connected person.

**Why it grows faster than the crowd:** each car update goes to everyone
watching its block — more people means more cars AND more watchers per
block, so messages grow ~with the SQUARE of the crowd in one area (4,000 →
5,000: 1.25× people, ~1.5× messages). Hence 2× the cores carries ~√2 ≈ 1.4×
the people HERE; the same crowd spread over a city scales far better.
Measured per type at 4,000: in ~60 car updates/s (spot changes + heartbeats;
a parked car's heartbeat is never broadcast — geo.ex), 69 syncs, 68
heartbeats; out ~12,700 car updates/s + ~3,500 "car left"/s.

**Where the CPU goes** (`msacc` + process reductions at 4,000 on 2 cores):
delivering map updates — the WebSocket processes (encode + send, 46%) and
the map channels (receive, role check, push, 43%); socket I/O ("port") the
largest single cost, garbage collection ~1%; joins, database, map writers
under 2% together. **Not needed for the beta** (tens of people); if ever:
batch each watcher's updates (~0.5 s, one frame) — fewer socket writes;
then encode once per update; skipping the map-channel hop would move the
privacy role check, so last.

**No 28k connection ceiling — proven (2026-11-04).** Over 127.0.0.1 every
connection takes a temporary port from Linux's pool (`ip_local_port_range`,
default 32768–60999: 28,232), so a proxy on the same machine tops out there;
the tunnel reaches the app over the Unix socket instead. `test_load/
conn_ceiling.mjs` against the loadtest release in WSL (Ubuntu 24.04, open
files 1,048,576 for both sides, the release's `+Q 1048576`), 40,000
connections at ~2,000/s, each asking `GET /api/me` (answered 200 by the
app) and asking again every 30 s so the app's 60 s idle close can't free
ports:

| | over 127.0.0.1 | over the Unix socket |
|---|---|---|
| held open at once | **28,231**, then a hard stop | **40,000**, all |
| first failure | #28,232: `EADDRNOTAVAIL` (the pool is empty) | none |
| Linux's count of the app's open files | 28,263 | 40,032 |
| time | ~233 s (crawls as the pool runs dry) | ~31 s |

The app's memory peaked ~1.5 GB with 40,000 idle connections. (A first run
without the 30 s re-ask crawled to ~27,900 open, then rose only as the
oldest connections timed out — the idle close blurred it.) Past this,
memory/CPU and the configured 1,048,576 are the limits, not ports.

**Arrivals:** a burst of thousands joining at once is what tips a busy
server (join work + each newcomer widens the fan-out). The database used to
fail first — every connect read the user (pool of 5): fixed by the sign-out
DENYLIST (connects read no database; Hoodride.SignOuts — since replaced by
the in-memory sign-ins, Hoodride.SessionTokens) and the pool's
queue_target 1 s. The logger used to drop errors under bursts (Erlang drops
past 200 queued messages): connect/join lines at :debug, prod request lines
off.

**Deploys (4,000 on 2 cores):** an instant reconnect storm — all back,
p99 3.2 s. A restart with the app's own backoff: everyone back in 22 s
(retries grew to 8–10 s while the server was down; 15,609 attempts). With
the **restart notice** (HoodrideWeb.RestartNotice: `prep_stop` tells every app
"restarting" + a 4–10 s window; sync.js restartWait): everyone back in
**13.4 s, one attempt each, none refused**. A crash/kill/power loss sends
nothing: the normal backoff applies. (At 5,000, past the ceiling: 75 s.)

**Deploys with blocks (2026-11-18, 4,000 on 2 cores, 3 blocks each):**
blocks read on demand at map join made the restart slow — live (a18b040,
sign-ins all read at start-up): server up after 14.7 s, everyone back
after 68.0 s, 11,130 attempts. With sign-ins on demand + the drop-race fix:
up after 7.5 s, back after 52.7 s, 5,621 attempts (503 "try again" while
the database queue was full — never "signed out").

**The warm start (owner, 2026-11-18, BUILT — `Hoodride.WarmStart`):** the
polite stop (`prep_stop`, which OTP runs before the supervision tree stops;
before the restart notice, while everyone's still connected) writes the
connected account numbers to `warm_start.bin` next to the database
(written aside, then renamed). The next start reads it ONCE (deleted
first), then loads those people's sign-ins and blocks 500 at a time, after
the sign-ins' start-up and before the Sweeper and the web server. Fresh
from the database: a list of numbers can't be stale. Skipped, logged, and
on demand as before: no file (a crash), unreadable (`binary_to_term` with
`:safe`: no atoms made from a file), another version's, older than 10
minutes, the database failing (whole chunks kept), out of time (10 s). The
standard technique: MySQL's buffer-pool dump at shutdown / load at
start-up (on by default; AWS RDS docs). Only at a polite stop, by the
owner's choice; a save every minute would cover crashes too (AWS's advice
for MySQL; a file, never a table — a million people ≈ 8 MB) — not built.
Same test (4,000, 2 cores, 3 blocks each), three runs: 4,000 preloaded in
130–175 ms; everyone back after 31.9 / 26.7 / 26.8 s (was 52.7 s);
4,229–5,033 attempts (was 5,621); no 503s, no 403s, no server warnings.
(Run 1's 4,000 ARRIVAL step, before any restart, missed its p99 — 9.5 s;
runs 2 and 3: 4.3 / 4.4 s, as before (4.7). It came right after a run that
died on a wrong port, whose load shards likely ran on; not proven.)
WarmStartTest (35; 19 breaks), including memory after the warm start
compared whole to memory after on-demand reads, and a test that 20
requests at once for one person make ONE read (sign-ins and blocks).

**Soak (2026-11-18):** `mix test --only soak`, 10 minutes, ~66,600 rides —
memory flat at ~116.6 MB, processes ~270, no mailbox growth.

**Overload, the chosen behaviour** (Fred Hebert's "Handling Overload": pick
back-pressure or load-shedding deliberately): the map writer NEVER drops
work — every change matters. Its callers wait (back-pressure), then STOP
WAITING WITHOUT CRASHING (`GeoWriter.exec` → `{:error, :timeout}`): the
request is already in the writer's queue (OTP gen.erl sends, then waits)
and lands later, in order (one writer per user id); since OTP 24 a late
reply never reaches the caller. No retries (a second copy), no deadlines (a
late "lower ✋" must still happen), no high process priority (the writer
does fan-out work: it would starve every channel — OTP team's advice). A
ride looks both people up FIRST (`Accounts.profile/1`): a missing account
refuses the ride cleanly; a database that can't answer shows "Neighbor" —
the ride always starts and both are told (before: a failure on the second
lookup told one person "ride started" for a ride that didn't exist); its
map cleanup waits ≤1 s. A tap answers "unavailable". Only
`DBConnection.ConnectionError`/`Exqlite.Error` are absorbed; any other error
still crashes loudly. Upstream protection: per-person rate budgets, the
server's size. Known limit: the writer's queue is unbounded — under
sustained overload it costs memory, and drains once the burst ends.
Before the fix, 6,000 on 4 cores logged 192 channel crashes (writer
timeouts); after, 0. 17 tests (a writer made stuck with :sys.suspend, a
failing database), all mutants caught.

### The optimisation matrix (2026-10-26) — map batching ON at 500 ms

**A REALISTIC crowd first.** The tables above gave everyone a fixed 7-cell
view. A real phone (390×844 px, plus the app's one-cell margin) watches
15 cells even at street level (zoom 16), 34 at the app's opening zoom 14,
69 at zoom 13, up to the 110 budget at ~12.5. The harness now plans each
person's view with the app's own `planWatch` over a zoom mix (ZOOMS, default
50% at 15, 30% at 14, 20% at 13 — an ASSUMPTION), half the drivers parked
(PARKED), and times every 10th driver's car updates send → receipt (car
delay). Same dense 4 km area. Its old heartbeat began 30–60 s late — the
server's 60 s idle limit closed a few test riders: fixed (the app was fine).
Realistic views cost ~3× the old test: 4 cores carried ~4,000, strained.

**What was built (all behind switches, test-first, 14/14 mutants caught):**
- App: at most ONE redraw per screen frame (priv/static/mapframe.js;
  before, every car update regrouped and redrew every marker on screen).
- Server: MAP BATCH (`:map_batch_ms`, WorldChannel): each map channel holds
  its updates on its OWN timer (never a shared clock — every channel would
  send at once), keeps only the newest per car/hand/count cell, sends
  everything before any reply or "role" (a sync's snapshot is never
  followed by an older position), checks the role LIVE once at send time,
  and drops what's held on a role change. Protocol 3 (the app reads
  "batch"). The full suite also passes with it on (`MAP_BATCH_MS=500 mix
  test`; the 8 `:per_message` tests are skipped there). The MEGA MONSTER
  with batching on (400 × 4 waves × 300 s, chaos ×3; the monster judges
  every batch item by the same laws — its selftest has 3 batch cases):
  365,925 batches carrying 1,519,529 map items, L1–L8 all PASS, 0 replies
  over 1 s, idle memory flat after each wave (183 → 183 → 189 → 185 MB).
- First rejected, then BUILT: encode-once. A micro-test of ONE message
  (6,000 encodes 19 vs 18 ms; ~3 µs each) said "not worth it" — wrong
  context: under load that 3 µs is paid per update × per watcher, and once
  batching cut the frame writes, the profile (tprof inside 300 map channels
  at 4,000 people) showed JSON encoding at ~36% of a channel's time. Now
  the map writer encodes each update ONCE (Geo `with_json`: the broadcast
  carries `json` beside the plain update) and a batching channel puts it in
  its frame as-is (Jason.Fragment); batching off still sends the plain
  update (no `json` on the wire). Holding a message = one assigns update
  (was three). Tests: Hoodride.MapJsonTest (json is exactly the update;
  batch bytes identical with the switch on and off), count privacy covers
  `json`; 18/18 mutants. Switch `:map_encode_once` (MAP_ENCODE_ONCE=0) only
  to measure against. A/B, same build, alternating off/on ×2, 4 cores:
  CPU 53→38% (2k), 110→94% (4k), 174→157% (6k) — 10–14% where it matters,
  LESS than the profile's 20–25% estimate (tracing overstates small fast
  functions: the profile picks the target, the A/B gives its size); memory
  −33% / −19% / −15% (one shared binary per update instead of a copy in
  every watcher). 2,000-at-once arrival bursts at 6k failed with it on AND
  off (3 of 4 runs): burst noise. GC was ~4% of scheduler time: not tuned.
  Rejected without measuring: WebSocket compression (CPU per watcher).

**Results (server on 4 cores, realistic crowd), at 4,000 people:**

| Setting | CPU (one core) | Frames out/s | Car delay p50/p99 | Memory | 6,000 people |
|---|---|---|---|---|---|
| batching off | 213% | 28,798 | (the generator choked) | 1.4 GB | overloaded |
| 250 ms | 149% | 7,122 | 0.28 / 2.0 s | 1.5 GB | 2,000-at-once arrivals slow |
| **500 ms (default)** | **97%** | **4,222** | **0.44 / 1.1 s** | **1.9 GB** | arrivals p99 7 s, otherwise fine |
| 1 s | 88% | 2,438 | 0.81 / 1.6 s | 2.5 GB | arrivals slow |
| 2 s | 91% | 1,579 | 1.26 / 2.5 s | 2.8 GB | passed (luck: same CPU as 1 s) |
| 500 ms + view cap 60 | 89% | 4,250 | 0.46 / 1.3 s | 1.5 GB | passed |
| 500 ms + view cap 40 | 91% | 4,381 | 0.49 / 1.2 s | 1.6 GB | passed |

0 server errors in every run (one known start-up line on a fresh database).
Why 500 ms: most of the merging happens in the first few hundred ms; past
it CPU stays flat while memory and delay grow. The delay is invisible:
cars show as ~170 m spots, which a car at 36 km/h crosses in 17–35 s.
Batching halves the server's work AND the phones' (and cloudflared's,
not measured). Realistic capacity, 4 cores: ~4,000 strained → 6,000 fine
(only the slowest 1% of 2,000 joining in one instant wait ~7 s — a
restart, which the restart notice spreads over 4–10 s).

**View cap: kept at 110 (owner's call).** Cap 60 = ~8% less CPU and ~18%
less memory, but below zoom ~13.5 (a ~5 km-wide view) people see counts
instead of cars; 40 measured the same as 60 (zoom 14's 34 cells fit both);
30 would show counts at the opening zoom 14 — not an option. **FUTURE: if
memory becomes the limit, cap 60** — change MAX_WATCHED_CELLS in app.js
and keep the server's @max_watch (WorldChannel) just above it.

**Final numbers, all optimisations on (realistic crowd, 2026-10-26):**

| Server, area | 2,000 | 4,000 | 6,000 | 8,000 |
|---|---|---|---|---|
| 2 cores, dense 4 km | 26% | 60–76% | 113% (5% of joins fail, car p99 3.9 s) | 188% FULL (18% of joins fail, car delay 3 s) |
| 4 cores, dense 4 km | 38% | 94% | 157% | — |
| 4 cores, city 15 km | 19% | 37% | 58% | 99% (car delay 0.5 s steady) |

(CPU = % of one core: 2 cores max 200%, 4 cores 400%.) At 10,000 on 2
cores new sign-ups failed (database requests queued > 2.5 s behind a full
server, refused) — degrades, never crashes. **2 cores (the launch VPS):
comfortable to ~5,000 online at once in one dense area, far more spread
over a city. Upgrade to 4 cores at ~3,000–4,000 regularly online in one
area** (headroom for cloudflared, not in the test, and restart bursts).

**What breaks first: ARRIVALS.** A newcomer opens a socket, joins two
channels, subscribes ~34 cells and gets a snapshot of each — 2,000 at once
is ~68,000 subscriptions + snapshots in seconds, beside the live traffic;
staying costs ~2 small frames a second. Only a restart brings everyone at
once; the restart notice spreads it over 4–10 s. **Lever if crowds grow:
scale the reconnect window with the number connected** (e.g. 5,000 people
over ~20 s) — a small change to HoodrideWeb.RestartNotice. Not built.

**Reading CPU: idle schedulers SPIN.** An Erlang scheduler with no work
busy-waits briefly before sleeping, and the OS counts that as CPU — more
schedulers, more spin. At 4,000 people on 4 cores the schedulers' own
accounting (msacc) showed ~84% real work while the OS said ~118%: ~30% was
spin. So 2 cores looked CHEAPER than 4 for the same crowd (60% vs 94%), and
the earlier "2× cores = √2 people" was partly spin. Harmless (it yields to
real work at once), but judge fullness by reply times and msacc, not
`top`.

**What's left on one server:** each watcher's channel still RECEIVES every
update on its cells (batching merges what it sends, not what it gets):
~25% of a channel's time is that receive itself. Phoenix's fast path
(broadcasts straight to the connection) was REJECTED: it bypasses the
channel, so it would undo per-watcher batching (a cell gets an update only
~every 5 s per watcher — per-cell batching merges almost nothing; estimate
~120% CPU at 4,000 vs batching's ~95%), and the live role check at send
time would be gone (fixable only by unsubscribing synchronously before
every role change). Profile with batching + encode-once at 4,000 people:
map channels ~75% of process work, connections ~22%, map writers ~3%.

## Distances (2026-10-27)

The app shows distances ("🚗 Maria is on the way · 0.9 mi away"; the
peer card) from positions, with no routing service: Google/Mapbox cost per
request and send trips to a third party; a self-hosted router (OSRM) is $0
per request but a server of its own plus regular map rebuilds — the real
upgrade if true ETAs are ever wanted. So: the straight line × 1.3, the
established "detour index" / "circuity factor" (Cole & King 1968; Love &
Morris 1979 — it beat the grid "Manhattan" distance on urban samples;
Ballou, Rahardja & Sakai 2002 by country; Boscoe et al. 2012, 66,000 US
locations: road and straight-line distance correlate r² > 0.9, exceptions
at shorelines and barriers). Measured factors: US grid cities ~1.18–1.20,
city pairs median 1.235, ~300 European cities ~1.34, curvy suburbs > 1.5;
1.3 is the usual middle (owner's choice after the research). An average,
not a route; shown plainly ("0.9 mi away" — owner dropped "about");
under 0.1 mi, "nearby". Ride apps
use real routing and fall back to the straight line.

**Miles or km, automatically (owner: automatic, no setting).** The
standard: the user's locale looked up in Unicode CLDR's unit preferences
for ROAD length — the data iOS's and Android's own formatters use — which
give mile to US and GB only, kilometer to everyone else. Browsers can't do
the lookup yet (TC39 "smart unit preferences", Stage 1) and no JS library
does it (Globalize, FormatJS and ICU4X format units but don't pick one;
Elixir's ex_cldr_units does, server-side, at the cost of the whole CLDR
data set for a two-entry answer), so distance.js does it: the first
`navigator.languages` entry that names a region; else that language's
likeliest region (`Intl.Locale(...).maximize()`: en → US); else miles (the
US launch). Not Intl's default locale: Chrome builds it from the UI
language and can lose the region. Known limits: iPhone Safari takes the
region from the chosen language, not the Region setting; small mile-using
places (Guam, the Isle of Man, some Caribbean states) get km unless their
browser says en-US/en-GB — CLDR's own answer, which a later Auto/mi/km
setting would cover. "Nearby" is the same real distance in both units
(< ~160 m by road). Tests: distance.test.mjs (9); 9/9 mutants.

**In chat and requests (owner: "a rider messaging a driver already shows
consent").** Someone NOT DRIVING shares their ~170 m block — never a
position — with a person by messaging them or asking them for a ride.
Online drivers are public as cars, so theirs is never attached
(UserChannel.shareable_spot: a well-formed block, not an online driver's).
The block travels only WITH what's sent (never streamed): the latest per
sender per conversation (Chat, `:chat_spots`), and per request stamped
with that exact request (Requests, `:request_spots` — served only while
the same rider/driver/time request is open). Both go to that one person,
live and in /api/state with an age counted on the SERVER's clock (phones'
clocks can be off); both disappear with their conversation or request (and
the repair passes sweep strays). The app (priv/static/distance.js,
HoodDistance) measures to the best position it may have: the ride
partner's exact one → her request's pickup block, while it waits —
picked on the map or "Current location" alike (no age: a place, the
block as she sent it) → the block they show on your map → the block they
last shared, with its age ("0.6 mi away · 20 min ago") → nothing. The
pickup comes before her ✋ on the driver's map (round Z2 review; owner,
2026-12-06; "Current location" too, round AA4: a pickup in her own block
followed her later messages, a reload back): his number is how far
he'd drive to pick her up, the place 📍 and 🧭 take him after Accept, and
one number whether her ✋ is in his view or not (it had jumped between
her ✋ at home and the café she picked) — in the request banner, the 📋
list and the chat header alike, redrawn as the request starts or ends.
The card opened by tapping her ✋ ("✋ needs a ride · …") measures to
her ✋: it's about where she is (owner, 2026-12-06, round AA2). Her ✋ still shows where she is.
Her own block is kept beside the pickup for after it (the newer of the
request's and one already held — a reload put back the older: round AB2);
once the request ends, her own block again, with its age. A car
that LEAVES your map (offline, out of view, hidden by your request or
ride) keeps its last block and the moment it left, in this app only
(`noteCarsGone`, 2026-11-24 — the rider's chat went blank): measured like
a shared block, with its age; of the two snapshots the newer wins. Cars
only (public anyway); a ✋ isn't kept. No expiry — the age says it;
gone with the peer, with a reload (the map's memory), and with a ride
with them (they've driven since) — a ride seen live, or, after the phone
was away, the request it knew of found gone at the reload (a missed ride,
or just a decline or a request that ended: the server keeps no ride history to tell
them apart — owner, 2026-11-25 — so a blank distance, which his car on
the map fills in again; an ask whose answer never came counts as known).
Stamped when the car is removed, not at
the next redraw (no screen frames in a background tab), at its latest
block (a car in a cell the view left but the server still sends reads
live till that cell goes). Ages on the wall clock (`Date.now()`: the
page's steady clock stops while the phone sleeps, w3c/hr-time#115), for
shared blocks too. "Last seen" means when this phone last KNEW, not
when it found out (every socket message, Phoenix's heartbeat answers
every 30 s, says it was live; 45 s of silence is a gap). Two gaps: the
SAME connection silent — a frozen tab (iOS holds its messages, hands
them over on waking): the burst right after is old news, dated to the
silence's start; the connection LOST: the new one's news is fresh, only
what the reconnect's snapshots find missing is dated to the loss (a
connection that died silently — no close, replaced at Phoenix's
heartbeat timeout, its late close never reaching socket.onClose — is
noted lost by the world channel's error: laststall). Cars
hidden meanwhile (a mode switch) take the same date. Once cleared for a
ride or a vanished request, no older block is taken
again (a late snapshot dropping their stale entry). (2026-11-24/25
reviews.) The
privacy policy says so ("who sees what"). The chat box note "📍 Drivers you
message see roughly where you are (about a block)" is OFF since 2026-10-29
(owner) — commented out in index.html and app.js, to bring back. Why blocks: a
distance IS a location (trilateration located Grindr, Tinder, Bumble,
Hinge users from distances alone); "snap to grid" was the fix Recon and
Hornet adopted, and a fixed grid reveals nothing more however often it's
asked (random noise can be averaged out). Tests: shared_spot_test (9),
hot_paths (state survives a reload), distance.test.mjs (5); 14/14 mutants;
Chrome, two signed-in sessions (localhost and 127.0.0.1, stand-in GPS
~450 m apart): the driver, who can't see the rider on the map, reads "0.4 mi away" from the rider's message; the driver's reply carries no block;
the request's block reaches the driver's waiting list; both survive a
reload; a cancel removes the request's block while the chat's stays; no
console errors. (Running dev servers need a restart after this change: the
new tables are created at start-up, which every deploy does.)

## Profile photos: our own copy, made at sign-in (2026-10-27, BUILT)

Built as planned below: Hoodride.Avatars (+ AvatarsOffPlug in tests),
HoodrideWeb.AvatarController, the `:avatar` pipeline with HttpBudget's
`config:/name:` options (burst 40 — the shared GCRA budget allows burst + 1
at once, like every budget here), migration 20261027042532, the start-up
step in Application (folder made, unreferenced old files removed), the
privacy wording, priv/static/avatarretry.js. Tests: avatars_test (16),
avatar_serving_test (10), the Facebook sign-in tests rewritten, a test that
the budget stays 2× reveal's (WorldChannel.reveal_per_minute/0); 17/17
mutants (incl. a redirect to an ALLOWED host must still not be followed, a
lookalike host `evilgoogleusercontent.com` refused). Chrome: the user's
photo loads from /avatars/…; signed out → 401; a missing photo → 🙂, retry
at ~1.7 s and ~4.2 s, then stops. The Chrome check caught a real bug: the
"reset the retry count when an image loads" rule also fired for the 🙂
(which always loads) — a missing photo retried every 2 s forever; it now
resets only when one of our photos loads. Load test config left identical
to prod (a guard test caught an extra override). Untested until the keys
exist: real Google/Facebook downloads (Facebook Development-mode
behaviour is the thing to watch on deploy day).

Plan as agreed:

Owner asked whether provider photos are stored or loaded from Google/
Facebook. They were HOTLINKED: every viewer's phone fetched them from
Google/Facebook, telling them (viewer IP + Referer) who looked at whom;
Google's links can rot into a silhouette between sign-ins (developer
reports), and Facebook's tokenless picture address returns a SILHOUETTE
for apps in Development mode (Meta's own reference) — every Facebook user
in our beta. Privacy-minded platforms (GitLab's asset proxy, Lemmy's
image_mode, forum avatar caches) serve outside images themselves. Plan
(owner-approved after research rounds):

- **At sign-in** (Hoodride.Avatars): download ONE small copy. Google: the
  `picture` link with the documented size suffix `=s128-c` (People API
  image sizing), falling back to the link as given. Facebook: with the
  signed-in user's OWN token, `/me/picture?redirect=0&width=128&height=128`
  (Meta's reference) → its `url`, unless `is_silhouette` (→ no photo, 🙂).
- **Safe fetching** (OWASP SSRF): https only; hosts allowlisted
  (`*.googleusercontent.com`; `*.fbcdn.net`, `*.fbsbx.com`); NO redirects
  (they bypass the check); 3 s; ≤ 512 KB; the type from the BYTES (JPEG,
  PNG, WebP), never the header. Any failure: keep the current photo (or
  none) — sign-in never fails for a photo.
- **Stored** as files next to the database (prod /var/lib/hoodride/avatars),
  random 22-character names (unguessable, uncountable); `users.photo` =
  `/avatars/<name>`. An unchanged photo keeps its name (byte-identical);
  a new one gets a new name (browsers cache forever, a change shows at
  once); once the account is SAVED with it, the replaced file is kept a DAY
  (socket tokens carry the old link that long), then deleted — if the save
  fails, the new file goes at once and the old one stays the account's
  (`Avatars.keep_if_saved/3`, 2026-11-08: the old one used to be retired
  before the save); deleting the account deletes it at once;
  start-up removes any file nothing points to (older than a day).
- **Served** at `/avatars/:name` to SIGNED-IN users only; the name must
  match the pattern exactly; `Content-Security-Policy: default-src 'none'`,
  `nosniff`, `Cache-Control: private, max-age=31536000, immutable`
  (private: Cloudflare must not cache past the sign-in check).
- **Own budget** per account: burst 40, 120/min = 2× reveal's (20 names at
  once, 60/min) — a photo is only learned through reveal, chat or a ride,
  and each loads once per device. Off in dev/loadtest like the others.
- **The service worker skips `/avatars/`** (it stored every response,
  errors included, and kept others' photos after sign-out).
- **A failed photo**: 🙂 at once, then up to 2 retries (~2 s, ~4 s,
  jittered) while still on screen.
- **Existing outside links** cleared by a migration (🙂 until the next
  sign-in). Privacy policy: "a small copy of your profile photo, refreshed
  when you sign in, deleted with your account"; the line saying Google/
  Facebook can see when a photo is shown goes. `/privacy#delete-account`
  = Meta's data-deletion instructions page.

## Looking users up when things fail (2026-10-26)

Audit of every place a user is read or written (owner asked "all the
issues that come with getting user"). Sockets read no database (token
carries name/photo and names its sign-in, checked in memory); chat and
requests use the connection's copy. The rest:

**DONE:**
- **Opening the app never mistakes "can't reach" for "signed out".**
  `boot()` used to show the sign-in screen for ANY failure of /api/state —
  a deploy (Cloudflare 502), a database hiccup (500), the rate limit (429),
  no signal — though the session was fine. Now priv/static/boot.js
  (HoodBoot): only 200 `{user: null}` or 401/403 is signed out; anything
  else shows "Can't reach Hood Ride — retrying…" and retries with the
  reconnect backoff (HoodSync.reconnectBackoff), the server's Retry-After
  (seconds, capped 60 s), and at once on `online`/visible. The sign-in
  buttons start hidden ("Connecting…"). Rule as auth clients state it:
  clear only on 401/403, retry network/5xx. Chrome: server stopped →
  "retrying…", started → in by itself, no reload. 12 tests, 8/8 mutants.
- **The reconnect reload retries.** A failed /api/state after a rejoin
  waited for the NEXT rejoin (a live connection may not have one for
  hours); now it retries with the same backoff, and judges the answer with
  HoodBoot.classify (a 500's JSON body used to read as "logged out").
- **A database hiccup during reveal isn't "gone".** Accounts.profile/1
  tells nil (no account) from {:error, :unavailable} (the pool/SQLite
  couldn't answer); reveal now answers busy names with `later` (a batch:
  that name and the rest — a struggling database isn't asked again in the
  same breath) or `busy` (a tap: the app says "Couldn't reach the server —
  try again"), with `retry_ms` = the pool's own `queue_target`
  (WorldChannel.busy_wait_ms/0). It used to read "Not available" for good.
  The allowance is spent before the lookup, as before (scraping stays
  costly). 5 tests, 5/5 mutants.

- **A deleted account no longer comes back after a restart (privacy
  hole, reproduced by a test that failed on the old code).** The denylist
  reloaded from `users.logged_out_at` — deleted WITH the row — so after any
  restart within a day a leftover socket token (n/p, no database read)
  reconnected as the deleted account. Now revocations have their own table,
  `sign_outs` (user_id key, `at`; the later wins, never the older), loaded
  at start-up; deleting an account is ONE transaction done FIRST (row
  deleted + revocation saved): a database failure → 503, NOTHING changed
  (then: still signed in, still on the map — see the reversal below) and a
  retry works — it used to revoke
  first, so a failed row delete left the person signed out, unable to
  retry, and the account came back at their next sign-in. (Reversed
  2026-11-19, owner: the account is shut down — signed out, off the map —
  before the row goes, because between the erase and the teardown someone
  it blocked could see it; a failed erase now leaves it signed out, and
  signing in again the retry works.) Sign-out saves
  to the table too (and the `logged_out_at` column HTTP sessions still
  read). The table stays small with NO database work in the Sweeper (owner
  asked why the sweeper would need the database — it doesn't): rows only
  arrive with a sign-out or deletion, and that same write drops rows older
  than 30 days, as does the start-up load; the Sweeper still trims the
  in-memory copy. Migration 20261027032653 copies existing sign-outs.
  revocation_test.exs (8), 9/10 mutants (1 equivalent: the load's 30-day
  filter, redundant after the start-up trim — kept as a safeguard).

- **Sign-in: a database failure gets the friendly page.** Saving the user
  at the end of sign-in raised a raw error page; the callback now catches
  ONLY database errors (DBConnection/Exqlite) → 503, the same page; no
  session is made; a bug still crashes. The page (HoodrideWeb.SignInPage,
  2027-01-01): "Sign-in didn't work — try again." or "busy", in the
  reader's language, with a way back — also past the sign-in budget (429)
  and when the database can't say who's signed in. Never a 502 or 504:
  Cloudflare puts its own English page in their place.
- **Sign-out: complete, or clearly not done.** It refused in memory first,
  then wrote the database; a failed write left the app HALF signed in (the
  HTTP session — which reads the database — still valid, the socket —
  which reads the denylist — refused: an app that opened but never
  connected). Now the database step comes FIRST (column + `sign_outs`, one
  transaction), as with deletion: if it fails NOTHING changes (still signed
  in everywhere), the server answers 503 and the app says "Couldn't sign
  out — try again" (OWASP: a sign-out the server couldn't make is a failed
  one). The app forgets this phone's leftovers only after success.
  Tests: real failures (a table renamed inside the test sandbox); 7/7
  mutants. Chrome: a normal sign-out still lands on the sign-in screen.

- **The database off the busiest paths.** (a) WHO YOU ARE: every HTTP
  request read the user row (`Auth.session_user`) — after a restart,
  thousands of /api/socket_token + /api/state calls queued for a pool of 5.
  Sign-in now puts name, photo and provider in the (signed) session — they
  change only at sign-in, which always makes a new session — and a request
  checks, in memory: the session is < 30 days old, and the denylist (now
  restart-proof) holds no sign-out or deletion after it began. Measured:
  ZERO queries for a signed-in request. Sessions from before carry no name:
  checked the old way (one read) until the next sign-in — nobody signed
  out by the switch. Revocation tested with no database read and after a
  simulated restart (CVE-2026-86533's lesson: a reloaded user whose
  revocation record was never checked). (b) ONE QUERY, NOT ONE PER PERSON:
  `Accounts.profiles/1` (`WHERE id IN …`); /api/state (ride partner, every
  chat partner, every request) = 1 query (was 1 + N); reveal of 10–20 names
  = 1 query (was one per name), its per-name allowance and privacy check
  unchanged (in memory). A busy database: /api/state → 503 (the app
  retries — never a state with people missing); a reveal batch → ALL its
  names `later` (one query fails as one). hot_paths_test.exs (counts real
  queries via Ecto telemetry), 9/9 mutants.
  **Measured** (2 cores, 4,000 people, a deploy restart; the harness's
  phones now make the app's real reconnect calls — fresh socket token,
  then /api/state — which it hadn't, so earlier deploy numbers flattered
  the old code): BEFORE, 5,329 server errors on those calls (socket_token
  4,240, state 1,089), only 2,720 of 4,000 states reloaded, 608 log errors,
  the logger in drop mode twice, everyone back in 45.7 s. AFTER, three
  runs: 0 server errors on those calls and every state reloaded, every
  time. Recovery time (23–44 s) and arrival bursts swing as much between
  identical runs as between before and after: noise; the zero errors are
  the repeatable gain.
- **Join deadlines no longer crash during a deploy.** Each connection's
  10 s "must join" timer could fire while the old server was stopping,
  after the user-channel registry had shut down: "unknown registry" — 124
  errors in one second of a deploy (older code, exposed by the repeat
  runs), burying any real one. The timer now does nothing when that
  registry is gone.

- **"Neighbor" corrected mid-ride** (owner: "do it"). A database that
  couldn't answer at a ride's start shows the partner as "Neighbor"
  (overload fix) — and it stayed for the whole ride, only a reload fixing
  it. The ride now remembers whose name it lacks and asks again (the
  pool's own patience, doubling, at most 30 s, for as long as the ride
  lasts); once known it tells the RIDE channel (`peer`: id, first name,
  photo — only the two seated people can join it) and stops; an account
  gone meanwhile is dropped. Accounts.retry_wait_ms/0 is the one wait
  (reveal's busy_wait_ms uses it too). The app's handler updates the shared
  peer object (banner, open chat title, open card). 4 tests, 7/7 mutants;
  the app handler itself is glue, not run in a browser (it would need a
  real ride started during a database failure).
Backups (when added) must expire and be named in the privacy policy. The
one kind there is so far — each deploy's database copy (deploy/db_copy.sh,
for putting the database back if a new version fails) — does both since
2026-12-06 (owner): kept up to 14 days — removed once older than 13
(`prune-old 13`) by a run at midnight UTC daily (`hoodride-copies-prune.timer`,
on time: no random delay and `AccuracySec=1s` — systemd's default lets a
timer start up to a minute late; 13 + the day between runs; round 11 found
14 + a day + an hour) and at each deploy. That holds while the server is
on: off at midnight, the missed run comes at boot (`Persistent`), and a
copy due then outlives 14 days by as long as the server was off (Slack, for
comparison, removes deleted data from backups within 14 days) — and named on the
privacy page, deleted accounts included (DeployRollbackTest works the 14
out from the unit files; PrivacyTest). Before, the newest 3 stayed whatever
their age. A server set up before then needs `setup.sh` run again for the
daily removal: deploy.sh stops and says so until the timer is on. An empty
copies folder is fine (a "found nothing" once failed the daily run).

## Data model (reference — the durable subset is just `users`)

Conceptual relations (live in memory; only users on disk):

```
users          (SQLite: id (a RANDOM integer, not a count), name, email, photo, provider)
conversations  one per pair, created on first message or at ride start
messages       belong to conversation (NOT to requests — chats outlive requests)
requests       point at conversation; lifecycle above; rider creates, driver answers
rides          born from an accepted request; carry pin, started_at
```

Separate lifespans → separate structures: users(years) / conversations(while occupied) /
rides(hours) / requests(while both are around — no timer since 2026-12-04) /
positions(seconds).

## Push notifications (Web Push — backend era)

- Open standard, $0: Phoenix signs with VAPID keys and posts to the browser vendors'
  push services directly. No Firebase/FCM account, no per-message cost.
- Purpose: reach a phone whose socket is dead ("something happened, come back") —
  incoming message, incoming request, accepted/declined, driver arrived.
  Does NOT enable background GPS (nothing does, on the web).
- Routing via Presence: recipient connected → channel push; past grace → web push.
  Same presence machinery, second delivery leg.
- Caveats: iOS delivers only to an installed PWA (16.4+) → "Add to Home Screen" is a
  real onboarding step, especially for drivers. Android works in-browser too.
- Push subscriptions (endpoint + keys per device) are **durable by necessity** → SQLite.
  Durable set becomes: users, push_subscriptions, (later) blocks, ratings.

## Frontend status (built, mock-driven)

Two screens (login, map). Mock auth in `localStorage`. Mock drivers wander; mock riders
(✋ hand + direct incoming request) exercise the driver side; canned chat replies.
Implemented and tested: both modes, GO ONLINE/OFFLINE, ✋ toggle with cleanup,
multichat (per-peer history, unread badges, chat list when >1, straight-open when 1),
request lifecycle incl. Cancel request + race guard, Decline keeps chat + re-request,
pin placement/moving (pin wins for pursuit & Navigate), wake lock, PWA install,
state-aware banner. The mock `auth` object and MOCK-commented blocks in `app.js` are
the backend swap points; screens/flows don't change.

**Copy a chat message (2026-10-26, owner chose "tap → Copy chip"):** tap a
bubble (or Enter) → a "Copy" chip; tap Copy → the whole message is
copied, "Copied ✓" ~1.2 s, gone. One chip at a time; a second tap, another
bubble, an outside tap or the person's scrolling closes it (the app's own
scrolls — new message, opening the chat — are told apart by where the app
put the chat). Press-and-hold stays the phone's text selection (partial
copies); a tap during a selection shows nothing. Why not a button per
bubble: person-to-person chat apps don't (clutter, mis-taps; Google
Messages / Sendbird use a per-message menu); why not long-press-to-copy:
Safari allows the clipboard only inside a real tap. Fallback: execCommand
copy on plain http, else "Couldn't copy". priv/static/msgcopy.js
(HoodMsgCopy) + test_js/msgcopy.test.mjs (12 tests, 9/9 mutants);
Chrome-verified with real clicks. The chip is where Report/Block can go.
The chip FLOATS (owner caught v1 inserting it into the list, which pushed
every later message down): absolutely positioned inside the scrolling
message area (moves with its message, no re-measuring), placed by
HoodMsgCopy.place — BESIDE the bubble's empty side (WhatsApp), else ABOVE
it (iMessage), else BELOW (the chat's start would clip it). Plain
positioning, not CSS anchor positioning (Baseline only Jan 2026; Safari 26).
Measured: no message moves at 1,333 px or 390 px; every chip beside its
message there ("Couldn't copy", 106 px, flips above a full-width message on
a phone). Tap area 72×45 (::before, Apple 44 pt / Material 48 dp; WCAG
2.5.8), Escape closes and refocuses the message, aria-label "Copy message",
no iOS tap flash. 18 tests (2,000 random placements never cover the bubble
or leave the chat), 8/8 placement mutants.

## Backend build order — status (Oct 2026)

1. ✅ Phoenix + SQLite(users) + session auth. Google OAuth server flow coded,
   **waiting on credentials** (see GOOGLE_SETUP.md). Until then `/api/dev_login`
   (dev-only) gives the mock buttons real sessions — two browsers = two real users.
2. ✅ Presence + geo channels (opaque cells, h3-js client-side). Grace via sweeper.
3. ✅ Chat: routed through recipient's `user:<id>` channel, ETS conversations,
   created on first message, `/api/state` rehydration.
4. ✅ Requests (atomic `:ets.take` transitions) + GenServer-per-ride +
   `ride:<id>` two-party channels + naive sweeper (60s: request expiry,
   geo grace, empty-room chat cleanup).
   Verified by channel integration tests (`mix test`): full flow,
   cancel-vs-accept race, join auth, decline/re-request.
5. ✅ Aggregate tier SHIPPED (2026-10-21): budget-driven ladder (markers →
   agg res7 → agg res5 → floor, same 80-cell budget at every rung), client
   parent-chains keep the server H3-free, `agg:<cell>` read-only channels,
   sweeper-tick recompute with change-only broadcasts, MapLibre hex fills
   with count labels, tap-to-dive. Browser-verified across all four rungs.
6. ⏳ Later/maybe (owner decides): ratings, block/mute, request-cooldown,
   push notifications (installed PWA)

Dev notes: the app is the repository's top folder (frontend = `priv/static/`), run with
`mix phx.server` → http://localhost:4000. `?demo=1` forces the old mock world.
Demo-mode request flows mirror the real protocol but stay client-local.

## Coming back as what you were (driver/rider)

A reload or a sign-in restores the mode last PICKED on this device, per
account (priv/static/modestore.js, HoodModeStore: `hoodride_mode_<id>`,
"driver" or "rider" only; blocked storage = nothing remembered, nothing
breaks). What the server knows wins in hydrate: an online shift and riders
waiting → driver; a ride → its role; a waiting ride request or a raised ✋
→ rider. The MODE only: a driver comes back OFFLINE unless the server has
them on the map — going online is always a tap and a location. Kept across
sign-out (same person, same mode); someone else on the phone starts as a
rider; deleting the account forgets it. Same device only (across devices
would be a database write per switch). Tests: modestore.test.mjs (6), 7/7
mutants; Chrome: driver → reload → driver, offline; rider → reload → rider;
a second account starts as rider; its deletion removes its key and keeps
the other's; signing back in restores driver. Also live-checked (a
parked fixture car): with "driver" saved, a waiting request and a raised ✋
each come back as rider. The demo remembers its mode too, under its own
key (`hoodride_mode_demo`), offline.

## Your car (BUILT)

What a rider looks for on the street — colour, make, model (Uber: make,
model, plate; Uber paints the map car in its colour; rider safety advice:
"check that the make and colour match"). **No plate** (owner's choice).

* **Set** in Settings → "🚗 Your car", or in the box Go online opens when
  none is set ("Add your car" → "Save & go online"). Colour from a list (the
  common US colours first — iSeeCars 2025: white, black, gray, blue, silver,
  red ≈ 96%), make with suggestions under the box (36 common makes,
  HoodCar.suggest: starts-with first, then a later word — "benz" →
  Mercedes-Benz; at most 6; our own list, not a <datalist>: Chrome drew
  that popup outside the page, far to the left, where no test could see
  it; ↓/↑/Enter/Escape work); any make can be typed — make/model databases go stale, and this needs no
  outside service), model free text. Server rules (User.car_changeset; the
  form's car.js mirrors them, a test keeps the colour lists equal): all
  three required, spaces trimmed and squeezed, 1-24 characters (graphemes),
  and Unicode category C (control, zero-width, right-to-left override)
  REFUSED, not stripped — a stranger reads it on a card. POST/GET /api/car;
  503 when the database can't answer.
* **Required before going online — in the app.** The server doesn't check
  (that would be a database read on every location update); a modified app
  going online without one just shows "Driver".
* **Who sees it: riders only** — the name lookup for a rider looking at a
  car (`reveal`, one and batch), the ride's driver side (`ride_started`,
  the name retry's `peer`), /api/state's ride (when you're the rider) and
  open request. Other drivers never get it; a rider's own car (if they
  once drove) never travels. Shown on the car's card ("Silver Toyota Prius"
  / "0.2 mi away") and the rider's banners ("🚗 Sam is on the way · Silver
  Toyota Prius · 0.4 mi away", "🚗 Sam has arrived · …").
* **Read only when needed:** Settings opening, becoming a driver (so Go
  online is usually instant) — never on page load. The name lookups were
  already one query; the car rides along in it. Deleted with the account
  (it's columns on the user row). Edits show on the next tap.
* Map colouring (Uber-style) skipped: cars sit at their block, so it
  wouldn't help find them; the ride partner's exact marker could be tinted
  later from data the app already has.
* Tests: car_test (14), car.test.mjs (6); 15/15 mutants. Chrome (rider
  test account + an auto-accepting fixture car with a car set via the API):
  the card shows it; the ride banner shows it, also after a reload; Go
  online without a car opens the box, a wrong entry names the fields,
  saving goes online (on the map); the second Go online asks nothing;
  Settings shows and edits it; a right-to-left override sent as a JSON
  escape is refused (400).
* (The "server doesn't check" above is old: since step 5 the server refuses
  a car update with `no_car` — `Accounts.ready_to_drive?/1`, kept on the
  connection once true.)

## Payment I accept (owner 2026-12-02, BUILT)

How riders can pay a driver: **tags, as on YouTube** — typed, Enter or a
comma makes a bubble with ✕, Backspace in the empty box takes the last one
off. Hood Ride never handles money; it's a note riders read before asking.

* **Rules (server, `Hoodride.Payments`; the app's `payments.js` checks the
  same at once — one shared fixture, `test/fixtures/payment_tags.json`):**
  1 to **5** tags; each tidied as a name is (hidden characters and
  direction tricks dropped, NFC, spaces squeezed), then **2 to 24 counted
  as X counts** (the chat's own counter, `Hoodride.MsgCount`: CJK and emoji
  2 — "Transferência bancária" is 22, "微信支付" 8) plus a **96-byte**
  backstop; no two alike, capitals ignored. **Names only:** links (a
  scheme, `www.`, a `word.word` domain), emails and @handles, `$cashtags`
  and phone numbers (5+ digits, any script) are refused — every rider who
  taps the car reads them; a handle goes in chat once a ride's agreed. All
  limits in `Hoodride.Limits` (`payment_tags_max` …); a JS test reads them
  from there.
* **Free and Cash: kept as themselves, shown translated** (owner,
  2027-01-01; they were saved as the driver's word of the day): picked, or
  typed in the driver's language, they're stored and sent as "Free" /
  "Cash" (`HoodPayments.keep`) and read in each reader's language wherever
  shown — Settings, the form, the card, past trips (`payShown`). A word
  saved before (`Efectivo`) counts as the choice for readers of that
  language and becomes it at the driver's next Save.
  The same for a past trip's car (its parts kept, `car_parts`) and the
  server's stand-in name "Neighbor" (`nameOf`): nothing ready-made is kept
  as one reader's words.
* **Offered: only "Free" and "Cash"** (translated), as tappable chips —
  owner: no brand names, a driver's country is unknown (Venmo means
  nothing in Kenya). Anything else is typed. "Free" for neighbors giving
  lifts; combinable ("Free" + "Cash" reads as "tips welcome").
* **Required to go online, as the car is:** Go online → the car form if
  none, then this one ("How riders can pay" / "Save & go online"); the
  server refuses a driver update with `no_payment` (after `no_car`). Saved
  payments can't become empty (an empty list is refused), so a yes stays
  yes, as the car's.
* **One release only — pages from before (owner, 2026-12-02):** a page
  open across the deploy (protocol 4, or none) went online with the car
  alone for one release. Removed with protocol 6 (2026-12-04): every page
  needs a way to pay.
* **Told honestly:** a "no_payment" refusal (the app thought it had some)
  takes the app offline and opens the form — never "online" with no car.
* **Stored** as a JSON list on the user row (`users.payments`, an add-only
  migration); `POST /api/payments` (JSON only, its one field); read with the
  car (`GET /api/car` → `{car, payments}`). Deleted with the account.
* **Who sees them: wherever the car goes, riders only** — the card
  (`reveal`), the ride (`ride_started`), /api/state's ride and open
  request. Shown as bubbles under the car on the card: what was typed,
  exactly as typed (never translated); the two offered, in each reader's
  own language. Other drivers never get them.
* **Privacy page (owner-approved wording, 51 languages, effective
  2026-12-02):** the riders row adds "and the ways you take payment … and
  know how to pay … Other drivers don't see them. Hood Ride doesn't handle
  payments or ask for payment details: you and your riders settle up
  yourselves"; the account row adds "your car and the ways you take payment
  if you drive" (the car was missing there too).
* **Privacy page, sign-in records (effective 2026-12-06, 51 languages):**
  "up to 30 days after you last use the app" (renewed weekly, so 23–30 in
  fact), "a few per signed-in device" (replaced ones stay until they
  expire), "expired records are deleted within a day" (`Hoodride.TokenPrune`;
  TokenPruneTest ties the promise to `Limits.token_prune_every_ms`). Owner
  chose to ship it; still on the lawyer list to confirm before launch.
* **Icon:** 🪙 coin (Fluent Emoji, MIT, as the others) — owner: not a
  dollar sign, a driver's country is unknown.
* Design guidance followed (2026-12-02 research): chips 2+ characters,
  the limit shown before it's reached ("2/5"), a refused tag keeps its text
  with the reason, 44 px taps (Visa, Red Hat, Material, Semrush, Discourse's
  20-character default — 24 here for other languages' longer words).
* Tests: PaymentsTest (rules, the shared fixture), PaymentsApiTest (save,
  refusals, the gate, who sees them), payments.test.mjs (the same fixture,
  limits read from limits.ex); journey `payments` (Go online asks after the
  car, + Cash, a link refused, comma, duplicate, Backspace, ✕, saved and
  online, the rider's card shows them, 5/5 hides the box, none refused —
  proven by breaking the go-online ask and the card).

## Saved places: on each rider's phone (owner 2026-12-08, BUILT)

Home, Work and the rider's own named places — up to 10 in all
(`HoodTripStore.PLACES_MAX`) — kept on the phone only, beside the trips
(`priv/static/tripstore.js` `readPlaces` / `savePlace` / `removePlace`,
localStorage `hoodride_places_<user>`), removed with the trips at sign-out
(`forgetAccount` / `forgetAll`). Nothing about them reaches the server.

- Settings: a "📍 Saved places" row → its sheet (Home, Work first, each Add
  or Edit; then her own; "Add a place", off at 10 with the reason said). The
  editor: a name (her own places only — Home and Work are named by the app),
  the address, an optional pin picked with the request form's picker in its
  own mode (`state.pickArmed === "place"`: the banner "📍 Move the map to put
  the pin on this place", Set / Back to the editor).
- The request form: her saved places are the first chips under the pickup
  and destination boxes (called by their names there only), before the
  recent places (a recent one that IS a saved place is offered once, by
  name: the same words, and a recent one without a pin, or — the saved one
  pinned — a pin within 30 m;
  a pin-only saved place hides its own pin as a recent pickup. Offered
  still: a recent pinned place at the words of a saved one without a pin,
  or pinned more than 30 m from the saved pin — `renderRecentPlaces`). A
  tap fills the box as a recent place does (`useRecentPlace`): the address
  and the pin — the driver is sent those, never the name (journey
  `savedplaces`, break-proven). A pin-only place is offered for the pickup
  only (a destination needs words); the editor says so while a pin is set
  and the address box is empty — "Without an address, this place can only
  be a pickup." (owner, 2026-12-09: pin-only kept — a gate, a park corner).
- The demo: the same, in a storage of its own on the page (`demoPlacesStorage`).
- Riders only: a driver's Settings has no row (rounds SA/SB review). The row's
  note: the first two places' names, "+N" for the rest, or "No places yet" (its own words, agreeing with
  "places"). The sheet: "Saved on this phone until you sign out".
- The editor checks the address as the request form will (100 counted, the
  byte cap, stacked marks) — said on Save, not at every Send. Its pin: the
  Settings drawer closes first (the picker sits under it), Back says "Back",
  a request form's own picking is ended properly first (its words kept for
  the next "Request ride"), a ride's start ends the place's picking (back to
  the editor). An update reload,
  a Google refresh or new Terms wait for the editor (busyView, refusedReload).

- Sheets close Google's way (material-web's dialog; owner, 2026-12-09:
  "follow the standard"): a sheet the user closes (Close, Cancel, its
  backdrop, Escape, Save) or the app closes when done (the Requests list
  at a ride's start or an Accept, a block finished) is shut at once but
  fades out 0.2 s (hideSheet, `.closing`), its backdrop taking taps only
  meanwhile — a quick double tap's second tap on Close lands there, not on
  what's under it; then nothing waits. Nothing on opening, no other tap
  guard: a slower double tap, or one whose first tap brings something up
  under the finger (Set → the request form, a car → its card), isn't
  caught — as Google's. It replaced 0.6 s "ignore every tap" guards (after
  a Close, and after the request form, the Saved places list or the editor
  came up), which ate real quick taps. A fading sheet counts as gone
  (mapOutOfSight — counted as covering, the payment form's fade kept a
  first-time driver from being asked for a number). Another sheet
  coming up meanwhile ends the fade at once (its backdrop shown: a
  MutationObserver after hideSheet) — one already up under it (Trips under
  the map-app chooser, Blocked people under Block) ends nothing, so those
  fade as any; reduced motion: none. A sheet hidden
  FOR something else goes at once (hideNow): picking a pin, the editor and
  the list taking each other's place (the place editor always), the list
  closed back to the drawer after a pin, the phone question's Add or going
  offline, the Requests list's Chat, the request form ended (the chat
  closed, another person's chat opened, Ride/Drive switched, a ride's
  start, the server), Saved places ended in Drive (switched, or a
  reconnect finding Drive). A fade cut short still does what it was to
  do once faded (the Requests list's rows cleared).

- Placing any pin (a saved place's, or a request's pickup or destination) is
  one step: "Set" or "Back", nothing else. The top bar's account picture and
  Ride/Drive are off until then (owner "go", 2026-12-09 — the standard pin
  step of Google Maps, Grab and Uber; Settings or Drive opened over a
  half-placed pin was most of rounds SA–SE's bugs). One map: a second live
  WebGL map is a risk on phones' browsers.

## Trips: on each phone (owner 2026-12-03 – 12-07, BUILT)

Trips live only on the phone (`priv/static/tripstore.js`, localStorage per
account), written when a ride starts, gone at sign-out. Each keeps who you
rode with, their car and payments if they drove, their number if they added
one, and the ride's places as the rider set them (`placesOf`): the words,
and a point when she picked it on the map (a pin). Both phones keep them.

- "Current location" pickup: where she was when she tapped "Send request"
  (owner, 2026-12-07). The form runs live GPS while it's open with
  "Current location" (`gpsNeeded({form})`, as GO ONLINE: a good reading
  from the live watch, never a remembered one); Send waits for one
  ("📍 Finding your location…", 15 s, then "Still finding…"). Her exact
  point goes with the request, marked `live: true`; the server keeps it
  with the request in memory and gives the driver only her block (and a
  trip length measured from its centre) until he accepts
  (`RequestDetails.preview/1`), the point with the ride (`exact/1`). A
  request that ends otherwise: served to no one, its row removed within
  ~6 minutes (the repair pass). Trips keep a
  not-chosen point only when `live` (an older app sent her block's
  middle; a pickup address typed with no pin sends only that too — the
  words are the pickup: owner, 2026-12-08). No point: her words only, and
  "Open in maps" searches them.
- The ride's price (owner, 2026-12-07): `price`, as the request set it —
  0 a free ride ("Free ride"), shown as the request showed it
  (`amountText`); an older trip has none and shows no line; a price past
  the server's cap is dropped.
- A kept point is never wiped (`update` merges: the ride's places
  written again with words only, or none — a reload's re-read — keep it).
- Recent places in the request form: her rider trips only, newest first;
  a pin-only place is offered as a pickup only (a destination needs words).
- Nothing exact reaches the driver before Accept. The privacy page says
  so.

## Admin panel v1 (owner 2026-12-10, BUILT)

/admin — for whoever runs the install. Every piece follows a published
standard (the owner's rule: no wheels reinvented):

- **Who is the admin:** a sign-in's PERMANENT account id, `google:<sub>`
  (`admins` table) — never an email: Google's Sign in with Google best
  practices ("Use the sub claim as the unique and permanent user
  identifier… don't use email address as an identifier"). The app still
  never asks Google for anyone's email.
- **Becoming the admin:** only a ONE-TIME ADMIN LINK made on the server
  (`deploy/admin_link.sh`, installed root-owned as
  /usr/local/sbin/hoodride-admin-link — run with the account's password,
  NOT a password-free rule: it makes an admin). It runs `bin/hoodride
  eval` (Release.admin_link: its own VM opens the database, like
  `migrate`), never `rpc` — rpc hands the app's real release cookie to a
  command line other users can read (review round 1); eval's VM joins
  nothing and gets a random throwaway cookie. (Rounds B9/B10: the RUNNING
  app's own command line carries its real cookie too — every release
  start passes it as -setcookie — readable through /proc by every user on
  the server, the system's own daemons included. So the app runs NO
  distribution (RELEASE_DISTRIBUTION=none, rel/env.sh.eex — Elixir's mix
  release docs): no node port and no epmd, nothing the cookie could open;
  `rpc` and `remote` don't work, on purpose — every server tool uses
  `eval`, which never starts distribution. As a second layer the tunnel's
  user doesn't see other users' processes at all (ProtectProc=invisible in
  deploy/cloudflared.service); SudoRulesTest.) Never "the first visitor
  becomes admin" (the setup-token pattern: OneUptime, Infisical; Mastodon's
  and Discourse's server commands). The code is Phoenix's own sign-in link
  recipe (phx.gen.auth, read in deps/phoenix): 32 random bytes, only the
  SHA-256 kept (`admin_claims`), 15 minutes, used once, claimed in ONE
  delete (two can't both win); a newer link replaces an older. The link
  puts its code in the session and redirects (off the address bar; the
  browser's history and the proxy's log saw it — once, 15 minutes). Only a
  code that's waiting is kept: another site sending junk to /admin/claim
  can't replace a real one.
- **Signing in from a computer** (owner, 2026-12-11: the app itself is
  phone-only, so "sign into the app first" was a dead end there): signed
  out, `/admin` shows Sign in with Google itself — Cloudflare's check
  first when it's on, exactly as the app's sign-in (turnstile.js → POST
  /auth/start; admin.js), then `/auth/google?admin=1` as a WHOLE sign-in
  (any account, no hint; `:oauth_admin` in the session). Back from Google
  the app sign-in happens as usual, then the admin step below (a waiting
  link claimed, or the account already an admin) — and every way back
  (refused, cancelled, not an admin, check not passed) lands on
  `/admin?signin=…`, never the phone-only app.
- **Signing in:** someone signed into the app confirms with a Google
  round trip (it proves this browser holds that Google account's session;
  Google may answer at once, without asking for a password) — `/auth/google?admin=1`, the "refresh" path: Google must come
  back as the SAME account (login_hint = its sub) — except "Switch
  accounts" (`&switch=1`, owner 2026-12-31: signed in, not the admin):
  Google's picker, any account, refused in a ride or with a request out
  (at the start and on the way back); the account before is signed out of
  this browser only — all that signing out does when signed in nowhere
  else, else just its open app closed (`sign_in_ended`) — and what it left
  saved there goes (`others.js`). Then an ADMIN SESSION
  opens ON THE SERVER (review round 1): the cookie holds a random token,
  its SHA-256 (hex) and times kept in the database (`admin_sessions`,
  owner 2026-12-29 — phx.gen.auth's tokens table: an update's restart keeps
  the admins signed in), read there on every request as phx.gen.auth
  reads its tokens — no copy in memory (test-gap review: a cache let a
  sign-out racing another request come undone); when last used written at
  each admin page (never a page's own background asks). Its session over:
  a page the admin goes to is sent to sign in, and back after; anything a
  script asks for (Fetch Metadata: `sec-fetch-dest: empty` — the search as
  you type, Show more, a save in place, the background asks) gets a plain
  401, as Google's IAP answers scripts, and admin.js has the browser go to
  the page itself; the cookie's dead token is left as it is (`let_go/1`) —
  so a late answer from before a new Google confirmation doesn't put the
  old cookie back (GitLab #607459; adminsigninrace.mjs); a new one written
  BEFORE the old is ended (busy: the old kept); ended ones deleted at
  sign-in and daily (TokenPrune) — so "Sign out of admin"
  ends it (the database refusing: busy, try again) and a copy of the
  cookie opens nothing after (OWASP: logout invalidates server-side).
  An hour without an admin page (owner, 2026-12-30, from 15 minutes: NIST
  SP 800-63B-4's most, and Google's own Admin console's), 8 hours at most
  (OWASP's Session Management Cheat Sheet: absolute 4–8 h). Google signs a
  browser it knows back in without asking, so this bounds a stolen cookie,
  not someone at the unlocked computer (later: a passkey before risky
  actions — Google takes no request to ask again). Every
  admin request checks it all again: still signed in, still that account,
  still an admin, still fresh (HoodrideWeb.AdminAuth). Limits in
  Hoodride.Limits (admin_link_ms, admin_idle_ms, admin_max_ms).
- **Layout** (owner, 2026-12-11: one narrow column left a desktop's width
  unused): a top bar (title; Sign out of admin on the right, wrapping under
  it when narrow), then the sections as cards in one grid — Google's "feed"
  canonical layout (developer.android.com, adaptive canonical layouts: a
  grid "from a single, scrolling column to a multi-column scrolling feed")
  in web.dev's CSS pattern (`repeat(auto-fit, minmax(min(100%, 300px),
  1fr))`, "RAM"): as many 300 px+ columns as fit, one on a phone, no
  breakpoints. Cards per PatternFly's dashboard guidelines (one topic, a
  title, the action at the bottom, 16 px gaps, most used first). Up to
  1400 px wide, then centred. Plain CSS (admin.css) — Google's own web
  library (Material Web) is in maintenance mode since 2024, and the app
  has no Tailwind; when pages come (admins, approvals, bans), Google's
  navigation rule: a bar at the bottom on phones, a rail on wider screens.
  Journey `admin` checks a desktop window (cards in one row) and a phone
  (one column, nothing sideways).
- **Forms:** Phoenix's protect_from_forgery; the admin pipeline alone
  reads an encoded form body (4 KB) — the rest of the app stays JSON-only.
- **The server dashboard:** the Phoenix team's LiveDashboard at
  /admin/dashboard, behind the admin pipeline AND its live connection's
  `on_mount` (the official README: "put authentication in front of it";
  the socket can be reached without the page), and checked again every
  minute: signed out elsewhere, idle or over → closed. "← Admin" in its
  menu goes back to the panel (owner, 2026-12-11: it felt apart) — its
  documented `additional_pages` (HoodrideWeb.DashboardBackPage; it has no
  "back to my app" link of its own). Its request logger
  is off (it needs an endpoint plug the app doesn't run). One cosmetic
  loss: an inline `style="width:…"` on the Applications tree is refused by
  the CSP (a nonce can't cover a style attribute) — accepted. The `/live` socket is HoodrideWeb.AdminLiveSocket: no open admin
  session, no connection at all (LiveView's own accepts anyone until a
  page joins — review round 3); no long-poll, 64 KB frames (EEF-CVE-2026-121807's
  workaround; Phoenix 1.8.18 has the fix too). The strict CSP stays: its
  scripts and styles allowed by a per-page nonce (its official
  `csp_nonce_assign_key`; HoodrideWeb.AdminCsp), plus `font-src data:`
  there only (its icon font is inline — the admin journey saw it
  refused). OS data via Erlang's `os_mon`. Its Ecto page is
  PostgreSQL-only: empty on our SQLite.
- **Currency:** the browser's own list and names (Intl.supportedValuesOf
  + Intl.DisplayNames — Safari 15.4+), searchable by name or code, saved
  as the ISO code (`settings`); a browser without them keeps a plain
  three-letter box. The search rebuilds the list (iPhone's Safari shows
  hidden options all the same — WebKit 255335); code and sign are
  bidi-isolated (U+2068…2069) for right-to-left pages. A write re-reads
  the settings from the database (never patched in memory). Settings are
  read into memory at start
  (Admin.warm_settings): the app's page doesn't wait on the database (if
  that first read fails, the next ones try until one works).
- **Error log:** Erlang's own file handler (`logger_std_h`), warning and
  up, 1 MB files — the current one and 4 older (Hoodride.ErrorLog) — and,
  as the privacy policy says of error logs, no line kept past 14 days
  (Limits.error_log_keep_days: the daily pass, TokenPrune, drops older
  lines with the handler paused a moment; review round 19) — beside the database
  (/var/lib/hoodride/errors.log, ERROR_LOG_PATH). The app's user can't read
  the journal and shouldn't. "Download" gives it straight (owner,
  2026-12-05: our log lines carry no personal data); a file the rotation
  moves away mid-read is skipped. A path it can't write is logged and
  skipped — never a failed start.
- **Known costs, accepted (review round 4):** the dashboard's Processes
  page lists every process each refresh — one per connected person — so
  with very many people connected it's heavy while an admin keeps it
  open. And LiveView puts the page's session (signed, not encrypted) in
  the dashboard page itself, as every LiveView does: a script running on
  that page could read the admin's tokens — the strict CSP with a nonce is
  what stands in front of that. `errors.sh` reports "error log: can't
  write" (the Download would be empty). A database hiccup while an admin
  opens a page: "Sign-in is busy right now — try again in a moment." (503,
  `AdminAuth.status/3` `:busy` — the check couldn't be made), or "Couldn't
  load this page right now — try again in a moment." (503 — the page's own
  reads refused, `AdminPage.unavailable/1`); the admin time kept — never
  signed out for it — the dashboard's minute check carrying on. (Its idle
  clock: not restarted by "Sign-in is busy", when the check itself
  couldn't be made; "Couldn't load" comes after the check passed, which
  restarted it as any page does) (rounds 41, 42: the Today card's numbers ask
  every minute, and one busy moment cost a Google sign-in).
- **Confirm what can't be undone** (owner, 2026-12-19 — NN/g, Microsoft:
  confirm only the irreversible or high-impact; undo or nothing for the
  rest, never every button): Dismiss (reports), Lift ban and Keep ban open
  a fold first, its button naming whom it's about ("Dismiss reports: {name}",
  "Lift the ban on {name}", "Keep the ban on {name}" — in the other 50
  languages the action, a colon, the name: never a name declined into a
  sentence); Ban and Reject were folds already, their buttons now name the
  person. The opener stays, a tap closing the fold again; and a Cancel
  after the button (owner, 2026-12-29 — Material's confirmation: the action
  named, Cancel beside it; AdminPage.fold_cancel/1, a type=button that
  admin.js shuts the fold with, under the opener's guard, focus back on
  the opener; shown only once the script that makes it work has marked the
  page — `admin-js` on <html>, admin.css: GOV.UK's progressive
  enhancement — so on rows loaded later too, never a dead button);
  a click within the settle time after a fold opens is ignored (a
  double-click's second click lands on its button — Chromium's
  InputEventActivationProtector). Stop / Allow reports stay one tap (undone
  in one); Approve stays one tap WITH an undo (owner, 2026-12-19 — NOT
  otherwise undoable: no "un-approve" existed): its greyed row says
  "Approved" with Undo — brought by Approve's own answer
  (`done=approved&who=<id>`: a `<template class="admin-undo">` holding the
  approval's stamp, offered only while it is this admin's), with no clock:
  it stays until the next save or leaving the page (round B6 — Flutter
  3.38/Material 3: a message with an action stays until acted on; the
  10 s timer before kept producing edge cases). The server takes back only
  that very approval — this admin's, its `approved_at` unchanged (Fowler's
  optimistic offline lock), however late; People's approved rows "Take
  back approval: {name}" behind a confirm fold (Approvals.take_back/3). Either
  leaves them as before — waiting in their own place, when they asked kept
  (asked only by opening the app under Everyone, since turned off: not asked);
  never asked, still not (approving never makes up a date: round B5) —
  stopped where approvals are on, recorded; admins are never stopped.
  Approve changes nothing for someone already approved; an Undo or take
  back that finds nothing to undo says "Nothing was taken back." (a fact,
  not a reason). The turn-down kept for an Undo comes back with it (next
  batch) — since the cleanup batch only for a page drawn before it: today's
  Approvals Approve is refused for anyone turned down. Approve carries what
  its page saw (`seen`: the person's `decision_version`, a count every
  approve, turn-down and take-back adds one to — Fowler's optimistic
  offline lock, Rails' lock_version, HTTP's If-Match; never a time: two
  turn-downs in one second told apart): a turn-down the page didn't see
  (another admin's, meanwhile) refuses it — "Not approved — they were
  rejected meanwhile." (on Approvals the row kept greyed saying so — only
  a refusal saying what became of that row keeps it, `data-row-said`,
  round C2; on People the row stays, shown turned down, its Approve now
  for that one); the one it saw, or that one taken back meanwhile, lets it
  through (a conflict only when the same thing changed: round C1); a value
  no page draws (empty, out of range, a list or a map): nothing changes,
  never "meanwhile"; none (a page from before it): unchecked; approved
  meanwhile by another admin: "Already approved" — the state as it is, a
  calm note, never silence (cleanup batch). After any save, the form that
  was pressed stays where it was on screen — a note drawn above it moves
  nothing in view (admin.js; CSS Scroll Anchoring's aim, its anchor the
  pressed control, as the spec's priority candidates; the browsers' own
  does nothing at the page's very top, Safari's none before 27): measured
  once the done note went to its corner, the browser's own adjustment
  applied first (reading scrollY), so never moved twice; never while the
  admin scrolls (a scroll in the last 150 ms — a script's scroll ends an
  iPhone's flick) nor when the answer asks something of them (`data-asks`,
  "Continue with Google" must be seen) (rounds D1–D2). Not yet: "in view"
  under a pinch-zoom on iPhone (innerHeight there follows the zoomed view;
  unproven in Chromium, whose emulated pinch leaves it — next batch, on a
  real iPhone). Lift/Keep of one appeal share `name="appeal-<id>"` (one open at a
  time); one rule for every confirm fold's opener (round B6 — the
  leading-edge guard against double clicks): the first click acts at once,
  another within the settle time of the last open or shut is cancelled,
  either way — by time, as Chromium's protector, since iPhones report every
  tap as one click.
- **Saves in place** (admin.js, owner 2026-12-15: every Save reloaded the
  page and jumped to its top): progressive enhancement, Turbo Drive's
  pattern — every admin POST form (not sign-out) sent from the page with
  fetch, the server's answer unchanged (Post/Redirect/Get: Back never sends
  it again). A redirect to the same page, or an answer that is a panel page
  in the same language: its `<main>` put in place by **morphing** (owner,
  2026-12-19 — the standard of Turbo 8, htmx 4, LiveView: idiomorph 0.8.0,
  0BSD, vendored as priv/static/idiomorph.min.js, npm's sha512 checked) —
  the page's elements updated, never replaced: the field being typed in
  stays the same element, an input method's composition carried on (round
  B2: a save landing mid-syllable doubled it, 김김민); each part's
  listeners on elements through hoodAdmin.listen (dropped on restart —
  morphed elements persist); row folds carry ids (ban-fold-, reject-fold-,
  unban-fold-, lift-/keep-fold-, dismiss-fold-r<first report>,
  report-chat-) so idiomorph pairs them, never rebuilding a fold closed
  around a kept field. What the admin has under their hands elsewhere is
  still decided by hand first, into the new page, then morphed in
  (Turbo's permanent elements, by hand: a form known by where it goes and
  its hidden fields — every one unique on its page; a value carried only if
  the admin changed it and what it stood on is still what the server has —
  another admin's change, a "Back to the default", wins; an open `<details>`
  kept open, the field they're in still theirs; never the form sent, never a
  hidden field — the stale-page guards always the new page's), the head's
  color and icon links followed, the address replaced without its one-time
  words (`hoodAdmin.once`: done, error, saved, removed, which, confirm,
  confirmed — a test keeps every redirect's words on that list). Anything
  else the browser loads itself: another page (signed out, sent elsewhere),
  a refusal that is no panel page (a 403 after a sign-out in another tab),
  an answer past `Limits.admin_save_ms` or cut off after it came (the save
  may have been made: the page as the server has it, never "Couldn't
  reach"). Only a 429/503 that is no panel page says "Couldn't save that…"
  (the request never reached the action), and only a fetch that got no
  answer at all says "Couldn't reach…" (the menu's `data-failed`,
  `data-reach`). What came of it in its corner (`.admin-toasts`: top right
  on a computer — top left right to left — just above the menu's bar on a
  phone, measured, a variable only the phone layout reads; at the top while
  the admin types — the keyboard's height is the phone's own): the page's
  `.admin-ok` moved there (`Limits.admin_toast_ms`); an error
  (`AdminPage.failed/1`, `data-result` — every `"error"` note, a test keeps
  it so) said there for twice that AND kept in the page (errors aren't
  toast-only: Polaris, Elastic). A panel page loaded the browser's own way
  says it the same way, its address cleaned — a reload never says it
  again; the list bar's Refresh asks without those words too. One send at a
  time — the forms', a picture's upload (`hoodAdmin.begin/end`), a page
  asked again (`hoodAdmin.go`, queued behind a send, never dropped) — and
  while one is on its way every save and picker visibly off
  (`.admin-sending`). A browser without addEventListener's `signal`, or
  one that doesn't say which button sent a form with named buttons (Safari
  15.0–15.3): the browser's own submit, as before. admin.js runs in parts
  (`hoodAdmin.part`), started again after each swap, the last start's
  page-wide listeners and timers stopped first (one AbortController).
  A send that leaves for a page is the browser's own from there: its trip
  stopped releases it. A tap within `Limits.admin_settle_ms` of a swap is
  not a send (Firefox's input_protection_ms for its own dialogs, Mozilla
  bug 724353: the page changed under a pointer already on its way). A row
  acted on (a list's `li` known by its hidden `user_id`/`id`/`identity`)
  stays where it was when the new page has it no more — greyed
  (`.admin-row-done`), its forms gone, the server's `.admin-ok` in it —
  carried through later saves, gone at a Refresh or a load (owner,
  2026-12-16 — as the app's Requests list; Reddit's mod queue): nothing
  below slides up under the next tap. Journeys `adminsave`,
  `adminapprove` (two in a row).
- **Lists that change while open** (`HoodrideWeb.AdminLists`, owner
  2026-12-13, as the app's update bar): every admin page asks
  `GET /admin/waiting` on the Today card's timing (the menu's
  `data-refresh-ms`, paused while the tab is hidden, the idle clock not
  restarted) for the menu's badges and a marker per list (a fingerprint
  of the ids on Reports, Appeals, Approvals — and approvals on or off).
  Its answer also has the tabs' numbers and the running version
  (`AdminPage.version`: the app's files, HoodrideWeb.Build — a release that
  changes none of them needs no reload). Another version than the page's:
  "Update available — tap to reload" (`hoodAdmin.newer`), never by itself —
  but the Updates page, once, its run ended; a save made on an old page is
  made once, then the new page loaded whole, unless refused or something
  else is half typed (journeys `adminnewversion`, `adminnewversion2`).
  The badges follow at once; a list whose marker differs from the one its
  page was drawn with shows "This list has changed." and Refresh (the list
  as it is now, without the last action's note). Never reloaded by
  itself. The bar is always laid out above its list, just unseen until it
  shows (visibility: hidden — web.dev's placeholder pattern, rounds
  B11/B12, owner): its space is its own in every language, width and text
  size, so showing it moves nothing and covers nothing (floating, rounds
  B8–B10 covered the heading, then the last rows). **Taps on a moved
  control** (rounds B8–B12, owner: Chromium's InputEventActivationProtector,
  IntersectionObserver v2's click check): every control on screen is
  watched — where it is and since when; a save's press or click (a form
  sent: Approve, Reject, Ban, Dismiss…) counts only on a control that has
  been still for the settle time — links, Refresh and fold openers have
  their own guards. Watched from a screen's height away (rootMargin), so
  a control pushed INTO view by the page is caught; a move counts only
  when the control is on screen in either frame (W3C Layout Instability —
  a row shifting while wholly unseen is no shift), never from an empty box
  (a closed fold's button), and a control coming within that margin as the
  admin scrolls far has its place taken afresh (rounds B13/B14). Measured
  at every press and click (moved = its place on screen
  changed in a way the admin's own scroll doesn't explain and the browser's
  scroll anchoring didn't keep; just put on the page = not still yet).
  Checked at most once a frame (the page's size or content changing, a
  scroll, a pinch-zoomed view panned) and at once when pressed or clicked;
  the per-control rule never drops a press for a change elsewhere. The
  landing guards are page-wide, on purpose: for the settle time after a
  page is put in place, or after ANY fold is opened or shut (a confirm fold
  since B7, a report's chat too since B14), every press is dropped — a
  quick tap elsewhere then needs a retap (Chromium's protector: input just
  after the UI changed). Narrowing that to the controls a fold showed or
  moved was tried (next batch) and undone in review round N1: a confirm
  fold's button keeps its box while closed (::details-content's
  content-visibility — Chromium, and current Safari and Firefox), so it was
  never "just shown"; and a fold shut at the page's end has the browser
  pull the view up — the rows come down under the finger, read as the
  admin's own scroll (journey adminfold, "a fold shut at the bottom").
  "On screen" is the layout viewport's height
  (documentElement.clientHeight), as the boxes' own coordinates —
  innerHeight is the pinch-zoomed part in Safari and Firefox (MDN's
  viewport concepts; Firefox bug 1598487). The page reads its marker before its list (round 66): an item
  arriving in between brings the bar on the next ask, never lost. Stale
  actions are guarded by the server, not the bar: Dismiss decides only up
  to the newest report shown (`upto`), Lift ban only the ban shown
  (`ban_at`), and Ban from a form drawn without "In a ride now" is sent
  back, now warning, if a ride started since (`ride`, round 66).
- **os_mon, system memory only** (`config :os_mon, memsup_system_only:
  true`): by default its memsup walks every process each minute for the
  biggest — one per connected person here — whether or not anyone looks
  (review round 6). And `:temporary` in the release (mix.exs `releases:`):
  if it ever gives up, only the OS page goes — Mix's default `:permanent`
  would stop the app (review round 7).
- **Also accepted (round 7):** in a warning storm the error log's file
  handler adds a file write per warning to the journal's (it costs
  nothing when quiet); an admin's save rewrites the settings' persistent
  term, which makes the VM look over every process once — rare, admin
  only.
- **Never kept by the browser:** `no-store`, and the app's service worker
  leaves /admin and everything under it alone (sw.js — it saved the panel
  and the error log past "Sign out of admin": review round 3).
- **Languages:** all 50, the same pipeline (server text via `I18n.t`); the
  glossary has `admin` and `currency` (`currency` app-only — `appOnly`;
  `admin` on the privacy page since batch 2).
- Tests: AdminTest (the link: once, hash only, 15 min, replaced, made-up,
  one winner of eight), AdminWebTest (who gets in; 15 min / 8 h; another
  account; no longer admin; a real encoded form with its token; one
  without, 403; the log; the dashboard's nonce; on_mount), journey
  `admin` (link → admin; a used link refused; currency searched and saved;
  the log; the dashboard live with nothing refused by the CSP; sign-out;
  someone else kept out).
- Next (owner's order): driver approvals and bans/appeals (sensitive
  actions: Phoenix's "sudo mode" — signed in within 10 minutes), then
  the app's name, logo and link preview, then the installer wizard.

## Admin batch 2 (owner 2026-12-11, BUILT)

The owner's eight parts (the sections below: Menu and Admins, Bans and
appeals, Approvals, Reports, Today and Activity, Community links, Look and
Legal), one batch ("your call, go until all this is done"), committed part
by part. All numbers in Hoodride.Limits; all text in the 50 languages;
journeys adminadmins, adminban, adminapprove (+ adminapprove2), adminreport, adminlinks,
adminlook (Today and Activity: page tests).

- **Menu** (HoodrideWeb.AdminPage `@places`): Home · People (+ Approvals)
  · Reports (+ Appeals) · Admins (+ Activity), each with a badge of what
  waits. A rail on wide screens, a bar on phones.
- **Admins** (Hoodride.Admin): the list; Remove needs "sudo mode"
  (Phoenix's pattern: signed in with Google within `admin_sudo_ms`,
  else confirm again — `:admin_return` brings you back, restricted by
  `AdminAuth.return_to/1`); never the last admin from the panel, and never
  yourself (owner, 2026-12-29 — no Remove on your own row, the server's
  `:self`; another admin removes you), its confirm red and naming whom
  ("Remove as admin: {name}", as Ban and Reject). The
  emergency way: `hoodride-admin-remove` on the server (same eval-VM
  recipe as `hoodride-admin-link`), which may remove the last. It names
  each admin by a code made from their sign-in identity
  (`Release.admin_code/1`), never a place in the list: the list can
  change between reading it and removing (review round 1).
- **Bans and appeals** (Hoodride.Moderation): on the user row
  (`banned_at`, `ban_reason`, `banned_by`) — the DSA Art. 17 statement of
  reasons, shown to the person. Banning: `SessionTokens.sign_out_with/2`
  (every sign-in revoked in the ban's own transaction), then
  `AccountDeletion.shut_down_signed_out/1` (sockets closed — a ride ends), their
  conversations deleted. Sign-in tokens live in memory, so the next
  sign-in hits the database, and the session gets a `:banned` mark;
  HoodrideWeb.BannedGate lets that session reach only the banned screen's
  endpoints (state, appeal, sign out, delete account, its own photo).
  Deleting a banned account leaves HMAC-SHA256("provider:id") in `bans` —
  a keyed hash under a key from `secret_key_base` (owner, 2026-12-12;
  ENISA's pseudonymization guidance: without the key nobody can match the
  row — kept with no end date — to a person; the activity log below still
  names the account for its year; lose or change SECRET_KEY_BASE and old
  bans stop matching) — with
  the ban's time and reason and `appeal_kept_at` (its appeal turned
  down), checked in Accounts.create — and the admins' activity log keeps
  its entry ("provider:id" and the reason) for `admin_log_keep_ms`, a
  year; nothing else kept; the privacy page says so. One appeal per ban — across an account deleted and made again
  too (`appeal_kept_at`); deleted `appeal_keep_ms` after the decision; a
  ban lifted from People decides its waiting appeal; an old appeal's
  button never lifts a newer ban (`ban_at` must match). The ban and the
  deletion of its sign-ins are ONE transaction (a session's banned mark
  comes only at sign-in; the mark is read again after the token is made,
  so a ban racing a sign-in still marks it). Admins can't be banned.
  The banned/waiting screen (app.js showBanned/showWaiting): while a
  delete, a sign-out or an appeal is being sent, its other actions are
  locked — the HTML `inert` attribute plus `.gate-locked` (gateLock), the
  standard (WHATWG inert; web.dev "disable the whole UI while a form is
  submitting"); unlocked on a failure once its reason is read, a success
  leaves the screen. Flags (`bannedLeaving`, `bannedSignedOut`) stay as a
  second guard; background checks never reload over a request under way,
  "signed out" said, or a form being typed in (review rounds 24–30).
  Every reload a server's answer calls for elsewhere (signed out, banned,
  waiting for approval: Drive's look, Apply, the background refresh) goes
  through one function, `answerReload` — by refusedReload's rules: a tab
  stepped aside reloads nothing; a delete under way holds it for its own
  answer (round 31).
- **Approvals** (Hoodride.Approvals): Off / Drivers only / Everyone, a
  setting with an epoch so `socket_token` re-checks only after a change
  (`:approval_ok`). Drivers only: `Accounts.ready_to_drive?` says
  `:not_approved`; the app's drive sheet applies. Everyone: the session's
  `:approval_pending` mark and a waiting screen polling (jittered) until
  decided. Turning it on stops the unapproved — never mid-ride; a ride's
  end checks its two people again (`Approvals.after_ride/2`), and turning
  someone down stops them at once. The connection pass carries the epoch
  (`a`): with Everyone on, a pass from before a change connects no more
  (`:stale` — refused, not counted), so a stopped person can't reconnect
  on the day-long pass they held; Everyone turned off, whoever asked since
  it was on did so only by opening the app: no longer asked
  (`everyone_changed/2`); someone unapproved mid-ride gets a
  ride pass (`r`) that connects only while the ride lasts. Admins never
  need it.
- **Reports** (Hoodride.Reports): from a card or a chat; reasons a fixed
  list (seven since 2026-12-16: Payment problem and Offensive name or
  photo added; ReportsTest keeps the sheet's radios the server's list),
  optional details; the chat with it (owner, 2026-12-16 — message
  franking, as Messenger's; WhatsApp's reports carry the last messages
  too): every chat message the server passes along carries its mark
  (Hoodride.ChatTag: HMAC-SHA256 over id, sender, recipient, time and
  text, with a key made from `secret_key_base` for this use — made again
  whenever it's sent out, never kept: live, waiting, and in the sender's
  own answer); the phone keeps it with the message (HoodChatStore, a
  by id beside the rows, `t`, the rows four fields as before so the app before the marks still reads every message — copies from before have none and aren't sent); a report
  sends the newest `chat_history` marked ones, at most
  `report_chat_bytes` as JSON (the oldest left out — twenty messages of
  control characters didn't fit one connection frame), and the server
  keeps only those whose mark matches between exactly these two
  (`reports.chat`, JSON, deleted with the report), adding what the reported
  person sent that still waits for the reporter on the server (a chat past
  her first page has none on her phone — round 10), the newest
  `chat_history` in all; the sheet sends what it saw as it opened (its note
  said so then), its note in the page's direction with the name isolated;
  the admin reads them folded under it, escaped (each fold carries its
  report's id, `data-report`: the one opened stays open after a save —
  never another in its place; a stored entry of the wrong kind makes that
  chat unreadable, never the page). Not a list, or past
  `report_chat_messages` (80: every ended chat kept with them, 60 in
  all, and the live one's 20 — "A chat ended, kept to report" below): refused ("chat"). No date check — only the
  mark and the count (owner, 2026-12-17). Journey reportchat; a partial unique index keeps one OPEN report per
  reporter and person — a second sent while the first waits is "already
  reported" and nothing of it is kept, its reason and chat neither (owner,
  2026-12-16, "B": one report = one reason, its date, its own messages;
  merging a later chat into the waiting report showed it under the first
  reason and changed a report under an admin's open page; Discord asks for
  no repeat reports of the same issue; blocking stops more, and once an
  admin has decided a new report can be sent); `reports_per_day` (Throttle.take_report);
  **reports about a deleted account** (owner, 2026-12-17; migration
  20261218031547 — `reports.target_id` may be empty, ON DELETE SET NULL):
  at an account's deletion (Reports.keep_about_deleted/1, inside its
  transaction) its sign-in's one-way code (Moderation.sign_in_hash — a
  ban's) and first name go to `deleted_accounts` for
  `Limits.ended_chat_keep_ms` (pruned daily) — a report about it in that
  window is kept (`deleted_target_id`, `target_hash`, `target_name`; one
  open per reporter and person, checked by the code); its open reports
  stay, decided ones go. **One lookup by code** (owner, 2026-12-18): every
  account keeps its own code (`users.sign_in_hash`, set at sign-up and at
  each sign-in; the daily pass fills older accounts —
  Accounts.fill_sign_in_codes), so "who is this person now" is
  Reports.now_of/1: the account, or the one made again with a gone
  account's code (`{:live, id}`), else `{:gone, code}` — no re-link, no
  chains (A → B → C is one lookup). Reports held by a code group with the
  live account that has it ("About an account they deleted"); none:
  "{name} · Deleted account" (no photo: the letter). Dismiss/Ban by the
  old id reach that person: Moderation's `ban_deleted` bans the live
  account, else the code (only while a report about it is open; an
  admin's code never; one banned already: the first ban kept); the ban
  form's ride check is on the live account. Every sign-in checks the
  bans (Accounts' `signed_in_code`): a code banned meanwhile is banned
  at once (the code made afresh each time, never one kept — a changed
  SECRET_KEY_BASE: round 17). Block on an old ended chat blocks the
  account they use now (Blocks.block_person, its lookup under the same
  busy-database rescue; the answer names the account blocked: the app
  marks that one's chat and rows too); gone and not back: "none" → the
  app's "That account was deleted". A lost answer is settled the same way
  (GET /api/blocks?peer= by any id: `peer`, `gone`, `was`). An unblock
  answers `was` (Blocks.old_ids): the app's old rows of them lose "You
  blocked". Unban by an old id reaches the account made again. A report
  about your own old account: `:self`. A decided report keeps no code or
  name. A Ban of a gone entry racing the same person's sign-up (round
  17 — forced in test/hoodride/ban_signup_race_test.exs with test-only
  pause points, Hoodride.RaceHooks, compiled in only for tests): the ban
  takes the write lock first (`:immediate`) and asks again for a live
  account; a sign-up asks again for a ban once its account is made. One
  open report per reporter and ACCOUNT REPORTED (`reports_one_open` on
  coalesce(deleted_target_id, target_id) — owner, 2026-12-18): his new
  account reported, his old one (deleted, same sign-in) can be too — the
  admin sees both chats under the one person; the phone is never told
  they're one. A deletion keeps each report's own account
  (`deleted_target_id` filled only where empty — round 18: two open under
  one key refused the deletion for ever). The Ban's checks (admin, banned,
  something open) are asked again under its write lock (round 18: two
  Bans logged twice; a Dismiss between). **Blocks follow the person**
  (owner, 2026-12-19): at a deletion each block ON the account is kept by
  its sign-in code (`blocked_codes`, Blocks.keep_about_deleted/1, pruned
  daily past Limits.ended_chat_keep_ms); a new account with the code is
  blocked again at sign-up (Blocks.carry/1 — no allowance; within the cap, kept blocks counted), and
  at every sign-in after (round 19: the database busy just after the
  account was written left the rows unused — the retry found the account,
  and only a sign-up handed them over); a hand-over runs the block's
  effects too (a second tab's chat meanwhile). An Unblock by an old id
  (a Blocked list drawn before he came back) unblocks the account he uses
  now and names it (`peer` — Blocks.unblock_person/2, round 19). A Block
  on someone already gone and not back (his old ended chat, or "Also
  block" with a report) is kept the same way (owner, 2026-12-19, round 19
  — Blocks.block_person/2 → `{:kept, id}`, the channel's `kept: true`,
  the app's "Blocked" alone: he's in no Blocked list yet), from his
  deletion's own time — never 14 days of its own; his window over (only
  an open report holds his code): "none", the app's "That account was
  deleted"; GET /api/blocks?peer= says `kept: true` to its blocker and
  `gone: true` for an id nobody is (round 19: a lost answer asked until
  "Couldn't confirm"). Round 20: kept from his LATEST deletion still in
  the window (`window_at/1` — the daily pass may lag: never kept or said
  kept past the window), within the Blocked list's cap with kept ones
  counted; asked again after the save — back meanwhile: handed over at
  once; not kept but keepable: the settle's answer says `keepable` and the
  app asks on (a slow save) instead of "That account was deleted". An
  Unblock of a gone id drops my kept row too. carry/1 deletes only the rows
  it read (one written meanwhile waits for the next sign-in) and writes
  nothing when it read nothing (no write lock for every sign-in); the app
  remembers which account a block from an old row reached (`blockedVia`),
  so an unblock of that old id whose answer is lost clears it too. The
  admin's dismiss box has no `autocomplete="off"` (Safari's back/forward
  cache resets such a box to its default); instead, after a reload or a
  Back (Navigation Timing's type — not a first load, not a page from the
  back/forward cache), admin.js puts the row forms' checkboxes and text
  back to the server's own at `pageshow` (Chromium restores its saved
  state only after DOMContentLoaded), only the page's first fields the
  admin hasn't touched since, never hidden fields (Firefox remembers a
  hidden field once a script writes it): browsers restore form state by
  a control's place on the page, and a list changed meanwhile put a tick
  or a half-typed reason on another person's form (rounds 21–23). Each
  row's box and ban/reject reason also carries an id naming the form and
  the person ("dismiss-stop-<id>", "ban-reason-<id>"): Firefox's reopened
  tab / restored session puts state back by id, else by place (round 24).
  Round 21: the cap counts kept blocks for a new block too; a hand-over
  skipped at the cap keeps its row; an Unblock's kept look refused →
  failed (never "none" = done); after an Unblock the person is looked up
  again (signed up or deleted meanwhile: that account unblocked, or its
  kept row dropped); a new Block renews a stale kept row. Round 22–23: an
  Unblock's second look also drops my kept row of the live account's own
  code, under the hand-over's lock, and a hand-over checks the row is
  still there under that lock (an unblock between its read and its write
  isn't undone); it deletes only rows not renewed since its read; a kept
  Block whose own hand-over the database refused answers "failed" (the
  app asks again); my kept row of the person I'm blocking never counts
  toward my cap, and blocking him directly drops it and spends none of
  the day's blocks (he was blocked already, by his code — round 24).
  Privacy page rows: "Who you've blocked … (someone
  who deletes theirs: see below)"; "Who had blocked a deleted account —
  14 days after the account is deleted" (its own row: a report open
  keeps the name and code, never the blocks). Who an
  account was is told only to someone who blocks it: GET
  /api/blocks?peer= gives `peer`/`was` only when blocking; the Blocked
  people list gives each row's `was` (Unblock clears "You blocked" on
  their old rows, its answer lost or not). Privacy page: the Delete
  account paragraph and the retention row ("…and who had blocked it").
  Privacy page: the Delete account paragraph, the Reports item, two rows
  of "How long we keep it". **Avatars beside names** (owner, 2026-12-18):
  each report line's reporter and each line of its chat (AdminPage
  `avatar_mini`), and the phone's Report and Block sheets (`sheetPhoto`); "Also
  block" reuses the block action. Admins see the reporter's name; the
  reported person never does — unless they're an admin: admins see and
  dismiss every report, ones about themselves included (owner,
  2026-12-12). **Lists a batch at a time** (owner, 2026-12-19 — NN/g's
  load-more for lookup lists; Meta/LinkedIn/Reddit for the queue's order):
  People shows everyone A→Z when the search is empty (or those by the
  name), Reports keeps its order (the most people first, then the longest
  waiting); Approvals and Appeals oldest first (queues), Activity newest
  first, every entry of its year reachable (owner, 2026-12-19 — Activity
  had shown the newest 100 only); each Limits.admin_list_page at a time
  after the last shown — keyset (People: name, id — Moderation.people_page/4;
  Reports: reporters, first report's at and id — Reports.open_page/2, only
  that batch's chats read; Approvals: applied_at, id —
  Approvals.waiting_page/2; Appeals: at, id — Moderation.waiting_appeals_page/2;
  Activity: at, id descending — Admin.actions_page/2), an opaque `after`
  (JSON, base64url; anything else: the start). The helpers are shared
  (HoodrideWeb.AdminLists: cursor, batch, Show more, the place a save goes
  back to); admin.js loads any `ul[data-paged]`. Saves on Approvals and
  Appeals keep `shown` and `after` too. **People's search as the admin
  types** (owner, 2026-12-19): asked once they pause
  (Limits.admin_search_wait_ms, 300 ms — the usual debounce), on every
  change — a word an input method is still composing too (Android's
  keyboard composes each English word until a space). Only what's under
  the box is put in place: the box itself is never replaced (round B1: a
  box swapped under Korean's syllable-by-syllable composition doubled
  them — 김민 became 김미민). The search's list from its start (the form's
  address and the words alone — never an old list's place); the newest
  typing wins (an earlier search on its way is stopped, its answer never
  shown); a save on its way: the search after it; the address the
  search's (a reload or Back keeps it); signed out or another language
  meanwhile: the browser goes there itself. A save landing while typing
  keeps the box's words (data-keep, over the server's value). Search and
  Enter as before (no script: the browser's own). Korean, Japanese or
  Chinese being composed (Hangul, kana, CJK, Zhuyin, full-width letters) —
  or ANY composition on a Chinese, Japanese or Korean page (pinyin and
  romaji compose Latin letters first; Vue's default): asked once it's put
  in (compositionend) — half a syllable finds no one; the wait kept across
  a save's restart (round B3); Latin letters composed elsewhere (Android):
  as they come.
  The card is morphed (idiomorph, innerHTML): a fold the admin opened stays
  open and what they typed in it stays (round B2 — the server knows
  neither); the search box itself is never touched. A search landing sets
  the saves' tap guard (hoodAdmin.landed — a tap within the settle time, or
  pressed while a search was on its way, is the old list's: round B2, a
  "Stop their reports" landed on another person); a save starting stops
  the search on its way; the list's loader waits while one is. The panel keeps room for the
  scrollbar (`scrollbar-gutter: stable`, MDN Baseline 2024): a short
  result never shifts the centred layout sideways.
  admin.js asks for the next as the admin nears the end (an
  IntersectionObserver, 600 px ahead) or on "Show more" (a real link: no
  script, the next page alone), adds its rows (one already here never
  twice) and its own "Show more"; a save or a Refresh sends `shown` (rows
  showing) and the page comes back with as many (at most
  Limits.admin_list_shown_max). A count changing meanwhile can move a
  Reports row across a batch's edge: the list's "This list has changed."
  bar says so. Round 29: `shown` counts live rows only (greyed ones grew
  the page each Dismiss); no batch is fetched while a save is on its way;
  an answer that left the panel (signed out) is followed, one without the
  list keeps the link; 30 s at most a batch; Ctrl/Cmd/Shift/other buttons
  left to the browser; the added rows' dates localized; a greyed row gives
  way to the same person's live row; the address carries `shown` after
  each batch (reload and Back draw as many — Google's infinite-scroll
  guidance); a batch adding nothing never asks again by itself; a cursor
  up to 16 KB (a name of many marks); admin identities and the approvals
  mode read once a page, never per row. Round 30: nothing after a place
  (the rest gone meanwhile) answers an empty list (Show more goes, never
  dead); a page that starts after a place (a new tab's Show more) keeps
  it — a save sends `after`, the server's way back keeps it, Refresh and
  the address keep it; a save or Refresh starting stops a batch on its way
  (hoodAdmin.stopMore); a batch asked for while a save was on its way is
  asked again once it's done (a failed save left the link in view).
  Round 31: a batch stopped by a save is asked again once the save is done
  (one that failed redraws nothing); a batch asked for while another is on
  its way is asked once that one ends; admin.js marks its batch asks
  (x-hood-batch) — nothing after a place answers it an empty list, but the
  page itself (a new tab opened later) goes to the list's start; a batch
  in another language (the panel's changed in another tab) loads this page
  again in it; Approve from People comes back to People with its place;
  `after` (the last shown's name, coded) is in the log filter. **The
  loader rewritten to the standard pattern** (2026-12-19, after rounds
  29–31 kept finding timing gaps between patches; htmx's infinite scroll
  and hx-sync, Turbo's lazy frames, htmx's afterRequest): the link
  replaces itself; one batch on its way at a time (a second dropped); a
  save or Refresh stops a batch on its way (hoodAdmin.stopMore — "save
  wins"); one `check()` — the link within reach (IntersectionObserver),
  nothing on its way, no save on its way, the last not failed — run when
  the link's observer reports (each batch watches the link again) and when
  a save ends (the admin-sending class goes); a failed batch waits for the
  link to come into reach again, a tap or a save ending (never a loop).
  Three pieces of state: inFlight, near, failed. Each report notes whether each side was riding or driving
  when it was sent (`reporter_role`, `target_role` — Reports.role: in a
  ride, its roles — unknown, never guessed, when the ride can't answer;
  else a car on the map drives, anyone else rides): "Cy (rider) reported
  Bo (driver)"; a role unknown: the reporter's name alone. An admin can
  turn an account's reporting off from People and on again
  (`users.reports_off_at`, recorded; the EU DSA's article 23 — suspending
  the notices of someone who often sends unfounded ones): its next report
  is refused as "reports_off" — said to it as such — while "Also block"
  is still done; reports it already sent stay for an admin — unless the
  admin ticks "Also dismiss their open reports about others (n)" (owner,
  2026-12-18), offered on Stop (ticked) and on Ban (not ticked: a banned
  person can still be a real victim) only when they have some open:
  `Reports.sent_open/0` gives each sender's count and newest id, the box
  carries that id, and `Reports.dismiss_sent/3` dismisses only that
  sender's open reports up to it (one sent since stays, as Dismiss's
  `upto`), inside the Stop's or the Ban's own transaction
  (`Moderation.ban/4`'s `dismiss_sent:`), one log entry
  ("dismiss_reports_sent"); a refused Ban or Stop dismisses nothing. The
  box's value is fixed ("1") and the newest id rides in a hidden
  `dismiss_upto` (round 19: admin.js finds a box again after an in-place
  save by name and value — the id changed meanwhile and the admin's untick
  came back ticked). The Ban form is `guarded` (round 19: its look-up of
  who the id is now reads the database — a busy one gave a crash page). The
  queue marks each report whose sender is banned ("Reporter is banned")
  or can't report ("Reporter can't report") — read from the sender's
  account at each page, never stored, so it goes with an unban. The app says
  so on tap: /api/state's `reports_off`, read from memory (the
  `:reports_off` set — /api/state's budget is one query for everyone it
  names): filled from the database at the first look after a start, set
  from the database after each switch, both under one lock (cache-aside's
  stale fill — Facebook's memcache, NSDI 2013); the database busy then:
  "not off" for now, read again next time — a report itself is always
  checked in the database. Each switch is pushed to the account's own
  channel ("reports_off" %{off}) so an open app knows at once — the
  database busy at that moment: the committed value pushed all the same. Dealt with (dismissed, or the person banned) → deleted `report_keep_ms` later.
- **Today** (Hoodride.Stats): counts only — drivers online, ride requests
  waiting, rides today and in 7 days (`ride_counts`, one row a day,
  counted at Rides.start_ride); the day is the **counts' time zone's**
  (owner, 2026-12-19 — one for the app, as Stripe's and Google Analytics'
  reporting time zone): Admin.stats_zone, an IANA name an admin picks on
  the Today card (UTC until then; the picker — the browser's own zone list,
  Intl.supportedValuesOf, old names such as Chrome's "Asia/Calcutta" shown
  and saved by their current ones — suggests this computer's zone, not
  saved until Save; UTC listed once; Etc/GMT±N left out — IANA's signs
  read backwards); its rules the `tz` library's (Elixir ships none —
  config :elixir, :time_zone_database); the card says "Today (Los
  Angeles, PST)" (Stats.zone_label — IST alone is India's, Israel's or
  Ireland's), its title refreshed with its numbers (another admin's change
  of zone). A
  change of zone leaves the days before counted in the old one (as GA); a
  zone the rules stop knowing counts by the UTC day. Accounts in constant time: `row_counts`,
  one row kept by two triggers on `users` (+1 insert, −1 delete, in the
  change's own transaction — sqlite-utils' enable_counts pattern; seeded
  by its migration, which runs at deploy); `recursive_triggers` on for
  every connection (config.exs custom_pragmas) so an INSERT OR REPLACE's
  delete counts too. **`secure_delete` on** for every connection (owner,
  2026-12-19 — sqlite.org/pragma.html; Android's and Firefox's SQLite have
  it on): a deleted row's bytes are zeroed in the file, never left readable
  in free pages (Hoodride.SecureDeleteTest reads the file). The
  write-ahead log emptied each time it starts over (journal_size_limit 0)
  and emptied by the daily pass right after its deletions (TokenPrune —
  wal_checkpoint TRUNCATE, the usual practice for personal data — on a
  connection of its own, opened read-write and never creating a file (a
  wrong path fails and is logged), a 500 ms wait limit, closed after: never
  `PRAGMA busy_timeout` on the pool's connections, which would replace
  exqlite's busy handler (round B4). Readers never wait — sqlite.org:
  TRUNCATE "does not impede readers" — writers at most half a second; out
  of time, it says so in the log and tries again tomorrow); what was deleted
  before secure_delete was on: cleared once by the VACUUM migration
  (20261219111941_vacuum_once) — ALWAYS run, once (Ecto records it): no
  count tells whether deleted rows remain, since they sit in free space
  inside pages still in use too (round B5; sqlite.org: VACUUM "will clean
  the database of all traces of deleted content"); its temporary copy on
  disk (temp_store FILE — ecto_sqlite3's MEMORY would need the database's
  size in RAM; SQLITE_TMPDIR=/var/lib/hoodride: on the database's own
  disk), put back after; the log folded in at once (wal_checkpoint
  TRUNCATE — the file itself rewritten, never left for the daily pass:
  round B7). Run in the **release phase** (round B7 — Heroku's release
  phase, Fly's release_command): deploy/switch.sh runs every new
  release's database changes as their own step — after the database copy,
  before it starts, no time limit (`/usr/local/sbin/hoodride-migrate`,
  deploy/migrate.sh, root-owned by sudo_rules.sh, password-free for a
  release under /opt/hoodride/releases); failing, the copy is put back and
  the previous release started, the new one never. Run as a unit of its own
  (round B8 — `systemd-run --unit=hoodride-migrate --wait`, every setting of
  hoodride.service's: its user, its data folder made by systemd — a fresh
  install's first deploy; its settings file read by systemd; its
  protections — DeployRollbackTest keeps the two the same), never tied to
  the ssh session: the rollback stops it, waited for, before the copy goes
  back. Not reached: the
  deploy copies (14 days), the disk's own leftovers (an SSD's wear
  levelling). The card refreshes itself from GET /admin/stats every
  `admin_stats_refresh_ms` (60 s ±20%), only while its tab is seen, at once
  when seen again (admin.js; Shopify's reports refresh every 60 s); a
  failed or signed-out answer leaves the numbers as they were.
- **The shared link's picture** (PageController.preview/0; owner,
  2026-12-12): the admin's own preview (1200×630, X's large card); else
  Hood Ride's banner (og.png) only while the app keeps its own name and has
  no logo; else the 512 px app icon — the admin's logo, or the car alone
  (icon-plain-*: the app's icons letter "HOOD RIDE" under the car) —
  512×512, X's "summary" card (square; Discourse falls back to its icon the
  same way). A preview whose file is gone counts as none (BrandFiles.preview).
  A renamed app without a logo gets the car-alone icons on the home screen
  too.
- **The link picture's size** (next batch, owner 2026-12-20): WhatsApp
  reportedly shows no picture past ~300 KB (not official; Facebook takes
  8 MB), so admin.js steps the JPEG's quality down from
  `preview_jpeg_quality` by `preview_quality_step` until it's within
  `preview_target_bytes`, never below `preview_min_quality`; the Look card
  shows the kept file's size and, past the target, says so.
- **The car and raised hand** (BrandFiles.app_icon/1 — next batch, owner
  2026-12-20): the admin may upload their own, one picture each, separate
  from the logo (a logo may hold words; the logo's fallback stays the app's
  car). Drawn in the admin's browser with its shape kept — longest side
  `brand_icon_px` (192), the other at least half, see-through PNG — and
  checked by its bytes (signature + IHDR, `brand_icon_bytes`, 256 KB:
  Discord's emoji limit; a 192 px RGBA PNG is ~148 KB at worst). The page
  names it wherever the app showed car.png or hand.svg (PageController's
  with_app_icons, before the logo's mark is filled) and in a meta each for
  app.js (buttons, text, map markers; where a photo would be, the picture
  whole in the round). The Look card shows it on a button and in a marker.
  Her picture failing to load (offline, the phone's copy gone — the
  offline copy keeps the app's own, never /brand/): the app's own instead,
  wherever it was — a fallback on EACH picture (the HTML spec: an image's
  error is fired at it and its ancestors only — a page-wide listener missed
  a marker drawn before it was shown: review round N3), and the page's own
  pictures checked when app.js starts (one that failed before it ran:
  complete, no size); where a photo would be, the app's own round car or
  hand. Offline the stand-ins come from the offline copy under their
  versioned addresses (sw.js SAVED_PATHS — the Cache API's ignoreSearch for
  any file of the saved list asked for by name alone, icons the app draws
  too — one asked for under a version of its own never given another
  version's file, round C3 — each deploy's cache holding only its own
  build; read from the list
  itself, whose names the server stamps with versions: review round N5,
  cleanup batch). A failure
  remembered a minute: a car or ✋ drawn meanwhile is the app's own at once
  (negative caching). The kept turn-down for an Undo: only where one is
  offered (the Approvals list) — GDPR's data minimisation. The server takes a PNG only with IHDR's length 13.
  The car's tags carry its own width and height (web.dev: its box kept
  before it loads, the words beside it never move) — the app's car
  384 × 213 in index.html, the admin's read from its PNG at each page
  (BrandFiles.app_icon_size) and in the meta for the cars app.js draws; a
  failed one falls back with the app car's own size. The logo's tags too:
  the app's car, or the admin's square logo 192 × 192 — from one read of
  its setting (round D1–D2).
  Both stylesheets keep text at its own size on a phone turned sideways
  (text-size-adjust 100% — Apple, WebKit 178383; zoom still works).
- **Look previews**: the logo and link picture in use beside their pickers
  (Shopify, WordPress Site Icon), and "Roughly how a shared link looks" —
  one generic card (the picture shared — 1.91:1, or square when it's the
  app icon — site address, name, line), following
  the name and line as typed (X dropped its own preview as inaccurate, so
  no per-network mockups); a note that apps keep old previews (Facebook
  days, X up to a week) with Facebook's Sharing Debugger.
- **Activity** (Admin.record!/4 — OWASP's Logging Cheat Sheet; an admin
  added by a one-time link too: "Made admin", by "Server" — the owner's
  grant — in the claim's own transaction, rounds 47/48): when, by
  whom, what, to whom (`provider:id`), a note. Deleted
  `admin_log_keep_ms` (a year) after — it names accounts (GDPR storage
  limitation; the privacy page says so).
- **Community links** (Hoodride.Links): 10 networks, each with its own
  host allowlist (https only; Website any host); a JSON setting; until
  saved, none — at hoodride.app, Hood Ride's Discord (runtime.exs). Icons
  `social-*.svg`: Simple Icons (CC0) and Fluent's globe (MIT),
  `social-icons.LICENSE.txt`.
- **Look** (Hoodride.Brand, BrandFiles): the name fills `{brand}` in
  every text (1071 catalog entries renamed; i18n.js fills `{brand}` from
  the `hoodride-brand` meta and `{site}` from the address; the server
  fills English), the page's `__HOODRIDE_BRAND__`-style marks, the
  manifest (now a route) and the link preview. The color: `/brand.css?c=`
  sets `--accent` and `--accent-text`; a color under WCAG's 4.5:1 against
  the cards (#1d1d1f — the app is dark only) is refused. The logo and
  preview picture are drawn by the admin's browser (canvas: 512/192/180/32
  and a 1200 × 630 JPEG — the server takes a PNG preview too); the server
  checks the bytes (PNG IHDR, JPEG SOF) and size, keeps them in
  `:brand_dir` under their VERSION's own names (icon-192-<12 hex>.png —
  BrandFiles.stored_name/2), the current and the one before (prune), and
  serves `/brand/:name?v=`: that version's own file kept a year; any other
  address the current one, "no-cache"; a file gone (a database restored
  without the folder) the app's own picture, "no-cache". Each picture's
  bytes are read from disk once and then served from memory (an ETS table,
  `BrandController`: an open address, no disk read per request — round
  45): at most a few files of `Limits.brand_file_bytes` each. Saves and resets
  one at a time (a :global lock — two admins' prunes deleted each other's
  files); a reset deletes the files (review rounds 2–3).
  The car and ✋ markers stay the same on every install.
- **Legal pages** (Hoodride.Legal): the 102 pages are templates —
  `{operator}`, `{email}`, `{brand}` and `<!--op-run-->`,
  `<!--op-servers-->`, `<!--op-country-->` marks. With Hood Ride's own
  values every left-to-right page is byte-for-byte what it was (on the
  right-to-left pages — ar, fa, he, ur — the name is isolated: U+2068/
  U+2069 in `<title>`, `<bdi>` in the body, W3C inline bidi); otherwise the marked
  sentences become "Run by: {operator} ({country})." and "The servers
  are in: {country}." in the page's language (country names from CLDR,
  `priv/countries.json`, made by `assets/countries/make.mjs`). Or the
  admin's own pages: `/privacy` and `/terms` redirect there.
- **The server's marks outlive the deploy's minify:** the pages lose
  their comments at deploy (Mix.Tasks.Hoodride.Minify), but
  `<!--hoodride-links:N-->` and `<!--op-…-->` are kept — the server fills
  them in and takes them out at each request (stripped, prod would have
  had no links and always Hood Ride as the operator; NoCommentsTest).
- **One name, one function:** the page's scripts share one scope; a
  second top-level `function reportError` (the report dialog's) silently
  replaced the crash reporter — AppNamesTest refuses a name declared twice.
- **Privacy page:** a "Reports, bans and approvals" section
  (`#moderation`), the admins' row in "Who sees what", and five rows in
  "How long we keep it" — all 51 pages, effective 2026-12-11.

## Chat list

Like chat apps (Messenger, Instagram, WhatsApp): the conversation with the
newest message ON TOP; unread rows bold (name and last message) with the
count bubble, read rows in normal weight; and how long ago the last
message came — "now", "5m", "3h", "2d" (relative, not a clock time: Hood
Cab's chats are short-lived) — redrawn every 30 s while the list is open
(the times only; rows stay put). priv/static/chatlist.js (HoodChatList).
Times: a live message is stamped on arrival; after a reload they're the
server's message stamps put on this phone's clock — /api/state carries
the server's `now`, so a phone whose clock is off still reads right (the
same reason distances' ages use the server's clock). Tests:
chatlist.test.mjs (5) + hot_paths (state has `now`); 8/8 mutants. Chrome:
a message from the oldest chat moves it to the top, bold, "now", "1"; a
"now" became "2m" at the 30 s redraw; opening it clears the bold; a real
conversation reloaded 1.14 min after its message reads "1m".

**In pages (owner, 2026-11-14).** Nothing capped how many chats OTHER
people start with you, and every app open and reconnect brought them all.
Now `/api/state?chats=list` brings the 30 most recent (`Limits.chat_page`,
by last activity, then the partner's id) plus `more`, a cursor — "older
than this chat" (`<last activity>.<partner id>`), not "page 2", so chats
moving to the top meanwhile cause no duplicates or gaps. `GET
/api/chats?before=<cursor>` brings the next page (the chat API's budget and
checks); the app asks when the list's last row, "Loading older chats…",
comes into view (`loadOlderChats`; a failure says "tap to try again"). The
chat on screen always comes, however old. A reconnect starts the list
again from the first page. No ceiling on how many chats you're in (owner:
the per-account limits already bound memory; paging bounds each reload;
spam is the block button's job).

**"Read up to" — this phone's only (since 4b, 2026-11-30).** The 💬
badge counts unread messages, and chats not loaded yet must count. The
app keeps its per-chat bookmark ([time, id] of their newest message
you've seen — HoodReadStore); the server kept one too, from 2026-11-14,
only for this count — removed with store and forward (owner, 2026-11-30:
no read receipts exist, nobody else ever saw it). Now each page carries
`rest`: every chat after it, `[partner id, since, waiting ids]`, and the
phone counts each one's unread itself — its own copy past its bookmark,
plus what still waits that it doesn't have (by id: never twice). No
bookmark (a new phone, cleared storage) = all unread: it's only what
waited, never seen here. A new message in a chat not loaded yet makes it a
chat "not loaded" — loaded at once, in the background (it's kept and
confirmed then) — and its count moves over. (`unread_rest`/`unread_more`
stay in the answer for app copies from before — they count only what
still WAITS, so they say nothing of what's unread on a phone; the "read"
event, answered ok for one release, is gone: refused as any unknown
event, 2026-12-01.) Tests: ChatPagingTest,
readstore.test.mjs; journeys `chatpages`, `readmarkpages`.

## Chat: store and forward (4b, owner 2026-11-21/30, BUILT)

The server keeps a chat message only until the RECIPIENT's phone says it
has it; the history lives on the phones. WhatsApp/Signal's model — and the
same rule XMPP stream management (XEP-0198) and Signal's queue use: a
message is deleted on the receiver's acknowledgement, never on the push
alone (a connection can look open after the phone is gone).

- **On the server** (`Hoodride.Chat`): `:chat_messages` holds only what
  waits. The phone saves what it's given, THEN says `got` on its user
  channel — `{chats: [{peer, ids}]}`, up to 30 chats × 20 ids in one push
  (one per chat spent the account's 30-event burst at a reload) →
  `Chat.delivered/3`, under the pair's lock; only the recipient's word
  frees a message. Until then it comes again with every reload.
- **Limits** (`Hoodride.Limits`): per chat, per sender, at most 20 messages
  and 6 KB waiting (`chat_history`, `chat_history_bytes`) — the next is
  refused `full` ("{name} hasn't received your earlier messages yet — try
  again later"), never an older one dropped. All chats together: 100 MB
  (`chat_waiting_bytes`) = the table's own memory + the waiting texts'
  bytes, counted as they come and go (a text over 64 bytes lives outside
  the table — its size alone missed it) and counted again at each repair
  pass. Past it, a message to someone NOT connected is refused `busy`
  ("Message didn't send — try again"); to someone connected it still goes.
- **Where a chat begins** (`:chat_since`, `Chat.since/2`): its first
  message's id, or an id taken when a ride's chat opens (`Chat.open/2`,
  under the pair's lock). Every message of the chat has an id at least
  this; what a phone kept from before it is an ENDED chat's (it ended while
  the phone was away, and the same two started again) — never shown in the
  new one. Sent as `since` with each chat.
- **Each sender's newest id** (`:chat_newest`): where a ride request's note
  sits among the messages (`newest_id/2`) and whether someone wrote after
  it (`sent_after?/3`) — the messages themselves leave once confirmed.
- **On the phone** (`priv/static/chatstore.js`, HoodChatStore): per account
  and chat (`hoodride_chat_<account>_<partner>`), the newest 20 — id, time,
  whose, text, the server's mark apart (`t`), the partner's name (`n`); no
  photos; each ended chat kept apart (`hoodride_chat_<account>_<partner>_<last
  message id>`, below). A reload merges what waited into it (by id, from
  `since` on). Deleted at once when YOU end the chat (End chat — here or on
  another device: the live copy and every ended one with them), at sign-out
  and at account deletion; at most 300 copies kept. Storage blocked or full: nothing kept, nothing breaks. A new phone
  (or cleared storage) has only what waits.
- **A chat ended, kept to report** (owner, 2026-12-16/17; journeys
  `chatended`, `chatended2`; decisions in full: memory
  ended-chat-design). Ended any way but your own — they tapped End chat, a
  block either way, someone away past grace, an account deleted or banned,
  a restart, or found gone at a reload (not in its page plus `rest`) — the
  chat STAYS on the phone, read-only — **a row of its own** (owner,
  2026-12-17, "B": never merged into a new chat with them — rounds 11–13
  kept finding what merging broke): its own copy (when, how, its unread;
  -1 = count by the read marks — never the read mark itself: that's the
  live chat's), its own key in `chats` (an ended row: `endedRow`, the same
  object for the same chat, so a reload keeps it on screen; its name and
  photo the person's, nothing else of theirs — no ride from it; Report and
  Block act on the person, `liveOf`), brought back at every reload
  (`restoreEnded`), its last line how it ended (HoodBrowse.endedLine —
  facts only: a block on you is "Chat with {name} ended", yours "You
  blocked {name}") and, when a message of it carries the server's mark,
  "You can report it until {date}"; the box greyed ("Chat ended"), End chat
  → Remove (tap twice; this phone only, never the server — that row),
  Report there (Block too, unless you blocked them; a block marks every
  ended row of theirs "You blocked", an unblock makes them neutral).
  **Kept `Limits.ended_chat_keep_ms` (14 days — Instagram's window) from
  its LAST message** (the server's time — `HoodChatStore.kept`, the app's
  `stillKept`; gone by itself: `dropExpiredEnded`, `kept`). **A new chat
  with them is a row of its own beside it — never merged, never replacing
  it** (round 11: replacing let the other person wipe what could be
  reported by ending, then writing "hi"; a chat begun again while away:
  what's before the new `since` is kept apart as an ended chat —
  HoodChatStore.save/prune). **Your own End chat takes everything with
  them** — the live chat and every ended row (owner, 2026-12-17: "she
  wants it all gone", as WhatsApp's delete). Reports: everything kept
  with them goes (below) — **no date check** on the server (owner,
  2026-12-17: the server's mark proves each message real, she has them;
  WhatsApp publishes no age limit either). Nothing more is kept on the
  server. **At most
  `Limits.ended_messages_per_person` (60) messages of a person's ended
  chats on a phone** (owner, 2026-12-18; round 14: one person ending and
  restarting chats filled the storage; a count of chats, tried first, let
  three cheap "hi"-and-end chats push out a rude one) — their OLDEST
  messages go first, before a new ended chat is written (a chat only when
  it's empty), the list kept in step (`syncEndedRows`); storage full at an
  end: the live copy goes first, making room, and is put back if there's
  still none (HoodChatStore.end). Storage full or blocked at an end: the
  row lives only on the page (`onlyHere`) — never read back from storage
  as gone, kept through a reconnect (resetMirror), the same 60 applied in
  memory; a trim of the row on screen keeps the reading place and the
  "New messages" line (round 17). An older stored copy of a page-only
  row turned ended later (a reconnect's prune): the page's row stands,
  that copy dropped — never two rows (showEnded, round 18); a reconnect
  reading the stored rows back whole beside a page-only one applies the
  same 60 again (restoreEnded, round 19). iOS Safari (not added to the
  Home Screen) deletes a site's storage after 7 days of Safari use without
  a visit (WebKit's ITP): ended chats can go before their 14 days — no
  wrong date shown, the row just isn't there. **A report sends everything kept with
  that person** (owner, 2026-12-18 — from any row or the live chat): every
  ended chat, oldest first, its messages `"e": n` (the chat's number), and
  the live one — `Limits.report_chat_messages` (80); the server keeps the
  numbered run that never goes back, each chat its own newest 20, 60 in
  all, and the admin's fold draws "A new chat started here" at each change. Accepted (owner): your own End chat on another device that
  was offline is only "gone" there — greyed, Remove there; a restart greys
  every open chat. Privacy page: "On your device", and the Reports item.
- **A server restart ends every chat** (as before) — each phone keeps its
  copy as ended (found gone at its next reload).
- **Old app pages: the one-release shim, removed (owner, 2026-12-01).**
  For the release after 4b, a page from before (joined without `{v: 4}`,
  never says `got`) had what was pushed to it counted delivered 30 s
  later. Gone, with the `read` no-op and the `msg` intercept it needed:
  such a page's messages wait for `got` like anyone's, and its reload (the
  map's join reply asks it to update) brings them. Not refused outright
  (owner's choice): a page that old is days stale by now, and the update
  prompt already covers it.
- Tests: ChatWaitingTest, LightReloadTest, ChatPagingTest,
  chatstore.test.mjs; journeys `chatstore` (kept, confirmed, merged once;
  a reply lost to a reconnect; a full box; ended here, away, past the
  first page; a restart; sign-out), `msglimit`.

## Memory: new people turned away (owner 2026-11-30, BUILT)

A cap that follows the server's memory, not a fixed number (owner). While
memory is short, someone NEW is told the server is busy and comes back by
itself; everyone already on keeps going. Researched until nothing new turned
up (2026-11-30); the standard, and where each piece comes from:

- **Shed early and cheaply; keep who's served** — Google SRE "Handling
  overload" (reject what you can't serve, gracefully; memory pressure is a
  signal), AWS Builders' Library "Using load shedding to avoid overload"
  (cheap rejection; thresholds changeable while running; prove it with an
  overload test).
- **New connections refused on memory** — Envoy's overload manager
  (`tcp_listener_accept` on its `fixed_heap` monitor), RabbitMQ's memory
  watermark (blocks publishers at 60% of RAM; "does not prevent … using
  more than the computed limit").
- **No flapping** — Kubernetes' node-pressure eviction: a margin
  (`evictionMinimumReclaim`) and a minimum time on
  (`eviction-pressure-transition-period`).
- **A fixed backstop too** — Envoy's edge best practices use both a memory
  trigger and a global connection limit.

**How it works** (`Hoodride.Admission`, checked every second):

- Two readings. (1) The memory the app USES (`:erlang.memory(:total)`): it
  falls as people leave. Deliberately not the process's size as Linux sees
  it (RSS): the VM keeps memory it freed for reuse, so RSS can stay high
  long after people have gone — a limit on it can get stuck refusing
  (RabbitMQ users hit exactly this); RSS also leaves out what's in swap.
  (2) What the MACHINE still has (`/proc/meminfo` MemAvailable): what the
  first misses — memory the VM keeps, swap, a deploy building beside it.
  Kubernetes' default hard line is the same reading, 100 MiB.
- On when the app uses `memory_refuse_share` (50%) of RAM, or the machine
  has under `memory_refuse_available` (100 MB). Off only when BOTH clear —
  under `memory_resume_share` (40%) and over `memory_resume_available`
  (150 MB) — and at least `memory_refuse_hold_ms` (1 min) after it went on.
  Backstop: `connections_max` connections, whatever memory says. All in
  `Hoodride.Limits`, each changeable on the running server
  (`Application.put_env`; read at every check). Not Linux (no
  /proc/meminfo): the share can't be judged — the backstop only.
- One log line each way, with the readings (`memory: refusing new
  connections — used … MB of … MB, … MB available` / `… accepting … again`);
  `deploy/errors.sh` shows them.

**Who's turned away — decided once per connection, at connect**
(`HoodrideWeb.UserSocket`): only someone NOT around (`Hoodride.Presence`).
Never: anyone connected (another tab, a device swap), back within the
presence grace (a dropped signal — their things are still in memory, so
letting them back costs nothing), in a ride, or with a request open (SRE's
"criticality": shed the least important first; a ride is never cut off).

**How it's said** (`HoodrideWeb.SessionGate`, the first check of every
join): `{reason: "busy", retry_min_ms, retry_max_ms}` (10–30 s), then the
connection is closed — an idle open connection holds memory too (one that
never joins is closed after the usual join deadline). Refused at the JOIN,
not the connect: a browser hides why a connection was refused (WHATWG: the
script only ever sees 1006), so the app could never tell "busy" from "no
signal". Such a connection is never registered (`SocketStamps`): it isn't
counted toward the backstop and doesn't fence the account's other device.

**The app** (`app.js` onServerBusy, `sync.js` busyNotice): the window
becomes the next reconnect's (`restartWait`, as a planned restart's — a
random moment in it, so not everyone comes back at once when it clears;
AWS: backoff with jitter; the server's window fits the app's own 30 s cap,
`RESTART_MAX_MS` — a JS test reads limits.ex). The status line says "Hood
Ride is busy — trying again…" (the server said so — facts rule) until a
join gets in — no flash of "Reconnecting…" between the tries.

**Ruled out:** RSS alone (can stick, above); Linux memory pressure (PSI —
fires once the machine is already struggling: right for systemd-oomd's
killing, late for turning people away); Netflix's adaptive limits (latency-
driven, for request services, not memory held by long connections); a
systemd `MemoryHigh` on the service (throttles everyone already on).

Tests: AdmissionTest (readings, levels, margin, hold, log, who's turned
away, backstop), AdmissionJoinTest (busy at both joins, closed, never
registered; grace and connected get in), sync.test.mjs (busyNotice; the
window fits the app's cap); journey `memorybusy` (a newcomer told busy and
in by itself when it clears; one in a ride gets in; someone on all along
untouched — proven by breaking the ride bypass and the line's clearing).

**Fixed before shipping (2026-12-01):**
- *A refused newcomer was let in at the next try.* Phoenix calls a channel's
  `terminate/2` after a REFUSED join too ({:error, reply} → {:stop,
  :shutdown}); the user channel's "gone: start the grace" ran for someone
  never on, so the next try was "back within the grace". `terminate` now acts
  only for a socket that joined (caught by the journey in the precommit; the
  overload tool never retries).
- *The flag could stay on for good* if the checker restarted while on (the
  flag outlives it): written at every check now. Tests: no tick
  (`admission_checks: false`), only check_now/force.
- *The app:* a try that fails at the network (`socket.onError`) drops the
  busy line — "busy" was the server's word for an earlier try; a window past
  the app's 30 s cap is shrunk to fit (same proportions), not clipped (every
  phone back at exactly 30 s). The journey's window is 4–5 s, clear of the
  app's ~1 s backoff, and it checks no try comes sooner (proven by dropping
  the window's hand-over: tries at 0.06–0.9 s).
- Still as before: switching back to the app (visibilitychange) reconnects
  at once, inside or not — one extra refused connect per switch, as for a
  planned restart.

**Overload run (2026-12-01, WSL, the loadtest release pinned to ONE core
like the server; `test_load/capacity.mjs`, steps 500→2,000 then memory made
short before 2,500 by raising `memory_refuse_available` on the running
server):**

| people | app uses (`:erlang.memory`) | process (RSS) | CPU (of 1 core) | sync p99 |
|---|---|---|---|---|
| 0 | ~130 MB | ~200 MB | — | — |
| 500 | ~180 MB | 282 MB | 4% | 11 ms |
| 1,000 | ~280 MB | 402 MB | 11% | 20 ms |
| 1,500 | ~390 MB | 530 MB | 16% | 20 ms |
| 2,000 | ~500 MB | 676 MB | 22% | 29 ms |
| 2,000 + 500 refused | ~495 MB | 686 MB | 20% | 28 ms |

About 215 KB the app uses and 265 KB of the process per person. On the
server (984 MB, ~557 MB available with the app idle, 2.5 GB swap) the
"available under 100 MB" line comes first, at roughly 1,700 people, the 50%
share at roughly 1,900 — memory, not CPU, is the limit on this server.
Refused: all 500 newcomers told busy, none counted in, the 2,000 already on
untouched (none dropped, sync p99 unchanged); a refusal costs next to
nothing (~9 MB for 500). Backstop `connections_max` = 2,500 — about where
1 GB runs out, so it bites only if the readings ever fail; raise it with a
bigger server. (The tool first counted 38 refusals as "dropped": the busy
reply and the close frame arrive in one read and its socket handed both over
before the await that marked the refusal resumed — fixed in the tool,
re-run: 0 dropped.)

**Where a person's memory goes — and why it's left as is (owner,
2026-12-01).** Measured the same way (1,000 people, one core; the server's
own report by process type during a hold, `:erlang.memory` categories):

| per person (VM's count) | typical (~34 cells) | worst (~107 cells, zoom 12.5) | watching nothing (≈ in a ride / offline driver) |
|---|---|---|---|
| connection process (WebSocket) | 52 KB | 169 KB | 11 KB |
| map channel (WorldChannel) | 70 KB | 133 KB | 4 KB |
| user channel | 3 KB | 3 KB | 3 KB |
| map subscriptions (PubSub, 2 tables, ~280 B a cell) | 11 KB | 31 KB | 2 KB |
| system (socket buffers…) | ~24 KB | ~45 KB | ~14 KB |
| **total** | **~150 KB** | **~350 KB** | **~35 KB** |

Almost all of it is the WORKING SPACE of the two busiest processes, sized
for the map traffic passing through them — not kept data (shared binaries
~1 KB, no message backlog). It grows with how busy the city is (~240 KB
a person by process size at 2,000 in the overload run). `ERL_FULLSWEEP_AFTER
20` changed nothing (278 vs 264 MB): there's no old garbage to sweep.
Why the space stays: Erlang shrinks a heap only once its live data is
under a QUARTER of it (erts `erl_gc.c`, OTP 29: `minor_collection` —
`HEAP_SIZE > 3000` words and `4 * need_after < HEAP_SIZE`, and over 8000
words or bigger than the old heap, then to 3× live; `adjust_after_fullsweep`
— under 25%, to 2× live), so a busy heap can sit at up to 4× its live data;
a quiet one shrinks (Phoenix/Bandit hibernate after 15 s), and a person
gone frees it all.

The fix, if ever needed: compact the connection and the map channel when
over a size, every few seconds (Phoenix documents `send(transport_pid,
:garbage_collect)` "after processing large messages"; never after every
message — the Erlang docs: "improper use may seriously degrade system
performance"); estimated ~150 → ~70–100 KB, at some CPU. NOT DONE: the
standard advice is defaults until memory is a real cost, measured first
(Erlang Efficiency Guide); the 1 GB server holds ~1,700–1,900 at once, the
cap guards past that, and more memory is a few dollars. Revisit when
`deploy/errors.sh` shows `memory: refusing new connections`, or peaks of
several hundred online at once.

## Browser journeys (2026-10-30, BUILT)

The glue in `app.js` can't be loaded by the Node tests, and the Elixir tests
only read it — so a real browser runs it. `test/browser/journeys_test.exs`
starts the app on its own port (4100) with the test database (shared
sandbox; per-address budgets off) and runs each journey script in
`test_browser/`, one ExUnit test each — part of `mix precommit`.

- **No download.** `test_browser/cdp.mjs` starts the Chrome-engine browser
  already on the machine — Microsoft Edge (ships with Windows), else Chrome
  or Brave; `BROWSER=` picks one — headless, in a throwaway profile, and
  drives it over its own debugging connection (the Chrome DevTools Protocol)
  with Node's built-in WebSocket. Each person is a separate browser context
  (own cookies and storage), signed in by name (dev sign-in, local only),
  with the browser's location set and allowed.
- **Journeys:** `offline` (✋ / Go online / Drive-Ride refused while
  disconnected, working once back, the driver sees the ✋; a ✋ tap that
  waits for GPS, the connection dropping meanwhile: refused, the message
  stays), `chats` (a new
  chat and its text survive a reconnect; the text belongs to its person;
  unread after a reconnect and after reopening the app; a message with no
  answer isn't shown as sent; "isn't in view" / "isn't available" close the
  chat, text kept / dropped; sign-out erases the read note), `ride`
  (request; cancelling refused offline; accept, the car in the banner,
  "· Reconnecting…" mid-ride, End ride refused offline, then ends for
  both), `account` (a second device → "opened on another device", Use here
  takes it back; a new version deployed → "Update available — tap to
  reload" → the new version; Delete account → confirmed, signed out, the
  server knows nobody, the other person's chat closes). A journey can ask
  the test to act on the server: it prints `@@server <what>` (now:
  `new_build`) and reads the answer on stdin.
  `ridedetails` (a driver declines; "Too late" when the rider cancelled
  as the driver tapped Accept — the cancel held back on its way; a ride:
  Navigate to the rider, the 📍 pin set with a real click on the map and
  Navigate going there, I'm here), `map` (a pile of 3, its list by name;
  zoomed out: no markers, a count of 3 — the app's data, the drawn layer
  needs the map style from the internet; the map opening where you left
  it), `settings` (the drawer: name, no car, no Change for a dev account,
  sign out on all devices; Go online without a car opens the car form;
  the blank-form error; Other/Honda/Civic → online, "Honda Civic" in
  Settings and on a rider's card), `visitor` (the signed-out screen:
  Continue with Google, Facebook only if the server offers it, 18+ and the
  privacy policy, which opens; on hoodride.app the button goes to Google,
  here it signs in by name; the demo: pretend drivers, no account and no
  connection, ✋ → a pretend driver writes, a reply, a ride accepted and
  ended), `signout` (a rider signs out: her ✋ leaves the driver's map in
  seconds; a waiting request the phone hadn't heard of: the server refuses
  the sign-out, "Cancel your ride request first"; the driver signs out:
  his car leaves the rider's map, her request is declined).
- **Rule (owner, 2026-10-30):** any change to a feature adds or updates
  its journey. Not covered: Refresh from Google (needs a real Google
  sign-in) and the drawn zoomed-out layer (map style from the internet). Any page error fails a journey.
- **Run:** `mix test test/browser` (about a minute); one:
  `--only journey:chats`; `BROWSER_VERBOSE=1` prints the steps, each with
  the seconds since the script started.
- **Time limit (2026-12-09):** a journey has 150 s in all (cdp.mjs
  `journey()`; the runner stops it at 170 s), so a hang names its step. A
  journey near the limit is split, not given more: `requestdetails` (148 s)
  gave its location-blocked steps to `requestblocked` — a picked pickup
  sends with location blocked, her screen while she waits, her own ◎ tap
  answered (late, and after an "only approximate": locator.js
  `tapAnswered`), the location line said at the ride's start.
  `requestdetails`' real waits are shortened by the test only: it checks `REQ_FIX_WAIT_MS` is
  15 s, then sets 2 s (a `let` for that); the demo rider's first ask 3 s,
  not 14.
- **Proof:** 26 deliberate breaks of the app, each caught by its journey.
- **First find:** tapping ✋ offline started a GPS wait; the reading then
  redrew the banner and wiped "Can't reach Hood Ride — try again". Fixed:
  the taps are refused at once while not live, and the later refusal shows
  its message after the redraw.
- **Later:** Playwright would add WebKit (closest to iPhone Safari) — worth
  it if iPhone-only bugs appear; it's a download.

## Minified JS at deploy (2026-10-30, BUILT)

Our own JS is minified with esbuild in the **release copy only** (the repo
and the server's source stay readable): `deploy/build_release.sh` runs `mix
hoodride.minify --in-place` on the new release's `priv/static` after `mix
release` (on GitHub for a released version, on the server for a build
there), before the switch — a failure stops the deploy with the running
release untouched. Settings and why: `config :esbuild` (config/config.exs).

- **The Phoenix team's `esbuild` package (0.10.0)**, program pinned to
  esbuild **0.28.2**; the download is checked against npm's signature and
  SHA-512. No bundling: esbuild then keeps every top-level name (the files
  share globals; the journeys call app functions).
- **The program, between deploys** (owner, 2026-10-31): the package only
  downloads when the program is missing, and an outdated one only gets a
  warning. A deploy builds from a fresh folder, so it re-downloaded every
  time: now `--keep ~/.cache/hoodride` holds it, put back only when it's the
  configured version (a version bump downloads the new one and keeps that),
  and minifying with any other version stops the deploy. MinifyTest.
- **Browsers:** `--target=es2020,safari13.1,ios13.4,chrome80,edge80,firefox78`
  — the minimum for what our code uses (`??`), so minifying never needs a
  newer phone than the code itself (`?.` is rewritten for Chrome < 91 /
  Firefox < 74). Not a standard list on purpose: Vite's "baseline widely
  available" (Safari 16+) would let the output break iOS 13.4–15.
  `--supported:destructuring=true`: esbuild counts destructuring only from
  Safari 14.1 / iOS 14.5 (edge-case conformance) and can't rewrite it; our
  code already relies on it. `--log-override:bigint=error`: esbuild only
  warns about BigInt.
- **Source maps** written beside the files (`--sourcemap=external`: no
  link in the JS), never served — not in `HoodrideWeb.static_paths/0` (a
  `.map` address gets the app's page, like any unknown path).
- **Left alone:** the libraries that come minified (except idiomorph —
  rebuilt: its `||=` is newer than our target), and `sw.js` (the page
  controller rewrites its cache name).
- **Size:** our JS 242 KB → 103 KB raw, 78 → 32 KB gzipped; live `app.js`
  139 KB → 73 KB, 22 KB on the wire (Brotli).
- **Tests:** `minify_test.exs` (all files minified, < 60% size, every
  top-level name kept, maps written but never linked or served, BigInt
  fails the build); the **browser journeys run the minified files**
  (`HoodrideWeb.MinifiedStatic`; each page checks it got them). Every
  setting removed on purpose fails a test.

## Addresses that don't exist (2026-10-30, BUILT)

Any address that isn't a real page, the API, sign-in or a file answers a
real **404** — with the app as the page (`PageController.not_found`), so a
typo or a stray link still lands on the map. Google: "a 404 for a page that
could not be found"; it ignores the content of a 4xx and never indexes it,
so the app-as-404-page costs nothing in search (the GitHub Pages SPA
pattern, without its drawback: Hood Ride has no in-app pages). Scanners stop
reporting `/.env` or `/app.js.map` as found. Real pages keep 200: `/`,
`/index.html` (the offline copy downloads it — a 404 there and the service
worker never installs; a test checks every file in `sw.js` ASSETS answers
200), `/sw.js`, `/privacy`. Tests: `not_found_test.exs`; the visitor
journey opens a typo address (404) and lands signed in on the map.

## Terms of Use (2026-10-31, BUILT)

`/terms` (priv/static/terms.html, styled by privacy.css; PageController)
and a one-time **"Before you start"** screen before the map, kept minimal
(owner, 2026-10-31): "Please read and agree to our Terms and Privacy
Policy" and **I agree** (clickwrap — the kind courts enforce most
reliably). The rules themselves, 18+ among them, are in the Terms (and 18+
on the privacy page); the sign-in line says only "By continuing, you agree
to our Terms and Privacy Policy" (Uber, too, keeps 18+ in its terms rather
than asking at sign-up). Owner's choices: no state named (no
governing-law section), the $100 cap in bold, the one-year claim limit "to
the extent the law allows" with a fallback, and payments left open: section
4 says only that Hood Ride handles no payment and any arrangement is between
rider and driver (the no-profit rule is parked below). A lawyer's check is
still advised.

- **The server is the truth:** until the account has agreed to the CURRENT
  version (`Hoodride.Terms.version/0` — the page's effective date; TermsTest
  ties them) `/api/socket_token` answers 403 `terms`: no map, rides or
  chats. Sign-out, account deletion and both pages still work.
- **The proof:** `POST /api/terms/accept` saves `terms_accepted_at` and
  `terms_version` on the account (gone with it; the privacy page says so).
- **No database read on the token check:** the agreed version rides in the
  signed session cookie (`Auth.sign_in` copies it from the account;
  accepting adds it). A session from before an agreement made on another
  device: `/api/state` reads the account once and updates the cookie.
- **A new version** (a new date in both places): everyone is asked again;
  an open app's next token fetch gets 403 and reloads into the screen.
- The load scripts (`test_load/*.mjs`) agree through dev_login
  (`{"agree_terms": true}`); the journeys tap the real button
  (`signIn` in test_browser/cdp.mjs). The `terms` journey: the screen
  first, no token; offline → "Couldn't reach Hood Ride — try again";
  agreed → the map; reopened → not asked; a new version → asked again.

### Parked: the no-profit rule (owner, 2026-10-31)

Taken out of the live terms (payments left open, owner's choice) — kept here
word for word. Bringing it back changes the terms significantly: a new
version (`Hoodride.Terms` and the page's date), so everyone agrees again,
and TermsTest's "no money rule" test changes with it.

Section 4, as it was:

> **4. No profit.** Rides are favors between neighbors, not a business. A
> rider may offer to pay some or all of the real costs of the trip (fuel or
> electricity, tolls and parking), and the driver may accept, but no one may
> ask for or accept more than those costs, or require payment as a condition
> of the ride. Hood Ride never handles, sets or takes any payment. Any payment
> between users is solely at their own risk. Giving rides for profit can
> break the law and void your car insurance.

The "Before you start" point, as it was:

> **No profit:** a rider may cover the real costs (fuel, tolls, parking),
> nothing more.

Why it was there (research, 2026-10-31; general information, not legal
advice):

- **State rideshare (TNC) laws exempt cost-sharing carpools:** Texas
  excludes "shared expense carpool or vanpool arrangements" and rides where
  the driver's fee doesn't exceed the cost (TDLR TNC rules; Tex. Bus. & Com.
  Code § 113.0001); Florida the same (Fla. Stat. § 627.748); the NCOIL model
  act too. Texas: even rides arranged on social media need a TNC permit if
  the fee exceeds the cost. No state found uses the IRS mileage rate as
  the test.
- **Insurance:** the standard personal auto policy excludes carrying people
  "for a fee" but not a "share-the-expense car pool"; some forms add "not
  operated or arranged for profit".
- **Other carpool apps:** Lets Carpool (non-commercial; fuel or
  electricity, tolls, parking only), Waze Carpool (no profit; at most the
  IRS mileage rate), Ryde (costs, no profit).
- **Empower (DC):** "just software", drivers setting their own fares — held
  to be a vehicle-for-hire company (DC Court of Appeals, 2024), contempt and
  ~$8.85M in fines; a 2026 ruling let it give free rides.
- Open question for a lawyer: a rider covering ALL of the costs of a trip
  made only for them (insurance may see it as "for a fee").

## Open to anyone, anywhere; GDPR section (2026-10-31, BUILT)

The Terms no longer limit users to the United States (owner: anyone can
use it anywhere); "call your local emergency number (911 in the US)". The
privacy page still says where Hood Ride is RUN (the United States) — that's
the operator, not who may use it. TermsTest: no page says users must be in
the US.

The privacy page has a section for the EU, the UK and Switzerland (`#gdpr`),
GDPR Article 13's items in plain words: who's responsible (Hood Ride and the
contact address), the legal bases (contract: account, map area, rides,
requests, messages, ride location; legitimate interests: abuse prevention,
error logs, the Terms agreement record, cookieless visit
counts), the rights and how (one month to answer; the local data
protection authority), transfers (servers in the US; Cloudflare under the
EU-U.S. Data Privacy Framework and the SCCs — its DPA), that sign-in and
location are needed, no automated decisions, and retention (the table).
PrivacyTest pins each item. "For significant changes we'll tell you in the
app" is gone: no in-app notice exists for privacy changes (owner's pick).

When EU users actually appear (not solved by the page; a lawyer's call):
- **An EU representative** (GDPR Art. 27): a non-EU business offering its
  service to people in the EU must appoint one; the "occasional, low-risk"
  exemption very likely doesn't fit continuous location processing. A paid
  service, usually yearly.
- **The controller's identity:** today just "Hood Ride" and an email (no
  company); an LLC would make the company the controller.

### The contact address (2026-10-31)

The pages show **contact@hoodride.app** (owner's pick over a new Gmail).
Cloudflare **Email Routing** (free, receive-only) forwards it to the owner's
Gmail — SELF_HOSTING.md, "Make it yours". **Until hoodride.app is bought, on
Cloudflare, and routed, mail to it bounces** (Phase C). Then: send a test
from another account, check spam — forwarded mail can be filtered or, now
and then, rejected by Gmail. Google's consent screen keeps a Gmail support
address (it must be on the Google account). PrivacyTest: no @gmail.com on
the privacy page.

## Hardening, 2026-11-13 – 2026-11-14

Two rounds of reviews (crashes, then shared processes and abuse, then the
plan checked against RFC 9700, OWASP, NIST 800-63B, Cloudflare's and
Google's docs). Every change has a test that failed first; the tests named
here say the rest.

### When the server or the network struggles
- **A ride slow to answer is "busy", not "gone"** (`Rides.call`): a phone
  rejoining used to close a live ride. The ride channel's join answers
  `busy` (the app retries it); `/api/state` answers 503. A ride looks up a
  name it started without in `Hoodride.Rides.Lookups`, never in itself — a
  slow database froze it (RideBusyTest).
- **The Sweeper waits at most 1 s on the map writers**, then not at all for
  the rest of the pass (`GeoWriter.short_waits/2`); changes still land, in
  order (SweeperStallTest). A removal of someone judged gone asks "still
  gone?" again inside the writer, when it runs (`Geo.reap`, 2026-11-18):
  queued behind busy writers, it used to remove a ✋ whose rider had come
  back and whose app had already read it back — nothing told them (a ✋ is
  sent once; a car's 20 s heartbeat brings a car back).
- **The offline worker gives the network 4 s**, then shows the saved app
  (Workbox's `networkTimeoutSeconds` pattern; `sw.js NETWORK_WAIT_MS`;
  journey `weaksignal`). No signal and nothing saved: a network error
  (`Response.error()`), never "nothing" — Chrome tried the network again,
  Firefox failed it (2026-11-19).
- **The 2026-11-08 server review's last lows, closed 2026-11-20:**
  - a send and its chat's delete run one at a time per pair (`Chat`
    `pair_locked/2`, re-entrant, a dead holder taken over): a send between
    a delete's take and its wipe left an EMPTY chat on the server, the
    message lost though "sent" (the "ghost chat around a deletion";
    `ChatEndRaceTest`);
  - a rider's own Cancel landing INSIDE a driver's Accept (taken, seats
    not yet claimed) answered "ok" before the ride opened, or was lost when
    the ride then couldn't start (put back): the Accept leaves a mark while
    it works, `Requests.cancel_by_rider/1` waits for it, then answers by
    what it did (`CancelAcceptRaceTest`). Only the rider's own — the
    server's cancels (a ride starting withdraws its people's other asks)
    never wait: that would wait for the Accept starting it;
  - the deploy's check asks `/api/health` (`HoodrideWeb.Health`): the
    write lock taken and a no-op write rolled back — a read-only or locked
    database fails it (`/api/me` read nothing with no session). At most
    once a second (public);
  - production's socket origin check, HTTPS-only (HSTS) and https
    addresses guarded by a test (`LoginLockdownTest`, "config").
- **A file of the app that didn't arrive** (2026-11-19 — one phone's
  `sendfilter.js` never did; `ridepos.js` and `app.js` crashed on it and the
  app sat broken, no word): `loadcheck.js` (`HoodLoadCheck`), the page's LAST
  script, reloads the page — the whole page, not the file: those after it
  already ran without it — at most twice in 5 minutes, counted in
  `sessionStorage` (a timer alone loops forever when a failing load is
  slower than it; storage that can't keep the count: no reload). Still
  missing: `#load-fail` over everything — its words put in by the server in
  the reader's language (`PageController.with_load_fail`: the files that
  translate may be the missing ones), "Try again" a plain link — and a try
  by itself back online. Which files: `errors.js`, now the page's FIRST
  script, hears every later one fail (`HoodErrors.failedScripts`, an
  `error` caught while it passes down — it doesn't bubble) — only our own
  files, only while the page is read: Cloudflare's analytics script, added
  in production and blocked by Brave and ad blockers, counted, muted every
  report after (first review); itself and the
  libraries by their globals. One report, `LoadError: file missing: … 
  (reloading, try N | gave up)`; the crashes it sets off aren't reported.
  Only files the app runs WITHOUT missing (`HoodLoadCheck.optional`): a
  language's words (`i18n-ja.js` — in English; second review), the reporter
  (no reports), the check itself — the same two reloads, then on, no
  message, reports on (`gave up: runs without it`; third review). A file
  that ARRIVES broken (owner, 2026-11-19): cut off, it fails to parse — a
  syntax error of the ENDING-EARLY kind ("Unexpected end of input",
  "unterminated string literal", "Unexpected EOF" — never Chrome's
  "Invalid or unexpected token": an old Chrome says it for `60_000`, which
  we ship; sixth review) from the script RUNNING (`document.currentScript`,
  not where it was thrown) while the page is read counts as not arrived;
  any other syntax error (not JSON, not a refused selector) means this
  browser can't READ our code — too old for it (owner, 2026-11-19): no
  reload, no "Try again", the same screen saying "Your browser is too old
  for Hood Ride — update it to continue" (50 languages, by the server),
  ONE report `OldBrowser: can't read: <files> (<its words>)` naming the
  browser and its main version from its own description — but only a
  browser OLDER than the build target says so (`olderThanUs`: chrome/edge
  80, firefox 78, safari 13.1, ios 13.4; the engine counts); a current one
  can't read a file only if it arrived cut off (Chrome's words for half the
  cuts look like an old browser's): reloaded like any cut (eleventh
  review). `errors.js` and `loadcheck.js` are minified for OLDER browsers
  (es2017, chrome 58, edge 16, safari/ios 11, firefox 54 — `Minify`
  `@for_older_browsers`): the shared target wrote `catch{}`, which the
  very browsers to be told can't read. The minimum itself checked
  against what the code really needs (twelfth/thirteenth reviews): Firefox
  78, not 72 (car.js's `/\p{C}/u`); `Element.replaceChildren` (Chrome 86,
  Safari 14) added where missing, at the top of i18n.js — Chrome 83 and
  iOS 13.5 crashed drawing the app's buttons, every file read fine; the
  message box by its four edges, not `inset` (Chrome 87, Safari 14.1);
  its lists walked with `forEach.call`, never `for…of` (old Edge can't
  iterate them — fourteenth review); and a browser older than us with ANY
  needed file broken — unreadable, crashed, missing — is told "too old"
  whatever its error's words (old Edge's may not say "SyntaxError";
  `oldFiles`, fifteenth review), the report naming what it couldn't read;
  app.js — not one wrapped function like the others: cut between two
  statements, what arrived still reads, its functions there — is checked
  by a marker its LAST line sets (`HoodAppRan`), and unfinished after a
  crash it counts as not arrived when it's the only file that crashed
  (else the crash is another's echo); its report is kept (a real bug at
  its top level reaches the log) — seventeenth review;
  empty, it says nothing — so every file is also checked by the name it
  makes (`MAKES`, kept equal to the page's scripts by a test), except one
  that CRASHED as it ran (`HoodErrors.crashedScripts`): a bug, reported,
  never reloaded or "check your connection". The reporter missing, it
  heard nothing: names alone. The start-up's error reports — uncaught,
  and the app's own (`reportError` → `whenSettled`) — wait for the check
  (`HoodErrors.settle`): a needed file missing — dropped, its echo; else
  sent (no check: once the page is read); a cut-off file's own syntax
  error never. Before each reload — and "Try again", and back online —
  the missing files are fetched afresh (`cache: "reload"`, each read to
  its end, ≤ 5 s): a broken copy that came as a full answer is kept a year
  (versioned, immutable) and a plain reload took it from the cache again
  (seventh, eighth reviews). Only the APP's files count — each stamped
  `?vsn=` (LoadFailTest): Cloudflare's own same-site scripts (`/cdn-cgi/`)
  never (eighth review). No report from the demo
  (it talks to no server); the report names the browser when it can.
  Vite's "reload on a failed load", with the counted guard the write-ups
  settled on; no library fits plain in-order scripts (Rsbuild's retry
  skips them: a file re-fetched late arrives after those needing it).
  `LoadFailTest`, `loadcheck.test.mjs`, journey `loadfail`.
- **Clock jumps:** the app starts only once the clock is synced
  (`time-sync.target`, with the wait capped at 3 minutes, as chrony's own — Ubuntu's has no
  limit, and a reboot without a time server kept the site down); the
  Sweeper skips its time-based steps for a pass after the wall clock jumped
  against the steady one (OTP 29 follows clock jumps: `multi_time_warp`;
  ClockJumpTest). Lengths of time nobody sees are kept by the STEADY
  clock, which never jumps (Erlang's time guide): the per-person rate
  budgets (`RateBudget`), sign-in failure windows, and since 2026-11-18 (the sweeper reviews) a message's
  10-minute retry id — by the wall clock a forward jump made a retry
  "never seen", the message delivered twice — the day an offline
  account's "device you chose" is kept, presence (gone 5 minutes?), a
  car's last position (frozen?), a request's age (sent to the app as a
  wall-clock time, `Requests.wall_ts`) and a ride's silence
  (abandoned?). A step BACK of the wall clock kept departed cars and
  requests for as long as the step; a skipped pass only helped a forward
  jump. Only times from outside the running server still skip a jump's
  pass: a sign-in's (stored) and a sign-in state's (in the cookie). (The
  Hammer-backed `RateLimit`/`Throttle` cooldowns still use the wall clock:
  a jump only shortens or lengthens one cooldown.)
- **A starting ride's seats name the start** (`{:pending, caller, rider,
  driver}` — claimed first, both or neither, in the accepting driver's
  connection's name; the ride then takes them over only if they're still
  that claim: `select_replace`). The connection ending before the ride's
  process existed used to leave both "in a ride" with no ride until a
  restart, and the rider's request (already taken by the accept) waited
  on "asking…" forever. Now the Sweeper frees a starting seat whose caller
  is gone AND no ride is working on that start (`Ride.starting_for?/1`;
  a ride mid-start-up finishes, or frees its seats in its own
  `terminate/2`); never one whose caller is alive, however slow the
  start-up. Whoever frees the rider's seat tells them "declined" — once. (Claimed
  first, not after starting the process: a Cancel in between would answer
  "cancelled" and then the ride would open — CancelAcceptRaceTest.)
- **Dropping a person from memory reads only their own rows**: blocks in a
  sorted table (`{{user, other}}` — a range), sign-ins through
  `session_token_by_user` (`{{user, hash}}`). Each used to scan whole
  tables: 4,000 people not back after a restart took ~50 s for one pass;
  ~0.3 s now (SweeperMemoryTest).
- **A shared piece restarting** never crashes its callers: the rides'
  supervisor (`start_child` exits caught, seats freed), the rate-limit
  table's owner (`RateLimit.guarded`), the database's supervisor
  (`Hoodride.Repo.down?/1` in every "unavailable" rescue) (RestartGapsTest).

### Sign-in (the standard checked part by part)
- **One-time `state`** (RFC 9700): the session is a cookie the browser
  keeps, so a saved copy replayed the same state — each a call to Google.
  Used up on the server before the provider is asked (`Hoodride.SignInStates`,
  atomic, a fingerprint only, 15 minutes, at most 5,000 remembered), tied to
  its provider. A repeat leaves the session alone and goes home.
- **Only a refused CODE counts** — Google's `invalid_grant`, Facebook's
  code 100 — never our own setup errors (logged: `sign-in: … refused our
  request`) or their throttling.
- **No address is blocked any more.** The old rule (30 refused codes in 3
  minutes → the address blocked an hour, GitLab's numbers) let one person on
  a shared network lock everyone there out. Per address: the sign-in budget
  (120 a minute, burst 60), for every start and return, signed in or not —
  the silent refresh excepted (its own per-account limit). Site-wide: a
  WARNING only (`sign-in: N codes refused…`, 50 in 10 minutes) — a global
  count that blocked would be an off switch anyone could flip (the
  documented anti-pattern). The only pause: Google or Facebook throttling
  us — their Retry-After, else Google's truncated exponential backoff
  (1 s doubling to 32 s, jitter) (SignInHardeningTest, SignInFailuresTest).
- **The session cookie is sent only when the session changed**
  (`HoodrideWeb.FetchSession`, every pipeline's `fetch_session`): the whole
  session is in it, and Plug sends it at every put/delete, changed or not —
  an answer to a request from before a new sign-in, arriving after it, put
  the OLD one back: signed out (reproduced in a real browser:
  signinrace.mjs). As Django and express-session's `resave: false`. Its 30
  days in the browser start again at the weekly renewal. What's left: a
  request that really changes the session (the weekly renewal, an approval
  noted, a panel page gone to with the admin time over — it's remembered,
  to come back to) crossing a sign-in can still do it.
- **The session cookie is encrypted** too (`encryption_salt`): changing it
  signed everyone out once.
- **…and named `__Host-hoodride` in production** (sign-in review round 5,
  2026-12-06 — cookie tossing): a browser keeps a `__Host-` cookie only if
  it came over HTTPS with `Secure`, `Path=/` and no `Domain`, so a cookie
  planted by plain HTTP (a café's Wi-Fi, a first visit) or by another
  subdomain can't shadow the real one (OWASP ASVS v4.0.3 3.4.4). Dev keeps
  `_hoodride_key` and the tests use `_hoodride_test` (their own, so
  SessionCookieTest proves the endpoint reads the config) — plain names:
  both run on `http://localhost` without `Secure`, which a `__Host-` cookie
  requires. The rename signed
  everyone out once. `deploy/check.sh` (its `cookie_check.sh`) checks the
  live header from one request: ok when it's right; a skip only for the
  Turnstile answer (a redirect to "/" before anything is written — then
  check it once in a browser after signing in); otherwise a failure naming
  the status.
- **The sign-in cap: 4, two devices** (owner, 2026-11-17, from 10): a
  device holds 2 sign-ins for a moment after its weekly renewal, so 4
  covers iPhone Safari + the home-screen app (iOS keeps them signed in
  apart); a third device may be signed out by a renewal and sign in again.
  Only one is ever live. Sign-ins are in memory for the people around —
  see "Sign-ins on demand" below (until 2026-11-18: all of them, read at
  start-up).
- **Sign-ins on demand** (owner, 2026-11-18 — the same rule as blocks):
  memory holds the sign-ins of people around (`Presence.around?/1`), read
  on first need — ONE query for all of a person's rows, under their lock
  (several requests at once read once) — and dropped by the Sweeper once
  they're gone; memory grows with who's around, not with every account.
  Once a person is in memory it has ALL their sign-ins: a token missing
  there is signed out, with no read (a sign-out bites at once). The cookie
  and the connection pass both name the account, so the read is that
  account's (`lookup_as`, `lookup_hash_as`). The database unable to answer
  for someone not in memory: "try again" (503, `retry-after` 2 or 3 s at
  random — never every phone on one beat; the same on the admin batch's
  "busy" answers: the panel's busy pages, BannedGate, the uploads, the
  approval and ban reads — round 43; the app
  retries) — NEVER "signed out" (the sign-in screen); a refused connection
  isn't counted against the address. Start-up loads only the people
  around at the last polite stop (`Hoodride.WarmStart`; no one after a
  crash or on a first start), and deletes everyone's expired rows (each sign-in and renewal deletes its own
  person's — 2026-11-19), and so does `Hoodride.TokenPrune` once a day
  (owner, 2026-12-06 — the privacy page promises "expired records are
  deleted within a day"; before, someone who never came back kept a
  useless row until the next deploy). Its first pass comes 5 minutes
  after start, then daily (`Limits.token_prune_first_ms` — admin batch 2:
  the pass also deletes old appeals, reports and admin-log lines, which
  start-up doesn't, and a server restarted at every deploy never reached
  a day's wait). Its own process, never the Sweeper
  (which stays memory-only and must never wait on the database); a refusal
  is tried again an hour later; a jumped clock skips a pass. The delete
  finds expired rows through an index on each date (SQLite's MULTI-INDEX
  OR), never a scan of every row (TokenPruneTest).
  (SessionTokensOnDemandTest, SignInsOnDemandTest, PresenceTest,
  ReconnectBurstTest.)
- **The drop race** (found by the capacity run, 2026-11-17: 1 join in
  ~3,000 refused "signed_out"; its blocks twin failed open): the Sweeper
  could drop a person between "loaded?" and the read of their rows. The
  drop now takes the "loaded" mark first, then the rows; a read checks
  "loaded?", reads, then "STILL loaded?" — gone: read again from the
  database (3 tries; then "try again" for sign-ins, "blocked" for blocks
  — never a guess). Proven by tests that pause a read mid-drop (hooks),
  4 breaks caught. "Still loaded?" became "the SAME load still?"
  (2026-11-19): each load's mark carries its own number, compared before
  and after the read — a drop followed by a new load (another request of
  theirs) read as "still loaded", and the read made while they were gone
  answered "signed out" / "not blocked". 4 more breaks caught.
- **One person's sign-ins by the per-person index** (2026-11-19): "any
  sign-in left?" (a ride's start) and the per-account cap (every
  sign-in and renewal) read only that person's rows — they read everyone's
  (SessionTokensByUserTest: with 50,000 others in memory, ~200,000 units
  of work → under 2,000).
- **An area's snapshot, one layer** (2026-11-19): a viewer's map asks
  for the layer it watches (Geo.cell_snapshot/2 — a rider the cars, a
  driver the ✋); it built both and threw one away, every ✋ in a crowded
  block looked up for a rider (5,000 ✋: ~73,000 units of work for one
  car → ~5,000: the area's index rows are still walked, one comparison
  each — the layer is a row's value, not its key). (CellIndexTest.)
- **A deleted account's block rows, by key — none comes back** (2026-11-19).
  Deleting an account read every block row of everyone in memory to find
  the others' rows naming it ({anyone, it} has no leading key). Now the
  deletion reads its block partners in its own transaction, before the
  cascade, and Blocks.forget/2 deletes {partner, it} by key — under each
  partner's lock too: a partner's load holds its lock from its database
  read to its memory write, so one that read before the deletion committed
  and wrote after used to put a row naming the deleted account back (it
  read as "blocked" until the partner was dropped — harmless while ids are
  never reused: ecto_sqlite3's AUTOINCREMENT). The deletion now waits for
  that load and removes the row after it. One partner's lock at a time,
  each only for its own row — all of them at once held up every other
  partner's load while waiting for a busy one (the standard advice: never
  hold several locks when each step needs one; a lease or version check,
  as big caches use, isn't needed — the load's read and write are already
  inside the partner's lock). Rare (a deletion), one local lock per
  partner. (BlocksTest: the 50,000-row work count; a partner's load paused
  across the deletion; no other partner's lock held during each step.) And blocking
  someone whose account is deleted that very moment answers "not there"
  (the database refuses the row by its foreign key) — it read as "the
  database is down: try again".
- **The sign-in cap never splits a device** (2026-11-14): a sign-in and
  its renewal no request has used yet are one device — its phone may hold
  either (the reply arrived and the app was closed, or the reply was lost).
  The cap dropped that renewal first, signing the phone out the next time
  it opened the app. Now, in order: expired sign-ins, replaced ones whose
  replacement is in use or gone (that browser signed in again since —
  sign-in review, 2026-12-05), then whole devices, the least recently
  renewed first (SessionTokensTest).
- **A connect that never opens kicks no one** (2026-11-14): the hand-over to
  your other device, and your new stamp, wait for the JOIN — see "One
  socket per account" above.
- **Cloudflare Turnstile** on sign-in START, off until its keys are set
  (GOOGLE_SETUP.md, "Turnstile"). The check runs AS THE SIGN-IN SCREEN
  SHOWS (the app's, and /admin's) — Cloudflare's default (`execution:
  render`) and recommendation ("execute the Turnstile script as early upon
  the visitor's page entry as possible, so that the verification is
  complete … once the visitor attempts an action", its client-side
  rendering page); owner, 2026-12-11: the tap waited for it. It was
  "execute on tap" before. A pass lasts 5 minutes and works once:
  Cloudflare renews it (`refresh-expired: auto`), a used or failed one is
  asked for afresh on the next tap (`turnstile.reset`), an expired one is
  never sent, and a failure before the tap is said only on the tap
  (`turnstile.js`: `warm`; interaction-only, the reader's language). The
  tap POSTs the pass as JSON to `/auth/start`; the server checks it with
  Cloudflare (hostname, the `signin` action, the visitor's address, an
  idempotency key; junk refused unasked) and allows ONE start for a minute.
  Cloudflare unreachable: asked once more (`turnstile_retry_ms`, the same
  idempotency key), then REFUSED — "Couldn't check right now — try again in
  a moment" — and logged (owner, 2026-12-20: it used to let the sign-in
  through; Cloudflare's docs retry, and every example rejects). Cloudflare
  saying "too many" (HTTP 429): refused at once the same way, never asked
  again right away (every guide on 429s), never counted (cleanup batch).
  And a circuit breaker (Azure's pattern; SignInFailures `check_*`):
  Cloudflare down or saying "too many", every sign-in after it is refused
  at once, Cloudflare not asked — paused for its Retry-After (seconds, at
  most 10 min), else backoff that doubles (1 s … 32 s, jitter), said once;
  the pause over, ONE sign-in's check is the trial (the others meanwhile
  refused at once): answered — closed; not — paused again (its Retry-After,
  else a longer step). An
  outage costs the sign-ins already under way their wait; every later one
  is refused at once. A step of backoff only for the first failure or a
  failed trial; a pause only ever made longer (Retry-After kept); a 503's
  Retry-After honored too; said once as it opens, once as it closes with
  how long it was out — log every transition (rounds D1–D2), each a
  constant line with its facts in `[how: …]` so deploy/errors.sh groups
  them (round D3 — Microsoft CA2254, Serilog's templates). Each check
  notes the breaker's generation as it starts; every opening and closing
  begins a new one, and an answer from an older one counts for nothing — a
  sign-in already waiting when it closed can't re-open it (round D3 —
  sony/gobreaker). The one trial owns the trial by when it began (gobreaker
  runs it under a lock): taken over as stale, its late FAILURE counts for
  nothing (any real answer still closes it — Cloudflare answered), and an
  answer dropped for its generation gives the trial back (round D4). The
  whole state is ONE record — generation, opened at, level, paused until,
  trial since — every change a compare-and-swap of the whole (round D5 —
  Resilience4j's AtomicReference, a Clojure atom: rounds D1–D5 each found
  a race between separate rows; fifty failures at once open it once — a
  test makes the race happen inside a swap, every time). A check's gate and
  its generation come from that one read (round D6 — gobreaker's one
  lock); an older sign-in's answer — or a lost trial's — counts for
  nothing, but its Retry-After, while open, still makes the pause longer
  (RFC 9110 — never a step; rounds D6–D7). Its own keys: Google's
  pause never stops Cloudflare's checks. Both asks
  and the pause within ONE deadline set at the start (`turnstile_total_ms`,
  10 s — each ask gets the smaller of `turnstile_verify_ms` and what's
  left, connecting and answering together; a retry that can't fit isn't
  made — at least half an ask's limit left, round N2), well inside the
  app's and the admin page's 15 s (review round N1:
  a slow connect then a slow answer ran to ~17 s, the app gave up first
  and said something else). Never counted as a failed check. A failed
  check: refused, counted site-wide — one warning past the mark
  (`SignInFailures.check_failed`), never a block. Not on
  the live connection or the API — a pass is single-use per action, and a
  sign-in already guards those (TurnstileTest, journey `turnstile`).
- **Cut off — told, then closed** (next batch, UserSocket.cut_off/1: a
  ban, a deletion, a sign-out, approvals): each device in use gets
  "access_changed" from its own channel, then the close (one sender, in
  order); it asks for a fresh pass a random moment later (up to 1 s —
  AWS's backoff and jitter: approvals turned on cuts off many at once) —
  ONE ask: the close's own failed reconnect leaves it to that one (single
  flight, round N2) — and
  shows its screen in seconds. A device JOINING as the cut came (its
  channel subscribed only once join/3 returned) misses the word: every
  connection there at the cut and still open `cut_off_close_ms` later is
  closed then (none there: no timer — round N2); one made after the cut is
  left alone (review round N1;
  AccessChangedTest, journey `accesschanged`). A phone told it's signed
  out wipes what it kept of the account when it reloads (boot's
  onSignedOut — journey `signedout`).
  **On since 2026-11-14**, with its privacy-policy line (all 51 pages).
  The box sits out of the layout under the buttons and shows only when
  Cloudflare wants a click (before/after-interactive callbacks — even
  invisible, it inserts its own box while it checks, which pushed the
  button down and back). Its script is fetched once the sign-in screen
  shows, after the page's load event (a script added earlier holds that
  event up), with a preconnect to challenges.cloudflare.com.

### Abuse
- **One character at most 100 bytes** in a message: marks split up by
  joiners dodged the 30-in-a-row rule (ServerTruthTest).
- **Error reports: a few per address a minute** under the site-wide 100, so
  one address can't silence everyone's (ClientErrorTest).
- **CSP reports:** a site name that isn't one is logged as "other" (no
  forged log lines).
- **Odd page addresses** (`/en?x=/%09`, a backslash) redirect instead of
  500 (`PageController.safe_query`, LangTest).
- **Ids count nothing:** a message's id is its send time in microseconds
  (still in order); a ride's id is random (MessageIdTest).

### A new server: the one-line install (wizard part 3, 2026-12-30)

`curl … install.sh | sudo bash`, for someone else's server (hoodride.app was
set up before it, and has none of this). Asked in the terminal: the web
address and a limited Cloudflare key; the rest in the browser.

- **deploy/install.sh**: everything inside `main` (a download cut short runs
  nothing); asks through /dev/tty. Checks the server, gets the release and
  checks its signature (the key inside is deploy/release.pub), runs its
  setup.sh, connects the address, starts the app, prints the one-time admin
  link. Run again: carries on.
- **Hoodride.Tunnel** (from `Hoodride.Release`): makes the tunnel and points
  the address at it, with the pasted key — used once, never saved. An address
  already in use is said and left alone, looked at before anything is made.
  The settings stay on the server (`config_src: local`), as by hand. The
  link to Cloudflare's form fills in the permissions
  (`permissionGroupKeys`; `argotunnel` and `challenge_widgets` aren't in
  their docs, tried on the form 2026-12-30 and -31: an unknown one is dropped
  without a word). The same key makes the bot check on sign-in (Turnstile;
  owner, 2026-12-31: on from the start), for that address only, last: when
  it can't be made, why is said and the install goes on.
- **Setup page** (`Hoodride.Setup`, SetupController, `/admin/setup`): open
  only while the installer's mark is there AND nobody is an admin, and only
  through the one-time link (an hour while setup is open). The language is
  asked first (owner, 2026-12-31: the picker in the corner went unseen), the
  browser's own ticked; kept in the app's cookie. Then Google's steps in
  our words with their exact button names, and our own drawings
  (they fit every language). Real screenshots are in the guides only
  (`docs/images/`; the page links to them): cropped, with example names
  — never an account, an email or a key.
- **Saving the keys**: the app never reads or writes /etc/hoodride/env. It
  writes `/var/lib/hoodride/setup-request`; `hoodride-setup.path` starts the
  root-owned `hoodride-setup-keys` (deploy/setup_keys.sh), which reads it as
  the app's user, checks it again, saves those two settings only, restarts
  the app. The secret is never shown again. The first admin's sign-in sends
  `done`: the helper removes the mark, its units and itself.

### Lists that find, not scan (2026-12-30, owner)

A scan of a big table is kept only where it's needed; a number nobody needs
is removed instead (Home's count of who would need approval: gone,
2026-12-31). Migration 20261230095344: `users_waiting` (applied_at, id: only
those waiting — applied, and not approved, rejected or banned),
`users(name, id)`, `users_approved` and `users_rejected` (name, id),
`reports(reporter_id)`, `deleted_accounts(hash, at)`; the old index on
applied_at is gone (it held everyone, and SQLite went on choosing it).
- SQLite uses a partial index only when the query says its condition the same
  way: `applied_at IS NOT NULL`, not Ecto's `NOT (… IS NULL)` (hence the
  fragment in Approvals).
- A next batch compares a pair, `(name, id) > (?, ?)`: found in the index.
  The same said with OR walks to it from the start.
- **test/hoodride_web/admin_scans_test.exs** opens every admin page and asks
  SQLite how each query runs: a scan not listed there as fine, with why, fails.
- Kept: People's search (looks anywhere in a name), lists read once into
  memory at a start (blocks, bans…), tables of a few rows (admins, settings).

### The server's own permissions
- **Deploy steps run root-owned helpers** in `/usr/local/sbin`
  (`deploy/sudo_rules.sh`): the database copy, the site's name, the tunnel
  check, the release phase's database changes (hoodride-migrate — a release
  under /opt/hoodride/releases only, run as the app's user in a systemd unit
  of its own; the deploy user could already run code as the app's user) —
  never a file in the deploy user's folder (editable: it ran
  anything as root), never open `curl` as cloudflared. The deploy refuses
  when a helper isn't this version's (SudoRulesTest). The catch-all
  `NOPASSWD: ALL` goes only once the account has a password (owner: not yet).
- **The secrets file is root's alone** (0600; the tunnel's group could read
  every secret) (ServerHardeningTest).
- **One deploy at a time** (next batch): deploy.sh holds a lock
  (`flock -n` on /opt/hoodride/.deploy.lock, flock(1)'s own pattern) for its
  whole run — a second one started meanwhile stops, saying so.
- **The settings systemd RUNS are checked before a build** (next batch,
  `deploy/units_check.sh`): the app's unit installed as this version's;
  both units read by systemd (NeedDaemonReload "no" — anything else, an
  unreadable answer included, stops it); the running tunnel started after
  its settings changed (`tunnel_restart.sh --check`; a start time it can't
  read is said, not a stop — setup.sh restarts on that, and a check that
  could never pass would stop every deploy). Each stop says to run
  setup.sh, which always restarts the tunnel when that run changed its
  unit (`--changed`). Its settings file dated later than now (the clock set
  back): said, never a stop — GNU make's "clock skew detected" (round N2);
  setup.sh's rerun likewise says it and doesn't restart (every rerun would:
  the fix is the clock — cleanup batch).
- deploy.sh works out its own folder before any `cd` (cleanup batch —
  BashFAQ/028, CDPATH cleared): run as `./deploy.sh` from inside `deploy/`,
  as `deploy/deploy.sh`, or by its full path, it finds its helpers
  (test/deploy/path_cases.sh, run on Linux). Every deploy script finds its
  folder the same way (absolute, CDPATH cleared, cd's output dropped —
  DeployRollbackTest checks each), and each, run with `sh` (dash: no
  BASH_SOURCE), hands itself to bash as its first line (`exec bash "$0"`,
  the Autoconf manual's BASH_VERSION test — round D1). Every branch run on Linux (DeployRollbackTest).
- **Signed releases** (wizard part 1, owner 2026-12-22). A version tag
  (`v2026.12.0`: YEAR.MONTH.COUNT — CalVer YYYY.MM.MICRO, calver.org;
  Elixir's Version needs three numbers) starts
  `.github/workflows/release.yml`: the checks (`checks.yml` =
  `mix checks.ci`, precommit's list without the browser journeys, which
  run on the owner's PC before every commit), the build on Ubuntu 24.04
  (`deploy/build_release.sh` — the one build, also deploy.sh's without a
  version; the release carries its own Erlang), packed the same way every
  time (reproducible-builds.org, GNU tar: names sorted, the commit's time,
  owner 0, modes `u+rwX,go+rX,go-w`, `gzip -n`) with its SHA-256 handed to
  **publish** — which waits for the owner's Approve (the `release`
  environment: the owner as reviewer, version tags only), signs only a file
  with that SHA-256, and is the only job that can read the key or write to
  the repository: it signs (the trusted comment names the version and the
  file and the commit built — handed from build like the SHA-256, `git
  rev-parse HEAD`, never GITHUB_SHA, whose value for an annotated tag isn't
  documented), checks the signature against `deploy/release.pub`, and
  publishes the four files by name (`--verify-tag`): the app, its signature,
  its checksum, and the one-command installer — deploy/install.sh at the
  tagged commit, asked of GitHub, stamped with this version.
  GitHub's secure-use guide: actions pinned to full commits, exact
  permissions per job (release.yml: none at the top; checks.yml:
  read-only), no caches, GitHub's values reach
  scripts only as environment variables, no `secrets: inherit`,
  credentials not kept by the checkout, every script `bash` with pipefail,
  apt's lists updated before installing, one queue per tag (a run waiting
  for Approve never cancels another tag's); Erlang, Elixir (both checksums
  pinned in install_beam.sh) and gitleaks (pinned checksum) installed
  without third-party actions. The tag rule lets only the owner push
  version tags.
- **Keeping releases** (rounds E11–E15, owner: a deploy never removes a
  leftover itself). deploy.sh keeps the newest 3 of its OWN folders in
  releases/ — named YYYYMMDD-HHMMSS, from a glob, never ls's lines, each
  compared fully resolved with the live one, which is never removed. Any
  other folder (parked by hand) is never counted nor removed; a FOLDER.part
  a stopped download or build left (both build beside the folder and
  rename it once whole) is only reported, with the command; an old folder
  that can't be removed is said, with rm's own reason and the command —
  the deploy, already live, doesn't fail. migrate.sh with no argument takes
  only those folders too (Capistrano's keep_releases works the same way).
- **Deploying a released version** (`deploy.sh VERSION [--downgrade]`).
  First, under the deploy lock, `deploy/version_check.sh` (round E1 — TUF's
  mix-and-match: never newer or older scripts with a release): the project
  here must be a git copy at exactly tag vVERSION (`git tag --points-at`:
  one commit can carry two tags) with no file of it changed, and VERSION
  not older than the running one (start_erl.data; `sort -V`) unless
  `--downgrade` — an older version may not read a database a newer one
  changed (OpenStack: no downward migrations). Then root's copy of the key
  must be this version's: a DIFFERENT installed key is said with both ids,
  and replaced only by `setup.sh --new-release-key` (`deploy/release_key.sh`;
  apt pins one key per source — a key changes only when the project
  announces it). Then `deploy/fetch_release.sh` downloads the file and its
  signature (HTTPS only, redirects included; 30 s to connect, a download
  under 1 KB/s for a minute given up — curl's own advice; never a deploy
  hanging while it holds the lock; each file capped at its size limit,
  curl --max-filesize — round P12), unpacks only if minisign verifies it
  (`minisign -V -H`: a prehashed signature only, round P13) with root's key (/usr/local/share/hoodride/release.pub — never one from
  the download, and in production nothing set in the environment changes
  that: overrides work only with HOODRIDE_TEST), the signed comment is
  exactly this version, file and the commit the project here is at — kept
  in the release as COMMIT (a release built here too: build_release.sh),
  and the NEXT deploy refuses unless the running release's commit is in
  this version's history (`git merge-base --is-ancestor`, as GitLab's
  deploys check; a release built here from a later commit carries the same
  version number) or `--downgrade` (round E4) — `deploy/commit_check.sh`,
  also before a build here (round E5: a build skipped it); in a SHALLOW
  copy it steps aside (git answers "not an ancestor" past the cut: tested,
  git 2.43) and the version numbers decide (round E6: also when the copy
  isn't its own git copy; a build then compares mix.exs's version with the
  running one; said in one line when the commits couldn't tell). (Round
  E2: a release from another commit is never installed by this one's
  scripts — TUF's mix-and-match, closed by the commit, not only the tag's
  name.) And it is Hood Ride of that version —
  into FOLDER.part, made readable by all and written only by its owner
  (`chmod -R u+rwX,go+rX,go-w,ug-s`: GNU tar keeps the file's modes —
  setuid and setgid never kept, round P13), renamed
  into place last: an interrupted run leaves no half release. Next batch: a
  build here from uncommitted changes records only its base commit (round
  E5). Changed code of a self-hoster's own: a branch of theirs, built here
  (SELF_HOSTING "Changing the code itself" — round E6). Run on Linux:
  test/deploy/release_cases.sh, version_cases.sh, setup_cases.sh,
  downloads_cases.sh (ReleasePipelineTest,
  which also RUNS the workflow's tag check and signing step).
- **The release key** (maintainers). Made with `minisign -G -W` (no
  password: publish signs unattended; GitHub keeps the secret encrypted
  and the Approve guards it), kept in the owner's WSL
  (`~/hoodride-release-key/`) and an offline backup. It is stored ONLY as
  the `release` environment's secret `MINISIGN_KEY` — never a repository
  secret, which any workflow on any branch could read. A new key: a new
  pair, `deploy/release.pub` replaced in a release announced beforehand,
  and each server runs `sudo bash deploy/setup.sh --new-release-key`.
  Lost key: the same, after the announcement. Ids are printed as 16
  digits read from the key itself (minisign's own comment line drops
  leading zeros). Its id, `C5154E483301C36F`,
  is in SELF_HOSTING.md step 4 for a first install to compare (round E10 —
  trust on first use is only as good as that comparison; a copy off GitHub,
  on hoodride.app, is on the next-batch list). The publish job installs
  minisign from Ubuntu's signed package lists, unpinned, before the key is
  in reach (round E10: kept — pinning would break on every Ubuntu fix). **What it covers** (round
  E2, said plainly in SELF_HOSTING): a changed or swapped download, a
  release from another commit, and anyone who can push but isn't the
  owner publishing a release on their own — what is pushed is in the
  owner's next release, so only the owner pushes (version tags: the
  owner's alone while they're the repository's
  only admin — the ruleset's bypass is the admin role; signing: the
  owner's Approve). Servers: Ubuntu 24.04 on x86-64 (the release is built
  on GitHub's ubuntu-24.04 runner, which is x64).
  Not someone holding the owner's GitHub account — its two-factor login
  guards that. A deploy by hand runs the checking scripts from the git
  copy; the updater (below) runs root's own, and installs each version
  with the scripts inside its signed download. Trust on first use, as SSH,
  and apt for a third-party source.
  **Making a release** (the owner says "release"): set `version:` in
  mix.exs to YEAR.MONTH.COUNT, commit, push (the checks run); then
  `git tag vYEAR.MONTH.COUNT && git push origin vYEAR.MONTH.COUNT`; the
  owner Approves publish. Tag only commits that contain the previous
  release (`git merge-base --is-ancestor vPREVIOUS HEAD`): servers refuse
  a release whose history doesn't hold the running one's commit. Publish
  first removes a DRAFT a failed run left on the tag (never a published
  release), then makes the release a DRAFT, checks its
  four files are all there, then publishes it (GitHub: with immutable
  releases, a published one never changes and its tag can't be used again
  — so a release found wrong AFTER it's published takes the next COUNT;
  a run that failed before publishing is simply re-run on the same tag,
  unless the fix is new code: a new commit, so the next COUNT).
  **Setting it up again** (a new repository, the owner's steps on GitHub):
  two-factor login on; environment `release` — required reviewer: the
  owner, "Prevent self-review" OFF (the owner approves their own tags),
  deployment branches and tags: Selected, one rule of type **Tag**,
  pattern `v*`; environment secret `MINISIGN_KEY` = the key file's two
  lines (never a repository secret); a tag ruleset `version tags`, Active,
  target `v*`, bypass: Repository admin, rules: restrict creations,
  updates, deletions, block force pushes; Releases: release immutability
  on (published files and tags can't change); Actions → General → Actions
  permissions: "Allow hoodride, and select non-hoodride, actions and
  reusable workflows" with "Allow actions created by GitHub" ticked and
  nothing listed (the repository's own reusable workflow is the owner's),
  and "Require actions to be pinned to a full-length commit SHA" ticked;
  environment `release`: "Allow administrators to bypass" unticked;
  `deploy/release.pub` = the
  public half. A run waiting for Approve fails after 30 days (GitHub); the
  built file is kept 30 days to match. Not yet: signed "latest"
  information with an expiry (TUF's freeze attack — someone between the
  server and GitHub's HTTPS, or GitHub itself, hiding a newer release; an
  OLDER one is already refused); build provenance (artifact attestations).
- **Updates from the panel** (wizard part 2, owner 2026-12-25): Admins →
  Updates (HoodrideWeb.AdminUpdateController, Hoodride.Updates) — Check
  for updates asks GitHub's REST API for the newest release (no key;
  GitHub sees the server's address; its redirects followed, as GitHub
  says for a renamed project); Update installs the newest release AT THE
  TIME IT RUNS (asked again then — the Activity note names it; an older
  one: the terminal), with a recent Google confirmation (sudo mode) and
  the Activity entry written FIRST (the attempt logged — OWASP). Never on
  a version built on the server. The app never runs anything as root
  (hoodride.service: NoNewPrivileges — no sudo, no polkit): it only makes
  the empty file `/var/lib/hoodride/update-request`; systemd's
  `hoodride-update.path` (PathExists) starts `hoodride-update.service`,
  root's oneshot — one unit, so never two at once; `sudo hoodride-update`
  starts the same unit and prints its steps (one already running this
  boot: followed). The updater
  (deploy/update.sh → /usr/local/sbin/hoodride-update) removes the request
  first (systemd checks the path again when it ends; a folder planted
  there removed whole; deploy.sh refuses while the unit's ActiveState is
  anything but inactive/failed — a oneshot is "activating" while it runs,
  never "active") and READS nothing in it; refuses a link in place of
  /opt/hoodride or its releases (round P1 — CERT POS01-C: root would act
  where it points; setup.sh refuses them too, and makes releases AS the
  admin, never chown'ing inside the admin's folder — CVE-2017-16933's
  class); reads the running version AS THE ADMIN (runuser), a few bytes,
  given up after 5 s (a FIFO), a version only; updates only a version
  installed from a release (its
  RELEASE file, fetch_release.sh — one built on the server is the
  admin's own code); asks GitHub for the newest (newer by numbers, never
  text); downloads and checks it as root into its own folder
  (/usr/local/sbin/hoodride-fetch = fetch_release.sh, `signed`: the commit
  the signature names); runs the NEW version's own setup.sh as root from
  that copy (a Debian package's own install scripts — its release_key.sh
  stops on a key nobody announced) — but first checks the deploy lock as
  the admin (`flock -n`: a deploy by hand running, nothing put in place;
  deploy.sh in turn refuses while the updater runs); then switches AS THE
  ADMIN (runuser —
  CERT POS01-C: root never writes by name into the admin's /opt/hoodride):
  the copy's own deploy.sh `--from VERSION FOLDER`, the same few sudo rules
  as a deploy by hand. Steps come back as `::step NAME` / `::result WORD`
  lines (switch.sh and fetch_release.sh print them only under
  HOODRIDE_STEPS); only those words are taken. Each step goes to
  `/var/lib/hoodride-update/status` (root's, 0755; KEY=VALUE lines, renamed
  into place whole, with the boot it ran in) — the app reads only its
  known words, never a link, never over 1 KB; a "running" from an earlier
  boot (a reboot, a power cut) shows as `interrupted`. The new version not
  answering: switch.sh switches back ONCE and stops (AWS: no rollback
  loops) — `switched_back`, or `down` if neither answers. Stopped part way
  (a shutdown, the 10:00 UTC restart, `systemctl stop`): KillMode=mixed —
  the stop signal to the updater only, which ignores it and runs to its
  end, the rollback included; up to 30 minutes (TimeoutStopSec=1800, as
  Ubuntu 24.04's unattended-upgrades.service), then killed — ExecStopPost
  (`--stopped`) marks a status still "running" `interrupted`. (Round P16 —
  the standard: the tool says where it got to, the runbook only reads it —
  AWS OPS07-BP03, Lightdash's upgrade status.) The status also keeps the
  run's database copy (`copy=`, taken from db_copy.sh's "database copied"
  line, a YYYYMMDD-HHMMSS name only), and the next run says first where a
  run that never ended got to: "update: the update before this one was
  stopped at: STEP (from X to Y); its database copy: NAME". (Round P17 —
  GitLab/MongoDB restore only while nothing serves, Cloudera: a rollback
  loses what was written since; dpkg: the tool keeps an unfinished job's
  facts.) The recovery goes FORWARD: update again until live; a copy is
  put back only when nothing answers. What to put back is kept as `orig=`
  ("COPY FROM": the copy from before the database was first changed and
  not put back) and carried from run to run — a later run's copy is of the
  changed database, never taken in its place — until a run goes live, the
  run that made it puts it back itself, or (round P18 — the A/B update
  standard: Android's update_verifier, systemd's boot assessment: the way
  back kept only until the running system checks good) a run finds the app
  answering its health check, however it got there (round P19: asked only
  once the run's status is written — `sudo hoodride-update` waits 30 s for
  it; while hoodride is active, activating or reloading, up to 30 times a
  second apart — systemd.service: Type=simple is "active" once forked,
  before the app answers), or (round P19 — the copy's own mark, as dpkg
  keeps each package's state with it) its copy is no longer `unsettled`:
  put back by `restore`, settled, or gone; or (round P20 — the same
  standard where it puts the check: as the system comes up, Android's
  update_verifier, systemd's boot assessment; Octopus Deploy: a backup from
  before is no way back once the app takes writes) after EACH start of the
  app, however it was started: hoodride-verify.service (root, Type=exec
  — the 80-item check, A16/A22: a oneshot kept boot "starting" while it
  asked, and a stop before its trap left it failed —, pulled in by hoodride.service with Wants=, ordered After= it — measured:
  `systemctl start hoodride` doesn't wait for it) runs `hoodride-update
  --started`, which waits for a running update's lock, then, the app
  answering (round P23 — as a Kubernetes readiness probe, asked for as long
  as it runs: every second for 5 minutes, then every 10 s, the probe's
  default period — never given up on a timer: a start with long database
  changes answers late; round P25 — systemd's own PartOf=: the app stopped
  or restarted, the check stopped or restarted with it (stopped while
  asking, it says the copy kept), its own start limit off; rounds P23–P25
  read the app's state instead and each found a moment mid-restart where it
  misled — measured with PartOf=, systemd 255: a check running whenever the
  app is up, through restarts, stop then start, crashes and the start limit),
  settles the carried copy and empties `orig=` (round P21 — CWE-367: the
  lock held only to read — a status still "running" then marked
  `interrupted`, as `--stopped` does — and again to check the run id and
  the copy unchanged and write; never while the app is asked, so an update
  asked meanwhile never waits out the asking, and `--stopped` waits 5 s for
  the lock; changed meanwhile (an update ran, or a copy put back or settled
  by hand — it logs which: another run's status, or the copy put back or settled — a start of the app while the check
  runs starts no second one: systemd folds it in, measured), it retries
  from the top, as Kubernetes' RetryOnConflict and a level-triggered
  controller: judged from the newest state, never the event — round P22:
  judged until nothing is left, so a run cut off after its own copy,
  carrying an earlier one, has both settled; a start of the app while the
  check asks (systemd folds that start's check into the one running —
  measured) is asked along with it; the check settles a copy only on a 200 from the app
  (a copy is also settled by putting it back, by a deploy that went live,
  and by hand — `hoodride-db-copy settle`; the 80-item check, A12: one
  200 settles every copy the status carried when asked) (round P26 — and
  `db_copy.sh restore` refuses a settled one unless `restore --settled`,
  as `zfs rollback` won't go past newer snapshots without -r: the runbook's
  step 4 can't wipe what was written after the app answered — round P27:
  every place that finds the app answered after a copy settles it: the
  check after a start, and a run that finds the app answering at its start
  or goes live; a restore of a copy already put back, the live database
  exactly the copy, is done, nothing put back — idempotent; round P29: the
  copy flushed to disk (`sync -f`, syncfs) before its `complete` list is
  written and again after, and a restore's staged files flushed before
  their renames and the put-back database before the mark goes — data
  first, then the record that says it's done: reproduced, a power cut
  within the ~30 s the kernel holds writes left the copy as empty files and
  restore then deleted the live database; the 80-item check, B1: while a
  restore renames the files, the mark `/var/lib/hoodride/.putting-back`
  (naming the copy, flushed first, removed once the put-back is flushed) —
  dpkg's way, an operation's state written before it acts: killed between
  the renames left the copy's database beside the live -wal, a mix SQLite
  may read as malformed or worse; `hoodride.service` has
  `AssertPathExists=!` on the mark, so the app's start FAILS on it, a
  snapshot refuses it, and restoring again finishes the job — a settled
  copy's too, and the copy the mark names is pruned by nothing until then
  (as `zfs hold`; a mark naming none: nothing pruned — a deploy prunes
  before its own copy, and once took the one still needed); the 80-item
  check A25: the check waits out a deploy by hand — its lock held — before
  settling, the new version's 200 not yet its deploy's check; A6: the copy's
  name is written down BEFORE it's made (switch.sh's `::copying TAG`, a
  write-ahead record), so a run killed at that step still knows its own —
  carried only once finished (`complete`), never guessed from file times
  (a later deploy's copy was once taken for it); A27:
  switch.sh checks `current` still names the new release once it answers —
  pointed elsewhere meanwhile, `::result changed_meanwhile`, nothing undone,
  its copy kept — its own exit code, 4: deploy.sh removes a release that
  never went live, but never one in use (Capistrano #1922): not
  `current`'s, not after a 4, nor the one the running app was started from,
  as its command line says, nor while database changes run — or can't be
  told stopped: they run from it too), as the A/B standard
  has it — the app can already change the live database itself); every run
  that ends with one kept says it last ("update: if the app doesn't answer, the database from
  before: copy …"), on `sudo hoodride-update`'s screen too. A shutdown
  stops the app alongside (no ordering — an After= would deadlock: the
  app's stop waiting on the updater's): a switch then switches back, the
  database put back, but the app's start is refused until the reboot —
  `down`, said in the past tense — after the reboot the version before
  runs. setup.sh (run by every update) waits up to 10
  minutes for apt's lock when installing, tries the package lists 3 times
  30 s apart, and gives its own download a time limit. An update that fails
  AFTER its settings step (round P5: before it — check, download,
  signature, the deploy lock — nothing was put in place) leaves the old
  version under the NEW version's system settings, as a deploy by hand
  that failed after setup.sh did. The panel asks /admin/update/status and
  draws its card again from /admin/update/card (both in :admin_watch —
  never the admin's idle time: OWASP) from every second, less often while
  nothing changes (×1.5, at most 5 s), a 429 or 503 waited out as its
  Retry-After says; the Update button carries the run before
  (`?started=ID`, read before asking — the updater begins within
  milliseconds; the page waits only while that run is still the last),
  and the status is read again right before the request (CWE-367: another
  admin's update begun during the GitHub check — none asked on top). The
  tap itself asks GitHub anew (`Updates.check_now/0`): a newer version
  just out is shown, not installed unsaid. Check for updates asks at every
  tap too (`Updates.check/0`); only a refusal (403, 429) is waited out,
  and a failed ask never takes a good answer's place. The
  Activity entry first ("Update asked for" — a fact when written), and
  "Update couldn't be started" after it if the
  request failed. The run moved on: the card fetched and put in place only
  if the answer is the Updates page; an answer that isn't (an error page
  while the app restarts) is never the result: "No answer from the server — still asking" (round
  P9 — a fact, never a guessed reason: a dropped network looks the same),
  asked on.
  Sent to sign in instead — the admin session ran out meanwhile (idle,
  over 8 hours; an update's restart alone no longer ends it: admin
  sessions kept in the database, owner 2026-12-29): "Signed out…", and
  the page stops asking; the
  Updates page asked for by its address when signed out is remembered
  (phx.gen.auth's maybe_store_return_to — GETs that touch only, never the
  page's own background asks — and a page of the menu only, never the
  error log's download: round P4) and gone back to after signing in. Each
  way a rollback ends has its own word (round P4 — AWS ECS's
  ROLLBACK_SUCCESSFUL / ROLLBACK_FAILED, each with its reason): `down`
  (switched back, the version before didn't answer either), `not_stopped`
  (the app couldn't be stopped — the database not put back; round P6),
  `left_stopped` (the
  database not put back, or nothing to switch back to — the app stopped);
  each said (round P5) as two whole sentences — what became of the new
  version, by the step it ended at (its database changes failed / it
  didn't start / it didn't answer), then what was done — in the panel and
  in the terminal alike; the past tense, true whatever came after. While
  the newest isn't known yet (asking GitHub, or it ended there), the
  steps list only its first: no step named without its version. A first
  deploy (no "current" yet) whose release fails leaves the app stopped,
  never "current" pointing at itself (round P5 — readlink -e, not -f). The
  path unit has its own brake — 10 runs in 60 s (round P5; round P12:
  systemd's count of 200 never tripped for a real run of about half a
  second, each asking GitHub — 60 an hour without a key, and asking on
  while limited may ban the integration): a request that can't be removed
  stops within seconds; no one using the panel comes near it.
  Started again by setup.sh's enable --now once that minute is over
  (round P7, measured on systemd 255: an ENABLED path unit keeps the
  limit's count through start and reset-failed — within the minute the
  next click is refused again; the docs say wait a minute rather than
  more moving parts); deploy.sh refuses while it isn't active (round P6:
  enabled alone isn't watching). Round P6 — the Update
  button lets the APP start a rollback, so the database copy
  (deploy/db_copy.sh) never acts as root in the app's folder: every file
  there is read and written as the app's user (CERT POS01-C, least
  privilege — a link it planted reaches nothing it couldn't already),
  anything not a plain file refused, read without waiting (a pipe), written
  only as a new file (O_EXCL), permission bits alone carried. Round P7 —
  switch.sh first stops database changes left running by an update killed
  part way (their own systemd-run unit outlives it), and does nothing at
  all if they can't be stopped; the two-admins claim (Updates.claim) is
  let go on every way out but a request made (CWE-772).
  Round P8 — a pre-upgrade copy is rotated out (prune N) only once its
  deploy went live or the copy was put back ("unsettled" marker — round
  P9: written first, so a copy killed part way never takes a settled
  one's place — cleared
  by db_copy settle/restore — FirekeepHQ's PRE_UPDATE marker, instrukt's
  "nothing deleted after a failed upgrade"); age (prune-old, the privacy
  page's 14 days) removes every copy all the same. A copy reads at most
  the size checked before it (dd count_bytes). The request file is
  removed by root (round P9 — the standard spool layout: the app's own
  folder under root's /var/lib, so the folder can't be swapped; rm -rf
  never follows a link; removed as the app's user in round P8, a folder
  tree the app locked could never go — test/deploy/request_cases.sh runs
  every removal line as root against one). Known, not changed (round
  P10): an app already taken over that keeps re-creating the request
  while root removes it can make a removal fail now and then — the path
  unit's limit then stops the button until setup.sh; it could do worse.
  Round P11 — the request's removal is not essential (the updater reads
  nothing in it): the unit's ExecStartPre carries systemd's "-" (its
  failure ignored), update.sh and setup.sh go on and say so — a request
  left only starts the updater again, until the path unit's limit stops it, and
  sudo hoodride-update always runs. An unreadable status is reported as
  such (Updates.unreadable?): the card watches it, offers no Update, says
  the fact; Update is refused; the script asks on (an unknown status is
  never an ending — Azure's asynchronous request-reply).
  Database changes left running that can't be stopped end with switch.sh's
  own word (changes_running — the app may be stopped: never "still
  runs"). A new run asked clears the panel's last result (MAAS, Oozie:
  a new operation clears the last one's status); each claim carries its
  own reference, so letting it go never ends another admin's. Known, not
  changed: a compromised app can keep asking for updates — its own
  updates denied (GitHub's 60 an hour, the path unit's 10 a minute); it can do
  worse already.
  `--run` holds a lock in root's folder (flock, opened to read — Lennart
  Poettering: flock in the service; round P4: 0600, root's alone —
  flock(2) locks a file opened only to read, so anyone who could open it
  could hold it — and closed for the commands run as the admin, which
  could release it): a second run is refused before it touches anything,
  and `--stopped` leaves the status alone while a run holds it. The
  trigger is CONSUMED FIRST, by systemd (round P4): ExecStartPre removes
  the request before the updater runs, so systemd's re-check of the path
  when the run ends never finds it, whatever the run did (unless it
  couldn't be removed — round P11: the path unit's limit stops that; one
  left then is removed at the next boot — round P13: a tmpfiles.d rule,
  run before path units start); with nothing
  left to loop, StartLimitIntervalSec=0 in [Unit] (systemd.path: a service
  that trips its start limit fails the path unit too — the button dead
  until a reboot). deploy.sh refuses too when systemctl doesn't answer.
  The release carries `deploy/` (build_release.sh) — signed with it.
  Run on Linux: test/deploy/update_cases.sh (every way an update goes);
  AdminUpdateTest; journeys `adminupdate` and `adminupdatewait`.

### The app
- The map is made BEFORE the connection (it was blank for as long as the
  connection's pass took); a browser that can't draw it (no WebGL) says so
  and doesn't connect (journey `mapstart`).
- A Cancel just after the driver's Accept says "accepted" and the ride
  comes — re-checked with the server after 5 s if it doesn't (journey
  `cancelrace`).
- A quiet update reload decides again once the worker update is done — it
  reloaded under someone who'd come back (journey `updatereturn`).
- Location: the "is it allowed?" check gets 2 s (journey `permhang`).
- Android "denied" can be the phone's Location switch, not a block (Chrome
  then reports "ask"/"blocked" too — Chromium
  geolocation_permission_context_android.cc): the Android steps name both,
  the phone's switch first. Switched back on from the swipe-down panel
  (the page never hides): once the check turns "allowed" while something
  needs GPS, it restarts by itself (locator.js recheckDenied, each tick) —
  not when it said "allowed" all along (journey `phoneoff`).
- A reading is "live" (the request's exact pickup, ride positions, GO
  ONLINE) only from the running watch, and not the one from before the page
  hid. iPhone/iPad: Core Location "sometimes returns cached events" (Apple's
  guide: check the timestamp; its sample drops events over 15 s old —
  https://developer.apple.com/library/archive/documentation/UserExperience/Conceptual/LocationAwarenessPG/CoreLocation/CoreLocation.html) — one
  over 15 s old by its own time isn't live (an iPad says it's a Mac: told by
  its touchscreen; journey `applestale`). Android: one no newer than the
  last before the page hid (journey `phoneoff`). It still moves the dot.
- Back from a hidden page, the same watch goes on: the browsers pause it
  while hidden and resume it themselves (WebKit's GeolocationController,
  Chromium's visibility observer; Firefox keeps it). A fresh one asked for
  on return made Firefox Android ask again — not done (owner, 2026-12-07).
- Signed out elsewhere: the saved block and the refresh flag go too
  (journey `signedout`). Your car works in the demo, kept on the page.
- Every file the page loads is on the server's served list
  (StaticPathsTest — `turnstile.js` was missing, caught by its journey).

### Blocks (2026-11-15)
- **A Block or Unblock whose answer is lost** (a push timeout): the sheet
  says "Checking…" and the server is ASKED over the web, not the line that
  lost the answer (`GET /api/blocks?peer=<id>` → `{blocking}`; now, 5 s,
  20 s and 60 s later — a slow save may still land): blocked → done (what
  a block ends ended here too: a pending request, the chat); not →
  "Couldn't block — try again"; no answer → "Couldn't confirm — check
  Blocked people". A failure leaves nothing "being blocked". The sheet for
  that same person and action closes, even one reopened meanwhile; the
  newest wish wins (an older action's late check decides nothing). The
  server answers a no-op as ever, before the day's allowance (a block
  already there "ok", an unblock already done "none"). Never "Couldn't
  block" for one that went through (owner, 2026-11-25). A resend over the
  socket was built first and removed (owner, 2026-11-26): its states kept
  breaking (reviews, rounds 5–12).
- **What a reload says of what's gone: facts, never reasons** (owner,
  2026-11-26). A request or ride the phone knew of, gone from the
  snapshot: "Your ride request ended — ask again if you still need a ride",
  "Your ride ended" (`HoodRehydrate.lostBanner`; the ride channel's own
  "gone" too). Never "lost" or "ended unexpectedly": a snapshot can't tell a
  restart from a decline, her own cancel or block, or a ride — every rule
  that tried to (muting it for her own block or cancel; marks, a resend of
  her cancel) had a rare hole, and the reviews found one each round
  (rounds 4–20). Deleted. Only what the server SAID is said with a
  reason: "Blocked", "Driver can't take this one", "Request cancelled" —
  once per cancel wish (`cancelIntent`), on the cancel's ok (not one
  answered "nothing was there": `{done: false}`) or `cancel_done` (her
  Cancel, answered "accepted", carried out when the Accept failed). A
  reload never says "Request cancelled". Journeys `blockextra`,
  `blockretry`, `blockretry2`, `blockslow`, `blocksettle`, `blocklost`,
  `lostanswers`, `cancelaccepted`, `cancelride`, `cancelguess`,
  `cancelreload`; CancelAcceptRaceTest.
- **What a block does, either way:** off each other's maps (cars and ✋,
  live and in snapshots; area counts stay whole — a number names nobody),
  no messages or ride requests (the ordinary "unavailable",
  `HoodrideWeb.Reach`), a name tap "unavailable". What was between them
  ends at once (`Hoodride.BlockEffects`): a request (withdrawn or declined,
  as any other), a ride, their chat (closed with a neutral line, "Chat
  with … ended" — no "ended by", and not "they've been away", which was
  untrue: the other was here), and both maps drop the other's marker. A
  MESSAGE in that moment can't bring the chat back (2026-11-20): its block
  check runs before its write, so `Chat.send_message` looks again after
  writing — from memory only (`Blocks.known_blocked?`: never a database
  read, so a hiccup can't delete a chat) — and undoes it ("unavailable",
  allowances given back). A block saves then deletes; a send writes then
  looks: one always sees the other. A chat ended while past the first page
  (not loaded) takes its unread out of the 💬 count too (`chat_closed` →
  `takeUnreadRest`) — and a page of older chats already answered but not
  yet arrived can't bring it back, the chat nor its unread
  (`endedWhileLoading`). Journeys `blockchat` (the blocked one's side: an
  open chat, the list, away meanwhile, unblocked — from the server's copy
  too) and `chatunread` (the 💬 count: every way a chat ends, a page on
  its way, a message just before, inside another chat, a reload).
  A ride STARTING in that moment can't slip through: its
  own last look, once its seats are its own, checks blocks too
  (`Requests.accept`). Unblocked: each one's marker sent to the other at
  once if it's in view — a parked car sends nothing itself.
- **Where the map filter sits:** the map writer sends ONE broadcast per
  cell; each watcher's own map channel decides for its own app, before
  forwarding or batching (`WorldChannel.handle_info`), so a blocked
  person's id and block never reach the other's phone.
- **The record and the memory:** the `blocks` table (who, whom, when;
  either account deleted takes its rows) is the record. Memory holds the
  blocks of people around (`Hoodride.Presence.around?/1` — connected, in
  the presence grace, or in a ride or request; one rule, for sign-ins
  too) — read on first need and dropped by the Sweeper once they're gone
  ("cache-aside"); memory grows with who's around, not with every
  block ever made. A person not in memory is read first, never "not
  blocked"; the database unable to answer counts as blocked. Every change
  takes both people's locks, database first; a load takes the person's
  lock too, so a block can't fall between a load's read and its write.
- **Packed, own lists only (feature #4a, owner 2026-11-27):** memory holds
  one row per person, `{id, <<the ids THEY blocked, sorted, 8 bytes
  each>>}`, found by binary search. "Did either block the other?" = b in
  a's list or a in b's — a's loaded first (the one asking is around). The rows naming
  someone are no longer read: 5,000 accounts blocking one person cost her
  nothing (before: all 5,000 came into memory each time she was in use).
  Bound: people in use × the 200 cap, ~1.6 KB each at the cap, nothing
  for most. Only people AROUND are kept (self-review, 2026-11-29): the
  other person's list, if they're not around, is read for that check
  alone — 1,000 made-up ids messaged left a row each before (memory an
  attacker drives). Each block gets a time of its
  own among the blocker's (never a tie — the Blocked list is newest first
  without the row number). The server takes connections without a cap of
  its own (Bandit/ThousandIsland defaults, ~1.6 M): the bound in
  practice is the one-socket-per-account rule and sign-up.
- **The table as WITHOUT ROWID (owner, 2026-11-22; BUILT 2026-12-01,
  migration 20261202030507 — nothing read the row number since
  2026-11-27: expand, then contract):**
  (blocker_id, blocked_id) becomes the primary key and the unused `id`
  goes, so each pair is stored once instead of twice (table + unique
  index). SQLite's advice ([withoutrowid](https://www.sqlite.org/withoutrowid.html)):
  for a two-column key with small rows; not a default — measure, keep it
  where it helps. Measured on a scratch copy (1,000,000 fake blocks):
  76.6 → 51.5 bytes a block (−33%); the "did A block B?" check and
  adding a block unchanged; the Blocked list and "who blocked me" ~2x
  faster. The app never uses the row number, and nothing needs
  autoincrement or SQLite's update hook. SQLite can't convert a table in
  place, so a new migration copies the rows and rebuilds the `blocked_id`
  index (cheap while the table is young), with a test that every block and
  the newest-first order survive the copy.
- **The map never misses a parked car to a database hiccup:** a viewer's
  blocks load as their map joins; an update that came while the database
  couldn't answer is held back, the load tried again (full jitter, 1 s
  doubling to 10 s — as the app's reconnects), and the screen sent afresh
  once it works. (A database hiccup at a parked car's one update hid it
  for good: it sends no other.)
- **Limits** (`limits.ex`): 200 blocked each (then "unblock someone
  first", with the list a tap away), 20 blocks or unblocks a day together
  (`Throttle`; a refusal costs nothing), the list in pages of 30.
- **The app:** Block on a person's card and in their chat (beside End
  chat; mid-ride too — it ends the ride), asked first in a sheet. "Blocked
  people" always at the bottom of the profile drawer (owner, 2026-11-18,
  as WhatsApp/Instagram/iOS: it was shown only once you'd blocked someone,
  from a count asked as the drawer opened — a failed count hid it). No
  count now: opening the drawer asks the server nothing; the list loads
  when tapped, newest first, in pages as the chat list — "You haven't
  blocked anyone" when empty, "Couldn't load — tap to try again" on a
  failure.
- Privacy policy: who you block (only you see the list; the person isn't
  told), kept until unblocked or either account is deleted.
- **A chat gone while you were away** (2026-11-15): the reconnect finds
  the chat that was open no longer on the server — it closes, with the same
  neutral line (the app can't know why). It used to reopen EMPTY, with no
  word. A new chat nothing was sent in yet stays open (journey `chatgone`).
- Tests: BlocksTest (15; 6 breaks), BlocksEnforcedTest (16; 11 breaks),
  BlocksApiTest (7); journeys `block`, `blockride`, `blocklist`.

### The chat over the keyboard; a message's banner opens its chat (2026-11-17)

- **Keyboard** (owner's iPhone: the chat squished with the keyboard up).
  iOS (every iPhone browser is WebKit) never resizes the page for the
  keyboard: it shrinks the visual viewport and may scroll the page to the
  text box; CSS units (dvh) don't follow it, and the VirtualKeyboard API /
  `keyboard-inset-height` are Chromium-only. So, the standard way
  (W3C Visual Viewport API): while the chat's text box is focused and the
  visible area is > 80 px short of the page, the chat (`.chat.kb`) keeps
  the height it had and sits right on the keyboard (the visible area's
  bottom, `pageTop + height`) — shorter only when there isn't room, 8 px
  under the top (owner, 2026-11-21) — followed on the viewport's `resize`
  AND `scroll`. Not typing: half the screen again. On the keyboard
  (2026-11-22, owner's iPhone: white in the chat's bottom corners): its
  shape as at the screen's bottom, rounded on top only; its color carried
  down behind the keyboard to the page's bottom (`::after`, height
  `--kb-below` = whichever is further down, the page's `clientHeight` or
  the map screen's (`#screen-map`) bottom — iOS 26's 100dvh can run a few
  px over (Apple forums 803987) — minus the visible area's bottom,
  rounded down):
  the iOS 26 keyboard is see-through with rounded corners and showed the
  light map (Apple forums 801060; native sheets do the same,
  wolt_modal_sheet #395); and the text box loses the home bar's inset,
  which Safari keeps with the keyboard up (WebKit 217754). Everything
  that places the chat uses page places only (`offsetTop` up the
  offsetParents, `pageTopOf`) plus the visible area's own page numbers
  (`pageTop`, `height`) — never an on-screen place plus a scroll. Safari's
  `window.scrollY` is the visible area's top, not the page's (WebKit
  170981): read in, the chat sat that far above the keyboard, the map
  between; and where Safari measures on-screen places from is reported
  both ways (WebKit 257375; a real iPhone, shyden #934). The journey plays
  both. (The 1 px nudge below still uses `scrollY` with `scrollTo` — the
  same numbers both ways, so that's fine.)
  The keyboard area is trusted only while typing: iOS 26 can
  leave `offsetTop` non-zero after the keyboard closes (Apple forums
  800125, WebKit 297779) — 350 ms after the blur, if it's still shifted, a
  1 px scroll and back makes it measure again (Sedna.UI #172, nxlx #264).
  `fitChatToKeyboard` in app.js; journey `chatkeyboard` (hands the page an
  iPhone's viewport — Chrome has no phone keyboard; real-device check is
  the owner's).
- **Sideways: a side sheet** (2026-11-22, owner's iPhone: "so squished,
  can't see text" — 48% of a 390 px screen left the messages ~30 px).
  Material 2's sheets guidance: in landscape, swap a bottom sheet for a
  side sheet (Material 3 puts side sheets on the end side as a rule; the
  start side here is the owner's choice). Under
  `(orientation: landscape) and (max-height: 480px) and
  (min-aspect-ratio: 3/2)` (Material's compact height; truly wide, as a
  phone page an upright keyboard shrank can be just wider than tall —
  MDN's orientation note; `SIDE_SHEET` in app.js, the same in
  styles.css) the chat
  docks on the start side (left; right in right to left), from under the
  top bar (`--topbar-h`; the bar spans the width and stays tappable) to
  the bottom, `clamp(300px, 45vw, 400px)` wide plus the notch's inset.
  `updateSideSheet` (on the chat's class changing, its border box
  resizing — the notch's inset is padding, a content-box observer never
  fired — a turn, a resize, the top bar resizing) marks `html.chat-side`
  + `--sheet-w`, `--map-shift`, `--map-w`: what's centered over the map is
  centered in the map beside the sheet — the banner (wrapping there), a
  car's card, the pile list, "Share location" (still `left: 50%`, moved
  by `translate: var(--map-shift)`, worked out for either side: a lone
  left/right would break the pages mirroring by themselves, lang_test)
  — the bottom buttons too;
  the sheet and the top bar measured from page places, never on-screen
  ones (Safari's scrolled page put the sheet over the bar); and the map
  gets that side as
  padding (Google Maps SDK's `setPadding` pattern), so "center on me" and
  every camera move center in what you see. The chat opening or closing:
  the map's middle moved to the place already shown at the new middle,
  so the picture holds still (DEFRA interactive-map #570) — marked
  `sideSheet`, so it isn't "you moved the map" (find the nearest and its
  watch go on), and held until a move on its way (a glide, a search's
  step) arrives, never cutting it short. Re-centred instead of held
  still while find the nearest is looking (its sums take where it looks
  from as drawn in the middle of what's shown) or when the place in the
  middle would end up under the sheet (24 px or closer — a real iPhone
  sideways reports its insets on BOTH sides, ~44–59 px each, so there the
  sheet is always wider than half the screen); closing what opening
  re-centred re-centres back (both keep the map's middle: an open and
  close returns exactly — held still on close, each cycle walked the view
  ~190 px), but not a turn's re-centring, nor once you've moved the map
  yourself while it's open (closing then holds what you see still). The
  top bar and ◎ keep clear of the side insets too. The far side's
  notch counts too — the map's padding on that side, `--map-shift`,
  `--map-end` for the bottom buttons, so the banner, the buttons and
  "center on me" share one middle (`#safe-probe`'s own observer catches
  an inset changing alone). A turn: the
  map resized first (its own observer runs after the window's resize and
  the media query's change — padded against its old size, it jumped;
  only right before a padding change, never on every window resize),
  then the middle you were looking at stays the middle of what you see.
  Find the nearest's screen sums take where the middle is drawn
  (`mapSize().cx/cy`, `HoodNearby.screenPoint/screenAt`) — unpadded they
  put everyone ~200 px off. `rememberView` saves the screen's middle, not
  the padded `getCenter()`. Typing there, the name bar is one row (no
  distance line, no End chat/Block row). The hexes listened to don't
  change with the sheet: the map's whole box is still in view. Journey
  `chatsideways`.
- **Turning the phone re-plans the hexes:** MapLibre resizes the map
  (`trackResize`), a resize fires `moveend` → `syncGeoSubscriptions`:
  hexes now in view joined, those out of view (past the margin) left; a
  smaller screen still inside the old padded area keeps it (the
  margin's rule). Journey `turnhexes` (a car in a hex seen only
  sideways reaches the rider once she turns).
- **Settings sideways scrolls as one** (2026-11-23, owner's iPhone: the
  Your car / Navigation app / Language list squeezed into ~50 px of its
  own scroll between the top and the bottom, which never shrank). As a
  navigation drawer and iOS Settings do, the whole drawer scrolls
  (`.drawer` overflow-y auto, overflow-x hidden, overscroll-behavior
  contain); the list has no scroll of its own (`flex: 1 0 auto`: it grows
  to keep the sign-out part at the bottom upright, never shrinks below its
  rows). Its top and bottom room (16 px + the notch) are spacers
  (`::before`, `::after`), not padding: Safari 26.4 and later 26.x (iOS
  and macOS) leaves a scrolling flex column's padding out of its scroll
  (WebKit 316902; fixed in WebKit's code, 315813@main, not yet in every
  Safari), the last line — Terms · Privacy · Delete account — out of
  reach; spacers every engine counts. The journey (Chrome, which hasn't
  the bug) guards that the whole bottom room is a spacer, there at the end
  of the scroll. The ✕ is sticky at `top: calc(12px + notch)`, where it
  also sits at rest (its −4 px top margin pulls it 4 px up into the
  spacer), its room given back by negative margins
  (−4 above, −24 below = its 28 px border box), a round of the drawer's
  color behind it (rows scroll under it). `.card-close`'s later `top: 8px` used to win over the old rule and
  put it in an iPhone's status bar. Opening it, and the delete confirm,
  start at the top (`scrollTop = 0`; the confirm focuses Cancel with
  `preventScroll`, so the question shows first). Right to left, its
  padding leaves the notch's room on its own side, the right. Journey
  `drawerscroll` (each check failed first or was proven by a break).
- **Banner tap:** "💬 {name}: {text}" opens that chat when tapped while
  it shows (`bannerPeer`, `.banner.tappable`); nothing if the chat's gone
  meanwhile; no other banner is tappable. Journey `bannertap`.
- **Block and End chat in the demo** (owner: "i wanna see it"): played
  out on the phone alone, no server. End chat closes the chat (as for the
  person ending it); Block hides the pretend person (`peer.blocked`: off
  the map and its hex counts, no messages — `receiveMsg`, the ✋ ping, the
  pretend request), closes their chat, lists them in Blocked people
  (`demoBlocked`); Unblock brings them back. Not your demo ride partner.
  Journey `demoblock`.
- **You end a chat (End chat, Block) → the chat list**, even with one
  chat left (as ‹; as messengers — never into a chat you didn't pick); none
  left → the panel closes. Ended by them or the server: closed with the
  banner, as before. `HoodBrowse.chatClosedActions` (`others`, `toList`).
- **A person tapped on the map with a chat open:** the chat panel closes
  (the chat and its draft kept; 💬 brings it back) and their card or the
  pile's list shows in front — one panel at a time (`tappedOnMap`: marker
  and pile taps only; a card redrawn in place leaves the chat alone).
  Journey `endtolist`; the demo's in `demoblock`.
- Journey `bannerwrap`: ✋ tapped again and again keeps the same banner
  size (Chrome; the owner's report of it growing is likely WebKit-only —
  open).

### Phones and tablets only (2026-11-14)
- A desktop gets "Hood Ride works on your phone" and a QR code
  (`qr-hoodride.svg`, made once with eqrcode — not shipped — as one path, no
  inline style: the site's CSP) instead of the sign-in. The code is a fixed
  picture of `https://hoodride.app`, so it's shown only there
  (`Brand.qr_host/0`, `PageController.qr_shown?/1` — round 40): any other
  install's desktop gets only "Go to {address} on your phone". The app never starts
  there — no map, no `/api/state`, no connection. The privacy policy and
  Terms open on any device (Google's review reads them), and the screen
  keeps what Hood Ride is (Google's home-page rule).
- **Which device: Bowser** (vendored `bowser.js`, 2.15.0, MIT, no
  dependencies; THIRD-PARTY.md) — its platform type mobile or tablet — plus
  the two gaps every user-agent library has, checked by what the device can
  do (MDN): an iPad that says it's a Mac (iPadOS 13+: "Macintosh" with more
  than one touch point) and a big Android tablet in Chrome's desktop mode
  ("Linux": touch its main input, `pointer: coarse`). Chrome's own word
  (`userAgentData.mobile`) counts too. `device.js` (HoodDevice); Bowser
  failing falls back to the phone words — a phone is never turned away.
- **Why not a server-side library:** UAInspector needs hackney 1.x, which
  had 5 open advisories (one critical) fixed only in 4.9 — it would have
  shipped in the release. A server also can't see a touchscreen, so the
  iPad check is in the page either way. ua-parser-js was ruled out (its
  2021 account hijack; v2 is AGPL).
- The demo (`?demo`) opens on any device — the pretend world, which never
  asks the server (owner, 2026-11-15; journey `desktopqr`).
- Not a lock: any browser can claim to be a phone. Development and the
  tests' browsers (desktops) open it anyway: `config :hoodride,
  :any_device` (dev, test — never production or the load test, which
  runs production's settings; DeviceGateTest).
- Tests: device.test.mjs (real user agents with their touch values; 7
  breaks), DeviceGateTest, BrandPageTest (the QR at hoodride.app only),
  journey `desktopqr` (Windows → the phone screen and no request at all —
  at localhost no QR, the address line; privacy and Terms open; iPhone and
  an iPad-as-Mac → the app; a real Mac → the phone screen).

## Translations: one word per term (glossary, 2026-12-09, owner)

The app's text is in 50 languages (priv/gettext/<lang>/LC_MESSAGES/default.po,
built to priv/static/i18n-*.js by `mix hoodride.i18n.build`) and so is the
privacy page (priv/static/privacy.<lang>.html). Each language uses ONE word
for each key term — the standard termbase practice — kept in
test_js/glossary.json: per language, the word for pin, pickup, destination,
map, driver, ride, trip, request, chat, block, location, a saved place, Home
and Work (and since: the admin panel's words, sign in, an access key, a
project), as a stem (a case-insensitive regex covering its inflections).
- **The check** (test_js/glossary.test.mjs, in `mix precommit`): every
  translation whose English uses a term uses that language's word (the
  word terms by a pattern in the English; a saved place, Home and Work on
  their listed strings — `exact`); every
  privacy page lines up with the English one block by block (paragraphs,
  list items, table cells; the same links and bold parts) and each block
  whose English uses a term uses the word (and the page's own terms: saved
  places, Home, Work).
- **Exempt:** in the app, a string listed under the language's `exempt`
  (the English word in another sense: a verb, the phone's map app, a
  settings path); on the page, a PHRASE of the English (`privacy.exempt`
  for every language, a language's `privacyExempt`) taken out before
  looking — the rest of its block is still checked.
- **Guards on the guard:** each exemption names a live use; each `exact`
  string is in the English list; each pattern is used by some English
  string and some block; each catalog reads as (nearly) all the English
  strings, none of them empty; the English page reads as blocks; no
  control characters in the patterns (a scripted edit once wrote
  `\b` as a backspace — its check then passed matching nothing).
- **Meaning, not words:** test/hoodride/translations_test.exs checks
  meanings a word list can't (Czech/Slovak "wants a ride" is asking, not
  giving; Kannada/Amharic pickup). Native speakers check the text in the
  real screens before launch.
