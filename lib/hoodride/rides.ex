defmodule Hoodride.Rides do
  @moduledoc """
  One GenServer per active ride: its mailbox serializes every decision
  (no races), its death is the data's deletion (no cleanup).
  """

  def init_tables do
    Hoodride.ETS.new(:rides_by_user, [:named_table, :public, :set])
    :ok
  end

  @doc """
  Starts the pair's ride: `{:ok, id}` or `{:error, reason}`. `still_signed_in`
  (the accepting connection's own sign-in check — UserChannel) is asked once
  the seats are the ride's, before anyone is told: signed out meanwhile →
  `{:error, :signed_out}`, no ride. The sign-out looks for a ride AFTER it
  signs out (after_sign_out/1): whichever is second sees the other (A1).
  """
  # `trip`: the accepted request's details (Hoodride.RequestDetails), or nil
  def start_ride(rider_id, driver_id, still_signed_in \\ fn -> true end, trip \\ nil) do
    # The seats FIRST, claimed in the name of this caller (the driver's
    # connection): {user, {:pending, caller, rider, driver}} — atomically, both or
    # neither, so the same driver accepting two riders on two sockets gets
    # one ride. (2026-11-18, the sweeper reviews.) They used to be a bare
    # :pending: this caller ending before the ride's process existed left
    # both "in a ride" with no ride until a restart — nothing said whose
    # they were. Now: that caller gone while its seats are still starting
    # and no ride is working on the start (Ride.starting_for?/1), the
    # Sweeper frees them and tells the rider their request was declined; a
    # ride already in its start-up finishes or cleans up by itself (its
    # terminate/2); the caller alive: never touched. The ride takes the
    # seats over only if they're STILL this start's (Ride.start/7) — never
    # seats freed and claimed by another start since.
    claim = {:pending, self(), rider_id, driver_id}

    if :ets.insert_new(:rides_by_user, [{rider_id, claim}, {driver_id, claim}]) do
      # a claimed seat (even starting) means "in a ride": no more map for either
      Hoodride.Roles.changed(rider_id)
      Hoodride.Roles.changed(driver_id)
      # random: a counter ("r4675") told both people how many rides the
      # whole server had started (leftovers review, 2026-11-13)
      id = "r" <> Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)

      # the supervisor only STARTS the process (instant); the start-up — both
      # name lookups in the database, the announcements — runs in the ride,
      # this caller waiting for it. Run by the supervisor itself, it made
      # every ride start in the city wait in one line: one start stuck on a
      # slow database held up every other driver's Accept.
      with {:ok, pid} <-
             start_child(%{
               id: id,
               rider: rider_id,
               driver: driver_id,
               starter: self(),
               still_signed_in: still_signed_in,
               # (never printed, even in a crash before it starts)
               trip: Hoodride.Rides.Hidden.wrap(trip)
             }),
           :ok <- begin(pid) do
        # (the admin's daily number — Hoodride.Stats; never holds a ride up:
        # its own process — a write waiting on a busy database held the
        # driver's Accept answer up to 5 s: round 8)
        # (a bare process: nothing it needs can be down — a supervisor
        # gone made the start itself crash: round 8)
        # (tests: counted in place — a count left running landed in the
        # next test's empty table: round 9)
        if Application.get_env(:hoodride, :count_ride_inline, false),
          do: Hoodride.Stats.count_ride(),
          else: spawn_count(Application.get_env(:hoodride, :stats_write))

        {:ok, id}
      else
        error ->
          # only THIS start's rows — still starting, or listed as this ride
          # (undone after its look): never a newer ride's that took the seat
          for uid <- [rider_id, driver_id] do
            :ets.delete_object(:rides_by_user, {uid, claim})
            :ets.delete_object(:rides_by_user, {uid, id})
          end

          Hoodride.Roles.changed(rider_id)
          Hoodride.Roles.changed(driver_id)
          error
      end
    else
      {:error, :busy}
    end
  end

  # (the count's way of writing read HERE, before the spawn — read in the
  # spawned process, a test's stand-in could be gone by then and the real
  # write land in the next test: round 10)
  defp spawn_count(nil), do: spawn(fn -> Hoodride.Stats.count_ride() end)
  defp spawn_count(write), do: spawn(fn -> Hoodride.Stats.count_ride(write) end)

  @doc """
  A start abandoned — its caller (the accepting driver's connection) gone
  before the ride began, the request already taken: the rider is told it
  was declined, so they can ask someone else (it used to wait on "asking…"
  until a reload: independent review, 2026-11-18). Said ONLY by whoever
  actually freed the rider's starting seat — never twice.
  """
  def abandoned_start(rider_id, driver_id),
    do: Hoodride.Requests.declined_by(rider_id, driver_id)

  # the ride's process, started — or an error if the rides' supervisor can't
  # be reached (restarting): it used to EXIT here, crashing the driver's
  # connection with both seats still claimed — both "in a ride" with no ride
  # until the server restarted (crash review 2026-11-14; RestartGapsTest)
  defp start_child(args) do
    DynamicSupervisor.start_child(Hoodride.Rides.Supervisor, {Hoodride.Rides.Ride, args})
  catch
    :exit, reason -> {:error, {:start_failed, reason}}
  end

  # the ride's start-up, waited for (no limit, as the supervisor's start was:
  # each lookup ends on its own — a database that can't answer reads
  # "unavailable"). A start-up that crashes or stops: an error, the seats freed
  defp begin(pid) do
    GenServer.call(pid, :begin, :infinity)
  catch
    :exit, reason -> {:error, {:start_failed, reason}}
  end

  def get(id), do: call(id, :get_state) |> wrap_get()

  @doc """
  Whether ride `id`'s process exists — never asking it anything, so a ride
  slow to answer (busy on a slow database) never reads as gone. Cleanup's
  test for an orphaned seat: asking took "no answer in 5 s" for "gone" and
  ended live rides.
  """
  def alive?(id) do
    # (a process just ended is still listed for a moment — the registry
    # removes it a little later: alive means listed AND running)
    case Registry.lookup(Hoodride.Rides.Registry, id) do
      [{pid, _}] -> Process.alive?(pid)
      [] -> false
    end
  end

  # (a half-started ride's {:error, :starting} too: never read as a ride)
  defp wrap_get({:error, _} = error), do: error
  defp wrap_get(state), do: {:ok, state}

  def ride_id_of_user(user_id) do
    case :ets.lookup(:rides_by_user, user_id) do
      [{_, ride_id}] -> ride_id
      [] -> nil
    end
  end

  @doc "Are `a` and `b` in a ride together now (a started ride, not a pending seat)?"
  def partners?(a, b) do
    ride = ride_id_of_user(a)
    is_binary(ride) and ride == ride_id_of_user(b)
  end

  def set_pin(id, user_id, pin), do: call(id, {:set_pin, user_id, pin})
  def end_ride(id, user_id), do: call(id, {:end_ride, user_id})

  @doc """
  Just signed out (or the account deleted): a ride that started in that same
  moment — past the sign-out's "in a ride?" check — is ended (the partner
  told "ended"), and its own waiting request withdrawn (the driver told).
  Called AFTER the sign-in is gone (A1). A ride still starting isn't ended
  here: it looks itself, once its seats are its own (start_ride).
  """
  def after_sign_out(user_id) do
    case ride_id_of_user(user_id) do
      # (waits for a ride busy starting: its own look may end it first — gone)
      id when is_binary(id) -> call(id, {:end_ride, user_id}, 30_000)
      _ -> :ok
    end

    Hoodride.Requests.cancel(user_id)
    :ok
  end

  def arrived(id, user_id), do: call(id, {:arrived, user_id})

  @doc """
  A ride position from `user_id`: kept as their LAST one (for a partner who
  rejoins — `peer_position/2`) and stamped as activity. Synchronous, so the
  channel stores BEFORE it forwards: a joiner is never handed a position
  older than one already sent past it. `:ok`, or `{:error, :gone}`.
  """
  def position(id, user_id, %{lat: _, lng: _} = pos), do: call(id, {:position, user_id, pos})

  @doc """
  The PARTNER's last position for `user_id` in ride `id` — `%{from, lat, lng,
  age_ms}` — or nil (none yet, not in this ride, or the ride is gone).
  """
  def peer_position(id, user_id) do
    case call(id, {:peer_position, user_id}) do
      %{} = p -> p
      _ -> nil
    end
  end

  # a ride that's there but didn't answer in time is BUSY, not gone: read as
  # gone, a phone rejoining closed a ride that went on (Hoodride.RideBusyTest)
  defp call(id, msg, timeout \\ nil) do
    timeout = timeout || Application.get_env(:hoodride, :ride_call_timeout, 5_000)

    case Registry.lookup(Hoodride.Rides.Registry, id) do
      [{pid, _}] ->
        # the process can die between lookup and call — that's still "gone"
        try do
          GenServer.call(pid, msg, timeout)
        catch
          :exit, {:timeout, _} ->
            if Process.alive?(pid), do: {:error, :busy}, else: {:error, :gone}

          :exit, _ ->
            {:error, :gone}
        end

      [] ->
        {:error, :gone}
    end
  end
end

defmodule Hoodride.Rides.Positions do
  @moduledoc """
  Each person's last ride position, user_id => {lat, lng, at_ms}, in a
  wrapper that never prints. A crash report shows a callback's arguments —
  the WHOLE state — when no clause matches (format_status can't reach the
  stack trace, and the sensitive flag didn't hide it: tested). Wrapped, any
  inspect of the state — a stack trace, :sys.get_state, a debugger — shows
  `#Positions<redacted>` (the Erlang Ecosystem Foundation's advice: wrap
  secrets so introspection can't read them).
  """
  defstruct map: %{}

  defimpl Inspect do
    def inspect(_positions, _opts), do: "#Positions<redacted>"
  end
end

defmodule Hoodride.Rides.Ride do
  @moduledoc "A living ride. Born at accept, dies at end — the death IS the deletion."
  use GenServer, restart: :temporary
  require Logger

  @abandoned_after div(Hoodride.Limits.ride_abandoned_ms(), 1000)
  @check_every 60_000

  def start_link(args) do
    GenServer.start_link(__MODULE__, args, name: via(args.id))
  end

  defp via(id), do: {:via, Registry, {Hoodride.Rides.Registry, id}}

  alias Hoodride.Rides.Positions

  # Nothing here (the supervisor waits on init — every ride start in the
  # city does): the start-up is :begin, asked by start_ride right after.
  # Its starter is watched until then: dying in between, it would leave
  # this ride half-started forever (handle_info :DOWN below)
  @impl true
  def init(%{starter: starter} = args) do
    Process.monitor(starter)
    # "a ride is working on this start" — until its start-up is done (the
    # fifth review, 2026-11-18): the Sweeper frees a dead starter's seats
    # only when no ride is; one mid-start-up finishes (or cleans up) itself.
    # (one start per caller at a time — start_ride waits for it)
    case Registry.register(Hoodride.Rides.Registry, {:starting, starter}, nil) do
      {:ok, _} -> :ok
      # (never expected: the Sweeper's protection of this start would lapse)
      _ -> Logger.warning("ride start: couldn't mark the start as in progress")
    end

    {:ok, {:starting, args}}
  end

  @doc false
  # the Sweeper's question: is a ride process working on `starter`'s start?
  def starting_for?(starter),
    do: Registry.lookup(Hoodride.Rides.Registry, {:starting, starter}) != []

  defp peer_of(user_id, seat) do
    case Hoodride.Accounts.profile(user_id) do
      %{} = p -> {person(p, seat), :named}
      nil -> nil
      {:error, :unavailable} -> {%{id: user_id, name: "Neighbor", photo: nil}, :unnamed}
    end
  end

  # the DRIVER's side carries their car — what the rider looks for at
  # pickup ("Gray Honda Civic", or nil); the rider's side never does
  # (ARCHITECTURE.md "Your car")
  defp person(p, :driver),
    do: %{
      id: p.id,
      name: p.name,
      photo: p.photo,
      car: Hoodride.Accounts.car_label(p),
      car_parts: Hoodride.Accounts.car_parts(p),
      payments: Hoodride.Accounts.payments(p)
    }

  defp person(p, :rider), do: %{id: p.id, name: p.name, photo: p.photo}

  @doc """
  The wait before asking for a name the ride started without: the database
  pool's own patience (Hoodride.Accounts.retry_wait_ms/0), doubling, at most
  30 s — each spread ±20% — for as long as the ride lasts.
  """
  def name_retry_ms(attempt) do
    step = min(Hoodride.Accounts.retry_wait_ms() * 2 ** (attempt - 1), 30_000)
    # each within ±20% of its step: rides started together in a database
    # stall never all ask again at once (owner, 2026-11-20: "with jitter?")
    round(step * (0.8 + :rand.uniform() * 0.4))
  end

  defp start(id, rider, driver, starter, peers, unnamed, still_signed_in, trip) do
    now = steady_s()

    # the seats taken over ONLY if they're still this start's claim — each
    # in one step (select_replace): its caller gone, the Sweeper may have
    # freed them meanwhile and another start claimed them; this ride never
    # overwrites that (2026-11-18, the sweeper reviews)
    claim = {:pending, starter, rider, driver}

    took =
      :ets.select_replace(:rides_by_user, [
        {{rider, claim}, [], [{{rider, id}}]},
        {{driver, claim}, [], [{{driver, id}}]}
      ])

    if took == 2,
      do: seated(id, rider, driver, peers, unnamed, still_signed_in, now, trip),
      else: lost_seats(id, rider, driver, starter)
  end

  # a seat no longer this start's: what it did take, given back; the rider
  # told — if nobody else will (the caller gone: its own answer would put the
  # request back; the Sweeper tells the rider when IT frees the rider's seat)
  defp lost_seats(id, rider, driver, starter) do
    rider_taken = :ets.select_delete(:rides_by_user, [{{rider, id}, [], [true]}]) == 1
    :ets.delete_object(:rides_by_user, {driver, id})
    Hoodride.Roles.changed(rider)
    Hoodride.Roles.changed(driver)

    if rider_taken and not Process.alive?(starter),
      do: Hoodride.Rides.abandoned_start(rider, driver)

    # (only once its caller is gone — a trail in the log: the seventh review)
    Logger.warning("ride start: its seats were no longer its claim — given back")
    :lost
  end

  defp seated(id, rider, driver, peers, unnamed, still_signed_in, now, trip) do
    # the seats are this ride's now — THEN: is the accepting sign-in still
    # there? Signed out since its check, its sign-out may have looked for a
    # ride before this (A1): nothing announced, no ride (its terminate/2
    # frees the seats)
    if still_signed_in.(),
      do: started(id, rider, driver, peers, unnamed, now, trip),
      else: :signed_out
  end

  defp started(id, rider, driver, peers, unnamed, now, details) do
    # the accepted request's details, as sent (owner, 2026-12-04): to both,
    # now that the driver said yes — a pickup the rider CHOSE is the ride's
    # 📍 meeting pin; their own spot means their live position, as before
    trip = details && Hoodride.RequestDetails.exact(details)

    pin =
      case trip do
        %{pickup: %{chosen: true, lat: lat, lng: lng}} -> %{lat: lat, lng: lng}
        _ -> nil
      end

    # your ride starting withdraws any outstanding ask you had elsewhere
    # (found by the invariant fuzzer: mutual requests + accept left a live
    # outgoing request from someone already mid-ride) — withdrawn FIRST so
    # your own asks read "cancelled", before the decline sweep below
    Hoodride.Requests.cancel(rider)
    Hoodride.Requests.cancel(driver)
    # the accepted request's index row: the Accept's own clean-up does it
    # after this start — unless its connection died meanwhile (the fourth
    # review); done here too, harmlessly twice
    Hoodride.Requests.taken(rider, driver)
    # BOTH participants leave the browse map entirely — cars AND hands,
    # whichever seat you're in. Mid-ride means unavailable (waiters declined)
    # and invisible (no ghost 🚗 or ✋ from a lost mode-flip survives this).
    # Its answer isn't needed — the request lands either way, and the writer
    # itself keeps anyone in a ride off the map — so a short wait: a ride
    # starts within seconds even when the server is overloaded
    # (GeoWriter.exec)
    t = Application.get_env(:hoodride, :ride_geo_timeout, 1_000)
    Hoodride.Geo.driver_offline(driver, t)
    Hoodride.Geo.driver_offline(rider, t)
    Hoodride.Geo.hand_down(rider, t)
    Hoodride.Geo.hand_down(driver, t)

    # the pair's chat exists from the ride's first moment, BEFORE either app
    # hears ride_started: the first mid-ride message ("I'm the gray Honda")
    # is never a cold contact, and a silent ride stays reachable afterwards
    Hoodride.Chat.open(rider, driver)

    for {uid, role} <- [{rider, "rider"}, {driver, "driver"}] do
      # looked up before anything happened (init): no failure can stop this
      # loop half-way — before, a lookup failing on the SECOND person crashed
      # init after the first was already told "ride started"
      HoodrideWeb.Endpoint.broadcast("user:#{uid}", "ride_started", %{
        ride_id: id,
        role: role,
        peer: Map.fetch!(peers, uid),
        trip: trip,
        pin: pin
      })
    end

    Process.send_after(self(), :check_abandoned, @check_every)
    if unnamed != [], do: Process.send_after(self(), {:name_retry, 1}, name_retry_ms(1))

    # from here on it holds both people's exact positions: no tracing, no
    # reading its message queue, no stack back-traces, left out of crash
    # dumps. Set at the END of start-up — no position exists before — so the
    # start-up itself stays traceable (contact_privacy_test traces it).
    Process.flag(:sensitive, true)

    {:ok,
     %{
       id: id,
       rider: rider,
       driver: driver,
       # (both wrapped: never printed — Hoodride.Rides.Hidden)
       pin: Hoodride.Rides.Hidden.wrap(pin),
       # where from, where to, the note, the amount (nil: no details)
       trip: Hoodride.Rides.Hidden.wrap(trip),
       arrived: false,
       last_rider: now,
       last_driver: now,
       # each person's LAST ride position, for a partner who rejoins. Memory
       # only, gone with this process, never printed (Hoodride.Rides.Positions)
       positions: %Positions{},
       # people shown as "Neighbor" (their lookup failed at the start): the
       # real name follows on the ride channel once the database answers
       unnamed: unnamed,
       # the name lookup under way ({task ref, attempt}), or nil
       lookup: nil
     }}
  end

  @impl true
  def handle_call(
        :begin,
        _from,
        {:starting, %{id: id, rider: rider, driver: driver} = args} = starting
      ) do
    # who's who, FIRST — before anything is cancelled, moved or announced: a
    # partner that doesn't exist stops the ride here, cleanly (its
    # terminate/2 frees the claim). A database that can't answer (overload) shows
    # "Neighbor" instead, so the ride still starts and BOTH are told.
    case {peer_of(rider, :rider), peer_of(driver, :driver)} do
      {{rider_peer, rider_known}, {driver_peer, driver_known}} ->
        # whose name couldn't be looked up: asked again once the ride runs
        unnamed = for {uid, :unnamed} <- [{rider, rider_known}, {driver, driver_known}], do: uid

        peers = %{rider => driver_peer, driver => rider_peer}
        check = Map.get(args, :still_signed_in, fn -> true end)

        trip = Hoodride.Rides.Hidden.unwrap(Map.get(args, :trip))

        case start(id, rider, driver, args.starter, peers, unnamed, check, trip) do
          {:ok, state} ->
            Registry.unregister(Hoodride.Rides.Registry, {:starting, args.starter})
            {:reply, :ok, state}

          :signed_out ->
            {:stop, :normal, {:error, :signed_out}, starting}

          :lost ->
            {:stop, :normal, {:error, :gone}, starting}
        end

      _ ->
        {:stop, :normal, {:error, :no_such_user}, starting}
    end
  end

  # not started (or started already): nothing else is answered — a start-up
  # never runs twice, and nothing reaches a ride before it
  def handle_call(_msg, _from, {:starting, _} = starting),
    do: {:reply, {:error, :starting}, starting}

  def handle_call(:get_state, _from, state) do
    reply =
      state
      |> Map.take([:id, :rider, :driver, :pin, :arrived, :trip])
      |> Map.update!(:pin, &Hoodride.Rides.Hidden.unwrap/1)
      |> Map.update!(:trip, &Hoodride.Rides.Hidden.unwrap/1)

    {:reply, reply, state}
  end

  # only the driver declares arrival (their phone judges its own position,
  # or they tap "I'm here") — announced to both parties
  def handle_call({:arrived, user_id}, _from, %{driver: driver} = state)
      when user_id == driver do
    unless state.arrived, do: broadcast(state.id, "arrived", %{})
    {:reply, :ok, %{state | arrived: true} |> stamp(user_id)}
  end

  def handle_call({:arrived, _user_id}, _from, state),
    do: {:reply, {:error, :not_driver}, state}

  # only the rider places the meetup pin
  def handle_call({:set_pin, user_id, pin}, _from, %{rider: rider} = state)
      when user_id == rider do
    broadcast(state.id, "pin", %{pin: pin})
    {:reply, :ok, %{state | pin: Hoodride.Rides.Hidden.wrap(pin)} |> stamp(user_id)}
  end

  def handle_call({:set_pin, _user_id, _pin}, _from, state),
    do: {:reply, {:error, :not_rider}, state}

  def handle_call({:end_ride, user_id}, _from, state)
      when user_id in [state.rider, state.driver] do
    # seats are freed BEFORE anyone hears "ended" — so an immediate
    # re-request after the broadcast can never hit a stale busy-check
    free_seats(state)
    broadcast(state.id, "ended", %{by: user_id})
    {:stop, :normal, :ok, state}
  end

  def handle_call({:end_ride, _}, _from, state), do: {:reply, {:error, :not_yours}, state}

  def handle_call({:position, user_id, %{lat: lat, lng: lng}}, _from, state)
      when user_id in [state.rider, state.driver] do
    %Positions{map: map} = state.positions
    at = System.monotonic_time(:millisecond)
    state = %{state | positions: %Positions{map: Map.put(map, user_id, {lat, lng, at})}}
    {:reply, :ok, stamp(state, user_id)}
  end

  def handle_call({:position, _user_id, _pos}, _from, state),
    do: {:reply, {:error, :not_yours}, state}

  def handle_call({:peer_position, user_id}, _from, state)
      when user_id in [state.rider, state.driver] do
    partner = if user_id == state.rider, do: state.driver, else: state.rider

    %Positions{map: map} = state.positions

    reply =
      case map do
        %{^partner => {lat, lng, at}} ->
          %{from: partner, lat: lat, lng: lng, age_ms: System.monotonic_time(:millisecond) - at}

        _ ->
          nil
      end

    {:reply, reply, state}
  end

  def handle_call({:peer_position, _user_id}, _from, state), do: {:reply, nil, state}

  # anything else is refused or ignored, never a crash: a callback with no
  # matching clause prints its arguments — this message and the state
  def handle_call(_unknown, _from, state), do: {:reply, {:error, :bad_request}, state}

  # A crash report must not carry anyone's position (Erlang's format_status:
  # the state, the message that crashed it, the sys log). Ids, the pin's
  # presence and the reason stay: enough to debug.
  @impl true
  def format_status(status) do
    status
    |> Map.update(:state, nil, &redact_state/1)
    |> Map.update(:message, nil, fn _ -> :redacted end)
    |> Map.update(:log, [], fn log -> Enum.map(log, fn _ -> :redacted end) end)
  end

  # …nor the trip (typed addresses, note, exact points) or the meeting pin
  # (a picked pickup's exact point) — present or not is kept (security
  # review, 2026-12-04: a crash printed them)
  defp redact_state(%{positions: %Positions{map: map}} = state),
    do: %{
      state
      | positions: Map.new(map, fn {uid, _} -> {uid, :redacted} end),
        trip: state.trip && :redacted,
        pin: state.pin && :redacted
    }

  # (still starting: its arguments carry the trip)
  defp redact_state({:starting, %{} = args}),
    do: {:starting, Map.update(args, :trip, nil, &(&1 && :redacted))}

  defp redact_state(other), do: other

  @impl true
  def handle_info(:check_abandoned, state) do
    # how long both have been silent: the steady clock (a forward jump of
    # the wall clock read as silence and ended live rides — 2026-11-18)
    now = steady_s()

    if now - state.last_rider > @abandoned_after and now - state.last_driver > @abandoned_after do
      free_seats(state)
      broadcast(state.id, "ended", %{by: nil, reason: "abandoned"})
      {:stop, :normal, state}
    else
      Process.send_after(self(), :check_abandoned, @check_every)
      {:noreply, state}
    end
  end

  # "Neighbor" used to stay for the whole ride (only a reload fixed it):
  # ask again; tell the ride channel ("peer") once the name is known; an
  # account gone meanwhile is simply dropped.
  # The lookups run OUTSIDE the ride (Hoodride.Rides.Lookups): asked here,
  # a slow database froze the ride for seconds — every question to it then
  # timed out, and a phone rejoining was told the ride was gone (server
  # review, 2026-11-13; Hoodride.RideBusyTest). A lookup that crashes is
  # simply asked again later.
  def handle_info({:name_retry, attempt}, %{lookup: nil} = state) do
    unnamed = state.unnamed

    task =
      Task.Supervisor.async_nolink(Hoodride.Rides.Lookups, fn ->
        Enum.map(unnamed, &{&1, Hoodride.Accounts.profile(&1)})
      end)

    {:noreply, %{state | lookup: {task.ref, attempt}}}
  catch
    # the helper restarting: asked again later — it used to crash the ride,
    # ending it mid-trip (crash review 2026-11-14; RideBusyTest)
    :exit, _ -> {:noreply, ask_again(state, attempt)}
  end

  def handle_info({ref, found}, %{lookup: {ref, attempt}} = state) do
    Process.demonitor(ref, [:flush])

    still =
      for {uid, result} <- found, uid in state.unnamed, reduce: [] do
        still ->
          case result do
            %{} = p ->
              broadcast(
                state.id,
                "peer",
                person(p, if(uid == state.driver, do: :driver, else: :rider))
              )

              still

            nil ->
              still

            _unavailable ->
              still ++ [uid]
          end
      end

    {:noreply, ask_again(%{state | unnamed: still, lookup: nil}, attempt)}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{lookup: {ref, attempt}} = state),
    do: {:noreply, ask_again(%{state | lookup: nil}, attempt)}

  # its starter died before the start-up: nobody was told anything — the
  # two-seat claim freed (only if still the claim), and gone. (Once started,
  # a starter's end is just another message: ignored below.)
  def handle_info({:DOWN, _, :process, starter, _}, {:starting, %{starter: starter} = args}) do
    # (only seats claimed by THIS start — never another's)
    claim = {:pending, starter, args.rider, args.driver}
    freed = :ets.select_delete(:rides_by_user, [{{args.rider, claim}, [], [true]}]) == 1
    :ets.delete_object(:rides_by_user, {args.driver, claim})
    Hoodride.Roles.changed(args.rider)
    Hoodride.Roles.changed(args.driver)
    # the request was taken by the accept: the rider told, by whoever freed
    # their seat (here, or the Sweeper if it got there first)
    if freed, do: Hoodride.Rides.abandoned_start(args.rider, args.driver)
    {:stop, :normal, {:starting, args}}
  end

  def handle_info(_unknown, state), do: {:noreply, state}

  defp ask_again(%{unnamed: []} = state, _attempt), do: state

  defp ask_again(state, attempt) do
    Process.send_after(self(), {:name_retry, attempt + 1}, name_retry_ms(attempt + 1))
    state
  end

  @impl true
  def handle_cast(_unknown, state), do: {:noreply, state}

  @impl true
  # Stopped (or crashed) while starting: its own rows go here — the seats it
  # took over (its sign-in check failed: the driver signed out mid-Accept; a
  # crash in the start-up), or its claim if it never took them (no such
  # person). They used to wait for the caller's cleanup — but the caller may
  # be gone (signing out closes its socket), and then the rider was never
  # told and stayed "in a ride" (the third and fourth reviews, 2026-11-18).
  # The rider told "declined" only if nobody else will: the caller gone
  # (alive, its accept answers for itself). (Not on a brutal kill: the
  # Sweeper's heals free those seats.)
  def terminate(_reason, {:starting, %{id: id, rider: rider, driver: driver} = args}) do
    starter = Map.get(args, :starter)
    # taken over (its id) or still its claim — a start that stopped before
    # taking them (no such user; a crash in its look-up) frees its claim
    # here too, at once, not a Sweeper pass later (the fourth review)
    mine = [id, {:pending, starter, rider, driver}]

    rider_had =
      Enum.any?(mine, &(:ets.select_delete(:rides_by_user, [{{rider, &1}, [], [true]}]) == 1))

    driver_had =
      Enum.any?(mine, &(:ets.select_delete(:rides_by_user, [{{driver, &1}, [], [true]}]) == 1))

    if rider_had or driver_had do
      Hoodride.Roles.changed(rider)
      Hoodride.Roles.changed(driver)
    end

    if rider_had and is_pid(starter) and not Process.alive?(starter),
      do: Hoodride.Rides.abandoned_start(rider, driver)

    :ok
  end

  # a started ride: the safety net for abnormal exits; idempotent with the
  # eager free in end_ride. A NORMAL stop (end_ride, abandoned) already
  # announced "ended"; any other exit (a crash) must announce it here, or
  # both apps sit on a dead ride.
  def terminate(reason, state) do
    free_seats(state)
    # approvals turned on during the ride: its people checked now
    # (Hoodride.Approvals — never mid-ride; review round 1)
    Hoodride.Approvals.after_ride(state.rider, state.driver)

    unless reason == :normal or reason == :shutdown or match?({:shutdown, _}, reason) do
      broadcast(state.id, "ended", %{by: nil, reason: "error"})
    end

    :ok
  end

  # only the seats that still point at THIS ride (an exact-row delete): it
  # runs twice per end (end_ride, then terminate/2), and seats are keyed by
  # person — deleting by key erased a NEWER ride's seats had either person
  # started one in between (RideServerTest, found in the race audit)
  defp free_seats(state) do
    :ets.delete_object(:rides_by_user, {state.rider, state.id})
    :ets.delete_object(:rides_by_user, {state.driver, state.id})
    Hoodride.Roles.changed(state.rider)
    Hoodride.Roles.changed(state.driver)
  end

  # silence is a length of time: the steady clock, which never jumps
  defp steady_s, do: System.monotonic_time(:second)

  defp stamp(state, user_id) do
    now = steady_s()

    cond do
      user_id == state.rider -> %{state | last_rider: now}
      user_id == state.driver -> %{state | last_driver: now}
      true -> state
    end
  end

  defp broadcast(id, event, payload) do
    HoodrideWeb.Endpoint.broadcast("ride:" <> id, event, payload)
  end
end
