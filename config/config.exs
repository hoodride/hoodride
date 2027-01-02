# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :hoodride,
  ecto_repos: [Hoodride.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :hoodride, HoodrideWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [json: HoodrideWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Hoodride.PubSub,
  live_view: [signing_salt: "Z7pykpL4"]

# os_mon (the admin dashboard's OS page): system memory only — by default
# memsup walks EVERY process each minute for the biggest one, which its own
# docs call costly with many processes (ours: one per person), dashboard
# open or not (admin panel review round 6, 2026-12-10)
config :os_mon, memsup_system_only: true

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# the world's time-zone rules (the `tz` library — Elixir ships none): the
# admin's counts per day in the zone they pick (owner, 2026-12-19)
config :elixir, :time_zone_database, Tz.TimeZoneDatabase

# Our own JS, minified at deploy (and for the browser journeys) —
# Mix.Tasks.Hoodride.Minify. esbuild without bundling never renames
# top-level names (the files share globals). The browsers: the minimum for
# what our code uses (`??`: Chrome/Edge 80, Safari 13.1, iOS 13.4; Firefox
# 78: car.js's /\p{C}/u, which esbuild only turned into a RegExp call that
# Firefox < 78 throws on — twelfth review, 2026-11-19; esbuild rewrites `?.`
# for Chrome < 91) — so
# minifying never needs a newer phone than the code itself, and syntax the
# oldest can't run fails the build (bigint: esbuild only warns — made an
# error). Destructuring: esbuild counts it from Safari 14.1 / iOS 14.5 (older
# Safari fails edge-case conformance tests) and can't rewrite it; our code
# already uses it and runs on these phones, so it's declared supported —
# the minified files carry exactly the risk the readable ones do. Source
# maps written beside the files, never linked or served (not in
# HoodrideWeb.static_paths/0).
config :esbuild,
  version: "0.28.2",
  minify: [
    args:
      ~w(--minify --target=es2020,safari13.1,ios13.4,chrome80,edge80,firefox78 --supported:destructuring=true --log-override:bigint=error --sourcemap=external --log-level=warning)
  ]

# Never in a log line, at any level: exact positions (ride "pos", the
# meetup pin) travel as lat/lng; socket tokens (a day-long credential —
# Phoenix logs every socket connect WITH its params at :info, prod's level);
# chat text. Phoenix logs every channel message with its params at :debug —
# on in dev, and one level change away in prod.
# Every connection: delete triggers fire for rows an INSERT OR REPLACE
# removes too — the account counter's triggers (row_counts) stay exact
# whatever writes a row (sqlite.org/lang_conflict.html: off by default).
# And deleted rows overwritten with zeros in the file, never left readable
# in its free pages (owner, 2026-12-19 — sqlite.org/pragma.html
# secure_delete; Android's and Firefox's SQLite have it on): what the
# privacy page says is deleted is gone from the database file.
# The write-ahead log emptied each time it starts over (journal_size_limit
# 0), so a deleted row's older copies don't linger in its frames; the daily
# pass folds it in too (TokenPrune.daily — round B1).
config :hoodride, Hoodride.Repo,
  custom_pragmas: [recursive_triggers: true],
  secure_delete: :on,
  journal_size_limit: 0

config :phoenix, :filter_parameters, [
  "password",
  "secret",
  "lat",
  "lng",
  "token",
  "text",
  "phone",
  # a ride request's note (its addresses are *_text, its places lat/lng)
  "note",
  # map blocks: the rider's own, a request's pickup and destination (round
  # N3 review, 2026-12-05)
  "spot",
  # the amount a request offers (round Q3 review, 2026-12-05)
  "amount",
  # moderation's free text — a report's details, an appeal, a ban's or a
  # turn-down's reason — and the admin's People search (a name): admin
  # batch 2, review round 22
  "details",
  "message",
  "reason",
  "q",
  # the admin's People list's place: the last shown's name, coded (round 31)
  "after"
]

# The rate budgets (requests, photos, chats, live-connection handshakes,
# sign-in starts, refused sign-in codes, Google refreshes) are in
# lib/hoodride/limits.ex with every other limit, and their reasons
# (owner, 2026-11-12: all limits in one place). An environment may switch one
# off here: `config :hoodride, :http_budget, nil` (dev.exs, loadtest.exs).

# A planned restart (HoodrideWeb.RestartNotice): apps reconnect once at a random
# moment in [min_ms, max_ms] (the server is back in ~5 s); flush_ms is the
# pause after telling them, so the pushes leave before the sockets close.
config :hoodride, :restart_notice, min_ms: 4000, max_ms: 10000, flush_ms: 1000

# The warm start (Hoodride.WarmStart): who's connected at a polite stop,
# saved next to the database and loaded at the next start. A list older
# than max_age_ms is skipped; loading stops after max_ms (the rest on demand).
config :hoodride, :warm_start, path: :next_to_database, max_age_ms: 600_000, max_ms: 10_000

# map updates held per watcher and sent as one frame (WorldChannel); 0 = off.
# 500 ms from the capacity matrix (ARCHITECTURE.md "Capacity"): less than
# half the server work of off at 4,000 people; longer windows saved no more
# CPU but cost memory and delay.
config :hoodride, :map_batch_ms, 500

# the community links shown before the admin sets any (Hoodride.Links —
# admin batch 2): Hood Ride's own Discord. On a server only at hoodride.app:
# any other install starts with none (runtime.exs).
config :hoodride, :community_links, [{"discord", "https://discord.gg/ehce7eGQFt"}]

# Database changes the version before can't run on fail the precommit
# (mix excellent_migrations.check_safety — owner, 2026-11-11): a deploy that
# fails switches back to the version before, which must still read the
# database. Expand, then contract: a column goes in a LATER release than
# the one that stops using it. Kept on: removing, renaming or retyping a
# column; dropping or renaming a table; raw SQL (it could do any of those —
# mark a safe one: # excellent_migrations:safety-assured-for-next-line
# raw_sql_executed). Off: Postgres/MySQL locking and backfill checks, which
# don't apply to SQLite. Changes before the last one already shipped are
# not checked (start_after).
config :excellent_migrations,
  start_after: "20261108154456",
  skip_checks: [
    :check_constraint_added,
    :column_added_with_default,
    :column_reference_added,
    :column_volatile_default,
    :index_concurrently_without_disable_ddl_transaction,
    :index_concurrently_without_disable_migration_lock,
    :index_not_concurrently,
    :json_column_added,
    :many_columns_index,
    :not_null_added,
    :operation_delete,
    :operation_insert,
    :operation_update
  ]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
