defmodule HoodrideWeb.RidePhoneTest do
  @moduledoc """
  Your phone number, if you added one (owner, 2026-12-03): kept on your own
  phone, sent to your ride partner when the ride starts, for something left
  behind. The server passes it on and keeps no copy — not in the ride, not
  in a table, not in a log — and it reaches only someone seated in this
  ride. A partner who joins later (offline, reloaded) gets it too: their
  join says "partner_here" and the other app sends it again.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  import ExUnit.CaptureLog
  @endpoint HoodrideWeb.Endpoint

  alias Hoodride.Rides

  @number "+1 (555) 010-2000"

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Hoodride.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Hoodride.Repo, {:shared, self()})
    Hoodride.TestHelpers.scrub_live_state()

    {:ok, rider} =
      Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: "ph-r", name: "PhR"})

    {:ok, driver} =
      Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: "ph-d", name: "PhD"})

    {:ok, ride_id} = Rides.start_ride(rider.id, driver.id)
    %{rider: rider, driver: driver, ride_id: ride_id}
  end

  defp connect_as(user) do
    {:ok, socket} =
      connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(user.id)}
      )

    socket
  end

  defp barrier(chan) do
    ref = push(chan, "arrived", %{})
    assert_reply ref, _status, _
  end

  test "the number reaches the partner — as sent, from whom", %{rider: r, driver: d, ride_id: id} do
    {:ok, _, rchan} = join(connect_as(r), "ride:#{id}", %{})
    {:ok, _, dchan} = join(connect_as(d), "ride:#{id}", %{})
    rid = r.id

    push(rchan, "phone", %{"phone" => @number})
    barrier(rchan)
    barrier(dchan)
    assert_push "peer_phone", %{from: ^rid, phone: @number}
  end

  test "a partner joining later: told the other is here, so the number is sent again",
       %{rider: r, driver: d, ride_id: id} do
    {:ok, _, rchan} = join(connect_as(r), "ride:#{id}", %{})
    did = d.id
    # (the driver not there yet: what the rider sends now reaches nobody)
    push(rchan, "phone", %{"phone" => @number})
    barrier(rchan)
    refute_push "peer_phone", %{}

    {:ok, _, dchan} = join(connect_as(d), "ride:#{id}", %{})
    barrier(dchan)
    barrier(rchan)
    # the rider's channel hears the driver arrive — its app sends again
    assert_push "partner_here", %{from: ^did}
  end

  # (review round 2, 2026-12-03) pasted from Contacts on a Mac: wrapped in
  # invisible direction marks — the same check as the app's
  test "invisible formatting marks around a pasted number are taken out", %{
    rider: r,
    driver: d,
    ride_id: id
  } do
    {:ok, _, rchan} = join(connect_as(r), "ride:#{id}", %{})
    {:ok, _, dchan} = join(connect_as(d), "ride:#{id}", %{})

    push(rchan, "phone", %{"phone" => <<0x202D::utf8>> <> @number <> <<0x202C::utf8>>})
    barrier(rchan)
    barrier(dchan)
    assert_push "peer_phone", %{phone: @number}
  end

  # (owner, 2026-12-03) at least 4 digits (Niue's landlines), no digit
  # maximum (a number with its 00 / 011 exit code), at most 32 characters
  test "short island numbers and long ones with an exit code are passed on", %{
    rider: r,
    driver: d,
    ride_id: id
  } do
    {:ok, _, rchan} = join(connect_as(r), "ride:#{id}", %{})
    {:ok, _, dchan} = join(connect_as(d), "ride:#{id}", %{})

    for n <- ["4747", "00 49 30 1234 5678 9012", String.duplicate("1", 32)] do
      push(rchan, "phone", %{"phone" => n})
      barrier(rchan)
      barrier(dchan)
      assert_push "peer_phone", %{phone: ^n}
    end
  end

  test "not a number: refused, nothing relayed", %{rider: r, driver: d, ride_id: id} do
    {:ok, _, rchan} = join(connect_as(r), "ride:#{id}", %{})
    {:ok, _, dchan} = join(connect_as(d), "ride:#{id}", %{})

    for bad <- [
          "call me",
          "123",
          String.duplicate("1", 33),
          "<b>5550102000</b>",
          5_550_102_000,
          nil
        ] do
      ref = push(rchan, "phone", %{"phone" => bad})
      assert_reply ref, :error, %{reason: "bad_request"}
    end

    barrier(dchan)
    refute_push "peer_phone", %{}
  end

  test "the ride over (the sender's seat gone): nothing relayed", %{
    rider: r,
    driver: d,
    ride_id: id
  } do
    {:ok, _, rchan} = join(connect_as(r), "ride:#{id}", %{})
    {:ok, _, dchan} = join(connect_as(d), "ride:#{id}", %{})
    :ets.delete(:rides_by_user, r.id)

    push(rchan, "phone", %{"phone" => @number})
    barrier(rchan)
    barrier(dchan)
    refute_push "peer_phone", %{}
  end

  test "the receiver's seat gone (the end in between): nothing reaches them",
       %{rider: r, driver: d, ride_id: id} do
    {:ok, _, rchan} = join(connect_as(r), "ride:#{id}", %{})
    {:ok, _, dchan} = join(connect_as(d), "ride:#{id}", %{})
    :ets.delete(:rides_by_user, d.id)

    push(rchan, "phone", %{"phone" => @number})
    barrier(rchan)
    barrier(dchan)
    refute_push "peer_phone", %{}
  end

  test "kept nowhere on the server: not in the ride, not in any table, not in the log",
       %{rider: r, driver: d, ride_id: id} do
    {:ok, _, rchan} = join(connect_as(r), "ride:#{id}", %{})
    {:ok, _, dchan} = join(connect_as(d), "ride:#{id}", %{})

    log =
      capture_log([level: :debug], fn ->
        Logger.configure(level: :debug)

        try do
          push(rchan, "phone", %{"phone" => @number})
          barrier(rchan)
          barrier(dchan)
        after
          Logger.configure(level: :warning)
        end
      end)

    assert_push "peer_phone", %{phone: @number}
    # (its own digits — "555" alone can be in a random id)
    refute log =~ "010-2000" or log =~ "0102000", "the number in the log:\n" <> log

    {:ok, st} = Rides.get(id)
    refute inspect(st) =~ "010-2000", "the number in the ride"

    for t <- :ets.all(), is_atom(t), :ets.info(t, :protection) != :private do
      refute inspect(:ets.tab2list(t), limit: :infinity, printable_limit: :infinity) =~ "010-2000",
             "the number in #{t}"
    end
  end
end
