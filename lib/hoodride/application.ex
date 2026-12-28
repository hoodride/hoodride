defmodule Hoodride.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @doc """
  The map writers need Erlang/OTP 28 or newer (priority messages, EEP 76:
  Hoodride.GeoWriter). Older, every writer crashed at start with a cryptic
  error; now the start stops at once and says so (crash review 2026-11-14).
  """
  def check_otp!(release) do
    if String.to_integer(release) >= 28,
      do: :ok,
      else: raise("this app needs Erlang/OTP 28 or newer (this is OTP #{release})")
  end

  @impl true
  def start(_type, _args) do
    check_otp!(List.to_string(:erlang.system_info(:otp_release)))
    # the admin's error log file, when one is configured (prod)
    Hoodride.ErrorLog.attach()
    Hoodride.Geo.init_tables()
    Hoodride.Reports.init_table()
    Hoodride.Chat.init_tables()
    Hoodride.Requests.init_tables()
    Hoodride.Rides.init_tables()
    Hoodride.RateBudget.init_table()
    Hoodride.SignInFailures.init_table()
    Hoodride.SignInStates.init_table()
    HoodrideWeb.UserSocket.init_table()
    Hoodride.SessionStamp.init_table()
    Hoodride.SessionTokens.init_table()
    Hoodride.Blocks.init_table()
    HoodrideWeb.AdminAuth.init_table()
    # (the admin's last Check for updates — wizard part 2)
    Hoodride.Updates.init_table()
    # (the admin's pictures' bytes, read once — HoodrideWeb.BrandController)
    HoodrideWeb.BrandController.init_table()
    Hoodride.Admission.init_table()
    # the build is fixed at boot: files edited later are the NEXT build
    HoodrideWeb.Build.current()
    # prod: the stamped page, sw.js, the not-found page and the manifest's
    # base too, once (HoodrideWeb.PageController.prepare/1)
    if Application.get_env(:hoodride, :prepare_pages_at_boot, false),
      do: HoodrideWeb.PageController.prepare()

    # SOCKET_PATH: clear a socket file left by a stopped run (HoodrideWeb.SocketFile)
    if path =
         HoodrideWeb.SocketFile.listen_path(Application.get_env(:hoodride, HoodrideWeb.Endpoint)),
       do: HoodrideWeb.SocketFile.prepare(path)

    children = [
      HoodrideWeb.Telemetry,
      Hoodride.Repo,
      {Ecto.Migrator,
       repos: Application.fetch_env!(:hoodride, :ecto_repos), skip: skip_migrations?()},
      # can THIS version read the database as it now is? If not, it refuses
      # to start — a deploy switching back onto a newer version's database
      # changes fails its check loudly instead of failing every sign-in
      Hoodride.SchemaCheck,
      # the sign-ins (Hoodride.SessionTokens): expired rows pruned; each
      # person's read on demand
      Hoodride.SessionTokens,
      # the warm start: the people connected at the last polite stop get
      # their sign-ins and blocks loaded now, before the Sweeper and the web
      # server (Hoodride.WarmStart) — never stops the start
      Hoodride.WarmStart,
      # profile photos: the folder exists, files nothing points to removed
      Hoodride.Avatars,
      {DNSCluster, query: Application.get_env(:hoodride, :dns_cluster_query) || :ignore},
      # Subscriptions grouped by TOPIC (Elixir 1.19+ key-partitioned Registry):
      # a cell's watchers sit together in one sorted (CA-tree) table, so
      # leaving a crowded cell stays O(log n) instead of scanning the cell's
      # watchers, and busy cells' locks can split. Chosen for predictable
      # behaviour as users concentrate in cells; the default below measured
      # faster for sparse cells on small servers (bench/pubsub_stress_bench.exs).
      # To switch back, swap these two lines — no data to migrate, takes
      # effect on restart.
      # {Phoenix.PubSub, name: Hoodride.PubSub},
      {Phoenix.PubSub, name: Hoodride.PubSub, group_by: :key},
      {Registry, keys: :unique, name: Hoodride.Rides.Registry},
      # live user-channel directory: presence is DERIVED from this (crash-proof
      # — dead processes vanish automatically), never from last-event claims
      {Registry, keys: :duplicate, name: Hoodride.UserChannels},
      # live map channels: user_id → transport pid. Newest wins (one per
      # account), and the user channel on the same socket finds its own map
      # here to ask "is this person on my screen?" before a cold contact
      {Registry, keys: :duplicate, name: Hoodride.WorldChannels},
      # live sockets: user_id → the stamp of the tab behind each (who gets
      # in on an automatic reconnect: Hoodride.SessionStamp)
      {Registry, keys: :duplicate, name: Hoodride.SocketStamps},
      # rides look up a name they started without HERE, never in the ride
      # itself (a slow database froze it: Hoodride.RideBusyTest)
      {Task.Supervisor, name: Hoodride.Rides.Lookups},
      {DynamicSupervisor, strategy: :one_for_one, name: Hoodride.Rides.Supervisor},
      # the hex counts' one sender per hex (before the writers, who leave it
      # their notes: Hoodride.AggAnnouncer; the same restart allowance)
      {PartitionSupervisor,
       child_spec: Hoodride.AggAnnouncer,
       name: Hoodride.AggAnnouncers,
       max_restarts: 50,
       max_seconds: 5},
      # one supervisor for ALL the map writers: its restart allowance is
      # theirs together — the default 3 in 5 s let a few writer crashes in
      # a row give up and soon restart the whole app (supervision review,
      # 2026-11-13; Hoodride.HardeningTest). A real crash loop still stops.
      {PartitionSupervisor,
       child_spec: Hoodride.GeoWriter, name: Hoodride.GeoWriters, max_restarts: 50, max_seconds: 5},
      # shared per-user rate counters (Hoodride.Throttle); cleans itself
      {Hoodride.RateLimit, clean_period: :timer.minutes(1)},
      Hoodride.Sweeper,
      # expired sign-in records deleted once a day (the privacy policy's
      # promise) — its own process: the Sweeper never waits on the database
      Hoodride.TokenPrune,
      # new people turned away while memory is short (checked every second)
      Hoodride.Admission,
      # Start to serve requests, typically the last entry
      HoodrideWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Hoodride.Supervisor]

    with {:ok, pid} <- Supervisor.start_link(children, opts) do
      # the admin's settings into memory (the currency on the app's page)
      Hoodride.Admin.warm_settings()
      {:ok, pid}
    end
  end

  # A polite stop (SIGTERM — systemctl restart, deploy.sh): before anything
  # shuts down (OTP: prep_stop runs before the supervision tree stops),
  # write down who's connected for the next start (Hoodride.WarmStart —
  # first, while everyone still is; never stops the stop), then tell every
  # connected app it's a planned restart, so it reconnects promptly instead
  # of backing off (HoodrideWeb.RestartNotice).
  @impl true
  def prep_stop(state) do
    _ = Hoodride.WarmStart.save()
    HoodrideWeb.RestartNotice.announce()
    state
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    HoodrideWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp skip_migrations?() do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end
end
