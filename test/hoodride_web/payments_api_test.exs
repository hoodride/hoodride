defmodule HoodrideWeb.PaymentsApiTest do
  @moduledoc """
  "Payment I accept" (owner, 2026-12-02; Hoodride.Payments for the rules):
  a driver's payment methods, saved with `POST /api/payments` and read with
  the car (`GET /api/car`); required to go online, as the car is; shown ONLY
  where the car is — to riders: a car's card (`reveal`), a ride, a waiting
  request, after a reload. Other drivers never get them.
  """
  use HoodrideWeb.ConnCase, async: false

  require Phoenix.ChannelTest
  import Phoenix.ChannelTest, only: [subscribe_and_join: 3, assert_reply: 2, assert_reply: 3]

  alias Hoodride.{Accounts, Geo, Requests, Rides, TestClient}

  @endpoint HoodrideWeb.Endpoint
  @cell "882a1072c7fffff"
  @civic %{"color" => "Gray", "make" => "Honda", "model" => "Civic"}

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    :ok
  end

  defp user(key) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "dev", provider_id: key, name: key})
    u
  end

  defp signed_in(conn, u), do: init_test_session(conn, Hoodride.TestHelpers.session_for(u.id))

  defp set_payments(conn, u, tags),
    do: Hoodride.TestHelpers.post_json(signed_in(conn, u), "/api/payments", %{"payments" => tags})

  defp read(u), do: json_response(get(signed_in(build_conn(), u), "/api/car"), 200)

  describe "saving them" do
    test "saved tidied, and read back with the car", %{conn: conn} do
      u = user("pay-a")

      assert json_response(set_payments(conn, u, ["  Cash ", "Venmo"]), 200) == %{
               "payments" => ["Cash", "Venmo"]
             }

      assert read(u)["payments"] == ["Cash", "Venmo"]
    end

    test "none yet: an empty list", %{conn: _} do
      assert read(user("pay-b")) == %{"car" => nil, "payments" => []}
    end

    test "a refused tag: which and why, and nothing changes", %{conn: conn} do
      u = user("pay-c")
      json_response(set_payments(conn, u, ["Cash"]), 200)

      assert json_response(
               set_payments(build_conn(), u, ["Zelle", "venmo.com/jake", "zelle"]),
               400
             ) ==
               %{
                 "error" => "invalid",
                 "tags" => [
                   %{"index" => 1, "why" => "contact"},
                   %{"index" => 2, "why" => "duplicate"}
                 ]
               }

      assert read(u)["payments"] == ["Cash"]
    end

    test "none, more than 5, or not a list of text: refused", %{conn: conn} do
      u = user("pay-d")
      assert json_response(set_payments(conn, u, []), 400) == %{"error" => "none"}

      assert json_response(set_payments(build_conn(), u, ~w(a1 b2 c3 d4 e5 f6)), 400) == %{
               "error" => "count"
             }

      for bad <- ["Cash", [1], nil, %{"x" => 1}],
          do:
            assert(json_response(set_payments(build_conn(), u, bad), 400) == %{"error" => "bad"})

      assert json_response(
               Hoodride.TestHelpers.post_json(signed_in(build_conn(), u), "/api/payments", %{}),
               400
             ) ==
               %{"error" => "bad"}

      assert read(u)["payments"] == []
    end

    test "24 counted as X counts is fine; 25 not", %{conn: conn} do
      u = user("pay-e")
      assert json_response(set_payments(conn, u, [String.duplicate("a", 24)]), 200)

      assert %{"tags" => [%{"why" => "long"}]} =
               json_response(set_payments(build_conn(), u, [String.duplicate("a", 25)]), 400)
    end

    test "signed out: 401", %{conn: conn} do
      assert json_response(
               Hoodride.TestHelpers.post_json(conn, "/api/payments", %{"payments" => ["Cash"]}),
               401
             )
    end

    test "not JSON: refused (only its own field, never the address)", %{conn: conn} do
      u = user("pay-f")
      res = post(signed_in(conn, u), "/api/payments?payments[]=Cash", %{})
      assert res.status in [400, 415]
      assert read(u)["payments"] == []
    end

    test "the database can't answer: 503, never a half save", %{conn: conn} do
      u = user("pay-g")
      conn = signed_in(conn, u)
      Hoodride.Repo.query!("ALTER TABLE users RENAME TO users_away")

      assert json_response(
               Hoodride.TestHelpers.post_json(conn, "/api/payments", %{"payments" => ["Cash"]}),
               503
             ) ==
               %{"error" => "busy"}
    end
  end

  describe "going online needs them, as it needs a car" do
    # today's app joins with its protocol
    defp join!(u, v \\ HoodrideWeb.WorldChannel.protocol()) do
      {:ok, socket} =
        Phoenix.ChannelTest.connect(HoodrideWeb.UserSocket, %{},
          connect_info: %{session: Hoodride.TestHelpers.session_for(u.id)}
        )

      {:ok, _, chan} = subscribe_and_join(socket, "user:#{u.id}", %{"v" => v})
      chan
    end

    # (owner, 2026-12-02 — one release) a page from before payment methods
    # went online with just the car; that release is past (removed with
    # protocol 6, 2026-12-04): any page, old or new, needs a way to pay
    test "a page from before (protocol 4, or none): a car alone is no longer enough" do
      old = user("pay-old")
      {:ok, _} = Accounts.set_car(old.id, @civic)
      chan = join!(old, 4)
      ref = Phoenix.ChannelTest.push(chan, "driver_update", %{"spot" => "892a1072c67ffff"})
      assert_reply ref, :error, %{reason: "no_payment"}
      assert Geo.driver_cell(old.id) == nil

      older = user("pay-older")
      {:ok, _} = Accounts.set_car(older.id, @civic)

      {:ok, socket} =
        Phoenix.ChannelTest.connect(HoodrideWeb.UserSocket, %{},
          connect_info: %{session: Hoodride.TestHelpers.session_for(older.id)}
        )

      {:ok, _, chan2} = subscribe_and_join(socket, "user:#{older.id}", %{})
      ref = Phoenix.ChannelTest.push(chan2, "driver_update", %{"spot" => "892a1072c67ffff"})
      assert_reply ref, :error, %{reason: "no_payment"}
    end

    test "a car but no payment methods: refused, never on the map; once saved, it counts" do
      d = user("pay-gate")
      {:ok, _} = Accounts.set_car(d.id, @civic)
      chan = join!(d)

      ref = Phoenix.ChannelTest.push(chan, "driver_update", %{"spot" => "892a1072c67ffff"})
      assert_reply ref, :error, %{reason: "no_payment"}
      assert Geo.driver_cell(d.id) == nil

      {:ok, _} = Accounts.set_payments(d.id, ["Cash"])
      ref = Phoenix.ChannelTest.push(chan, "driver_update", %{"spot" => "892a1072c67ffff"})
      assert_reply ref, :ok
      assert Geo.driver_cell(d.id) != nil
    end

    test "no car and no payment methods: the car is asked for first" do
      d = user("pay-gate2")
      chan = join!(d)
      ref = Phoenix.ChannelTest.push(chan, "driver_update", %{"spot" => "892a1072c67ffff"})
      assert_reply ref, :error, %{reason: "no_car"}
    end

    # (admin batch 2 — Hoodride.Approvals) with "Drivers only" on: refused
    # until an admin approves, never on the map; approved, it counts
    test "approvals on: not approved — refused, never on the map; approved, it counts" do
      d = user("pay-appr")
      Hoodride.TestHelpers.give_car(d.id)
      :ok = Hoodride.Approvals.set_mode("drivers", "google:a")
      on_exit(fn -> Hoodride.Repo.delete_all("settings") && Hoodride.Admin.forget_settings() end)
      chan = join!(d)

      ref = Phoenix.ChannelTest.push(chan, "driver_update", %{"spot" => "892a1072c67ffff"})
      # (where driving stands too — the app said "Apply" to someone turned
      # down: review round 2)
      assert_reply ref, :error, %{reason: "not_approved", drive: %{status: "none", reason: nil}}
      assert Geo.driver_cell(d.id) == nil
      :ok = Hoodride.Approvals.reject(d.id, "Not from our area", "google:a")
      ref = Phoenix.ChannelTest.push(chan, "driver_update", %{"spot" => "892a1072c67ffff"})

      assert_reply ref, :error, %{
        reason: "not_approved",
        drive: %{status: "rejected", reason: "Not from our area"}
      }

      :ok = Hoodride.Approvals.approve(d.id, "google:a")
      ref = Phoenix.ChannelTest.push(chan, "driver_update", %{"spot" => "892a1072c67ffff"})
      assert_reply ref, :ok
      assert Geo.driver_cell(d.id) != nil
    end

    test "Accounts.ready_to_drive?/1" do
      d = user("pay-ready")
      assert Accounts.ready_to_drive?(d.id) == :no_car
      {:ok, _} = Accounts.set_car(d.id, @civic)
      assert Accounts.ready_to_drive?(d.id) == :no_payment
      {:ok, _} = Accounts.set_payments(d.id, ["Free"])
      assert Accounts.ready_to_drive?(d.id) == true
    end
  end

  test "the privacy policy says riders see them, they're kept with the account, and no payments pass through" do
    html = File.read!("priv/static/privacy.html")
    assert html =~ "and the ways you take payment, as you set them in the app"
    assert html =~ "your car and the ways you take payment if you drive"
    assert html =~ "{brand} doesn't handle payments or ask for payment details"
  end

  describe "who sees them: where the car goes, riders only" do
    defp drive(u), do: Geo.driver_update(%{id: u.id, name: u.name, photo: nil}, @cell, nil)

    defp driver(key) do
      d = user(key)
      {:ok, _} = Accounts.set_car(d.id, @civic)
      {:ok, _} = Accounts.set_payments(d.id, ["Free", "Cash"])
      d
    end

    test "a rider tapping the car: one tap, and a batch" do
      d = driver("pay-d1")
      drive(d)
      rider = TestClient.start(:pay_rider, user("pay-r1"))
      {:ok, _} = TestClient.request(rider, "world", "sync", %{"geo" => [@cell]})

      assert {:ok, %{payments: ["Free", "Cash"]}} =
               TestClient.request(rider, "world", "reveal", %{"id" => d.id})

      assert {:ok, %{users: [%{payments: ["Free", "Cash"]}]}} =
               TestClient.request(rider, "world", "reveal", %{"ids" => [d.id]})
    end

    test "a driver tapping a ✋: none — even if that rider once drove" do
      hand = driver("pay-h1")
      Geo.hand_up(hand.id, @cell, nil)
      d = user("pay-d2")
      drive(d)
      viewer = TestClient.start(:pay_driver, d)
      {:ok, _} = TestClient.request(viewer, "world", "sync", %{"geo" => [@cell]})
      assert {:ok, revealed} = TestClient.request(viewer, "world", "reveal", %{"id" => hand.id})
      refute Map.has_key?(revealed, :payments)
    end

    test "a ride: the rider gets the driver's; the driver none of the rider's; and after a reload",
         %{conn: conn} do
      d = driver("pay-d3")
      r = driver("pay-r3")
      HoodrideWeb.Endpoint.subscribe("user:#{r.id}")
      HoodrideWeb.Endpoint.subscribe("user:#{d.id}")
      {:ok, _} = Rides.start_ride(r.id, d.id)
      rt = "user:#{r.id}"
      dt = "user:#{d.id}"

      assert_receive %Phoenix.Socket.Broadcast{
        topic: ^rt,
        event: "ride_started",
        payload: %{peer: to_rider}
      }

      assert to_rider.payments == ["Free", "Cash"]

      assert_receive %Phoenix.Socket.Broadcast{
        topic: ^dt,
        event: "ride_started",
        payload: %{peer: to_driver}
      }

      refute Map.has_key?(to_driver, :payments)

      assert json_response(get(signed_in(conn, r), "/api/state"), 200)["ride"]["peer"]["payments"] ==
               ["Free", "Cash"]
    end

    test "a waiting request: the rider's app has them for the car it asked", %{conn: conn} do
      d = driver("pay-d4")
      drive(d)
      r = user("pay-r4")
      :ok = Requests.create(%{id: r.id, name: r.name, photo: nil}, d.id)

      assert json_response(get(signed_in(conn, r), "/api/state"), 200)["open_request"]["driver"][
               "payments"
             ] ==
               ["Free", "Cash"]
    end

    test "deleting the account deletes them with it" do
      d = driver("pay-d5")
      :ok = Hoodride.AccountDeletion.delete(d.id)
      assert Hoodride.Repo.query!("SELECT count(*) FROM users WHERE id = ?", [d.id]).rows == [[0]]
    end
  end
end
