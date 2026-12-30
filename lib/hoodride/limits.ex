defmodule Hoodride.Limits do
  @moduledoc """
  EVERY limit the app sets, in one place (owner, 2026-11-12: "put em all
  in same place" — so "find me the limits" is reading this file, or
  `mix hoodride.limits`). The code reads its numbers from here, so this
  list is always what the app really does; Hoodride.LimitsTest fails when a
  limit-like number is defined anywhere else, and checks the app's own
  copies (priv/static/chatlist.js, errors.js) against these.

  Each entry: `{group, name, value, what it limits and why}`. A `name` is
  also a function: `Hoodride.Limits.message_chars()` → 640.

  Rate budgets (`*_budget`, `sign_in_failures`) are a refill rate and a
  burst — `per_minute`, `burst` (RateBudget's token bucket). They can be
  switched off for one environment with `config :hoodride, :http_budget,
  nil` (dev: the load "monster" is one address; tests that need them on
  turn them on) — read through `budget/1`, never `Application.get_env`.

  Not here: internal tuning that limits nobody (how often the sweeper runs,
  map batching, recount pauses) — LimitsTest lists those, each with why.
  """

  @second 1_000
  @minute 60 * @second
  @hour 60 * @minute
  @day 24 * @hour

  @limits [
    # ---------- chat messages ----------
    {:messages, :message_chars, 640,
     "Characters in one chat message, as the server checks it — a backstop: the app stops at 160 counted as X counts (app_message_chars, Hoodride.MsgCount), which is never more than 640 characters (owner, 2026-11-22)."},
    {:messages, :message_bytes, 640,
     "Bytes in one chat message (owner, 2026-11-22): 160 of the heaviest letters that count 1 are 480 bytes, 80 heavier ones 320 — a full message fits in every language; 80 skin-toned emoji fit; only messages stuffed with heavy emoji (a family is 25 bytes: ~25 of them) reach it, and the app says \"too long\" too."},
    {:messages, :message_stacked_marks, 30,
     "Accent marks in a row on one letter; more is no language (Unicode's Stream-Safe Text Format)."},
    {:messages, :message_char_bytes, 100,
     "Bytes in ONE character (a letter with its marks, an emoji): the heaviest real emoji is 35, a flag 28. Stops marks stacked on one letter with joiners in between (the in-a-row rule alone missed that)."},
    {:messages, :app_message_chars, 160,
     "Where the app's message box stops you, counted as X counts a post — a letter 1, CJK and emoji 2 (owner, 2026-11-22: an SMS's length; an address and directions fit). A warning from 128, Send refused over. priv/static/chatlist.js MAX_CHARS — checked against this by a test."},
    {:messages, :messages_per_minute, 30, "Chat messages one person may send a minute, in all."},
    {:messages, :pair_messages_per_minute, 15,
     "Chat messages one person may send one other person a minute."},
    {:messages, :new_chats_per_hour, 20,
     "People one person may contact first (a message or a ride request to someone new) an hour."},
    {:messages, :message_id_keep_ms, 10 * @minute,
     "How long a sent message's id is remembered, so a resend after a lost reply isn't a duplicate."},

    # ---------- chats ----------
    {:chats, :chat_history, 20,
     "Messages one person may have WAITING for the other in one chat — sent, not yet on their phone (owner, 2026-11-21/22: store and forward; past it the next is refused \"not delivered\", never an older one dropped). Also what a phone keeps of each chat, and the most an unread count can show (owner, 2026-11-12: 50 → 20; ride chats are short)."},
    {:chats, :chat_history_bytes, 6_144,
     "Bytes of message text waiting in one chat for one person (owner, 2026-11-22: 6 KB — 20 messages of 100 characters in the heaviest 3-byte script; 9 full-size ones)."},
    {:chats, :chat_waiting_bytes, 104_857_600,
     "Memory for ALL waiting messages together (owner, 2026-11-21: 100 MB of a 1 GB server). Past it, a message to someone NOT connected is refused \"didn't send — try again\" (Redis's noeviction: refuse writes, never drop); to someone connected it still goes — it's confirmed and freed in moments."},
    {:chats, :ended_chat_keep_ms, 14 * @day,
     "A chat ended by the other person (or by a block, or by someone away) stays on the phone, read-only — a row of its own — this long after its last message so it can be reported, then it's deleted (owner, 2026-12-16/17: Instagram's 14 days for a disappeared message). The phone's rule: a report takes a real message however old (owner, 2026-12-17: no date check — the server's mark proves it real, and she has it)."},
    {:chats, :ended_messages_per_person, 60,
     "Messages of ended chats kept on a phone (to report) with one person, both sides, in all — past it the OLDEST messages go (a chat only when it's empty); each chat still its own newest chat_history (owner, 2026-12-18: a count of chats let someone push out a rude chat with three cheap 'hi'-and-end ones; round 14 — one person ending and restarting chats could fill the phone's storage)."},
    {:chats, :chats_started_open, 10,
     "Open chats one person STARTED (by a first message): the next is refused until one ends. Chats others start, and a ride's own chat, never count (owner, 2026-11-12)."},
    {:chats, :chat_page, 30,
     "Chats per page of the chat list: the first page comes with every app open and reconnect, older ones as the list is scrolled (owner, 2026-11-14: nothing capped how many chats others start with you)."},

    # ---------- blocks (Hoodride.Blocks) ----------
    {:blocks, :blocks_per_person, 200,
     "People one person may have blocked at once; past it, unblock someone first (owner, 2026-11-15: 200 — far past real use, easy to raise)."},
    {:blocks, :block_actions_per_day, 20,
     "Blocks and unblocks one person may make a day, together (owner, 2026-11-15) — stops scripted block/unblock loops."},
    {:blocks, :blocks_retry_first_ms, @second,
     "The database couldn't give someone's blocks: their map tries again after a random wait up to this, the limit doubling each time — full jitter, as the app's own reconnects (owner, 2026-11-15)."},
    {:blocks, :blocks_retry_max_ms, 10 * @second,
     "…never more than this (as the reconnects: the wait a person sees)."},
    {:blocks, :blocks_page, 30,
     "People per page of the Blocked people list (older ones as it's scrolled, as the chat list — owner, 2026-11-15)."},

    # ---------- ride requests and rides ----------
    # (never under 1 s: a request's stamp is the second it was made — one
    # cancelled and made again in the same second gets the same stamp, and
    # the driver's app drops it. If this becomes settable (the admin panel),
    # make stamps unique first: ARCHITECTURE.md "Request stamps";
    # RequestsEdgeTest guards it)
    {:rides, :request_cooldown_ms, @minute,
     "After a request to a driver is declined or cancelled, how long before the same rider may ask that driver again."},
    # (no timer on a request — owner, 2026-12-04: it ends as a chat does,
    # either person gone past presence_grace_ms. This is only the repair
    # pass's patience: a request may still be saving that young)
    {:rides, :request_repair_after_ms, 5 * @minute,
     "A request's leftovers — its index row, message place and details — are cleared once this old (a request may still be saving); its block rows on the first sweep after it ends."},
    {:rides, :ride_abandoned_ms, 30 * @minute,
     "A ride with no activity from either person for this long ends as abandoned (owner, 2026-11-10: kept)."},

    # ---------- the map ----------
    {:map, :map_cells_watched, 120, "Map areas (hexes) one screen may watch at once."},
    {:map, :cell_bytes, 24, "Bytes in one map area's name (a hex id)."},
    {:map, :presence_grace_ms, 5 * @minute,
     "How long someone who left stays (car, ✋, chats) before the sweeper removes them."},
    {:map, :position_stale_ms, 3 * @minute,
     "A car whose position stopped arriving while connected is removed after this (a stuck app)."},

    # ---------- memory: new people turned away (Hoodride.Admission) ----------
    # (owner, 2026-11-30: a cap that follows the memory, not a fixed number.
    # Each can be changed on the running server — `config :hoodride, name,
    # value` / Application.put_env — read at every check)
    {:memory, :memory_refuse_share, 50,
     "Percent of the machine's RAM the app may use before NEW people are turned away (\"busy\", try again) — everyone already on keeps going (RabbitMQ's watermark, Envoy's overload manager)."},
    {:memory, :memory_resume_share, 40,
     "…and new people are let in again only under this percent (the margin: Kubernetes' evictionMinimumReclaim — no flapping at the line)."},
    {:memory, :memory_refuse_available, 100 * 1024 * 1024,
     "Bytes the machine must still have available (Linux MemAvailable) — under it, new people are turned away too: what the app's own count misses (memory the VM keeps after use, swap, a deploy building beside it). Kubernetes' default hard line."},
    {:memory, :memory_resume_available, 150 * 1024 * 1024,
     "…and let in again only over this (the margin, as above)."},
    {:memory, :memory_refuse_hold_ms, @minute,
     "Once turned on, at least this long before letting new people in again (Kubernetes' eviction-pressure-transition-period: no flapping)."},
    {:memory, :connections_max, 2_500,
     "Connections at most, whatever the memory says — the backstop (Envoy's edge best practices: a memory trigger AND a fixed limit). Overload run 2026-12-01 (1 core, as the server): ~215 KB the app uses / ~265 KB of the process per person, so on the 1 GB server memory turns people away first, at ~1,700-1,900; 2,500 is about where 1 GB runs out — it bites only if the readings ever fail. A bigger server: raise it (CPU was 22% of the core at 2,000)."},
    {:memory, :busy_retry_min_ms, 10 * @second,
     "A turned-away app comes back at a random moment in this window: from…"},
    {:memory, :busy_retry_max_ms, 30 * @second,
     "…to (spread: not everyone at once when it clears — AWS's backoff with jitter). At most the app's own cap on a server's window (sync.js RESTART_MAX_MS)."},
    # ---------- actions on the live connection (per account) ----------
    {:live, :events_per_minute, 120,
     "Actions a minute on the user connection (position updates, ✋, requests, messages…)."},
    {:live, :events_burst, 30, "Of those, how many may come in one burst."},
    {:live, :sync_per_minute, 60, "Map re-syncs (and names looked up) a minute."},
    {:live, :sync_burst, 20, "…at once — also the most names one lookup may ask for."},
    {:live, :ride_per_minute, 120, "Actions a minute on a ride (positions, pin, end)."},
    {:live, :ride_burst, 30, "Of those ride actions, how many may come in one burst."},
    {:live, :joins_per_minute, 30, "Channel joins a minute."},
    {:live, :joins_burst, 30, "Of those joins, how many may come in one burst."},
    {:live, :connects_per_minute, 20, "Live connections opened a minute."},
    {:live, :connects_burst, 20, "Of those connections, how many may open in one burst."},

    # ---------- signing in ----------
    {:sign_in, :sign_in_valid_ms, 30 * @day,
     "A sign-in lasts this long from its last renewal (renewed weekly while in use: signed out 23 to 30 days after you last open the app)."},
    {:sign_in, :sign_in_renew_after_ms, 7 * @day,
     "A sign-in this old is renewed when the app is used."},
    {:sign_in, :sign_in_max_age_ms, 365 * @day,
     "At most this long from the real Google sign-in, however often renewed."},
    # 4 = TWO devices (owner, 2026-11-17, from 10). Each device holds up to 2
    # sign-ins for a moment: its weekly renewal keeps the old one until the
    # new one is used, in case the reply was lost (else a bad signal would
    # sign it out) — Hoodride.SessionTokens treats the two as one device and
    # never splits them. Two devices is iPhone Safari + the home-screen app:
    # since iOS 17.2 the home-screen app starts with a COPY of Safari's
    # cookie (WebKit, Safari 17.2) — the same token until either renews, then
    # the one that didn't may need to sign in once (sign-in review,
    # 2026-12-05). A third device (a tablet) may be
    # signed out by a renewal and sign in again. Only one is ever LIVE
    # anyway ("Use here"). Memory: about 128 bytes a sign-in.
    {:sign_in, :sign_ins_per_account, 4,
     "Sign-ins one account may hold: 4 = two devices (each holds 2 for a moment while its weekly renewal is unused); over it, expired ones go first, then replaced ones, then the device renewed longest ago (owner, 2026-11-17: from 10)."},
    # (sign-in review, 2026-12-05: the rescue had no end — a copy of the old
    # cookie could renew days later and take the phone's sign-in away.
    # Providers close theirs within minutes at most: Okta 30 s, AWS Cognito
    # ≤ 60 s, Ory ≤ 5 min; owner chose 5 min — a phone on bad signal. Round
    # 1, 2026-12-06: from the renewal itself, no minute's wait first)
    {:sign_in, :lost_reply_window_ms, 5 * @minute,
     "For this long after a renewal, the old sign-in is handed the same new one again while it's unused (its reply was lost on bad signal, or requests went out together); later, never (the old one still works until it expires)."},
    # (owner, 2026-12-06) the privacy policy promises it: "expired records
    # are deleted within a day" (Hoodride.TokenPrune; TokenPruneTest)
    {:sign_in, :token_prune_every_ms, @day,
     "Expired sign-in records are deleted this often (the privacy policy: within a day)."},
    {:sign_in, :token_prune_first_ms, 5 * @minute,
     "…the first time this soon after the server starts (a server restarted daily never waits a day)."},
    {:sign_in, :token_prune_retry_ms, @hour,
     "…and tried again this soon when the database couldn't."},
    {:sign_in, :socket_pass_ms, @day, "A live-connection pass is accepted for this long."},
    {:sign_in, :session_stamp_keep_ms, @day,
     "Which device was chosen last is kept this long after an account's last connection."},
    {:sign_in, :language_cookie_ms, 365 * @day,
     "A chosen language is remembered this long (a cookie)."},
    {:sign_in, :admin_link_ms, 15 * @minute,
     "A one-time admin link works this long, once (Phoenix's own sign-in links)."},
    {:sign_in, :setup_link_ms, @hour,
     "…while a new server is being set up: longer, as the Google keys are made meanwhile (running the installer's line again makes a new one)."},
    {:sign_in, :admin_link_bytes, 32, "Random bytes in a one-time admin link's code."},
    {:sign_in, :admin_idle_ms, @hour,
     "The admin panel signs its admin out after this long without an admin page (NIST SP 800-63B-4: at most an hour; Google's own Admin console: an hour — owner, 2026-12-30: from 15 minutes)…"},
    {:sign_in, :admin_max_ms, 8 * @hour,
     "…and after this long in all, then asks for Google again (OWASP's absolute timeout)."},
    {:sign_in, :admin_sudo_ms, 10 * @minute,
     "Removing an admin needs a Google confirmation this recent (Phoenix's \"sudo mode\")."},

    # ---------- the admin panel: moderation, approvals, reports, the Look, links, stats ----------
    {:admin, :ban_reason_chars, 500,
     "A ban's reason, at most this many characters (shown to the banned person)."},
    {:admin, :appeal_chars, 500, "An appeal's message, at most this many characters."},
    {:admin, :appeal_keep_ms, 30 * @day,
     "An appeal is deleted this long after the admin decides on it (the daily pass)."},
    {:admin, :reject_reason_chars, 500,
     "Why an application was turned down (optional), at most this many characters."},
    {:admin, :reports_per_day, 10,
     "Reports one person can send a day (one open report per person they report)."},
    {:admin, :report_details_chars, 500,
     "A report's optional details, at most this many characters."},
    {:admin, :report_chat_bytes, 48_000,
     "The chat a report carries (its newest chat_history messages and an ended chat's — report_chat_messages in all — each checked by the server's mark), as the phone sends it: at most this many bytes — the oldest left out past it (an ended chat's first: it's older), so a report always fits one message on the live connection (ws_frame_bytes; a message of control characters is six times its size when sent)."},
    {:admin, :report_chat_messages, 80,
     "The messages a report may carry: the current chat's last chat_history and every ended chat the phone keeps with that person (ended_messages_per_person in all, each its own last chat_history) — each its own, never one flushing another (owner, 2026-12-17/18)."},
    {:admin, :report_keep_ms, 90 * @day,
     "A report is deleted this long after an admin deals with it (the daily pass)."},
    {:admin, :admin_log_keep_ms, 365 * @day,
     "The admins' activity log: an entry is deleted this long after it was written (the daily pass)."},
    {:admin, :brand_chars, 30, "The app's name (the admin's), at most this many characters."},
    {:sizes, :brand_upload_bytes, 3_000_000,
     "The admin's logo or link-preview picture: one upload (all its sizes), at most this many bytes."},
    # (a busy photo's 512 px PNG can't be smaller than its pixels,
    # 512×512×4 = 1,048,576 bytes, plus PNG's overhead — a filter byte a
    # row, deflate's framing: ~1.05 MB at worst: never refused, ~15% to
    # spare — review round 2. The preview, a 1200×630 JPEG at
    # preview_jpeg_quality: ~1 MB at worst)
    {:sizes, :brand_file_bytes, 1_200_000, "Each of those pictures, at most this many bytes."},
    # (next batch, owner OK 2026-12-20: the admin's own car and raised-hand
    # pictures — kept shape, the longest side this, the other at least half)
    {:sizes, :brand_icon_px, 192,
     "The admin's car or raised-hand picture: its longest side, in pixels (the other at least half of it)."},
    # (Discord's emoji limit; a 192 px see-through PNG is ~148 KB at worst:
    # one the browser made is never refused)
    {:sizes, :brand_icon_bytes, 256 * 1024,
     "The admin's car or raised-hand picture, at most this many bytes."},
    {:admin, :operator_chars, 80,
     "Who runs the site (the legal pages' operator), at most this many characters."},
    {:admin, :email_chars, 254,
     "The legal pages' contact email, at most this many characters (RFC 5321's path)."},
    {:admin, :legal_url_chars, 300,
     "The admin's own Privacy Policy or Terms of Use address, at most this many characters."},
    {:admin, :people_search_chars, 60,
     "The admin's People search: what's typed, at most this many characters."},
    {:admin, :link_chars, 200, "A community link (the admin's), at most this many characters."},
    {:admin, :preview_width, 1200,
     "The link preview picture's width in pixels (Open Graph's recommended 1200 × 630: Facebook, X's large card)."},
    {:admin, :preview_height, 630, "The link preview picture's height in pixels."},
    {:admin, :preview_jpeg_quality, 0.88,
     "The link preview picture, made a JPEG in the admin's browser at this quality (0–1)."},
    # (next batch, owner OK 2026-12-20: WhatsApp reportedly shows no
    # picture past ~300 KB — guides say 300 or 600, none official;
    # Facebook takes 8 MB) the browser steps the quality down to fit
    {:admin, :preview_target_bytes, 300 * 1024,
     "The link preview picture: its quality stepped down in the admin's browser until it's at most this many bytes (past it, the Look card says so)."},
    {:admin, :preview_min_quality, 0.5,
     "…but never below this quality (0–1): the smallest made then, its size said."},
    {:admin, :preview_quality_step, 0.08, "…stepped down this much at a time."},
    {:admin, :preview_chars, 160,
     "The link preview's description, at most this many characters."},
    {:admin, :people_search_results, 50, "The admin's People search shows at most this many."},
    {:admin, :admin_list_page, 50,
     "The admin's lists — People, Reports, Approvals, Appeals, Activity: this many at a time — the next as the admin nears the bottom, or Show more (owner, 2026-12-19)."},
    {:admin, :admin_search_wait_ms, 300,
     "People's search as the admin types: the list asked for once they pause this long (owner, 2026-12-19 — the usual debounce, 300 ms)."},
    {:admin, :admin_list_shown_max, 1000,
     "A list's page drawn again after a save in place (or a reload) shows as many as were showing, at most this many."},
    {:admin, :admin_upload_ms, @minute,
     "A logo or preview picture being sent from the admin's page: given up after this (a stalled connection left its pickers off)."},
    {:admin, :admin_start_wait_ms, 15 * @second,
     "The admin's sign-in from a computer: its pass sent to the server, given up after this (a stalled connection left the button doing nothing)."},
    {:admin, :admin_save_ms, 30 * @second,
     "An admin's save sent from the page in place (no reload — owner, 2026-12-15): no answer after this, the page loaded as the server has it (the save may have been made)."},
    {:admin, :admin_update_poll_ms, @second,
     "An update running (the admin's Updates tab — wizard part 2): its steps first asked after this — and again this soon after each new step (then less often: admin_update_poll_max_ms)."},
    {:admin, :admin_update_poll_max_ms, 5 * @second,
     "An update's steps asked less often while nothing changes (×1.5 each time, from admin_update_poll_ms) — at most this far apart; a new step: back to the start (Google's polling guidance: back off — its Cloud client's example goes from 250 ms to 10 s)."},
    {:admin, :admin_update_check_ms, 10 * @second,
     "Check for updates (the Updates tab): GitHub's answer for the newest release given up after this — said as not got from GitHub (the same words as any other failed check)."},
    {:admin, :admin_update_refused_wait_s, 120,
     "Check for updates after GitHub refused an ask (403, 429: too many — 60 unauthenticated asks an hour per server address, shared with the updater's own): not asked again within this. Otherwise every tap asks."},
    {:admin, :admin_update_status_bytes, 1024,
     "The updater's status file read by the app: a few short lines; anything bigger isn't the updater's, never read."},
    {:admin, :admin_update_start_ms, @minute,
     "An update just asked for: if the updater hasn't begun within this, the page says it didn't start (systemd starts it within a second or two)."},
    {:admin, :admin_settle_ms, 500,
     "An admin's page just put in place after a save: a click within this is taken as the old page's (a double-click's second click — the next row now under the pointer) — never sent. Windows' double-click time."},
    {:admin, :admin_toast_ms, 5 * @second,
     "An admin's \"Saved.\" shown in its corner for this long (toasts: 4–10 s — Material, Polaris); errors stay in the page."},
    {:admin, :admin_stats_wait_ms, 15 * @second,
     "The Today card's own ask for its numbers: given up after this (a stalled connection left it asking for good, Refresh doing nothing)."},
    {:admin, :admin_stats_refresh_ms, @minute,
     "The admin's Today card refreshes itself this often, only while its tab is seen (Shopify's reports: 60 s)."},
    {:admin, :admin_stats_spread, 0.2,
     "…give or take this share of it, at random, so many open admin tabs don't all ask at once."},
    {:admin, :admin_check_ms, @minute,
     "The server dashboard (LiveDashboard), open: its admin time checked again this often — signed out elsewhere, idle or over, it closes."},

    # ---------- per-address and per-account rate budgets (budget/1) ----------
    {:budgets, :http_budget, [per_minute: 60, burst: 120],
     "Requests a minute to the app's server (per account when signed in, else per address; IPv6 per /64)."},
    {:budgets, :avatar_budget, [per_minute: 120, burst: 40],
     "Profile photos fetched a minute (their own budget: a busy pile list can't use up the rest)."},
    {:budgets, :chat_budget, [per_minute: 60, burst: 60], "Chats opened a minute."},
    {:budgets, :ws_budget, [per_minute: 60, burst: 120],
     "FAILED live-connection attempts (no sign-in, a forged or revoked one) a minute per address. Signed-in people never spend it: their own account's connect budget applies."},
    {:budgets, :sign_in_budget, [per_minute: 120, burst: 60],
     "Sign-in starts and returns a minute per ADDRESS, signed in or not (the silent refresh excepted: refresh_budget). Many share an address (a café, a carrier): 60 sign-ins a minute fits them; one-time states make each refused code cost a start."},
    {:budgets, :sign_in_failures,
     [
       alert: 50,
       alert_window_ms: 10 * @minute,
       backoff_ms: @second,
       backoff_max_ms: 32 * @second
     ],
     "Sign-in codes the providers refuse, SITE-WIDE, watched only: past alert in its window, a warning in the log (never a block — anyone could flip it). A provider throttling us: its Retry-After, else backoff from backoff_ms doubling to backoff_max_ms (Google's rule). The SAME steps pace Cloudflare's check when it's down (the Turnstile circuit breaker, cleanup batch): changing them changes both."},
    {:sign_in, :sign_in_state_ms, 15 * @minute,
     "A sign-in's state is good this long from its start (each used once: Hoodride.SignInStates)."},
    {:sign_in, :sign_in_check_ms, @minute,
     "A passed Turnstile check allows ONE sign-in start, within this long (HoodrideWeb.Turnstile)."},
    # (review round N1) a device joining as its account is cut off misses
    # the word (subscribed only after joining): every connection there at
    # the cut is closed this long after — the told ones are long gone
    {:sign_in, :cut_off_close_ms, 2 * @second,
     "An account cut off (ban, deletion, sign-out, approvals): its connections still open this long after are closed."},
    {:sign_in, :turnstile_retry_ms, @second,
     "Cloudflare's Turnstile check unreachable: asked once more after this long (the same idempotency key), then the sign-in is refused (HoodrideWeb.Turnstile) — never asked again at once when it said \"too many\" (429, or a 503 with Retry-After), nor at all while its check is paused (the circuit breaker)."},
    {:sign_in, :turnstile_verify_ms, 4 * @second,
     "Waiting for Cloudflare's check at most this long, each time it's asked — connecting and answering together (unreachable twice: the sign-in is refused, logged)."},
    # (review round N1 — one deadline, set once, each ask getting what's
    # left: two asks and the pause fit; well inside the app's and the admin
    # page's 15 s — past it, they gave up first and said something else)
    {:sign_in, :turnstile_unavailable_log_ms, @minute,
     "Cloudflare's check unavailable: said in the log at most once in this long (the log is capped — a flood of sign-ins in an outage never pushes older lines out)."},
    {:sign_in, :turnstile_total_ms, 10 * @second,
     "Cloudflare's check, both asks and the pause between: done within this long (a retry that can't fit isn't made). With turnstile_verify_ms, also how long the circuit breaker's one trial is its own before another may try (SignInFailures — changing either changes that)."},
    {:sign_in, :turnstile_retry_after_max_ms, 10 * @minute,
     "Cloudflare's Retry-After honored at most this long (RFC 9110 sets no upper bound): its check paused, every sign-in refused at once meanwhile."},
    {:sign_in, :sign_in_states_max, 5_000,
     "Used sign-in states remembered at most (about 500 KB): full, a sign-in is asked to try again in a moment."},
    {:budgets, :refresh_budget, [per_minute: 0.5, burst: 4],
     "\"Refresh from Google\" per account: 5 in a row, then one every 2 minutes."},

    # ---------- sizes ----------
    {:sizes, :ws_frame_bytes, 65_536, "Bytes in one message on the live connection."},
    {:sizes, :admin_form_bytes, 32_000,
     "Bytes in one admin panel form (the only place the app reads a form, not JSON): the biggest, the links (each network's address at link_chars — LimitsTest counts them), in any script — a 4-byte character is 12 bytes in a form."},
    {:sizes, :error_log_file_bytes, 1_000_000,
     "The admin's error log: each file at most this big (then a new one starts)…"},
    {:sizes, :error_log_files, 4, "…and this many older files kept beside it; the oldest goes."},
    {:sizes, :error_log_keep_days, 14,
     "…and no line in them kept longer than this many days (the privacy policy's promise; the daily pass)."},
    {:sizes, :turnstile_token_bytes, 2_048,
     "A Turnstile pass at most this long (Cloudflare's limit): anything else is refused without asking Cloudflare."},
    {:sizes, :http_body_bytes, 64_000, "Bytes in one request's body."},
    {:sizes, :car_text_chars, 24, "Characters in each of a car's make, model and color."},

    # ---------- a driver's payment methods (Hoodride.Payments) ----------
    {:payments, :payment_tags_max, 5,
     "Payment methods a driver may list (owner, 2026-12-02): drivers take 2-4; five fit a phone card in about two lines."},
    {:payments, :payment_tag_min, 2,
     "Shortest payment method, counted as X counts (Hoodride.MsgCount) — no one-letter tags."},
    {:payments, :payment_tag_max, 24,
     "Longest payment method, counted as X counts (CJK and emoji 2): fits \"Transferência bancária\" (22)."},
    {:payments, :payment_tag_bytes, 96,
     "Bytes in one payment method — the backstop (24 × 4): no one 'character' built from hundreds of hidden pieces."},
    # ---------- a request's details (owner, 2026-12-04: Hoodride.RequestDetails) ----------
    {:rides, :request_note_max, 100,
     "A request's note, counted as X counts (CJK and emoji 2) — Lyft's own is 60; addresses have their own fields."},
    {:rides, :request_place_text_max, 100,
     "A typed pickup or destination address, counted as X counts."},
    {:rides, :request_amount_max, 9_999_999,
     "The largest amount a request may offer: not a price cap (owner: no max) — only a number the screen can show."},
    # ---------- your phone number, passed to your ride partner (Trips) ----------
    {:rides, :phone_chars, 32,
     "Longest phone number passed on at ride start (owner, 2026-12-03): no digit maximum (a number may be written with its 00 / 011 exit code), at least 4 digits (Niue's landlines) — the app's own check (tripstore.js) the same."},
    {:rides, :phone_digits_min, 4,
     "Fewest digits in a phone number (owner, 2026-12-03): Niue's landlines are 4 — fewer is a number half typed."},
    {:sizes, :avatar_bytes, 512_000, "A profile photo fetched from Google is refused over this."},
    {:sizes, :avatar_fetch_ms, 3 * @second, "Waiting for that photo at most this long."},
    {:sizes, :avatar_px, 128, "Profile photos are kept this size (pixels)."},

    # ---------- the app's error reports (no names, no positions) ----------
    {:errors, :error_report_chars, 200, "Characters of an error's message logged."},
    {:errors, :error_scrub_chars, 1_000,
     "At most this much of a report is looked at (abuse review, 2026-11-12: all 64 KB took 18 s of CPU)."},
    {:errors, :error_reports_per_minute, 100,
     "Error reports logged a minute from everyone together; the rest of the minute dropped."},
    {:errors, :app_error_reports_per_minute, 5,
     "Error reports one app sends a minute. priv/static/errors.js PER_MINUTE — checked by a test."},
    {:errors, :app_error_reports_per_session, 30,
     "…and per session. errors.js PER_SESSION — checked by a test."},
    {:errors, :csp_report_bytes, 64_000, "Bytes in one browser security report read."}
  ]

  for {_group, name, value, _note} <- @limits do
    @doc false
    def unquote(name)(), do: unquote(Macro.escape(value))
  end

  @doc "Every limit: `{group, name, value, note}`, in this file's order."
  def all, do: @limits

  @budgets for {:budgets, name, value, _} <- @limits, do: {name, value}

  @doc """
  A rate budget as this environment runs it: its value here, unless the
  environment sets its own (`nil` = off — dev, the load test, tests that
  don't exercise it). Raises for a name that isn't a budget.
  """
  def budget(name) do
    case Application.fetch_env(:hoodride, name) do
      {:ok, own} -> own
      :error -> Keyword.fetch!(@budgets, name)
    end
  end

  @doc false
  def budget_names, do: Keyword.keys(@budgets)
end
