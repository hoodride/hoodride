defmodule HoodrideWeb.RequestDetailsFlowTest do
  @moduledoc """
  A request's details on their way (owner, 2026-12-04 — Hoodride.RequestDetails):
  the driver asked gets areas, a rough length, the note and the amount; the
  typed addresses and exact points only with the ride, once they accept. A
  pickup the rider chose becomes the ride's 📍 meeting pin. Details that
  don't hold are refused — nothing sent.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint HoodrideWeb.Endpoint

  @cell "882a1072c7fffff"
  @car_spot "892a1072c63ffff"

  @pickup %{"lat" => 40.7154, "lng" => -74.0086, "spot" => "892a1072c63ffff", "chosen" => true}
  @dest %{"lat" => 40.7484, "lng" => -73.9857, "spot" => "892a100d2c3ffff"}
  @details %{
    "pickup" => @pickup,
    "dest" => @dest,
    "pickup_text" => "12 Elm St, side door",
    "dest_text" => "Riverside Mall",
    "note" => "2 bags",
    "amount" => 10
  }

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Hoodride.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Hoodride.Repo, {:shared, self()})
    Hoodride.TestHelpers.scrub_live_state()

    {:ok, rider} =
      Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: "rdf-r", name: "RdfR"})

    {:ok, driver} =
      Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: "rdf-d", name: "RdfD"})

    :ok = Hoodride.TestHelpers.give_car(driver.id)

    rsock = connect_as(rider)
    dsock = connect_as(driver)
    # (as the app joins: its protocol — a page saying none is an old one)
    {:ok, _, rchan} = subscribe_and_join(rsock, "user:#{rider.id}", %{"v" => 6})
    {:ok, _, dchan} = subscribe_and_join(dsock, "user:#{driver.id}", %{"v" => 6})
    push(dchan, "driver_update", %{"cell" => @cell, "spot" => @car_spot})
    ref = push(dchan, "cancel_request", %{})
    assert_reply ref, :ok
    {:ok, _, world} = subscribe_and_join(rsock, "world", %{})
    ref = push(world, "sync", %{"geo" => [@cell]})
    assert_reply ref, :ok

    %{rider: rider, driver: driver, rchan: rchan, dchan: dchan}
  end

  defp connect_as(user) do
    {:ok, socket} =
      connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(user.id)}
      )

    socket
  end

  test "before Accept the driver gets the typed addresses, areas, a length, the note and amount — no exact point",
       %{rider: r, driver: d, rchan: rchan} do
    ref = push(rchan, "request_ride", %{"to" => d.id, "details" => @details})
    assert_reply ref, :ok

    rid = r.id
    assert_push "request", %{from: %{id: ^rid}, details: details}
    assert details.pickup_spot == "892a1072c63ffff"
    assert details.dest_spot == "892a100d2c3ffff"
    assert details.pickup_text == "12 Elm St, side door"
    assert details.dest_text == "Riverside Mall"
    assert details.note == "2 bags"
    assert details.amount == 10
    assert is_integer(details.trip_m)
    for leak <- ["40.7154", "40.7484"], do: refute(inspect(details) =~ leak, leak)

    # …and the same on a reload (/api/state's waiting list)
    [pending] = Hoodride.Requests.pending_for_driver(d.id)
    assert pending.details == details
  end

  test "on Accept both get everything as sent; the chosen pickup is the ride's meeting pin",
       %{rider: r, driver: d, rchan: rchan, dchan: dchan} do
    ref = push(rchan, "request_ride", %{"to" => d.id, "details" => @details})
    assert_reply ref, :ok
    assert_push "request", %{}
    ref = push(dchan, "accept_request", %{"rider_id" => r.id})
    assert_reply ref, :ok

    assert_push "ride_started", %{ride_id: ride_id, trip: trip}
    assert_push "ride_started", %{ride_id: ^ride_id, trip: ^trip}
    assert trip.pickup_text == "12 Elm St, side door"
    assert trip.dest_text == "Riverside Mall"
    assert trip.dest == %{lat: 40.7484, lng: -73.9857}
    assert trip.pickup == %{lat: 40.7154, lng: -74.0086, chosen: true}
    assert trip.note == "2 bags"
    assert trip.amount == 10

    {:ok, st} = Hoodride.Rides.get(ride_id)
    assert st.pin == %{lat: 40.7154, lng: -74.0086}
    assert st.trip == trip
  end

  test "a pickup not chosen (the rider's own spot): no meeting pin — their live position, as before",
       %{rider: r, driver: d, rchan: rchan, dchan: dchan} do
    details = Map.put(@details, "pickup", Map.put(@pickup, "chosen", false))
    ref = push(rchan, "request_ride", %{"to" => d.id, "details" => details})
    assert_reply ref, :ok
    ref = push(dchan, "accept_request", %{"rider_id" => r.id})
    assert_reply ref, :ok
    assert_push "ride_started", %{ride_id: ride_id}
    {:ok, st} = Hoodride.Rides.get(ride_id)
    assert st.pin == nil
  end

  # (owner, 2026-12-07) "Current location": her EXACT position at Send, a
  # live reading (`live`) — the driver gets only her block before Accept,
  # the point with the ride; a request that ends without one: never served
  test "Current location: her live point — only her block before Accept, the point with the ride",
       %{rider: r, driver: d, rchan: rchan, dchan: dchan} do
    here = %{
      "lat" => 40.71537,
      "lng" => -74.00863,
      "spot" => "892a1072c63ffff",
      "chosen" => false,
      "live" => true
    }

    ref =
      push(rchan, "request_ride", %{"to" => d.id, "details" => Map.put(@details, "pickup", here)})

    assert_reply ref, :ok
    assert_push "request", %{details: details}
    assert details.pickup_spot == "892a1072c63ffff"
    refute inspect(details) =~ "40.71537"
    [pending] = Hoodride.Requests.pending_for_driver(d.id)
    refute inspect(pending) =~ "40.71537"

    ref = push(dchan, "accept_request", %{"rider_id" => r.id})
    assert_reply ref, :ok
    assert_push "ride_started", %{ride_id: ride_id, trip: trip}
    assert trip.pickup == %{lat: 40.71537, lng: -74.00863, chosen: false, live: true}
    {:ok, st} = Hoodride.Rides.get(ride_id)
    assert st.pin == nil
  end

  test "Current location, the request cancelled: its point never served to anyone",
       %{rider: r, driver: d, rchan: rchan} do
    here = %{
      "lat" => 40.71537,
      "lng" => -74.00863,
      "spot" => "892a1072c63ffff",
      "chosen" => false,
      "live" => true
    }

    ref =
      push(rchan, "request_ride", %{"to" => d.id, "details" => Map.put(@details, "pickup", here)})

    assert_reply ref, :ok
    assert_push "request", %{}
    ref = push(rchan, "cancel_request", %{})
    assert_reply ref, :ok
    assert Hoodride.Requests.pending_for_driver(d.id) == []
    refute inspect(Hoodride.Requests.pending_for_driver(d.id)) =~ "40.71537"
    _ = r
  end

  # an app from before (no `live`): its "Current location" point was her
  # block's middle — not where she was: never marked live
  test "Current location from an older app (no live mark): not marked live",
       %{rider: r, driver: d, rchan: rchan, dchan: dchan} do
    details = Map.put(@details, "pickup", Map.put(@pickup, "chosen", false))
    ref = push(rchan, "request_ride", %{"to" => d.id, "details" => details})
    assert_reply ref, :ok
    ref = push(dchan, "accept_request", %{"rider_id" => r.id})
    assert_reply ref, :ok
    assert_push "ride_started", %{trip: trip}
    assert trip.pickup == %{lat: 40.7154, lng: -74.0086, chosen: false, live: false}
  end

  test "details that don't hold: refused, nothing sent", %{driver: d, rchan: rchan} do
    for bad <- [
          Map.delete(@details, "dest_text"),
          Map.put(@details, "note", String.duplicate("a", 101)),
          Map.put(@details, "amount", -5),
          Map.put(@details, "dest", %{"lat" => 999, "lng" => 0, "spot" => "x"})
        ] do
      ref = push(rchan, "request_ride", %{"to" => d.id, "details" => bad})
      assert_reply ref, :error, %{reason: "bad_request"}
    end

    refute_push "request", %{}
    assert Hoodride.Requests.pending_for_driver(d.id) == []
  end

  test "an app from before details (none sent): the request goes as it always did",
       %{driver: d, rchan: rchan} do
    ref = push(rchan, "request_ride", %{"to" => d.id})
    assert_reply ref, :ok
    assert_push "request", %{details: nil}
  end

  # (review round 1, 2026-12-04: the details were written AFTER the request
  # — a reload (/api/state) or an Accept in between got a request with
  # none: a ride with no destination. Written first now, as its place
  # among the messages is)
  test "the details are there the moment the request is", %{rider: r, driver: d, rchan: rchan} do
    me = self()

    Application.put_env(:hoodride, :requests_hook, fn
      :saved -> send(me, {:saved, Hoodride.Requests.pending_for_driver(d.id)})
      _ -> :ok
    end)

    on_exit(fn -> Application.delete_env(:hoodride, :requests_hook) end)

    ref = push(rchan, "request_ride", %{"to" => d.id, "details" => @details})
    assert_reply ref, :ok
    rid = r.id
    assert_receive {:saved, [%{rider_id: ^rid, details: %{note: "2 bags"}}]}
  end

  # (review round 1: chat text is kept out of the log, the note wasn't)
  test "the note and the places never in the log", %{driver: d, rchan: rchan} do
    log =
      ExUnit.CaptureLog.capture_log([level: :debug], fn ->
        Logger.configure(level: :debug)

        try do
          ref =
            push(rchan, "request_ride", %{
              "to" => d.id,
              "details" =>
                @details |> Map.put("note", "zq-secret-note") |> Map.put("amount", 4321.75)
            })

          assert_reply ref, :ok
        after
          Logger.configure(level: :warning)
        end
      end)

    refute log =~ "zq-secret-note"
    refute log =~ "Elm St"
    refute log =~ "40.7154"
    # (round N3 review, 2026-12-05) the destination's block either — new
    # with details (the rider's own spot already went this way)
    refute log =~ "892a100d2c3ffff"
    # (round Q3 review, 2026-12-05) …nor the amount offered
    refute log =~ "4321.75"
  end

  # (review round 2, 2026-12-04: a refused second request — a retry after a
  # lost reply, another tab — wrote its details over the waiting one's)
  test "a refused second request leaves the waiting one's details alone", %{
    driver: d,
    rchan: rchan
  } do
    ref = push(rchan, "request_ride", %{"to" => d.id, "details" => @details})
    assert_reply ref, :ok

    ref =
      push(rchan, "request_ride", %{"to" => d.id, "details" => Map.put(@details, "note", "OTHER")})

    assert_reply ref, :error, _

    [pending] = Hoodride.Requests.pending_for_driver(d.id)
    assert pending.details.note == "2 bags"
  end

  # (round D2 review, 2026-12-05) the app's Accept names the request it
  # showed ("req"): an older stamp takes nothing — the request standing now
  # isn't the one the driver saw
  test "an Accept naming an older request: refused, the newer one stands", %{
    rider: r,
    driver: d,
    rchan: rchan,
    dchan: dchan
  } do
    ref = push(rchan, "request_ride", %{"to" => d.id, "details" => @details})
    assert_reply ref, :ok
    [%{ts: ts}] = Hoodride.Requests.pending_for_driver(d.id)
    req = Hoodride.Requests.req_of(ts)

    ref = push(dchan, "accept_request", %{"rider_id" => r.id, "req" => req - 5})
    assert_reply ref, :error, %{reason: "gone"}
    assert [_] = Hoodride.Requests.pending_for_driver(d.id)

    ref = push(dchan, "accept_request", %{"rider_id" => r.id, "req" => req})
    assert_reply ref, :ok
  end

  # (owner, 2026-12-05 — round G4) a driver still on a page from before
  # details (protocol < 6, open across the deploy) can't show them, while
  # the rider's form says "the driver sees this": a request with details to
  # him is refused as unavailable until his page updates
  test "a request with details to a driver on an old page: unavailable; updated, it goes", %{
    driver: d,
    rchan: rchan
  } do
    Hoodride.Requests.note_protocol(d.id, 5)
    ref = push(rchan, "request_ride", %{"to" => d.id, "details" => @details})
    assert_reply ref, :error, %{reason: "unavailable"}
    assert Hoodride.Requests.pending_for_driver(d.id) == []

    Hoodride.Requests.note_protocol(d.id, 6)
    ref = push(rchan, "request_ride", %{"to" => d.id, "details" => @details})
    assert_reply ref, :ok
  end

  # (rounds J2/J4, 2026-12-05: its leaving KEPT — a phone's socket drops
  # all the time, the car stays through the grace, and a forgotten version
  # let a request with details through to an old page. The sweeper clears it
  # once they're gone past the grace — RequestNoExpiryTest)
  test "a page's join notes its protocol; its leaving keeps it", %{driver: d} do
    {:ok, sock} =
      Phoenix.ChannelTest.connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(d.id)}
      )

    {:ok, _, chan} = subscribe_and_join(sock, "user:#{d.id}", %{"v" => 5})
    assert Hoodride.Requests.protocol_of(d.id) == 5
    Process.unlink(chan.channel_pid)
    ref = Process.monitor(chan.channel_pid)
    close(chan)
    assert_receive {:DOWN, ^ref, :process, _, _}
    assert Hoodride.Requests.protocol_of(d.id) == 5
  end

  # (round J4 review, 2026-12-05) reachability FIRST: a stranger's id learns
  # nothing — the old-page refusal ("unavailable") said that id is connected
  # right now on an old page
  test "a driver out of view on an old page: 'out of view', as any — not the old-page refusal", %{
    rchan: rchan
  } do
    # a driver on the map, far off this rider's screen, on an old page
    far = 999_000_333

    :ets.insert(
      :geo_drivers,
      {far, "882a100d2bfffff", "892a100d2bbffff", System.monotonic_time(:second)}
    )

    Hoodride.Requests.note_protocol(far, 5)

    ref = push(rchan, "request_ride", %{"to" => far, "details" => @details})
    assert_reply ref, :error, %{reason: "out_of_view"}
  end

  # (round K2 review, 2026-12-05) a page told it moved forgets its OWN
  # version note — two pages joining with equal stamps both counted as
  # "kept", and the old page's late note stood over the new one's
  test "a page told it moved forgets its own version note", %{driver: d} do
    {:ok, sock} =
      Phoenix.ChannelTest.connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(d.id)}
      )

    {:ok, _, chan} = subscribe_and_join(sock, "user:#{d.id}", %{"v" => 5})
    assert Hoodride.Requests.protocol_of(d.id) == 5
    send(chan.channel_pid, :session_moved)
    # (the message handled: the channel's next call answered after it)
    _ = :sys.get_state(chan.channel_pid)
    assert Hoodride.Requests.protocol_of(d.id) == nil
  end

  # (round M3 review, 2026-12-05) a page that says no version is an old one:
  # noted as that — the page before it's note stood for it
  test "a page joining with no version: noted old, not the last page's", %{driver: d} do
    Hoodride.Requests.note_protocol(d.id, 6)

    {:ok, sock} =
      Phoenix.ChannelTest.connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(d.id)}
      )

    {:ok, _, _chan} = subscribe_and_join(sock, "user:#{d.id}", %{})
    refute Hoodride.Requests.sees_details?(d.id)
  end

  # (round AB3 review, 2026-12-06) a join's payload needn't be a map (the
  # wire takes any JSON): one that isn't joins as an old page — reading its
  # "v" crashed the join, after the other session had been told it moved
  for payload <- [[], "x", 1, nil, %{"v" => "6"}] do
    test "a join whose payload isn't a map with a whole-number version: an old page, no crash (#{inspect(payload)})",
         %{driver: d} do
      Hoodride.Requests.note_protocol(d.id, 6)

      {:ok, sock} =
        Phoenix.ChannelTest.connect(HoodrideWeb.UserSocket, %{},
          connect_info: %{session: Hoodride.TestHelpers.session_for(d.id)}
        )

      # (straight to the channel's join, as Phoenix calls it: the test
      # helper itself takes only a map)
      topic = "user:#{d.id}"

      assert {:ok, _, _} =
               HoodrideWeb.UserChannel.join(topic, unquote(Macro.escape(payload)), %{
                 sock
                 | topic: topic
               })

      refute Hoodride.Requests.sees_details?(d.id)
    end
  end
end
