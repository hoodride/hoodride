defmodule HoodrideWeb.UserSocket do
  @moduledoc """
  The one websocket of an app. ONE SOCKET PER ACCOUNT, newest wins.

  A socket and its channels are separate in Phoenix: a client can connect
  and never join anything, and newest-wins used to act only on a user
  channel JOIN — so sockets that never joined one (idle, or a script's)
  piled up without limit, kept alive by heartbeats. Now, at connect:

    1. the user's CONNECT budget (Hoodride.RateBudget) is checked first: a
       connect loop isn't free (auth each — a database read when the
       person's sign-ins aren't in memory), and a refused
       connect kicks no one. Phoenix's client retries with backoff.
    2. every OLDER socket of the account is replaced. One that holds a user
       channel (a real tab) gets the hand-over: its channel pushes
       `session_moved` (the app stops auto-reconnecting and offers "Use
       here") and then closes its own socket — one process does both, so
       the message always lands first and two tabs never kick each other
       in a loop. One without a user channel can't be told anything: it's
       closed directly.
    3. WHO gets in at all (Hoodride.SessionStamp — the device you chose
       last wins): a connect that is a CHOICE (`takeover=true`: a page
       load, a refresh, "Use here") gets a new stamp and takes over. An
       AUTOMATIC reconnect carries its tab's `stamp` and takes over only
       if no higher stamp is known; otherwise the socket is accepted but
       MOVED: it kicks no one, every join is refused with `session_moved`
       (HoodrideWeb.SessionGate) and it is closed. A connect with neither
       param (an old cached app, a script) is a choice — as before.
    4. a JOIN DEADLINE: a socket that hasn't joined its user channel within
       10 s is closed. The real app joins within milliseconds; Socket.IO
       does the same by default (its connectTimeout is cleared only by a
       namespace join), and 5–10 s is the usual convention for "identify
       or be closed". It also settles two tabs loading at the same instant
       (the one closed before joining reconnects; the other gets the
       ordinary hand-over).

  Older sockets are found through Phoenix's own per-socket topic: every
  socket's process subscribes to `id/1` ("user_socket:<id>") — the
  documented way to reach "all sockets of a user" — and connect/3 runs
  BEFORE the new socket subscribes, so the topic lists exactly the old ones.
  """
  # connects at debug, not info (as joins: HoodrideWeb.channel/0) — a line per
  # connect let a burst push the logger into drop mode, losing its errors
  use Phoenix.Socket, log: :debug

  alias Hoodride.{RateBudget, SessionStamp}
  alias HoodrideWeb.Auth

  channel "world", HoodrideWeb.WorldChannel
  channel "user:*", HoodrideWeb.UserChannel
  channel "ride:*", HoodrideWeb.RideChannel

  # a page load or reconnect is one connect; a phone on flaky Wi-Fi
  # reconnects at most ~10 times a minute (the client backs off): 21 at
  # once, then one every 3 s
  @connects_per_minute Hoodride.Limits.connects_per_minute()
  @connects_burst Hoodride.Limits.connects_burst()

  # the latest connect of each user and its deadline token
  @slots :socket_slots

  def init_table do
    Hoodride.ETS.new(@slots, [:named_table, :public, :set])
    :ok
  end

  # WHO, decided by HoodrideWeb.Auth the same way on every path (a token
  # issued before the account's last sign-out, or a session past its 30
  # days, is refused):
  #   * the app: its token in the WebSocket protocol header (`auth_token`) —
  #     not the URL, so never in a proxy's access log;
  #   * scripts: `?token=` in the URL (filtered from Phoenix's logs);
  #   * tests: a session (a browser never has one here — Phoenix gives a
  #     socket the session only with a CSRF token, which our page lacks).
  @impl true
  def connect(params, socket, connect_info) do
    case user_of(params, connect_info) do
      nil -> failed_attempt(connect_info)
      # the database couldn't say (SessionTokens): refused for now, not
      # counted as a failure — the app tries again with its usual wait
      :unavailable -> :error
      # a pass from before the approvals check changed (HoodrideWeb.Auth.
      # token_user/1): refused, not counted — the app fetches a new one
      :stale -> :error
      user -> authorize(socket, user, params)
    end
  end

  # THE TOKEN FIRST, then PER ADDRESS ONLY FOR FAILURES (OWASP's WebSocket
  # guidance: per-user limits, per-IP only "where user identification isn't
  # available"). Checking a token is a signature — a forged one goes no
  # further — then memory, or for someone not in memory one indexed read
  # (HoodrideWeb.Auth, Hoodride.SessionTokens). A signed-in person
  # connects on their account's own budget (authorize/3); only attempts that
  # fail count against the address. Every attempt used to: junk from one
  # person on a café's Wi-Fi drained the address and locked every signed-in
  # person there out (review 2026-11-14; LoginLockdownTest). Over its
  # failures the address is refused as "rate_limited" — a counter more than
  # a shield (a refusal costs what a failure does); real flood control is
  # Cloudflare's, at the edge. IPv6 per /64. `config :hoodride, :ws_budget`
  # (nil = off: dev, the monster is one address).
  defp failed_attempt(connect_info) do
    case handshake_budget(connect_info) do
      :ok -> :error
      :deny -> {:error, :rate_limited}
    end
  end

  defp handshake_budget(%{peer_data: %{address: peer}} = connect_info) do
    case Hoodride.Limits.budget(:ws_budget) do
      nil ->
        :ok

      limits ->
        ip =
          HoodrideWeb.ClientIp.from_headers(
            peer,
            Map.get(connect_info, :x_headers, []),
            Application.get_env(:hoodride, :trusted_proxies, [])
          )

        key = {:ws, HoodrideWeb.ClientIp.budget_key(ip)}

        case RateBudget.spend(key, :ws, limits[:per_minute], limits[:burst]) do
          {:ok, _} -> :ok
          {:deny, _} -> :deny
        end
    end
  end

  # no peer data: a test calling connect/3 directly, never a real transport
  defp handshake_budget(_connect_info), do: :ok

  defp user_of(params, connect_info) do
    case connect_info do
      %{auth_token: token} when is_binary(token) ->
        Auth.token_user(token)

      _ when is_map_key(params, "token") ->
        Auth.token_user(params["token"])

      # (a banned session, or one told to wait for approval while
      # Everyone stands: no connection this way either — the pass route
      # checks it at /api/socket_token. Review round 2)
      %{session: session} when is_map(session) ->
        if gated?(session), do: nil, else: session |> Auth.session_user() |> may_connect(session)

      _ ->
        nil
    end
  end

  # Everyone, and this session not checked approved for this generation of
  # checks: the account read, as the pass route does (/api/socket_token) —
  # approved, an admin, or in a ride connects; a session never marked
  # waiting (an admin's, then removed) came in unchecked: review round 14
  defp may_connect(nil, _session), do: nil
  # (the database not answering: as before — connect/3 refuses quietly; round 15)
  defp may_connect(:unavailable, _session), do: :unavailable

  defp may_connect(user, session) do
    epoch_ok = Map.get(session, "approval_ok") || Map.get(session, :approval_ok)

    if Hoodride.Approvals.mode() != "everyone" or epoch_ok == Hoodride.Approvals.epoch() or
         approved_now?(user.id),
       do: user,
       else: nil
  end

  defp approved_now?(id) do
    case Hoodride.Accounts.get_user(id) do
      nil -> false
      acct -> Hoodride.Approvals.approved?(acct) or Hoodride.Rides.ride_id_of_user(id) != nil
    end
  rescue
    # (the database not answering: refused — the app tries again)
    e -> if Hoodride.Repo.down?(e), do: false, else: reraise(e, __STACKTRACE__)
  end

  # sobelow_skip ["DOS.StringToAtom"]
  defp gated?(session) do
    mark = &(Map.get(session, &1) || Map.get(session, String.to_atom(&1)))

    mark.("banned") == true or
      (mark.("approval_pending") == true and Hoodride.Approvals.mode() == "everyone")
  end

  defp authorize(socket, user, params) do
    with {:ok, _} <- RateBudget.spend(user.id, :connect, @connects_per_minute, @connects_burst) do
      socket =
        socket
        |> assign(:user_id, user.id)
        |> assign(:user, %{id: user.id, name: user.name, photo: user.photo})
        # the sign-in this connection belongs to: every join checks it is
        # still there (HoodrideWeb.SessionGate) — a connect made while a
        # sign-out ran can't keep going
        |> assign(:token_hash, token_hash(user))

      # memory short (Hoodride.Admission): someone NEW is told "busy" at
      # every join (HoodrideWeb.SessionGate) and closed — never registered,
      # so never counted, nor fencing the account's other device. Decided
      # here, once per connection: a refused connect can't say why (the
      # browser hides it), a join can
      # (one that never joins — a script — is closed after the usual
      # deadline, as a moved one)
      if Hoodride.Admission.refuse?(user.id) do
        Process.send_after(self(), disconnect(user.id), join_deadline_ms())
        {:ok, assign(socket, :busy, true)}
      else
        {:ok, admit(socket, user.id, choice?(params), stamp(params))}
      end
    else
      {:deny, _} -> {:error, :rate_limited}
    end
  end

  defp token_hash(%{token_hash: hash}), do: hash
  defp token_hash(%{token: %{hash: hash}}), do: hash

  # who gets in (Hoodride.SessionStamp). Runs in the process that becomes
  # this socket's transport, so the stamp registered here lives exactly as
  # long as the connection.
  defp admit(socket, user_id, choice?, stamp) do
    live = for {_pid, s} <- Registry.lookup(Hoodride.SocketStamps, user_id), do: s

    case SessionStamp.decide(choice?, stamp, SessionStamp.highest(user_id), live) do
      :take_over ->
        # (the stamp counts from the JOIN — HoodrideWeb.UserChannel: a
        # connect that never opens must not fence the other device out)
        stamp = if choice?, do: SessionStamp.issue(), else: stamp
        close_strays(user_id)
        {:ok, _} = Registry.register(Hoodride.SocketStamps, user_id, stamp)
        start_join_deadline(user_id)
        assign(socket, :stamp, stamp)

      :moved ->
        # every join refuses it (HoodrideWeb.SessionGate); one that never
        # joins is closed after the usual deadline
        Process.send_after(self(), disconnect(user_id), join_deadline_ms())
        assign(socket, :moved, true)
    end
  end

  # neither param: an older app or a script — a choice, as before
  defp choice?(%{"takeover" => "true"}), do: true

  defp choice?(params) when is_map_key(params, "takeover") or is_map_key(params, "stamp"),
    do: false

  defp choice?(_params), do: true

  # a stamp this server could have issued, or nil
  defp stamp(%{"stamp" => s}) when is_binary(s) and byte_size(s) <= 20 do
    case Integer.parse(s) do
      {n, ""} when n > 0 -> if n <= SessionStamp.latest(), do: n
      _ -> nil
    end
  end

  defp stamp(_params), do: nil

  defp disconnect(user_id),
    do: %Phoenix.Socket.Broadcast{topic: socket_topic(user_id), event: "disconnect", payload: %{}}

  @impl true
  def id(socket), do: socket_topic(socket.assigns.user_id)

  defp socket_topic(user_id), do: "user_socket:#{user_id}"

  @doc """
  The account cut off — banned, deleted, signed out, or no longer allowed
  by the approvals setting: every connection of theirs TOLD, then closed
  (next batch, owner OK 2026-12-20). A device in use (its user channel
  joined) gets "access_changed" and is then closed by its own channel —
  one sender, so the word always arrives before the close; the app asks at
  once whether it may still connect and shows its screen in seconds (it
  used to retry a fresh pass and wait up to a minute: app.js onError).
  Standard: the server says why it closes; a client never reconnects on a
  pass it was told is stale. A socket that never joined one: closed, as
  before. And every connection there at the cut that is still open
  Limits.cut_off_close_ms later is closed then (review round N1: a device
  JOINING as the cut came — its channel subscribed only once join/3
  returned — missed the word and stayed open); one made after the cut — a
  device still signed in, reconnecting — is left alone.
  """
  def cut_off(user_id) do
    topic = socket_topic(user_id)
    there = for {pid, _} <- Registry.lookup(Hoodride.PubSub, topic), do: pid
    HoodrideWeb.Endpoint.broadcast("user:#{user_id}", "access_changed", %{})
    close_strays(user_id)

    # (no connection at the cut — approvals turned on stops thousands, most
    # not connected: no timer for nothing — review round N2)
    if there != [] do
      # (tests: told when the backstop is set)
      if hook = Application.get_env(:hoodride, :cut_off_hook), do: hook.()

      {:ok, _} =
        :timer.apply_after(Hoodride.Limits.cut_off_close_ms(), __MODULE__, :close_still_open, [
          topic,
          there
        ])
    end

    :ok
  end

  @doc false
  # (cut_off/1's backstop: the connections there at the cut, still open)
  def close_still_open(topic, pids) do
    for pid <- pids,
        Process.alive?(pid),
        do: send(pid, %Phoenix.Socket.Broadcast{topic: topic, event: "disconnect", payload: %{}})

    :ok
  end

  # Close the account's older sockets that never joined a user channel
  # (idle, or a script's). One that DID join — a device in use — is left
  # alone here: it is handed over when this socket joins (UserChannel
  # hand_over). Phoenix runs connect/3 before it checks the upgrade request
  # is complete, so a request a broken proxy stripped gets this far and then
  # fails: kicking the other device here made a "Use here" ping-pong
  # between your own devices (parked 2026-11-14, fixed in the same batch).
  defp close_strays(user_id) do
    topic = socket_topic(user_id)
    olds = for {pid, _} <- Registry.lookup(Hoodride.PubSub, topic), do: pid

    joined =
      for {_chan, transport} <- Registry.lookup(Hoodride.UserChannels, user_id), do: transport

    for transport <- olds -- joined do
      send(transport, %Phoenix.Socket.Broadcast{topic: topic, event: "disconnect", payload: %{}})
    end

    :ok
  end

  # Only the LATEST connect's deadline counts: a newer connect replaced this
  # socket (and overwrote the token). When it fires and the account still
  # has no user channel, its socket is closed.
  defp start_join_deadline(user_id) do
    token = make_ref()
    :ets.insert(@slots, {user_id, token})

    {:ok, _} =
      :timer.apply_after(join_deadline_ms(), __MODULE__, :enforce_join_deadline, [user_id, token])

    :ok
  end

  @doc false
  # (`registry` only so a test can stand in a stopped one)
  def enforce_join_deadline(user_id, token, registry \\ Hoodride.UserChannels) do
    latest? = :ets.select_delete(@slots, [{{user_id, token}, [], [true]}]) == 1

    # a deploy: the server is stopping and the user-channel registry has
    # already shut down (its table is gone) — nothing left to enforce. Those
    # deadlines used to crash ("unknown registry"): 124 errors in one second
    # of a 4,000-person deploy, burying any real one.
    if latest? and :ets.whereis(registry) != :undefined and
         Registry.lookup(registry, user_id) == [] do
      HoodrideWeb.Endpoint.broadcast(socket_topic(user_id), "disconnect", %{})
    end

    :ok
  end

  defp join_deadline_ms, do: Application.get_env(:hoodride, :join_deadline_ms, 10_000)
end
