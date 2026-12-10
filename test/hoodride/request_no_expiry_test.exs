defmodule Hoodride.RequestNoExpiryTest do
  @moduledoc """
  A ride request has no timer (owner, 2026-12-03/04): it ends the way a chat
  does — cancelled, declined or accepted, either person gone past the
  presence grace (the driver's side: their car reaped, its requests
  declined), a block, a sign-out. It used to end 5 minutes after it was
  sent, however long both people were still there.
  """
  use ExUnit.Case

  alias Hoodride.{Geo, Requests, Sweeper}

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Hoodride.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Hoodride.Repo, {:shared, self()})
    Hoodride.TestHelpers.scrub_live_state()

    {:ok, rider} =
      Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: "ne-r", name: "NeR"})

    {:ok, driver} =
      Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: "ne-d", name: "NeD"})

    HoodrideWeb.Endpoint.subscribe("user:#{rider.id}")
    HoodrideWeb.Endpoint.subscribe("user:#{driver.id}")

    # the driver: on the map, connected (this test process stands in for
    # their live channel) — a request to anyone else is cleared as unlawful
    :ets.insert(:geo_drivers, {driver.id, "cellA", "cellA", now()})
    here(driver.id)
    %{rider: rider, driver: driver}
  end

  defp now, do: System.monotonic_time(:second)

  # connected: a live channel in the app's registry (Geo.connected?/1)
  defp here(user_id) do
    {:ok, _} = Registry.register(Hoodride.UserChannels, user_id, nil)
    Geo.user_connected(user_id)
  end

  # (well past every limit: an hour)
  defp long_ago, do: now() - 3600

  test "an hour old, the rider still here: the request stands", %{rider: r, driver: d} do
    :ets.insert(:ride_requests, {r.id, d.id, long_ago()})
    here(r.id)

    Sweeper.sweep_now()

    did = d.id
    assert %{driver_id: ^did} = Requests.open_request_of(r.id)
    refute_received %Phoenix.Socket.Broadcast{event: "request_expired"}
    refute_received %Phoenix.Socket.Broadcast{event: "request_expired_driver"}
  end

  test "the rider gone past the grace: it ends — both told", %{rider: r, driver: d} do
    # (asked a moment ago — its age plays no part)
    :ets.insert(:ride_requests, {r.id, d.id, now()})
    Geo.user_disconnected(r.id)
    :ets.insert(:geo_presence, {r.id, :grace, long_ago()})

    Sweeper.sweep_now()

    assert Requests.open_request_of(r.id) == nil
    assert_receive %Phoenix.Socket.Broadcast{event: "request_expired"}
    did = d.id
    rid = r.id

    assert_receive %Phoenix.Socket.Broadcast{
      topic: "user:" <> _,
      event: "request_expired_driver",
      payload: %{from_id: ^rid, req: req}
    }

    # (which request: a late one never ends a newer one — server-races
    # review, 2026-12-04)
    assert is_integer(req)

    assert Requests.pending_for_driver(did) == []
  end

  test "the rider away a moment (within the grace): the request stands", %{rider: r, driver: d} do
    :ets.insert(:ride_requests, {r.id, d.id, long_ago()})
    Geo.user_disconnected(r.id)

    Sweeper.sweep_now()

    did = d.id
    assert %{driver_id: ^did} = Requests.open_request_of(r.id)
  end

  # (no timer: "expired" would say why, and say it wrongly — the app says
  # the fact, as on coming back: owner's rule, facts not reasons)
  test "the app never says a request expired" do
    app = File.read!("priv/static/app.js")
    refute app =~ ~s[t("Request expired]
    assert app =~ ~s[t("Your ride request ended — ask again if you still need a ride")]
  end

  # (review round 1: the repair pass took a request's message place once
  # it was older than its 5-minute patience — fine when nothing lived
  # longer. An hour-old request out for an Accept — taken out while the ride
  # starts, put back if that fails — must keep its place)
  test "an old request out for an Accept keeps its place among the messages", %{
    rider: r,
    driver: d
  } do
    ts = long_ago()
    place = {r.id, d.id, ts}
    :ets.insert(:request_after, {place, 42})
    # (out for an Accept: not in the table, its rider marked as accepting)
    :ets.insert(:ride_requests_accepting, {r.id, {self(), {make_ref(), 0}}})

    Hoodride.Requests.heal_index(300)

    assert :ets.lookup(:request_after, place) == [{place, 42}]
  end

  # (review round 1: the chat step read the clock again — a rider crossing
  # the grace between the two steps lost the chat while the request stood)
  test "a chat isn't ended while a request between the two still stands", %{rider: r, driver: d} do
    {:ok, _} = Hoodride.Chat.send_message(%{id: r.id, name: "NeR", photo: nil}, d.id, "omw?")
    :ets.insert(:ride_requests, {r.id, d.id, now()})
    :ets.insert(:requests_by_driver, {{d.id, r.id}, now()})
    Geo.user_disconnected(r.id)
    :ets.insert(:geo_presence, {r.id, :grace, long_ago()})

    # the chat step alone (the request step had looked a moment before,
    # with the rider not yet past the grace)
    Sweeper.sweep_empty_room_chats()

    assert Hoodride.Chat.conversations_for(r.id) != []
  end

  # (full review, 2026-12-04) the driver's car taken off the map — offline,
  # the grace, a frozen car: every request waiting on them is declined. The
  # riders were told; the DRIVER's app wasn't — with no timer any more, his
  # 📋 Requests list showed them waiting until a reload
  test "every request declined at once: the driver is told too", %{rider: r, driver: d} do
    ts = now()
    :ets.insert(:ride_requests, {r.id, d.id, ts})
    :ets.insert(:requests_by_driver, {{d.id, r.id}, ts})

    Requests.decline_all_for_driver(d.id)

    rid = r.id
    assert_received %Phoenix.Socket.Broadcast{event: "request_declined", topic: "user:" <> _}

    assert_received %Phoenix.Socket.Broadcast{
      event: "request_expired_driver",
      payload: %{from_id: ^rid, req: req}
    }

    # (which request: a late one never ends a newer one — server-races
    # review, 2026-12-04)
    assert is_integer(req)
  end

  # (full review round 3, 2026-12-04) the repair pass declining one request
  # (the driver off the map or in a ride): the driver told as well
  test "a request the repair pass declines: the driver is told too", %{rider: r, driver: d} do
    ts = now()
    :ets.insert(:ride_requests, {r.id, d.id, ts})
    :ets.insert(:requests_by_driver, {{d.id, r.id}, ts})
    here(r.id)
    # (off the map — the request is no longer lawful)
    :ets.delete(:geo_drivers, d.id)

    Sweeper.sweep_now()

    rid = r.id
    assert_received %Phoenix.Socket.Broadcast{event: "request_declined"}

    assert_received %Phoenix.Socket.Broadcast{
      event: "request_expired_driver",
      payload: %{from_id: ^rid, req: req}
    }

    # (which request: a late one never ends a newer one — server-races
    # review, 2026-12-04)
    assert is_integer(req)
  end

  # (round E review, 2026-12-05) an Accept that fails because the rider
  # signed out meanwhile ends the request — the driver told too (his list
  # showed it waiting, Accept saying only "Couldn't accept")
  test "an Accept failing as the rider signed out: the driver is told the request ended", %{
    rider: r,
    driver: d
  } do
    here(r.id)
    :ok = Requests.create(r, d.id)
    assert_receive %Phoenix.Socket.Broadcast{event: "request"}

    assert {:error, _} = Requests.accept(d, r.id, fn -> false end)

    rid = r.id

    assert_receive %Phoenix.Socket.Broadcast{
      event: "request_expired_driver",
      payload: %{from_id: ^rid, req: req}
    }

    assert is_integer(req)
  end

  # (rounds J2/J4, 2026-12-05) a page's version note is kept through a
  # dropped socket, cleared once they're gone past the grace
  test "a version note: kept while they're around, cleared when gone past the grace", %{
    rider: r,
    driver: d
  } do
    Requests.note_protocol(d.id, 5)
    Requests.note_protocol(r.id, 6)
    Geo.user_disconnected(r.id)
    :ets.insert(:geo_presence, {r.id, :grace, long_ago()})

    Sweeper.sweep_now()

    assert Requests.protocol_of(d.id) == 5
    assert Requests.protocol_of(r.id) == nil
  end
end
