defmodule HoodrideWeb.RideFlowTest do
  @moduledoc "End-to-end walk of the whole protocol: two users, one ride."
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint HoodrideWeb.Endpoint

  # a real neighborhood and two of its blocks (the server works the
  # neighborhood out from the block — step 5)
  @cell "882a1072c7fffff"
  @car_spot "892a1072c63ffff"
  @hand_spot "892a1072c67ffff"
  @hand_wide "872a1072cffffff"

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Hoodride.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Hoodride.Repo, {:shared, self()})

    Hoodride.TestHelpers.scrub_live_state()

    {:ok, rider} =
      Hoodride.Accounts.upsert_oauth_user(%{
        provider: "dev",
        provider_id: "rider-t",
        name: "RiderT"
      })

    {:ok, driver} =
      Hoodride.Accounts.upsert_oauth_user(%{
        provider: "dev",
        provider_id: "driver-t",
        name: "DriverT"
      })

    :ok = Hoodride.TestHelpers.give_car(driver.id)

    %{rider: rider, driver: driver}
  end

  defp connect_as(user) do
    {:ok, socket} =
      connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(user.id)}
      )

    socket
  end

  # the rider's map watching `cell` (cold requests must be on screen)
  defp watch(socket, cell) do
    {:ok, _, world} = subscribe_and_join(socket, "world", %{})
    ref = push(world, "sync", %{"geo" => [cell]})
    assert_reply ref, :ok
    world
  end

  test "socket refuses strangers" do
    assert :error =
             connect(HoodrideWeb.UserSocket, %{}, connect_info: %{session: %{}})
  end

  test "socket token auth: valid token connects, garbage doesn't", %{rider: rider} do
    token = Hoodride.TestHelpers.socket_token_for(rider.id)
    assert {:ok, socket} = connect(HoodrideWeb.UserSocket, %{"token" => token})
    assert socket.assigns.user_id == rider.id

    assert :error = connect(HoodrideWeb.UserSocket, %{"token" => "garbage"})

    # a valid token for a since-deleted user is also refused
    ghost =
      Phoenix.Token.sign(HoodrideWeb.Endpoint, "user socket", %{
        u: 999_999,
        iat: System.system_time(:millisecond)
      })

    assert :error = connect(HoodrideWeb.UserSocket, %{"token" => ghost})
  end

  test "user channel refuses other people's topics", %{rider: rider, driver: driver} do
    socket = connect_as(rider)
    assert {:error, %{reason: "not_yours"}} = subscribe_and_join(socket, "user:#{driver.id}", %{})
  end

  @tag :per_message
  test "full flow: geo → chat → request → accept → ride → pin → pos → end", %{
    rider: rider,
    driver: driver
  } do
    rsock = connect_as(rider)
    dsock = connect_as(driver)

    {:ok, _, rchan} = subscribe_and_join(rsock, "user:#{rider.id}", %{})
    {:ok, _, dchan} = subscribe_and_join(dsock, "user:#{driver.id}", %{})

    # rider watches a cell via the world multiplexer; driver goes online in
    # it → the world channel forwards the car's appearance to the rider
    {:ok, _, world} = subscribe_and_join(rsock, "world", %{})
    ref = push(world, "sync", %{"geo" => [@cell]})
    assert_reply ref, :ok, %{geo: [%{cell: @cell, drivers: []}]}

    # a browsing car is its spot only: no position, no name (reveal on tap)
    push(dchan, "driver_update", %{"cell" => @cell, "spot" => @car_spot})
    assert_push "driver_update", car
    assert car == %{id: driver.id, cell: @cell, spot: @car_spot}

    # rider raises a hand — cells only (coarse topic + finer display spot),
    # no exact point anywhere. A rider's map carries cars only, so their
    # own hand never comes back to them (drivers' maps carry hands)
    push(rchan, "hand_up", %{"cell" => @cell, "spot" => @hand_spot})
    # (a replying event as a barrier: hand_up itself sends no reply)
    ref = push(rchan, "cancel_request", %{})
    assert_reply ref, :ok
    assert [{_, @cell, @hand_spot}] = :ets.lookup(:geo_hands, rider.id)
    refute_push "hand_update", %{}

    # chat: routed through the recipient's user channel
    ref = push(rchan, "send_msg", %{"to" => driver.id, "text" => "yo, can you grab me?"})
    assert_reply ref, :ok, %{id: mid, ts: mts, tag: sent_tag}
    assert_push "msg", %{text: "yo, can you grab me?", from: %{name: "RiderT"}, tag: ^sent_tag}

    # (the server's mark, in the sender's answer and with the message:
    # the message's own — Hoodride.ChatTag)
    assert Hoodride.ChatTag.valid?(
             sent_tag,
             mid,
             rider.id,
             driver.id,
             mts,
             "yo, can you grab me?"
           )

    # request: rider creates…
    ref = push(rchan, "request_ride", %{"to" => driver.id})
    assert_reply ref, :ok
    assert_push "request", %{from: %{name: "RiderT"}}

    # …only one open request per rider…
    ref = push(rchan, "request_ride", %{"to" => driver.id})
    assert_reply ref, :error, %{reason: "already_requested"}

    # …driver answers → ride is born, both notified
    ref = push(dchan, "accept_request", %{"rider_id" => rider.id})
    assert_reply ref, :ok
    assert_push "ride_started", %{ride_id: ride_id, role: _}
    assert_push "ride_started", %{ride_id: ^ride_id}

    # accepting cleared the demand and took the driver off the browse map.
    # The rider's own map is told it's mid-ride and goes silent: no
    # driver_left, nothing at all from the map
    assert_push "role", %{role: "in_ride"}
    refute_push "driver_left", %{}
    refute Hoodride.Geo.driver_on_map?(driver.id)
    assert :ets.lookup(:geo_hands, rider.id) == []

    # ride channel: two-party, position relay, pin, arrival, end
    {:ok, ride_state, ridechan_r} = subscribe_and_join(rsock, "ride:#{ride_id}", %{})
    assert ride_state.pin == nil
    assert ride_state.arrived == false
    {:ok, _, ridechan_d} = subscribe_and_join(dsock, "ride:#{ride_id}", %{})

    push(ridechan_d, "pos", %{"lat" => 3.0, "lng" => 4.0})
    assert_broadcast "peer_pos", %{lat: 3.0, lng: 4.0}

    push(ridechan_r, "set_pin", %{"lat" => 5.0, "lng" => 6.0})
    assert_broadcast "pin", %{pin: %{lat: 5.0, lng: 6.0}}

    # only the rider may pin
    _ref = push(ridechan_d, "set_pin", %{"lat" => 9.0, "lng" => 9.0})
    refute_broadcast "pin", %{pin: %{lat: 9.0}}

    # ...and only the rider may UN-pin: tap-to-clear reverts the target
    push(ridechan_d, "clear_pin", %{})
    refute_broadcast "pin", %{pin: nil}
    push(ridechan_r, "clear_pin", %{})
    assert_broadcast "pin", %{pin: nil}

    # arrival: rider refused, driver announces to both
    ref = push(ridechan_r, "arrived", %{})
    assert_reply ref, :error, %{reason: "not_driver"}
    ref = push(ridechan_d, "arrived", %{})
    assert_reply ref, :ok
    assert_broadcast "arrived", %{}

    push(ridechan_r, "end_ride", %{})
    assert_broadcast "ended", %{}

    # the ride is gone — death is deletion
    assert Hoodride.Rides.ride_id_of_user(rider.id) == nil
    assert Hoodride.Rides.ride_id_of_user(driver.id) == nil
    _ = ref
  end

  # accepting lowers the rider's ✋: every OTHER online driver watching
  # that block must hear it go (the ✋ and its count) — else it stays on
  # their maps, counted, and their find the nearest calls it found
  test "an accepted ride: other drivers watching hear the rider's ✋ go, and its count drop", %{
    rider: rider,
    driver: driver
  } do
    alias Phoenix.Socket.Broadcast
    rsock = connect_as(rider)
    dsock = connect_as(driver)
    {:ok, _, rchan} = subscribe_and_join(rsock, "user:#{rider.id}", %{})
    {:ok, _, dchan} = subscribe_and_join(dsock, "user:#{driver.id}", %{})
    # (another driver's map: the ✋ layer of this block and its count)
    HoodrideWeb.Endpoint.subscribe(Hoodride.Geo.geo_topic(:hands, @cell))
    HoodrideWeb.Endpoint.subscribe(Hoodride.Geo.agg_topic(:hands, @hand_wide))

    push(dchan, "driver_update", %{"cell" => @cell, "spot" => @car_spot})
    # the car is on the map before the rider looks (it never waited: the
    # car check, step 5, made the driver's side just slower than the rider's)
    ref = push(dchan, "cancel_request", %{})
    assert_reply ref, :ok
    push(rchan, "hand_up", %{"cell" => @cell, "spot" => @hand_spot, "parents" => [@hand_wide]})
    assert_receive %Broadcast{topic: "geo:h:" <> _, event: "hand_update", payload: %{id: rid}}
    assert rid == rider.id
    assert_receive %Broadcast{topic: "agg:h:872a1072cffffff", payload: %{hands: 1}}

    _ = watch(rsock, @cell)
    ref = push(rchan, "request_ride", %{"to" => driver.id})
    assert_reply ref, :ok
    ref = push(dchan, "accept_request", %{"rider_id" => rider.id})
    assert_reply ref, :ok

    assert_receive %Broadcast{topic: "geo:h:" <> _, event: "hand_left", payload: %{id: ^rid}}
    assert_receive %Broadcast{topic: "agg:h:872a1072cffffff", payload: %{hands: 0}}
  end

  # a message whose reply was lost (the connection dropped right after it
  # was delivered) is sent again by the app with the SAME id: delivered
  # once, the same receipt back — never twice, never counted twice
  # (owner, 2026-11-10: "didn't send" when it did, then a duplicate)
  test "a message sent again with the same client id is delivered once — same receipt", %{
    rider: rider,
    driver: driver
  } do
    rsock = connect_as(rider)
    dsock = connect_as(driver)
    # (today's app: what's pushed to it waits for its "got" — store and forward)
    {:ok, _, rchan} =
      subscribe_and_join(rsock, "user:#{rider.id}", %{"v" => HoodrideWeb.WorldChannel.protocol()})

    {:ok, _, dchan} =
      subscribe_and_join(dsock, "user:#{driver.id}", %{"v" => HoodrideWeb.WorldChannel.protocol()})

    _ = watch(rsock, @cell)
    push(dchan, "driver_update", %{"cell" => @cell, "spot" => @car_spot})
    assert_push "driver_update", %{}

    send = fn text, cid ->
      ref = push(rchan, "send_msg", %{"to" => driver.id, "text" => text, "cid" => cid})
      assert_reply ref, :ok, receipt
      receipt
    end

    r1 = send.("hi", "c-1")
    assert_push "msg", %{text: "hi"}
    # the retry: same id — the same receipt, nothing delivered again
    assert send.("hi", "c-1") == r1
    refute_push "msg", %{text: "hi"}
    # a NEW message with the same words: a new id — delivered
    r3 = send.("hi", "c-2")
    assert r3.id != r1.id
    # (the retry's answer has the same mark — r1 whole above; the new one
    # its own: same words, another message)
    assert is_binary(r1.tag) and r3.tag != r1.tag
    assert_push "msg", %{text: "hi"}
    # (the history holds two, not three)
    key = Hoodride.Chat.pair_key(rider.id, driver.id)
    assert length(:ets.lookup(:chat_messages, key)) == 2

    # a cid that isn't a short string (1–64 bytes) is no id at all: sent
    # TWICE, each is new — delivered twice
    for bad <- [123, "", String.duplicate("x", 65), String.duplicate("x", 200)] do
      for _ <- 1..2 do
        ref = push(rchan, "send_msg", %{"to" => driver.id, "text" => "again", "cid" => bad})
        assert_reply ref, :ok, _
        assert_push "msg", %{text: "again"}
      end
    end

    # the longest that counts (64 bytes): a repeat is recognized
    long = String.duplicate("y", 64)
    r64 = send.("long id", long)
    assert_push "msg", %{text: "long id"}
    assert send.("long id", long) == r64
    refute_push "msg", %{text: "long id"}
  end

  # the retry spends nothing: not the hour's new-chat allowance (a first
  # message is a cold contact), not the message rate — it's the same message
  test "a retried first message (same id) spends the new-chat allowance once", %{
    rider: rider,
    driver: driver
  } do
    rsock = connect_as(rider)
    dsock = connect_as(driver)
    {:ok, _, rchan} = subscribe_and_join(rsock, "user:#{rider.id}", %{})
    {:ok, _, dchan} = subscribe_and_join(dsock, "user:#{driver.id}", %{})
    _ = watch(rsock, @cell)
    push(dchan, "driver_update", %{"cell" => @cell, "spot" => @car_spot})
    assert_push "driver_update", %{}

    # 18 of the hour's 20 new chats already started
    for _ <- 1..18, do: :ok = Hoodride.Throttle.new_conversation(rider.id)

    for _ <- 1..2 do
      ref = push(rchan, "send_msg", %{"to" => driver.id, "text" => "first", "cid" => "cold-1"})
      assert_reply ref, :ok, _
    end

    # counted once: the 19th — one left (counted twice, none would be)
    assert Hoodride.RateLimit.get({:new_conv, rider.id}, 3_600_000) == 19
  end

  test "cancel-vs-accept race: first action wins", %{rider: rider, driver: driver} do
    rsock = connect_as(rider)
    dsock = connect_as(driver)
    {:ok, _, rchan} = subscribe_and_join(rsock, "user:#{rider.id}", %{})
    {:ok, _, dchan} = subscribe_and_join(dsock, "user:#{driver.id}", %{})

    # requests need an on-map driver, on the rider's screen
    push(dchan, "driver_update", %{"spot" => @car_spot, "lat" => 1.0, "lng" => 2.0})
    # driver_update sends no reply: a replying push proves it was processed
    # (without this, a busy machine let the request land first: "unavailable")
    ref = push(dchan, "cancel_request", %{})
    assert_reply ref, :ok
    watch(rsock, @cell)
    ref = push(rchan, "request_ride", %{"to" => driver.id})
    assert_reply ref, :ok

    # rider cancels first
    ref = push(rchan, "cancel_request", %{})
    assert_reply ref, :ok
    assert_push "request_cancelled", %{from_id: _}

    # driver's accept now finds nothing — no ghost ride
    ref = push(dchan, "accept_request", %{"rider_id" => rider.id})
    assert_reply ref, :error, %{reason: "gone"}
    assert Hoodride.Rides.ride_id_of_user(rider.id) == nil
  end

  test "decline keeps nothing; the same driver can be asked again after a minute",
       %{rider: rider, driver: driver} do
    rsock = connect_as(rider)
    dsock = connect_as(driver)
    {:ok, _, rchan} = subscribe_and_join(rsock, "user:#{rider.id}", %{})
    {:ok, _, dchan} = subscribe_and_join(dsock, "user:#{driver.id}", %{})

    # requests need an on-map driver, on the rider's screen
    push(dchan, "driver_update", %{"spot" => @car_spot, "lat" => 1.0, "lng" => 2.0})
    # driver_update sends no reply: a replying push proves it was processed
    # (without this, a busy machine let the request land first: "unavailable")
    ref = push(dchan, "cancel_request", %{})
    assert_reply ref, :ok
    watch(rsock, @cell)
    ref = push(rchan, "request_ride", %{"to" => driver.id})
    assert_reply ref, :ok

    ref = push(dchan, "decline_request", %{"rider_id" => rider.id})
    # (round BG review, 2026-12-07: "done" — the app says "Request declined"
    # only when it was)
    assert_reply ref, :ok, %{done: true}
    assert_push "request_declined", %{}

    # nothing left to decline (gone already): said so — not "declined"
    ref = push(dchan, "decline_request", %{"rider_id" => rider.id})
    assert_reply ref, :ok, %{done: false}

    # request is gone, but "no" sticks: the same driver is on a cooldown
    assert Hoodride.Requests.open_request_of(rider.id) == nil
    ref = push(rchan, "request_ride", %{"to" => driver.id})
    assert_reply ref, :error, %{reason: "request_cooldown", retry_ms: wait}
    assert wait > 50_000 and wait <= 60_000

    # once the minute has passed (simulated by expiring the counters), asking
    # again works
    :ets.delete_all_objects(Hoodride.RateLimit)
    ref = push(rchan, "request_ride", %{"to" => driver.id})
    assert_reply ref, :ok
  end

  # (bug list, 2026-11-22) the driver's Decline names the request it saw:
  # an older one's leaves the standing request alone
  test "a Decline names its request: an older one's leaves the newer standing",
       %{rider: rider, driver: driver} do
    rsock = connect_as(rider)
    dsock = connect_as(driver)
    {:ok, _, rchan} = subscribe_and_join(rsock, "user:#{rider.id}", %{})
    {:ok, _, dchan} = subscribe_and_join(dsock, "user:#{driver.id}", %{})

    push(dchan, "driver_update", %{"spot" => @car_spot, "lat" => 1.0, "lng" => 2.0})
    ref = push(dchan, "cancel_request", %{})
    assert_reply ref, :ok
    watch(rsock, @cell)
    ref = push(rchan, "request_ride", %{"to" => driver.id})
    assert_reply ref, :ok
    assert_push "request", %{req: req}
    assert is_integer(req)

    ref = push(dchan, "decline_request", %{"rider_id" => rider.id, "req" => req - 7})
    # (nothing declined: "done: false" — the app doesn't say "Request
    # declined" for it: round BG review, 2026-12-07)
    assert_reply ref, :ok, %{done: false}
    refute_push "request_declined", %{}, 50
    ts = Hoodride.Requests.ts_of(req)
    assert %{ts: ^ts} = Hoodride.Requests.open_request_of(rider.id)

    ref = push(dchan, "decline_request", %{"rider_id" => rider.id, "req" => req})
    assert_reply ref, :ok, %{done: true}
    assert_push "request_declined", %{}
    assert Hoodride.Requests.open_request_of(rider.id) == nil
  end
end
