defmodule HoodrideWeb.BrowserJourneysTest do
  @moduledoc """
  Browser journeys (owner, 2026-10-30): a real browser drives the real app
  — the glue in app.js that the Node tests can't load and the other Elixir
  tests only read. Each journey is a script in test_browser/ (Node, the
  browser's own debugging connection, no download); this starts the app on
  its own port with the test database and runs them, one test each.

  The browser: Microsoft Edge (ships with Windows), else Chrome or Brave;
  BROWSER= picks one. Headless, a throwaway profile per person.
  """
  use HoodrideWeb.ConnCase, async: false

  # (server("older_device …"): another device's socket, made here)
  require Phoenix.ChannelTest

  @moduletag :browser
  # (above the run's own 170 s deadline, which counts from the journey's
  # start, with room for what comes before it: a journey still going is
  # stopped THERE, its steps printed — at 180 s ExUnit's came first once,
  # chatreload 2026-12-05, and the steps were lost)
  @moduletag timeout: 240_000
  @port 4100
  # where HoodrideWeb.Build keeps the server's build once computed
  @build_key {HoodrideWeb.Build, :build}

  # the journeys run what production runs: our own JS minified (as at
  # deploy — Mix.Tasks.Hoodride.Minify), served by HoodrideWeb.MinifiedStatic
  setup_all do
    dir =
      Path.join(System.tmp_dir!(), "hoodride_journeys_min_#{System.unique_integer([:positive])}")

    # (emptied first: a run stopped part-way never ran its on_exit — the
    # number may be one an old run's leftovers already have, 2026-11-22)
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    sweep_old_builds(dir)
    # (waited for 20 s at most: under full CPU, one delete waited over 60 s
    # — on Windows Defender's scan, most likely — and the timeout failed a
    # run whose every journey had passed, 2026-11-24; what's left is swept
    # by a later run, above)
    on_exit(fn ->
      task = Task.async(fn -> File.rm_rf(dir) end)
      Task.yield(task, 20_000) || Task.shutdown(task, :brutal_kill)
    end)

    # (and our CSS too — the whole deploy build, Minify.build/4)
    0 = Mix.Tasks.Hoodride.Minify.build("priv/static", dir)
    %{minified: dir}
  end

  setup %{minified: minified} do
    Hoodride.TestHelpers.scrub_live_state()

    # every person and every reload comes from one address: no per-address
    # budgets here (as in dev)
    # (saved exactly — not set means the shipped number: restoring a nil
    # switched every budget OFF for the tests after, 2026-11-12)
    budgets = [:http_budget, :ws_budget, :sign_in_budget, :avatar_budget, :chat_budget]
    saved = Hoodride.TestHelpers.save_env(budgets)
    for key <- budgets, do: Application.put_env(:hoodride, key, nil)
    on_exit(fn -> Hoodride.TestHelpers.restore_env(saved) end)

    # a journey may "deploy" a new version (server("new_build")): the
    # server's own build is put back afterwards
    build = HoodrideWeb.Build.current()
    on_exit(fn -> :persistent_term.put(@build_key, build) end)
    # (and the Terms version, after server("terms_new"))
    on_exit(fn -> Application.delete_env(:hoodride, :terms_version) end)
    # (and Turnstile, after server("turnstile_on"))
    on_exit(fn -> turnstile_off() end)
    # (and the account deletion's test pause, after server("delete_slow …"))
    on_exit(fn -> Application.delete_env(:hoodride, :account_deletion_hook) end)
    # (and a block's save pause, after server("block_slow …"))
    on_exit(fn -> Application.delete_env(:hoodride, :blocks_hook) end)
    # (and memory short, after server("memory_short"))
    on_exit(fn -> memory_fine() end)

    # the server's side of a failure: every socket connect and channel join,
    # when and how long it took (a join stuck "joining" under load, 2026-11-02).
    # Started BEFORE the server: ExUnit stops them in reverse, so the log
    # outlives the server — a browser's last request as the journey ends
    # (its tabs closing) found the log gone, and the recorder crashed
    # (2026-11-07)
    log = start_supervised!({Agent, fn -> [] end})

    start_supervised!(
      {Bandit, plug: {HoodrideWeb.MinifiedStatic, minified}, ip: {127, 0, 0, 1}, port: @port}
    )

    started = System.monotonic_time(:millisecond)
    handler = "journeys-#{System.unique_integer([:positive])}"

    :telemetry.attach_many(
      handler,
      [[:phoenix, :socket_connected], [:phoenix, :channel_joined], [:phoenix, :endpoint, :stop]],
      &__MODULE__.record/4,
      %{log: log, started: started}
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    # the app's error reports, as the server logged them
    # (HoodrideWeb.ClientErrorController): asked for by server("client_error_has …")
    reports = start_supervised!({Agent, fn -> [] end}, id: :client_errors)
    reports_handler = "journeys-errors-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      reports_handler,
      [:hoodride, :client_error],
      fn _, _, %{line: line}, agent -> Agent.update(agent, &[line | &1]) end,
      reports
    )

    on_exit(fn -> :telemetry.detach(reports_handler) end)
    Process.put(:client_errors, reports)

    # requests refused as coming from another site (HoodrideWeb.CrossOrigin):
    # counted here, asked for by server("cross_site_refused")
    refused = :counters.new(1, [])
    refused_handler = "journeys-refused-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      refused_handler,
      [:hoodride, :cross_origin, :refused],
      fn _, _, _, c -> :counters.add(c, 1, 1) end,
      refused
    )

    on_exit(fn -> :telemetry.detach(refused_handler) end)
    Process.put(:cross_site_refused, refused)
    %{server_log: log}
  end

  @doc false
  def record(event, %{duration: d}, meta, %{log: log, started: started}) do
    at = System.monotonic_time(:millisecond) - started
    ms = System.convert_time_unit(d, :native, :millisecond)

    what =
      case event do
        [:phoenix, :socket_connected] ->
          "connect #{inspect(meta[:result])}"

        [:phoenix, :channel_joined] ->
          "join #{meta.socket.topic} #{elem_or(meta.result)}"

        # the page itself, and anything slow (a page stuck "loading", 0 files)
        [:phoenix, :endpoint, :stop] ->
          path = meta.conn.request_path
          if path in ["/", "/privacy"] or ms >= 300, do: "GET #{path} #{meta.conn.status}"
      end

    if what, do: Agent.update(log, &[" #{at} ms: #{what} (took #{ms} ms)" | &1])
  end

  @doc false
  # (only the first answer of that path; 60 s at most, whatever happens)
  def hold(_event, _measured, %{conn: conn}, {held, path}) do
    if conn.request_path == path and :atomics.compare_exchange(held, 1, 0, 1) == :ok,
      do: wait_let_go(held, System.monotonic_time(:millisecond) + 60_000)
  end

  defp wait_let_go(held, until) do
    if :atomics.get(held, 2) == 0 and System.monotonic_time(:millisecond) < until do
      receive after: (20 -> :ok)
      wait_let_go(held, until)
    end
  end

  # earlier runs' builds left behind (stopped part-way, or their cleanup not
  # done when the VM ended) — only ones untouched for 2 hours: never a run
  # still going. Best effort: one that won't go is tried again next time.
  defp sweep_old_builds(mine) do
    cutoff = System.os_time(:second) - 2 * 3600
    # (forward slashes: a wildcard reads Windows' "\" as an escape — the
    # temp folder's own path matched nothing, 2026-11-24)
    slashes = &String.replace(&1, "\\", "/")

    for old <- Path.wildcard(slashes.(Path.join(System.tmp_dir!(), "hoodride_journeys_min_*"))),
        old != slashes.(mine),
        match?({:ok, %{mtime: t}} when t < cutoff, File.stat(old, time: :posix)),
        do: File.rm_rf(old)

    :ok
  end

  defp setup_dir, do: Path.join(System.tmp_dir!(), "hoodride_journey_setup")

  defp google_keys,
    do:
      {Application.get_env(:hoodride, :google_client_id),
       Application.get_env(:hoodride, :google_client_secret)}

  defp put_google_keys({id, secret}) do
    Application.put_env(:hoodride, :google_client_id, id)
    Application.put_env(:hoodride, :google_client_secret, secret)
  end

  defp setup_teardown do
    with {_, _} = before <- Application.get_env(:hoodride, :setup_keys_before),
         do: put_google_keys(before)

    Application.delete_env(:hoodride, :setup_keys_before)
    Application.delete_env(:hoodride, :setup)
    File.rm_rf!(setup_dir())
  end

  defp elem_or({result, _}), do: inspect(result)
  defp elem_or(result), do: inspect(result)

  defp server_log(log) do
    case Agent.get(log, &Enum.reverse/1) do
      [] -> "server: no connects or joins at all"
      lines -> Enum.join(["server, connects and joins:" | Enum.take(lines, -40)], "\n")
    end
  end

  # every journey in test_browser/, found each time the tests start
  # (HoodrideWeb.Journeys) — one at a time: mix test test/browser --only journey:chats
  for journey <- HoodrideWeb.Journeys.list() do
    @tag journey: journey
    test "journey: #{journey}", %{server_log: log} do
      # (the admin journey changes the install's settings: put back however
      # it ended — a failure part-way, or a crash, left EUR for the next
      # journeys, which expect "$": review rounds 1 and 5, 2026-12-10)
      {out, code} =
        try do
          run_journey(unquote(journey))
        after
          if String.starts_with?(unquote(journey), "admin"), do: server("admin_reset")
        end

      # BROWSER_VERBOSE=1: the steps of a passing journey too
      if System.get_env("BROWSER_VERBOSE"), do: IO.puts(out)
      assert code == 0, out <> "\n" <> server_log(log)
    end
  end

  # the script's output, line by line; a line "@@server <what>" asks this
  # test to do something on the server, answered on the script's stdin
  defp run_journey(name) do
    port =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        {:line, 65_536},
        args: ["test_browser/#{name}.mjs"],
        env: [{~c"BASE", ~c"http://localhost:#{@port}"}]
      ])

    # a TOTAL deadline, under the test's own 240 s: a journey still going
    # then is stopped HERE, its output so far printed — the wait used to
    # restart with every line, so a slow journey that kept printing ran
    # into ExUnit's timeout and its steps were lost (bannerwrap, 2026-12-05:
    # 288 s in a full run, 41 s alone — and no clue where)
    collect(port, [], System.monotonic_time(:millisecond) + 170_000)
  end

  defp collect(port, lines, deadline) do
    left = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^port, {:data, {:eol, "@@server " <> what}}} ->
        Port.command(port, server(what) <> "\n")
        collect(port, lines, deadline)

      {^port, {:data, {_, line}}} ->
        collect(port, [line | lines], deadline)

      {^port, {:exit_status, code}} ->
        {lines |> Enum.reverse() |> Enum.join("\n"), code}
    after
      left ->
        # the script and its browser KILLED first: on Windows closing the
        # port to a hung script blocked until ExUnit's own timeout, and the
        # steps were lost again (a deliberate-break run, 2026-12-05)
        kill_tree(port)
        Port.close(port)
        out = lines |> Enum.reverse() |> Enum.join("\n")
        {out <> "\n(stopped: still running after 170 s — the last step above is where)", :timeout}
    end
  end

  # the journey's node process and everything it started (its browser)
  defp kill_tree(port) do
    case Port.info(port, :os_pid) do
      {:os_pid, pid} ->
        if match?({:win32, _}, :os.type()),
          do: System.cmd("taskkill", ["/PID", "#{pid}", "/T", "/F"], stderr_to_stdout: true),
          # (elsewhere: its children — the browser — first, then itself)
          else:
            (
              System.cmd("pkill", ["-9", "-P", "#{pid}"], stderr_to_stdout: true)
              System.cmd("kill", ["-9", "#{pid}"], stderr_to_stdout: true)
            )

      _ ->
        :ok
    end
  end

  # as if a new version were deployed: the server now runs another build
  # (an open app learns it on its next (re)join — "Update available")
  # a client error report the server logged, containing this text — and
  # nothing personal (waits a moment: the page sends it as it happens)
  # a message sent as soon as the box has room (store and forward, 4b):
  # :full until the receiving phone confirms ("got") — tried again every
  # 50 ms, for 10 s at most
  # what the receiver's state is when a box stays full (a failing journey's
  # clue): connected? and how many wait for them, per sender
  defp waiting_note(to) do
    per_peer =
      for c <- Hoodride.Chat.conversations_for(to),
          do: {c.peer_id, Enum.map(Hoodride.Chat.waiting_for(to, c.peer_id), & &1.text)}

    "receiver connected: #{Hoodride.Geo.connected?(to)}, waiting per sender: #{inspect(per_peer)}"
  end

  defp send_when_room(sender, to, text, tries \\ 200) do
    case Hoodride.Chat.send_message(sender, to, text) do
      {:error, :full} when tries > 0 ->
        Process.sleep(50)
        send_when_room(sender, to, text, tries - 1)

      other ->
        other
    end
  end

  defp server("client_error_has " <> text) do
    agent = Process.get(:client_errors)

    Enum.reduce_while(1..30, nil, fn _, _ ->
      lines = Agent.get(agent, & &1)

      case Enum.find(lines, &String.contains?(&1, text)) do
        nil ->
          Process.sleep(100)
          {:cont, "no client error with #{inspect(text)} — got: #{inspect(lines)}"}

        # found: and nothing personal in it — no long number, email or link
        line ->
          # (the build — a version hash — aside: its hex has digit runs)
          if Regex.match?(~r/\d{4,}|@\w|https?:\/\//, Regex.replace(~r/ build=\S+/, line, "")),
            do: {:halt, "a report carried something personal: #{line}"},
            else: {:halt, "ok"}
      end
    end)
  end

  # NO client error report containing this text arrived (given 2 s to come)
  defp server("client_error_none " <> text) do
    Process.sleep(2000)
    lines = Agent.get(Process.get(:client_errors), & &1)

    case Enum.find(lines, &String.contains?(&1, text)) do
      nil -> "ok"
      line -> "a report arrived that shouldn't have: #{line}"
    end
  end

  # every person here comes from one address: its few error reports a
  # minute (ClientErrorController's per-address share) start afresh — for a
  # journey whose people each send some (loadfail)
  defp server("client_error_share_reset") do
    :ets.delete_all_objects(:rate_budgets)
    "ok"
  end

  # exactly `n` client error reports contain this text (given 1 s to arrive)
  defp server("client_error_count " <> args) do
    [n, text] = String.split(args, " ", parts: 2)
    Process.sleep(1000)
    lines = Agent.get(Process.get(:client_errors), & &1)
    got = Enum.count(lines, &String.contains?(&1, text))

    if got == String.to_integer(n),
      do: "ok",
      else: "#{got} reports with #{inspect(text)}, not #{n} — got: #{inspect(lines)}"
  end

  # Cloudflare Turnstile on (HoodrideWeb.Turnstile): Cloudflare's public
  # always-pass test keys, its check answered here ("passed", for this host
  # and the sign-in action — nothing leaves the machine), and a Google
  # client so a sign-in start goes to Google (the journey stops it there)
  # phones and tablets only, as in production (HoodDevice) — every other
  # journey's browser is a desktop, so it's on only here
  # memory short (Hoodride.Admission): new people told "busy" and closed;
  # they come back in 4–5 s here (the real window is 10–30 s)
  defp server("memory_short") do
    # (clear of the app's own backoff, ~1 s at the first try: a retry
    # before 4 s is the app not waiting the server's window — review
    # 2026-12-01)
    Application.put_env(:hoodride, :busy_retry_min_ms, 4_000)
    Application.put_env(:hoodride, :busy_retry_max_ms, 5_000)
    Hoodride.Admission.force(true)
    "ok"
  end

  defp server("memory_fine") do
    memory_fine()
    "ok"
  end

  # someone no longer around: their grace over at once (only a ride or a
  # request can keep them now)
  # — once their last channel is gone: its goodbye (terminate) STARTS the
  # grace, and a page left a moment ago can still be closing (memorybusy,
  # 2026-12-01: the grace came after the forget, Bob let in as "back")
  defp server("forget_presence " <> id) do
    id = String.to_integer(id)

    gone =
      Enum.any?(1..100, fn _ ->
        if Hoodride.Geo.connected?(id), do: Process.sleep(50), else: true
        not Hoodride.Geo.connected?(id)
      end)

    Hoodride.Geo.forget_presence(id)
    if gone, do: "ok", else: "still connected after 5 s"
  end

  defp server("any_device_off") do
    Application.put_env(:hoodride, :any_device, false)
    "ok"
  end

  defp server("any_device_on") do
    Application.put_env(:hoodride, :any_device, true)
    "ok"
  end

  defp server("turnstile_on") do
    Application.put_env(:hoodride, :turnstile_site_key, "1x00000000000000000000AA")
    Application.put_env(:hoodride, :turnstile_secret, "1x0000000000000000000000000000000AA")

    Application.put_env(:hoodride, :turnstile_req,
      plug: fn conn ->
        Req.Test.json(conn, %{
          "success" => true,
          "hostname" => HoodrideWeb.Endpoint.host(),
          "action" => "signin"
        })
      end
    )

    Application.put_env(:hoodride, :google_client_id, "journey-client")
    Application.put_env(:hoodride, :google_client_secret, "journey-secret")
    "ok"
  end

  # (owner, 2026-12-20) Cloudflare's check unreachable from the server — its
  # 5xx, every time: asked twice (the second at once here), then refused
  defp server("turnstile_down") do
    Application.put_env(:hoodride, :turnstile_retry_ms, 0)

    Application.put_env(:hoodride, :turnstile_req,
      plug: fn conn -> conn |> Plug.Conn.put_status(503) |> Req.Test.json(%{}) end
    )

    "ok"
  end

  defp server("turnstile_off") do
    turnstile_off()
    "ok"
  end

  defp server("new_build") do
    :persistent_term.put(@build_key, "journey-new-build")
    "ok"
  end

  # …a named one: a journey that takes several updates in turn (formsupdate)
  defp server("build " <> name) do
    :persistent_term.put(@build_key, "journey-" <> name)
    "ok"
  end

  # this person has no car saved (one account per tab: a refused save left
  # it alone)
  # the server takes someone's car AND ✋ off the map — as it does with a car
  # whose positions stopped coming while connected, or after a restart:
  # the phone is told nothing (journey lostfacts)
  defp server("drop_marks " <> id) do
    id = String.to_integer(id)
    Hoodride.Geo.driver_offline_now(id)
    Hoodride.Geo.hand_down_now(id)
    "ok"
  end

  # this person's payment methods gone from the server (the app may still
  # think it has some): its next update is refused "no_payment"
  defp server("clear_payments " <> id) do
    id = String.to_integer(id)
    import Ecto.Query

    {1, _} =
      Hoodride.Repo.update_all(from(u in Hoodride.Accounts.User, where: u.id == ^id),
        set: [payments: nil]
      )

    "ok"
  end

  defp server("no_car " <> id) do
    case Hoodride.Accounts.car_of(String.to_integer(id)) do
      {:ok, nil} -> "ok"
      other -> "has a car: #{inspect(other)}"
    end
  end

  # the next account deletion's database step takes 2.5 s (a busy
  # database): the deleting phone's own connection is closed first, and it
  # notices before the answer comes. "fail": the erase then refused too
  # every block's save waits `ms` first (a database stuck on a lock): the
  # app's push times out, its retry queues behind it in the channel
  # (cross-feature review round 10, 2026-11-25). "off": no pause
  defp server("block_slow " <> args) do
    case String.trim(args) do
      "off" ->
        Application.delete_env(:hoodride, :blocks_hook)

      ms ->
        ms = String.to_integer(ms)

        Application.put_env(:hoodride, :blocks_hook, fn
          :inserting -> Process.sleep(ms)
          _ -> :ok
        end)
    end

    "ok"
  end

  # where the server has this driver on the map: their cell, or "none" —
  # for sees()'s diagnostics (the rare missed car: the server's side or the
  # app's? 2026-11-26)
  defp server("driver_cell " <> id) do
    case Hoodride.Geo.driver_cell(String.to_integer(String.trim(id))) do
      nil -> "none"
      cell -> cell
    end
  end

  defp server("delete_slow " <> args) do
    # "fail" | "ok" [, the pause in ms — 2,500 unless given]
    [how | rest] = String.split(args)
    ms = if rest == [], do: 2_500, else: String.to_integer(hd(rest))

    Application.put_env(:hoodride, :account_deletion_hook, fn
      :erasing -> Process.sleep(ms)
      _ -> :ok
    end)

    Hoodride.Repo.query!("DROP TRIGGER IF EXISTS journey_refuse_delete")

    if how == "fail",
      do:
        Hoodride.Repo.query!(
          "CREATE TRIGGER journey_refuse_delete BEFORE DELETE ON users BEGIN SELECT RAISE(ABORT, 'refused'); END"
        )

    "ok"
  end

  # as if new Terms of Use were published: open apps are asked again
  defp server("terms_new") do
    Application.put_env(:hoodride, :terms_version, "2099-01-01")
    "ok"
  end

  # …and newer still: asked again, after agreeing to those
  defp server("terms_newer") do
    Application.put_env(:hoodride, :terms_version, "2099-06-01")
    "ok"
  end

  # as if this person had already started the hour's 20 new chats: spent
  # until the real limit (Hoodride.Throttle) refuses — whatever the journey
  # used already — so the next cold contact is refused
  defp server("cold_used_up " <> id) do
    user = String.to_integer(id)

    spent =
      Enum.reduce_while(1..21, 0, fn _, n ->
        case Hoodride.Throttle.new_conversation(user) do
          :ok -> {:cont, n + 1}
          {:deny, _} -> {:halt, n}
        end
      end)

    if spent < 21, do: "ok", else: "the limit never refused"
  end

  # as if a minute had passed since a cancel or a decline: the pair's
  # re-request cooldown (Hoodride.Throttle) is over — every rate counter
  # starts afresh, as at the start of each test (scrub_live_state)
  defp server("cooldown_over") do
    :ets.delete_all_objects(Hoodride.RateLimit)
    # (answered in the NEXT second: with the cooldown off, a request asked
    # again in the same second as the one just ended gets its stamp, and the
    # driver's app drops it as withdrawn — people can't, the cooldown stops
    # them: ARCHITECTURE.md "Request stamps"; a full run's "Dan has it",
    # 2026-12-05)
    Process.sleep(1_100)
    "ok"
  end

  # 15 people have each written this person once (W1 first, W15 last): more
  # chats than fit on screen, real ones a reload brings back
  defp server("fifteen_write " <> id) do
    to = String.to_integer(id)

    for i <- 1..15 do
      name = "BT-W#{i}"

      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "dev",
          provider_id: name,
          name: name,
          photo: nil
        })

      {:ok, _} = Hoodride.Chat.send_message(u, to, "w#{i}")
    end

    "ok"
  end

  # a ride between this rider and driver, started as an accept starts one
  # (both are told)
  defp server("start_ride " <> ids) do
    [rider, driver] = ids |> String.split() |> Enum.map(&String.to_integer/1)
    {:ok, _} = Hoodride.Rides.start_ride(rider, driver)
    "ok"
  end

  # the rider's ride ends and a new one starts between the same two — at
  # once, as if both landed within one reload
  defp server("swap_ride " <> ids) do
    [rider, driver] = ids |> String.split() |> Enum.map(&String.to_integer/1)
    old = Hoodride.Rides.ride_id_of_user(rider)
    [{pid, _}] = Registry.lookup(Hoodride.Rides.Registry, old)
    ref = Process.monitor(pid)
    Hoodride.Rides.end_ride(old, rider)

    receive do
      {:DOWN, ^ref, :process, ^pid, _} -> :ok
    after
      5_000 -> raise "the ride didn't end"
    end

    {:ok, _new} = Hoodride.Rides.start_ride(rider, driver)
    "ok"
  end

  # every conversation this person has is deleted (as when everyone they
  # talked to has gone) — both sides are told, as by the sweeper
  defp server("close_chats " <> id) do
    user = String.to_integer(id)

    for c <- Hoodride.Chat.conversations_for(user),
        do: Hoodride.Chat.delete_conversation(Hoodride.Chat.pair_key(user, c.peer_id))

    "ok"
  end

  # `n` messages from one person to another, sent at once ("m1"…"mN", or
  # another prefix), past the per-minute limits (those aren't what's tested)
  # (store and forward, 4b: at most 20 wait for one person — past it, as a
  # sender would, it tries again once the receiving phone has confirmed
  # some: up to 10 s, then the journey fails here)
  defp server("many_msgs " <> args) do
    [from, to, n | rest] = String.split(args)
    prefix = List.first(rest) || "m"
    sender = Hoodride.Accounts.get_user(String.to_integer(from))

    # (a refusal answered, not raised: the journey fails at ITS step, with
    # its steps and the server's joins printed — a raise here hid both)
    Enum.reduce_while(1..String.to_integer(n), "ok", fn i, ok ->
      case send_when_room(sender, String.to_integer(to), "#{prefix}#{i}") do
        {:ok, _} ->
          {:cont, ok}

        other ->
          {:halt,
           "message #{prefix}#{i}: #{inspect(other)} — #{waiting_note(String.to_integer(to))}"}
      end
    end)
  end

  # `n` new people each message this person once — BT-C1 the quietest, a
  # second apart (the chat list in pages: owner, 2026-11-14)
  # a chat made older (its last activity `secs` ago): past the list's first
  # page once newer ones are there (test_browser/chatread.mjs)
  defp server("chat_age " <> args) do
    [a, b, secs] = args |> String.split() |> Enum.map(&String.to_integer/1)
    key = Hoodride.Chat.pair_key(a, b)
    true = :ets.update_element(:chat_conversations, key, {2, System.system_time(:second) - secs})
    "ok"
  end

  # the messages between two people so far, timed `secs` later — a time
  # that can't place a request's note among them (only its message id can:
  # test_browser/requesttop.mjs)
  defp server("msgs_later " <> args) do
    [a, b, secs] = args |> String.split() |> Enum.map(&String.to_integer/1)
    key = Hoodride.Chat.pair_key(a, b)

    for {^key, id, from, text, ts} = row <- :ets.lookup(:chat_messages, key) do
      :ets.delete_object(:chat_messages, row)
      :ets.insert(:chat_messages, {key, id, from, text, ts + secs})
    end

    "ok"
  end

  # (a third number: seconds ahead — every crowd chat newer than a chat
  # just written: formsupdate, 2026-12-06)
  defp server("chat_crowd " <> args) do
    [n, id | ahead] = args |> String.split() |> Enum.map(&String.to_integer/1)
    now = System.system_time(:second) + (List.first(ahead) || 0)

    for i <- 1..n do
      name = "BT-C#{i}"

      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})

      {:ok, _} = Hoodride.Chat.send_message(u, id, "hi from #{name}")
      key = Hoodride.Chat.pair_key(u.id, id)
      true = :ets.update_element(:chat_conversations, key, {2, now - (n - i)})
    end

    "ok"
  end

  # this person has already blocked `n` people (BT-X1 the oldest), as over
  # days — the Blocked people list in pages, and the limit (owner, 2026-11-15)
  # (a third number: the first BT-X number — a second fill, more people)
  defp server("blocks_fill " <> args) do
    [n, id | rest] = args |> String.split() |> Enum.map(&String.to_integer/1)
    from = List.first(rest) || 1
    now = System.system_time(:millisecond)

    for i <- from..(from + n - 1) do
      name = "BT-X#{i}"

      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})

      Hoodride.Repo.query!(
        "INSERT INTO blocks (blocker_id, blocked_id, inserted_at) VALUES (?, ?, ?)",
        [id, u.id, now - (from + n - i) * 1000]
      )
    end

    # (this person's own list out of memory, so their next check reads
    # these. Only theirs: forget/2 is a DELETED account's)
    :ets.delete(:block_loaded, id)
    "ok"
  end

  # BT-C<i> (of chat_crowd) writes this person again
  defp server("crowd_says " <> args) do
    [i, id | words] = String.split(args)
    name = "BT-C#{i}"

    {:ok, u} =
      Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})

    {:ok, _} = Hoodride.Chat.send_message(u, String.to_integer(id), Enum.join(words, " "))
    "ok"
  end

  # this person has already STARTED `n` open chats (a first message to n
  # new people each) — at the limit (Hoodride.Limits.chats_started_open),
  # the next new chat is refused
  defp server("chats_started " <> args) do
    [n, id] = args |> String.split() |> Enum.map(&String.to_integer/1)

    for i <- 1..n do
      name = "BT-S#{i}"

      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})

      {:ok, _} = Hoodride.Chat.send_message(%{id: id, name: "BT", photo: nil}, u.id, "hi")
    end

    if Hoodride.Chat.started_open(id) >= n, do: "ok", else: "not counted"
  end

  # the chat between BT-C<i> (of chat_crowd) and this person ends (as the
  # cleanup ends one) — by name: which id is the crowd's oldest isn't known
  # to a journey
  defp server("crowd_close " <> args) do
    [i, id] = args |> String.split() |> Enum.map(&String.to_integer/1)
    name = "BT-C#{i}"

    {:ok, u} =
      Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})

    Hoodride.Chat.delete_conversation(Hoodride.Chat.pair_key(u.id, id))
    "ok"
  end

  # `a` blocks `b`, as the block itself does (saved, then what's between them
  # ends — Hoodride.BlockEffects): for someone with no page of their own here
  defp server("block_pair " <> ids) do
    [a, b] = ids |> String.split() |> Enum.map(&String.to_integer/1)
    :ok = Hoodride.Blocks.block(a, b)
    Hoodride.BlockEffects.apply(a, b)
    "ok"
  end

  # `a` taps End chat on their chat with `b` (b is told "{a} ended the chat")
  defp server("end_chat " <> ids) do
    [a, b] = ids |> String.split() |> Enum.map(&String.to_integer/1)
    Hoodride.Chat.end_chat(a, b)
    "ok"
  end

  # a new server being set up (adminsetup): the installer's mark, no Google
  # keys yet; the root helper's part (deploy/setup_keys.sh) done by hand
  defp server("setup_open") do
    dir = setup_dir()
    File.mkdir_p!(dir)
    File.write!(dir <> "/open", "")

    Application.put_env(:hoodride, :setup_keys_before, google_keys())

    Application.put_env(:hoodride, :setup,
      open: dir <> "/open",
      request: dir <> "/request",
      answer: dir <> "/keys"
    )

    put_google_keys({nil, nil})
    "ok"
  end

  defp server("setup_request") do
    case File.read(setup_dir() <> "/request") do
      {:ok, text} -> text |> String.split("\n") |> hd()
      _ -> "none"
    end
  end

  defp server("setup_saved") do
    ["keys", id, secret, ""] = String.split(File.read!(setup_dir() <> "/request"), "\n")
    File.rm!(setup_dir() <> "/request")
    put_google_keys({id, secret})
    File.write!(setup_dir() <> "/keys", "saved\n")
    "ok"
  end

  # the admin panel (test_browser/admin.mjs): a one-time admin link's code,
  # as the server's helper makes it (Hoodride.Release.admin_link/0)…
  defp server("admin_link") do
    Hoodride.Admin.new_claim_code()
  end

  # an admin's decision on someone's approval, as the Approvals tab or
  # People makes it (Hoodride.Approvals)
  defp server("approve " <> id) do
    :ok = Hoodride.Approvals.approve(String.to_integer(id), "journey")
    "ok"
  end

  defp server("reject_why " <> id) do
    :ok = Hoodride.Approvals.reject(String.to_integer(id), "Not from our area", "journey")
    "ok"
  end

  # a report filed, as the app's Report does (adminreport: the admin's
  # list changed while its page is open — round 65)
  defp server("report " <> ids) do
    [by, about] = ids |> String.split(" ") |> Enum.map(&String.to_integer/1)
    :ok = Hoodride.Reports.report(by, about, "other", "while the page was open")
    "ok"
  end

  # the counts' time zone, as another admin's save would set it (admin:
  # the Today card's title follows — round B1)
  defp server("set_zone " <> zone) do
    :ok = Hoodride.Admin.save_setting("stats_zone", zone, "journey", "stats_zone")
    "ok"
  end

  # many waiting for approval, named <prefix>001…, asked in that order
  # (adminpaging: Approvals a batch at a time — owner, 2026-12-19)
  defp server("make_waiting " <> args) do
    [n, prefix] = String.split(args, " ")
    at = System.os_time(:second) - 100_000

    for i <- 1..String.to_integer(n) do
      name = prefix <> String.pad_leading("#{i}", 3, "0")

      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})

      Hoodride.Repo.query!("UPDATE users SET applied_at = ?1 WHERE id = ?2", [at + i, u.id])
    end

    "ok"
  end

  # many banned, each appealing, named <prefix>001…, in that order
  # (adminpaging: Appeals a batch at a time — owner, 2026-12-19)
  defp server("make_appeals " <> args) do
    [n, prefix] = String.split(args, " ")
    at = System.os_time(:second) - 100_000

    for i <- 1..String.to_integer(n) do
      name = prefix <> String.pad_leading("#{i}", 3, "0")

      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})

      :ok = Hoodride.Moderation.ban(u.id, "spam", "journey")
      :ok = Hoodride.Moderation.appeal(u.id, "sorry")
      Hoodride.Repo.query!("UPDATE appeals SET at = ?1 WHERE user_id = ?2", [at + i, u.id])
    end

    "ok"
  end

  # many entries in the admins' log, each a ban whose reason is <prefix>001…
  # — the newest of the log, <prefix>001 the oldest of them (adminpaging:
  # Activity a batch at a time — owner, 2026-12-19)
  defp server("make_activity " <> args) do
    [n, prefix] = String.split(args, " ")
    at = System.os_time(:second) + 1000

    Hoodride.Repo.insert_all(
      "admin_actions",
      for i <- 1..String.to_integer(n) do
        %{
          at: at + i,
          by: "journey",
          action: "ban",
          target: "journey",
          note: prefix <> String.pad_leading("#{i}", 3, "0")
        }
      end
    )

    "ok"
  end

  # many accounts at once, named <prefix>001… (adminpaging: the People
  # list a batch at a time — owner, 2026-12-19)
  defp server("make_people " <> args) do
    [n, prefix] = String.split(args, " ")

    for i <- 1..String.to_integer(n) do
      name = prefix <> String.pad_leading("#{i}", 3, "0")

      {:ok, _} =
        Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})
    end

    "ok"
  end

  # many people reported, each by their own reporter (adminpaging: Reports
  # a batch at a time — round 29)
  defp server("make_reports " <> args) do
    [n, prefix] = String.split(args, " ")

    for i <- 1..String.to_integer(n) do
      tag = String.pad_leading("#{i}", 3, "0")

      {:ok, t} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "dev",
          provider_id: prefix <> tag,
          name: prefix <> tag
        })

      {:ok, by} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "dev",
          provider_id: prefix <> "by" <> tag,
          name: "Rr" <> tag
        })

      :ok = Hoodride.Reports.report(by.id, t.id, "other", nil)
    end

    "ok"
  end

  # an account deleted, by its sign-in id (adminpaging: the rest of a list
  # gone meanwhile — round 30)
  defp server("delete_named " <> pid) do
    import Ecto.Query

    id =
      Hoodride.Repo.one(
        from(u in Hoodride.Accounts.User, where: u.provider_id == ^pid, select: u.id)
      )

    :ok = Hoodride.AccountDeletion.delete(id)
    "ok"
  end

  # (adminhistory — next batch, owner OK 2026-12-20) what the history views
  # show: a dismissed report about `prefix`Bo, a kept appeal by `prefix`Kim,
  # `prefix`Amy approved, `prefix`Ted rejected
  defp server("history " <> prefix) do
    mk = fn name ->
      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})

      u
    end

    [rae, bo, kim, amy, ted] = Enum.map(~w(Rae Bo Kim Amy Ted), &mk.(prefix <> &1))
    :ok = Hoodride.Reports.report(rae.id, bo.id, "harassment", "Rude in chat")
    :ok = Hoodride.Reports.dismiss(bo.id, "journey")
    :ok = Hoodride.Moderation.ban(kim.id, "spam", "journey")
    :ok = Hoodride.Moderation.appeal(kim.id, "I'm sorry")
    import Ecto.Query

    appeal =
      Hoodride.Repo.one(from(a in "appeals", where: a.user_id == ^kim.id, select: a.id))

    _ = Hoodride.Moderation.decide(appeal, :keep, "journey")
    now = System.os_time(:second)

    Hoodride.Repo.update_all(from(u in Hoodride.Accounts.User, where: u.id == ^amy.id),
      set: [approved_at: now]
    )

    Hoodride.Repo.update_all(from(u in Hoodride.Accounts.User, where: u.id == ^ted.id),
      set: [rejected_at: now]
    )

    "ok"
  end

  # (adminhistory, round C2) another admin's approval, by name
  defp server("approve_named " <> name) do
    import Ecto.Query

    id =
      Hoodride.Repo.one(
        from(u in Hoodride.Accounts.User, where: u.provider_id == ^name, select: u.id)
      )

    :ok = Hoodride.Approvals.approve(id, "journey")
    "ok"
  end

  # (adminhistory) another admin's turn-down, by name — with its reason
  defp server("reject_named " <> args) do
    [name, reason] = String.split(args, " ", parts: 2)
    import Ecto.Query

    id =
      Hoodride.Repo.one(
        from(u in Hoodride.Accounts.User, where: u.provider_id == ^name, select: u.id)
      )

    :ok = Hoodride.Approvals.reject(id, reason, "journey")
    "ok"
  end

  # (accesschanged) a ban or an account's deletion by its id, as the admin
  # panel's would
  defp server("ban_user " <> id) do
    :ok = Hoodride.Moderation.ban(String.to_integer(id), "spam", "journey")
    "ok"
  end

  # (review round N3) told "access changed" and closed — yet still allowed
  # (as a rider when approvals turn to Drivers only)
  defp server("cut_off " <> id) do
    :ok = HoodrideWeb.UserSocket.cut_off(String.to_integer(id))
    "ok"
  end

  defp server("delete_user " <> id) do
    :ok = Hoodride.AccountDeletion.delete(String.to_integer(id))
    "ok"
  end

  # the approvals setting, as an admin's Save would (adminpaging: People's
  # Take back approval shows only while approvals are on — round B5)
  defp server("approvals_mode " <> mode) do
    :ok = Hoodride.Approvals.set_mode(mode, "journey")
    "ok"
  end

  # an account's name changed, as its sign-in would (adminpaging: a person
  # moving across a batch's edge — round 29)
  defp server("rename " <> args) do
    [pid, name] = String.split(args, " ")
    import Ecto.Query

    Hoodride.Repo.update_all(from(u in Hoodride.Accounts.User, where: u.provider_id == ^pid),
      set: [name: name]
    )

    "ok"
  end

  # a Block of a gone account's old id saved on the server, as the app's
  # Block does (chatended3: a slow save landing late — round 20)
  defp server("keep_block " <> ids) do
    [me, old] = ids |> String.split(" ") |> Enum.map(&String.to_integer/1)
    {:kept, _} = Hoodride.Blocks.block_person(me, old)
    "ok"
  end

  # a deleted account's window over: what was kept of it gone, as the daily
  # pass does after 14 days (chatended3 — round 19)
  defp server("forget_deleted " <> id) do
    id = String.to_integer(id)
    import Ecto.Query

    case Hoodride.Repo.one(from(d in "deleted_accounts", where: d.user_id == ^id, select: d.hash)) do
      nil -> :ok
      hash -> Hoodride.Repo.delete_all(from(c in "blocked_codes", where: c.hash == ^hash))
    end

    Hoodride.Repo.delete_all(from(d in "deleted_accounts", where: d.user_id == ^id))
    "ok"
  end

  # the reports about someone dismissed, as an admin does from Reports
  # (adminreport: a page's numbers changed meanwhile — round 19)
  defp server("dismiss " <> id) do
    :ok = Hoodride.Reports.dismiss(String.to_integer(id), "journey")
    "ok"
  end

  # an account's reporting turned off / on again, as an admin does from
  # People (adminreport: owner, 2026-12-12)
  defp server("reports_off " <> id) do
    :ok = Hoodride.Reports.stop_reports(String.to_integer(id), "journey")
    "ok"
  end

  defp server("reports_on " <> id) do
    :ok = Hoodride.Reports.allow_reports(String.to_integer(id), "journey")
    "ok"
  end

  defp server("reject " <> id) do
    :ok = Hoodride.Approvals.reject(String.to_integer(id), nil, "journey")
    "ok"
  end

  # the newest Activity entry at a fixed moment: 2026-12-12 02:30 UTC — the
  # evening of Dec 11 in Los Angeles, whatever the clock now (adminadmins:
  # the dates where the reader is — round 62)
  defp server("admin_fixed_moment") do
    import Ecto.Query
    newest = Hoodride.Repo.one(from(a in "admin_actions", select: max(a.id)))
    at = DateTime.to_unix(~U[2026-12-12 02:30:00Z])

    {1, _} =
      Hoodride.Repo.update_all(from(a in "admin_actions", where: a.id == ^newest), set: [at: at])

    "ok"
  end

  # every open admin session's Google confirmation made older than the
  # sudo window (adminadmins.mjs: Remove after 10 minutes)
  defp server("admin_stale") do
    old = System.os_time(:second) - div(Hoodride.Limits.admin_sudo_ms(), 1000) - 60

    Hoodride.Repo.query!("UPDATE admin_sessions SET opened_at = ?1", [old])

    "ok"
  end

  # (wizard part 2 — adminupdate) updates set up in a folder of its own:
  # this version installed from a release, GitHub's newest a newer one, no
  # run yet. The updater itself never runs here (test/deploy/update_cases.sh
  # runs it): the journey writes its status file as it would
  defp server("update_setup") do
    dir = Path.join(System.tmp_dir!(), "hoodride_journey_update")
    File.rm_rf!(dir)
    File.mkdir_p!(Path.join(dir, "state"))
    File.mkdir_p!(Path.join(dir, "app"))
    File.write!(Path.join(dir, "RELEASE"), Hoodride.Updates.running() <> "\n")

    Application.put_env(:hoodride, :updates,
      request: Path.join(dir, "app/update-request"),
      status: Path.join(dir, "state/status"),
      release: Path.join(dir, "RELEASE")
    )

    Application.put_env(:hoodride, :update_req,
      plug: fn conn -> Req.Test.json(conn, %{"tag_name" => "v2099.1.0"}) end
    )

    Hoodride.Updates.forget_check()
    "ok"
  end

  # (round P2) every admin session ended — idle or over its time, as during
  # a long update (a restart alone no longer does: owner, 2026-12-29)
  defp server("admin_signout_all") do
    Hoodride.Repo.query!("DELETE FROM admin_sessions")
    "ok"
  end

  # (signinrace, adminsigninrace) the next answer of `path`, finished — its
  # cookie decided — held on the server just before it's sent (Plug.Telemetry's
  # stop event: the request's own process, waiting) until "let_answer_go"
  defp server("hold_answer " <> path) do
    held = :atomics.new(2, [])
    Process.put(:held_answer, held)
    name = "journeys-hold-#{System.unique_integer([:positive])}"
    :ok = :telemetry.attach(name, [:phoenix, :endpoint, :stop], &__MODULE__.hold/4, {held, path})

    on_exit(fn ->
      :telemetry.detach(name)
      :atomics.put(held, 2, 1)
    end)

    "ok"
  end

  defp server("answer_held"),
    do: if(:atomics.get(Process.get(:held_answer), 1) == 1, do: "yes", else: "no")

  defp server("let_answer_go") do
    :atomics.put(Process.get(:held_answer), 2, 1)
    "ok"
  end

  # (adminupdate) the last check made to be that many seconds ago, and what
  # GitHub answers from now on
  defp server("update_checked_ago " <> args) do
    [ago, version] = String.split(args)
    {result, _} = Hoodride.Updates.last_check()
    at = System.os_time(:second) - String.to_integer(ago)
    result = if ago == "0", do: {:ok, version}, else: result
    :ets.insert(:hoodride_update_check, {:last, result, at})

    Application.put_env(:hoodride, :update_req,
      plug: fn conn -> Req.Test.json(conn, %{"tag_name" => "v" <> version}) end
    )

    "ok"
  end

  # the Update button's request there? (taken away, as the updater does)
  defp server("update_requested") do
    path = Keyword.fetch!(Application.fetch_env!(:hoodride, :updates), :request)
    if File.exists?(path), do: File.rm!(path) && "yes", else: "no"
  end

  # (round P11) no update has ever run here: no status file at all
  defp server("update_status_none") do
    path = Keyword.fetch!(Application.fetch_env!(:hoodride, :updates), :status)
    File.rm(path)
    "ok"
  end

  # the updater's status file, as it writes it: "update_status ID STATE STEP"
  defp server("update_status " <> args) do
    [id, state, step] = String.split(args, " ")
    path = Keyword.fetch!(Application.fetch_env!(:hoodride, :updates), :status)

    File.write!(
      path,
      "id=#{id}\nstate=#{state}\nstep=#{step}\nfrom=#{Hoodride.Updates.running()}\nto=2099.1.0\nat=1\n"
    )

    "ok"
  end

  # how many times the currency was saved (adminnewversion: once per Save)
  defp server("currency_saves") do
    %{rows: [[n]]} =
      Hoodride.Repo.query!(
        "SELECT COUNT(*) FROM admin_actions WHERE action = 'setting' AND note = 'currency'"
      )

    "#{n}"
  end

  # the app updated while an admin page is open: the running build's name
  # (adminnewversion — owner, 2026-12-31); "-": the real one again
  defp server("admin_build " <> name) do
    if name == "-",
      do: Application.delete_env(:hoodride, :admin_build),
      else: Application.put_env(:hoodride, :admin_build, name)

    "ok"
  end

  # …and a clean start: no admins, no links, the settings as installed
  defp server("admin_reset") do
    Application.delete_env(:hoodride, :admin_build)
    update_teardown()
    setup_teardown()
    Hoodride.Repo.query!("DELETE FROM admins")
    Hoodride.Repo.query!("DELETE FROM admin_claims")
    Hoodride.Repo.query!("DELETE FROM admin_actions")
    Hoodride.Repo.query!("DELETE FROM admin_sessions")
    Hoodride.Repo.query!("DELETE FROM bans")
    Hoodride.Repo.query!("DELETE FROM reports")
    Hoodride.Repo.query!("DELETE FROM appeals")

    Hoodride.Repo.query!(
      "UPDATE users SET banned_at = NULL, ban_reason = NULL, banned_by = NULL, " <>
        "applied_at = NULL, approved_at = NULL, approved_by = NULL, rejected_at = NULL, reject_reason = NULL, " <>
        "undo_rejected_at = NULL, undo_reject_reason = NULL"
    )

    Hoodride.Repo.query!("DELETE FROM settings")
    Hoodride.Admin.forget_settings()
    File.rm_rf!(Hoodride.BrandFiles.dir())
    "ok"
  end

  # (store and forward, 4b) how many of `from`'s messages still wait on the
  # server for `to` — not yet on their phone
  defp server("waiting " <> ids) do
    [to, from] = ids |> String.split() |> Enum.map(&String.to_integer/1)
    Integer.to_string(length(Hoodride.Chat.waiting_for(to, from)))
  end

  # `from` writes `to` until the waiting box is full (20, or 6 KB): how many
  # went
  defp server("fill_box " <> ids) do
    [from, to] = ids |> String.split() |> Enum.map(&String.to_integer/1)
    sender = Hoodride.Accounts.get_user(from)

    n =
      Enum.reduce_while(1..(Hoodride.Limits.chat_history() + 1), 0, fn i, n ->
        case Hoodride.Chat.send_message(sender, to, "box#{i}") do
          {:ok, _} -> {:cont, n + 1}
          {:error, :full} -> {:halt, n}
        end
      end)

    Integer.to_string(n)
  end

  # a restart, as chats see it: every chat gone at once, nobody told (the
  # server's memory starts empty)
  defp server("chats_vanish") do
    for t <- [
          :chat_conversations,
          :chat_messages,
          :chat_by_user,
          :chat_spots,
          :chat_started,
          :chat_since,
          :chat_newest
        ],
        do: :ets.delete_all_objects(t)

    Hoodride.Chat.recount_waiting()

    "ok"
  end

  # these two's conversation is deleted (as when one of them has gone) —
  # both are told, as by the sweeper
  defp server("close_chat " <> ids) do
    [a, b] = ids |> String.split() |> Enum.map(&String.to_integer/1)
    Hoodride.Chat.delete_conversation(Hoodride.Chat.pair_key(a, b))
    "ok"
  end

  # someone new and this person share a conversation with no message in it
  # yet (as a ride opens one)
  defp server("quiet_chat " <> id) do
    {:ok, quiet} =
      Hoodride.Accounts.upsert_oauth_user(%{
        provider: "dev",
        provider_id: "BT-Quiet",
        name: "BT-Quiet",
        photo: nil
      })

    :ok = Hoodride.Chat.open(String.to_integer(id), quiet.id)
    "ok"
  end

  # another device of this account: connected (a choice — it takes over
  # from the page open now), but joined to nothing yet. A page loaded AFTER
  # it is newer (Hoodride.SessionStamp). Lives until the journey ends.
  defp server("older_device " <> id) do
    user = String.to_integer(id)
    test = self()

    pid =
      spawn_link(fn ->
        {:ok, socket} =
          Phoenix.ChannelTest.connect(HoodrideWeb.UserSocket, %{"takeover" => "true"},
            connect_info: %{session: Hoodride.TestHelpers.session_for(user)},
            test_process: test
          )

        send(test, {:older_device, :connected})
        older_device(socket)
      end)

    receive do
      {:older_device, :connected} ->
        Process.put(:older_device, pid)
        "ok"
    after
      5_000 -> "the other device didn't connect"
    end
  end

  # …its join of `topic` arriving now (late): "ok" only if it is REFUSED as
  # the older device ("opened on another device")
  defp server("older_device_refused " <> topic) do
    send(Process.get(:older_device), {:join, topic, self()})

    receive do
      {:older_device, "refused session_moved"} -> "ok"
      {:older_device, other} -> "the older device's join was not refused: #{other}"
    after
      5_000 -> "no answer"
    end
  end

  # as if this account signed out on another device ("Sign out" is on all
  # devices: every sign-in deleted, every connection told — as the app's
  # own sign-out, HoodrideWeb.AuthController.logout)
  defp server("sign_out_everywhere " <> id) do
    user = String.to_integer(id)
    :ok = Hoodride.Accounts.mark_logged_out(user)
    HoodrideWeb.Endpoint.broadcast("user_socket:#{user}", "disconnect", %{})
    "ok"
  end

  # as if `days` had passed since every sign-in of this account was made
  # (and its real sign-in), in memory and the database
  defp server("age_sign_ins " <> args) do
    [id, days] = String.split(args)
    {user, ms} = {String.to_integer(id), String.to_integer(days) * 86_400_000}

    for {h, ^user, ins, auth} <- :ets.tab2list(:session_tokens) do
      :ets.insert(:session_tokens, {h, user, ins - ms, auth - ms})
    end

    Hoodride.Repo.query!(
      "UPDATE user_tokens SET inserted_at = inserted_at - ?, authenticated_at = authenticated_at - ? WHERE user_id = ?",
      [ms, ms, user]
    )

    "ok"
  end

  # a rider's open request as if sent an hour ago (no timer since
  # 2026-12-04: its age alone must end nothing — requestnoexpiry)
  defp server("age_request " <> id) do
    rider = String.to_integer(id)

    for {^rider, driver, _ts} <- :ets.lookup(:ride_requests, rider) do
      :ets.insert(:ride_requests, {rider, driver, System.monotonic_time(:second) - 3600})
    end

    "ok"
  end

  # a rider's open request's block, as if shared an hour ago (the request
  # itself untouched — requestdetails: a reload shows its real age)
  defp server("age_spot " <> id) do
    rider = String.to_integer(id)

    for {^rider, driver, ts, spot, at} <- :ets.lookup(:request_spots, rider) do
      :ets.insert(:request_spots, {rider, driver, ts, spot, at - 3_600_000})
    end

    "ok"
  end

  # someone not connected, as if gone an hour (past the presence grace)
  defp server("gone_long " <> id) do
    user = String.to_integer(id)

    if Hoodride.Geo.connected?(user),
      do: "still connected",
      else:
        (
          :ets.insert(:geo_presence, {user, :grace, System.monotonic_time(:second) - 3600})
          "ok"
        )
  end

  # one sweeper pass now (it runs every minute on its own)
  defp server("sweep") do
    Hoodride.Sweeper.sweep_now()
    "ok"
  end

  # "ok" once at least one request was refused as coming from another site
  defp server("cross_site_refused") do
    case :counters.get(Process.get(:cross_site_refused), 1) do
      0 -> "nothing was refused as coming from another site"
      _ -> "ok"
    end
  end

  defp server(other), do: "unknown request: #{other}"

  defp update_teardown do
    Application.delete_env(:hoodride, :updates)
    Application.delete_env(:hoodride, :update_req)
    Hoodride.Updates.forget_check()
    File.rm_rf!(Path.join(System.tmp_dir!(), "hoodride_journey_update"))
  end

  defp memory_fine do
    Hoodride.Admission.reset()
    Application.delete_env(:hoodride, :busy_retry_min_ms)
    Application.delete_env(:hoodride, :busy_retry_max_ms)
  end

  defp turnstile_off do
    for k <- [
          :turnstile_site_key,
          :turnstile_secret,
          :turnstile_req,
          :turnstile_retry_ms,
          :google_client_id,
          :google_client_secret
        ],
        do: Application.delete_env(:hoodride, k)
  end

  defp older_device(socket) do
    receive do
      {:join, topic, from} ->
        result =
          case Phoenix.ChannelTest.join(socket, topic, %{}) do
            {:ok, _reply, _chan} -> "joined"
            {:error, %{reason: reason}} -> "refused " <> reason
          end

        send(from, {:older_device, result})
        older_device(socket)
    end
  end
end
