defmodule Hoodride.MixProject do
  use Mix.Project

  def project do
    [
      app: :hoodride,
      version: "2026.12.0",
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      listeners: [Phoenix.CodeReloader],
      # os_mon serves only the admin dashboard's OS page: if it ever gives
      # up, the page goes — never the app (Mix's default for an app is
      # :permanent: its end stops the node — admin panel review round 7)
      releases: [hoodride: [applications: [os_mon: :temporary]]],
      # advisories that don't affect us (hex.audit, precommit):
      # - CVE-2026-155471 (plug ≤ 1.20.6, low): uploads in a temp dir other
      #   local users can read. The app runs with its own /tmp
      #   (PrivateTmp=true) and UMask=0007 (deploy/hoodride.service) — the
      #   advisory's own "not exposed" case. Fixed in plug 1.21.0 (backwards
      #   incompatible upload/length changes): upgrade after the wizard
      #   (owner, 2026-12-22)
      hex: [ignore_advisories: ["CVE-2026-155471"]]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Hoodride.Application, []},
      # :os_mon — the server's CPU, memory and disk on the admin's dashboard
      # (LiveDashboard's OS page; Erlang's own monitor)
      extra_applications: [:logger, :runtime_tools, :os_mon]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test, "checks.ci": :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:phoenix, "~> 1.8.18"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:ecto_sqlite3, ">= 0.0.0"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:dns_cluster, "~> 0.2.0"},
      {:bandit, "~> 1.5"},
      {:req, "~> 0.5"},
      {:hammer, "~> 7.0"},
      # the world's time-zone rules (IANA's, built in): the admin's counts
      # per day in the zone they pick (owner, 2026-12-19 — Elixir ships no
      # zone rules; `tz` is the most-recommended library, tested against
      # ~10 million past dates). Updated when countries change their rules
      {:tz, "~> 0.28.4"},
      # the admin's server dashboard (owner, 2026-12-10): the Phoenix team's
      # LiveDashboard and what it runs on — official Phoenix libraries,
      # behind the admin sign-in only (HoodrideWeb.AdminAuth)
      {:phoenix_live_dashboard, "~> 0.9.1"},
      {:phoenix_live_view, "~> 1.2"},
      {:phoenix_html, "~> 4.4"},
      # minifies our own JS at deploy (and for the browser journeys): the
      # Phoenix team's package; it downloads the esbuild program, checking
      # npm's signature and its SHA-512 (config :esbuild, Mix.Tasks.Hoodride.Minify)
      {:esbuild, "0.10.0", runtime: false},
      # gettext's own .po/.pot reader and writer (Apache-2.0, the elixir-gettext
      # project): the translations' standard files, read at build time
      # (Mix.Tasks.Hoodride.I18n) — not needed while the app runs
      {:expo, "~> 1.1", runtime: false},
      {:sobelow, "~> 0.13", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      # database changes the version before can't run on (precommit)
      {:excellent_migrations, "~> 0.1", only: [:dev, :test], runtime: false},
      {:stream_data, "~> 1.1", only: [:dev, :test]}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      precommit: checks(false),
      # the same checks on GitHub (.github/workflows/checks.yml): reported,
      # never fixed in place; no browser journeys
      "checks.ci": checks(true)
    ]
  end

  # what must pass before a commit (precommit, on the PC) and before a
  # release (checks.ci, on GitHub) — one list, so they can't drift apart
  defp checks(ci?) do
    [
      # FIRST, before anything compiles (compiling a library runs its
      # code): no library with a known security advisory, none withdrawn
      # by its authors (Hex 2.5+, built in; the registry asked live, never
      # a cache). An advisory that truly doesn't affect us: listed under
      # `hex: [ignore_advisories: [...]]` in project/0, with why
      # (owner, 2026-11-05)
      "hex.audit",
      "compile --warnings-as-errors",
      if(ci?, do: "deps.unlock --check-unused", else: "deps.unlock --unused"),
      if(ci?, do: "format --check-formatted", else: "format"),
      # every message in the translators' list (priv/gettext/default.pot)
      "hoodride.i18n.extract --check",
      # each language's catalog script up to date with its translations
      "hoodride.i18n.build --check",
      # security scan: fails on any finding not reviewed in place (a
      # `# sobelow_skip [...]` above the function — survives line shifts)
      "sobelow --config",
      # no database change the version before couldn't run on — removing,
      # renaming or retyping a column, dropping or renaming a table (owner,
      # 2026-11-11: expand, then contract — the old column goes in a LATER
      # release than the one that stops using it). A deploy that fails
      # switches back to the version before: it must still read the
      # database. Settings: config :excellent_migrations (config.exs)
      "excellent_migrations.check_safety",
      # no secrets in anything git would publish (gitleaks: fails where it
      # isn't installed, unless HOODRIDE_SKIP_SECRETS=1) — .gitleaks.toml lists the harmless
      "hoodride.secrets",
      # the browser journeys (test/browser — Chrome, real map tiles, over
      # an hour) run on the owner's PC before every commit; GitHub runs
      # the rest (owner, 2026-12-22)
      if(ci?, do: "test --exclude browser", else: "test"),
      # client viewport logic (priv/static/viewport.js) against the pinned h3-js
      ~s(cmd node --test "test_js/*.test.mjs")
    ]
  end
end
