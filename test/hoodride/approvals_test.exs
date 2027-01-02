defmodule Hoodride.ApprovalsTest do
  @moduledoc """
  Approvals (admin batch 2, part 3 — owner, 2026-12-11; Hoodride.Approvals):
  the admin's setting — Off, Drivers only, Everyone (Mastodon's "approval
  required" mode). On: every account needs an admin's OK — those made
  before too — admins always count as approved. Approve, turn down (a
  reason optional); the queue; going online as a driver.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{Accounts, Admin, Approvals, Repo}

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("settings")
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)
    :ok
  end

  defp user(sub, name \\ "Bo") do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: name})
    Accounts.get_user(u.id)
  end

  test "off by default: everyone may" do
    assert Approvals.mode() == "off"
    u = user("g-bo")
    assert Approvals.may_use?(u)
    assert Approvals.may_drive?(u)
  end

  describe "the setting" do
    test "saved, recorded; anything else refused" do
      assert Approvals.set_mode("drivers", "google:a") == :ok
      assert Approvals.mode() == "drivers"
      assert [%{action: "approval_mode", note: "drivers"} | _] = Admin.actions()
      assert Approvals.set_mode("sometimes", "google:a") == {:error, :mode}
      assert Approvals.mode() == "drivers"
    end
  end

  describe "Drivers only" do
    setup do
      :ok = Approvals.set_mode("drivers", "google:a")
      :ok
    end

    test "riders unaffected; driving needs approval" do
      u = user("g-bo")
      assert Approvals.may_use?(u)
      refute Approvals.may_drive?(u)
      :ok = Approvals.approve(u.id, "google:a")
      assert Approvals.may_drive?(Accounts.get_user(u.id))
    end

    test "an admin always may" do
      u = user("g-adm")
      Repo.insert_all("admins", [%{identity: "google:g-adm", inserted_at: 1}])
      assert Approvals.may_drive?(u)
    end

    test "going online: refused until approved (Accounts.ready_to_drive?)" do
      u = user("g-bo")
      Hoodride.TestHelpers.give_car(u.id)
      assert Accounts.ready_to_drive?(u.id) == :not_approved
      :ok = Approvals.approve(u.id, "google:a")
      assert Accounts.ready_to_drive?(u.id) == true
    end
  end

  describe "Everyone" do
    setup do
      :ok = Approvals.set_mode("everyone", "google:a")
      :ok
    end

    test "nobody may use the app until approved — accounts made before too" do
      u = user("g-bo")
      refute Approvals.may_use?(u)
      refute Approvals.may_drive?(u)
      :ok = Approvals.approve(u.id, "google:a")
      assert Approvals.may_use?(Accounts.get_user(u.id))
    end

    test "turned off again: everyone may, as before" do
      u = user("g-bo")
      refute Approvals.may_use?(u)
      :ok = Approvals.set_mode("off", "google:a")
      assert Approvals.may_use?(u)
    end
  end

  # (owner, 2026-12-31) with Everyone on, opening the app asks by itself; the
  # setting then made Drivers only, someone who never asked to drive stood in
  # the queue as if they had
  describe "Everyone left: who asked only by opening the app" do
    test "out of the queue — for Drivers only and for Off" do
      for mode <- ["drivers", "off"] do
        :ok = Approvals.set_mode("everyone", "google:a")
        u = user("g-auto-#{mode}")
        :ok = Approvals.apply(u.id)
        assert Approvals.waiting_count() == 1
        :ok = Approvals.set_mode(mode, "google:a")
        assert Approvals.waiting() == [], mode
        assert Approvals.status(Accounts.get_user(u.id)) == {:none, nil}
      end
    end

    test "asked to drive before Everyone was on: still there" do
      :ok = Approvals.set_mode("drivers", "google:a")
      u = user("g-drv")
      :ok = Approvals.apply(u.id)
      Repo.update_all(from(x in "users", where: x.id == ^u.id), set: [applied_at: 1000])
      :ok = Approvals.set_mode("everyone", "google:a")
      :ok = Approvals.set_mode("drivers", "google:a")
      assert [%{id: id}] = Approvals.waiting()
      assert id == u.id
    end

    test "Everyone saved again meanwhile: still since it was first on" do
      :ok = Approvals.set_mode("everyone", "google:a")
      u = user("g-auto")
      :ok = Approvals.apply(u.id)
      Repo.update_all(from(x in "users", where: x.id == ^u.id), set: [applied_at: 1000])

      Repo.update_all(from(s in "settings", where: s.key == "approval_everyone_at"),
        set: [value: "1000"]
      )

      _ = Admin.reload_settings()
      :ok = Approvals.set_mode("everyone", "google:a")
      assert [_] = Approvals.waiting()
      :ok = Approvals.set_mode("drivers", "google:a")
      assert Approvals.waiting() == []
    end

    # (review, 2027-01-01) approved, banned or made an admin meanwhile: their
    # own asking, by opening the app, came back later as "asked to drive"
    test "approved, banned or an admin when it's turned off — undone later: never in the queue" do
      :ok = Approvals.set_mode("everyone", "google:a")
      [ok, ban, adm] = for s <- ["g-ok", "g-ban", "g-adm"], do: user(s)
      for u <- [ok, ban, adm], do: :ok = Approvals.apply_opening(u.id)
      :ok = Approvals.approve(ok.id, "google:a")
      Repo.update_all(from(x in "users", where: x.id == ^ban.id), set: [banned_at: 5])
      Repo.insert_all("admins", [%{identity: "google:g-adm", inserted_at: 5}])
      :ok = Approvals.set_mode("drivers", "google:a")

      :ok = Approvals.take_back(ok.id, "google:a")
      Repo.update_all(from(x in "users", where: x.id == ^ban.id), set: [banned_at: nil])
      Repo.delete_all("admins")
      assert Approvals.waiting() == []
      for u <- [ok, ban, adm], do: assert(Accounts.get_user(u.id).applied_at == nil)
    end

    # (round 2) turned down meanwhile, then approved, and that taken back
    test "turned down when it's turned off: still told why; approved and taken back later: not in the queue" do
      :ok = Approvals.set_mode("everyone", "google:a")
      u = user("g-no")
      :ok = Approvals.apply_opening(u.id)
      :ok = Approvals.reject(u.id, "Not here", "google:a")
      :ok = Approvals.set_mode("drivers", "google:a")
      assert Approvals.status(Accounts.get_user(u.id)) == {:rejected, "Not here"}
      :ok = Approvals.approve(u.id, "google:a")
      :ok = Approvals.take_back(u.id, "google:a")
      assert Approvals.waiting() == []
      assert Approvals.status(Accounts.get_user(u.id)) == {:none, nil}
    end

    # (two admins at once: the other's save is in the database, this one's
    # copy in memory not yet)
    test "another admin's Everyone just saved: what was on is the database's, not memory's" do
      :ok = Approvals.set_mode("drivers", "google:a")
      u = user("g-auto")
      :ok = Approvals.apply(u.id)
      now = System.os_time(:second)

      Repo.insert_all(
        "settings",
        [
          %{key: "approval", value: "everyone", updated_at: now},
          %{key: "approval_everyone_at", value: "#{now - 5}", updated_at: now}
        ],
        on_conflict: {:replace, [:value]},
        conflict_target: :key
      )

      :ok = Approvals.set_mode("off", "google:b")
      assert Accounts.get_user(u.id).applied_at == nil
      assert Admin.setting("approval_everyone_at") == nil
    end

    test "a restart meanwhile: cleared all the same" do
      :ok = Approvals.set_mode("everyone", "google:a")
      u = user("g-auto")
      :ok = Approvals.apply_opening(u.id)
      Admin.forget_settings()
      :ok = Approvals.set_mode("drivers", "google:a")
      assert Approvals.waiting() == []
    end

    # (a server with Everyone on since before the time was kept — updated
    # meanwhile: the activity log has it)
    test "on since before the update: the time from the log — since first on, not the last save" do
      :ok = Approvals.set_mode("drivers", "google:a")
      early = user("g-early")
      :ok = Approvals.apply(early.id)
      Repo.update_all(from(x in "users", where: x.id == ^early.id), set: [applied_at: 500])
      Repo.update_all("admin_actions", set: [at: 400])
      :ok = Approvals.set_mode("everyone", "google:a")
      Repo.update_all(from(x in "admin_actions", where: x.note == "everyone"), set: [at: 1000])
      auto = user("g-auto")
      :ok = Approvals.apply(auto.id)
      Repo.update_all(from(x in "users", where: x.id == ^auto.id), set: [applied_at: 1500])
      :ok = Approvals.set_mode("everyone", "google:a")
      :ok = Admin.delete_setting("approval_everyone_at")
      :ok = Approvals.set_mode("drivers", "google:a")
      assert Enum.map(Approvals.waiting(), & &1.id) == [early.id]
    end

    test "no time known at all: nobody taken out on a guess" do
      :ok = Approvals.set_mode("everyone", "google:a")
      :ok = Approvals.apply(user("g-auto").id)
      :ok = Admin.delete_setting("approval_everyone_at")
      Repo.delete_all("admin_actions")
      :ok = Approvals.set_mode("drivers", "google:a")
      assert [_] = Approvals.waiting()
    end

    # (opening the app read "Everyone" the moment before it was turned off)
    test "opening the app as Everyone is turned off: never in the queue" do
      u = user("g-late")

      for mode <- ["drivers", "off"] do
        :ok = Approvals.set_mode(mode, "google:a")
        assert Approvals.apply_opening(u.id) == :off
        assert Accounts.get_user(u.id).applied_at == nil
      end

      :ok = Approvals.set_mode("everyone", "google:a")
      assert Approvals.apply_opening(u.id) == :ok
      assert is_integer(Accounts.get_user(u.id).applied_at)
    end

    test "decided already: the decision kept" do
      :ok = Approvals.set_mode("everyone", "google:a")
      yes = user("g-yes")
      no = user("g-no")
      for u <- [yes, no], do: :ok = Approvals.apply(u.id)
      :ok = Approvals.approve(yes.id, "google:a")
      :ok = Approvals.reject(no.id, "no", "google:a")
      :ok = Approvals.set_mode("drivers", "google:a")
      assert Approvals.status(Accounts.get_user(yes.id)) == {:approved, nil}
      assert Approvals.status(Accounts.get_user(no.id)) == {:rejected, "no"}
    end
  end

  describe "asking, approving, turning down" do
    test "asking puts them in the queue once; status waiting" do
      u = user("g-bo")
      assert Approvals.apply(u.id) == :ok
      assert Approvals.apply(u.id) == :ok
      assert [%{id: id, name: "Bo"}] = Approvals.waiting()
      assert id == u.id
      assert Approvals.status(Accounts.get_user(u.id)) == {:waiting, nil}
    end

    # (round 16) asked, then made an admin: approved as one — out of the
    # queue and its count (Turning them down disconnected an admin)
    test "asked, then made an admin: not in the queue, not counted" do
      u = user("g-bo")
      :ok = Approvals.apply(u.id)
      id = u.id
      assert [%{id: ^id}] = Approvals.waiting()
      assert Approvals.waiting_count() == 1
      Repo.insert_all("admins", [%{identity: "google:g-bo", inserted_at: 1}])
      assert Approvals.waiting() == []
      assert Approvals.waiting_count() == 0
    end

    test "approved: out of the queue, recorded" do
      u = user("g-bo")
      :ok = Approvals.apply(u.id)
      assert [_] = Approvals.waiting()
      assert Approvals.approve(u.id, "google:a") == :ok
      assert Approvals.waiting() == []
      assert Approvals.status(Accounts.get_user(u.id)) == {:approved, nil}
      assert [%{action: "approve", by: "google:a"} | _] = Admin.actions()
    end

    test "turned down, with a reason or without; out of the queue; asking again doesn't put them back" do
      u = user("g-bo")
      :ok = Approvals.apply(u.id)
      assert [_] = Approvals.waiting()
      assert Approvals.reject(u.id, " Not from our area ", "google:a") == :ok
      assert Approvals.status(Accounts.get_user(u.id)) == {:rejected, "Not from our area"}
      :ok = Approvals.apply(u.id)
      assert Approvals.waiting() == []

      v = user("g-cy", "Cy")
      :ok = Approvals.apply(v.id)
      assert Approvals.reject(v.id, "", "google:a") == :ok
      assert Approvals.status(Accounts.get_user(v.id)) == {:rejected, nil}
    end

    # approved, connected, then turned down with Everyone or Drivers only
    # on: told to reconnect at once, as turning the setting on does —
    # their next pass is checked (review round 1)
    test "an approved person turned down: their connections told to reconnect; with Off, not" do
      for {mode, told?} <- [{"everyone", true}, {"drivers", true}, {"off", false}] do
        :ok = Approvals.set_mode(mode, "google:a")
        u = user("g-#{mode}")
        :ok = Approvals.approve(u.id, "google:a")
        HoodrideWeb.Endpoint.subscribe("user_socket:#{u.id}")
        :ok = Approvals.reject(u.id, nil, "google:a")

        if told?,
          do: assert_receive(%Phoenix.Socket.Broadcast{event: "disconnect"}),
          else: refute_receive(%Phoenix.Socket.Broadcast{event: "disconnect"}, 100)
      end
    end

    # (review round 2) a ride's end checks its people again — under Drivers
    # only, the DRIVER: a rider may ride unapproved, never stopped
    test "a ride's end, Drivers only: the unapproved driver stopped, never the rider" do
      :ok = Approvals.set_mode("drivers", "google:a")
      rider = user("g-rider", "Ri")
      driver = user("g-driver", "Dr")
      HoodrideWeb.Endpoint.subscribe("user_socket:#{rider.id}")
      HoodrideWeb.Endpoint.subscribe("user_socket:#{driver.id}")
      # (back on the map after the ride)
      Hoodride.Geo.user_connected(driver.id)
      Hoodride.Geo.driver_update(%{id: driver.id, name: "Dr", photo: nil}, "apD", "apD-s", [])

      _ =
        :sys.get_state(
          GenServer.whereis({:via, PartitionSupervisor, {Hoodride.GeoWriters, driver.id}})
        )

      :ok = Approvals.after_ride(rider.id, driver.id)

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: "user_socket:" <> d},
                     1_000

      assert d == "#{driver.id}"
      refute_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 200
    end

    # (review round 2) stopped by Everyone: the ✋ down at once — it stayed
    # for drivers to see until the sweeper's grace ran out
    test "Everyone turned on: an unapproved rider's ✋ comes down at once" do
      u = user("g-hand")
      Hoodride.Geo.hand_up(u.id, "apC", "apC-h", [])
      assert Hoodride.Geo.hand_cell(u.id)
      # (connected: the setting stops those connected)
      Registry.register(Hoodride.UserChannels, u.id, nil)
      :ok = Approvals.set_mode("everyone", "google:a")

      _ =
        :sys.get_state(
          GenServer.whereis({:via, PartitionSupervisor, {Hoodride.GeoWriters, u.id}})
        )

      refute Hoodride.Geo.hand_cell(u.id)
    end

    # (round 54) a phone locked a moment ago — the connection gone, its car
    # and ✋ kept through the grace (5 min): the setting stopped only those
    # connected, so theirs stayed — the ✋ a driver could still take, the car
    # still asked. Everyone on the map or in the grace: checked too
    test "turned on: an unapproved person in the grace (not connected) — the ✋ and the car off at once" do
      rider = user("g-grace-rider", "Gr")
      driver = user("g-grace-driver", "Gd")

      for u <- [rider, driver] do
        Hoodride.Geo.user_connected(u.id)
        Hoodride.Geo.user_disconnected(u.id)
      end

      Hoodride.Geo.hand_up(rider.id, "apG", "apG-h", [])
      Hoodride.Geo.driver_update(%{id: driver.id, name: "Gd", photo: nil}, "apG", "apG-s", [])

      settle = fn id ->
        :sys.get_state(GenServer.whereis({:via, PartitionSupervisor, {Hoodride.GeoWriters, id}}))
      end

      settle.(rider.id)
      settle.(driver.id)
      assert Hoodride.Geo.hand_cell(rider.id) && Hoodride.Geo.driver_on_map?(driver.id)
      assert Registry.lookup(Hoodride.UserChannels, rider.id) == []

      :ok = Approvals.set_mode("everyone", "google:a")
      settle.(rider.id)
      settle.(driver.id)
      refute Hoodride.Geo.hand_cell(rider.id)
      refute Hoodride.Geo.driver_on_map?(driver.id)
    end

    # (round 55) …and only them: an APPROVED driver and an ADMIN in the
    # grace keep their car and ✋ (owner: admins count as approved) — the
    # round-54 sweep reaches the grace, so stopping everyone would take
    # theirs too. An unapproved rider's open request withdrawn (Everyone);
    # under Drivers only, a rider's ✋ and request stay (riders may ride
    # unapproved), the unapproved driver's car comes off
    test "turned on: approved people and admins in the grace left alone; requests withdrawn as the setting says" do
      ok_driver = user("g-ok-driver", "Ok")
      :ok = Approvals.approve(ok_driver.id, "google:a")
      admin = user("g-adm-hand", "Ad")
      Repo.insert_all("admins", [%{identity: "google:g-adm-hand", inserted_at: 1}])
      asker = user("g-asker", "As")
      bare = user("g-bare-driver", "Ba")

      settle = fn id ->
        :sys.get_state(GenServer.whereis({:via, PartitionSupervisor, {Hoodride.GeoWriters, id}}))
      end

      for u <- [ok_driver, admin, asker, bare] do
        Hoodride.Geo.user_connected(u.id)
        Hoodride.Geo.user_disconnected(u.id)
      end

      Hoodride.Geo.driver_update(%{id: ok_driver.id, name: "Ok", photo: nil}, "apK", "apK-s", [])
      Hoodride.Geo.driver_update(%{id: bare.id, name: "Ba", photo: nil}, "apK", "apK-t", [])
      Hoodride.Geo.hand_up(admin.id, "apK", "apK-h", [])
      Hoodride.Geo.hand_up(asker.id, "apK", "apK-i", [])
      for u <- [ok_driver, admin, asker, bare], do: settle.(u.id)
      :ok = Hoodride.Requests.create(%{id: asker.id, name: "As", photo: nil}, ok_driver.id)

      # Drivers only: the unapproved driver's car off; the rest stay
      :ok = Approvals.set_mode("drivers", "google:a")
      for u <- [ok_driver, admin, asker, bare], do: settle.(u.id)
      refute Hoodride.Geo.driver_on_map?(bare.id)
      assert Hoodride.Geo.driver_on_map?(ok_driver.id)
      assert Hoodride.Geo.hand_cell(admin.id)
      assert Hoodride.Geo.hand_cell(asker.id)
      assert Hoodride.Requests.open_request_of(asker.id)

      # Everyone: the unapproved rider's ✋ and request off; the approved
      # driver's car and the admin's ✋ stay
      :ok = Approvals.set_mode("everyone", "google:a")
      for u <- [ok_driver, admin, asker], do: settle.(u.id)
      refute Hoodride.Geo.hand_cell(asker.id)
      refute Hoodride.Requests.open_request_of(asker.id)
      assert Hoodride.Geo.driver_on_map?(ok_driver.id)
      assert Hoodride.Geo.hand_cell(admin.id)
    end

    # (round 55) a connection holding only the map (its own channel left —
    # a modified app; its grace then over): in no list the setting looked
    # at — the live map and drivers' names kept. The map's channels looked
    # at too, as a ban's close_connections does
    test "turned on: someone on the map channel alone told to reconnect" do
      u = user("g-map-only", "Mo")
      Registry.register(Hoodride.WorldChannels, u.id, self())
      HoodrideWeb.Endpoint.subscribe("user_socket:#{u.id}")
      :ok = Approvals.set_mode("everyone", "google:a")

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: "user_socket:" <> id},
                     1_000

      assert id == "#{u.id}"
    end

    # (round 56) a connection holding NO channel (all left — a modified app;
    # its grace over): in no list — and free to join again later. Every
    # open connection looked at (SocketStamps: one per admitted socket, as
    # long as it lives)
    test "turned on: a connection holding no channel told to reconnect" do
      u = user("g-bare-socket", "Bs")
      Registry.register(Hoodride.SocketStamps, u.id, 1)
      HoodrideWeb.Endpoint.subscribe("user_socket:#{u.id}")
      :ok = Approvals.set_mode("everyone", "google:a")

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: "user_socket:" <> id},
                     1_000

      assert id == "#{u.id}"
    end

    # (review round 3) the checks' generation never repeats after a
    # restart (a counter from boot did: an old session's note matched again)
    test "the checks' generation: a time, not a count from start-up" do
      :ok = Approvals.set_mode("everyone", "google:a")
      [t, _] = String.split(Approvals.epoch(), "-")
      assert String.to_integer(t) > System.os_time(:nanosecond) - 60_000_000_000
      # (and two changes in one clock step: two generations — round 4)
      e1 = Approvals.epoch()
      :ok = Approvals.set_mode("everyone", "google:a")
      refute Approvals.epoch() == e1
    end

    test "turned down with a reason on two lines (a form's CRLF): kept" do
      u = user("g-crlf")
      assert Approvals.reject(u.id, "line one\r\nline two", "google:a") == :ok
      assert Approvals.status(Accounts.get_user(u.id)) == {:rejected, "line one\nline two"}
    end

    test "turned down with a tab in the reason: kept, the tab a space" do
      u = user("g-tab")
      assert Approvals.reject(u.id, "one\ttwo", "google:a") == :ok
      assert Approvals.status(Accounts.get_user(u.id)) == {:rejected, "one two"}
    end

    # (round 11) saved, then taking people off failing (the database not
    # answering a read): the setting stands, said so — never "failed"
    test "the setting saved, taking people off fails: still :ok, the setting in force" do
      Registry.register(Hoodride.UserChannels, 424_242, nil)
      Repo.query!("ALTER TABLE users RENAME TO users_away")
      assert Approvals.set_mode("everyone", "google:a") == :ok
      assert Approvals.mode() == "everyone"
    end

    test "turned down, approved later by an admin" do
      u = user("g-bo")
      :ok = Approvals.reject(u.id, nil, "google:a")
      :ok = Approvals.approve(u.id, "google:a")
      assert Approvals.status(Accounts.get_user(u.id)) == {:approved, nil}
    end

    test "a reason too long: refused" do
      u = user("g-bo")
      long = String.duplicate("x", Hoodride.Limits.reject_reason_chars() + 1)
      assert Approvals.reject(u.id, long, "google:a") == {:error, :reason}
    end

    test "banned accounts aren't in the queue" do
      u = user("g-bo")
      :ok = Approvals.apply(u.id)
      id = u.id
      assert [%{id: ^id}] = Approvals.waiting()
      :ok = Hoodride.Moderation.ban(u.id, "x", "google:a")
      assert Approvals.waiting() == []
      assert Approvals.waiting_count() == 0
    end

    test "the queue's count (the menu's badge)" do
      for i <- 1..3, do: :ok = Approvals.apply(user("g-#{i}").id)
      assert Approvals.waiting_count() == 3
    end
  end

  # (round 40: the branches no test reached)
  describe "who is stopped — the other ways" do
    test "approving someone who isn't there: :none, nothing recorded" do
      assert Approvals.approve(987_654, "google:a") == :none
      assert Admin.actions() == []
    end

    test "turning down with a control character: refused as such, still waiting" do
      :ok = Approvals.set_mode("drivers", "google:a")
      u = user("g-cc")
      :ok = Approvals.apply(u.id)
      assert Approvals.reject(u.id, "bell " <> <<7>>, "google:a") == {:error, :text}
      assert Approvals.status(Accounts.get_user(u.id)) == {:waiting, nil}
    end

    test "a ride's end with approvals off: nobody stopped" do
      rider = user("g-off-r", "Ri")
      driver = user("g-off-d", "Dr")
      HoodrideWeb.Endpoint.subscribe("user_socket:#{rider.id}")
      HoodrideWeb.Endpoint.subscribe("user_socket:#{driver.id}")
      assert Approvals.after_ride(rider.id, driver.id) == :ok
      refute_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 200
    end

    test "a ride's end, Everyone: an approved driver kept, the unapproved rider stopped" do
      :ok = Approvals.set_mode("everyone", "google:a")
      rider = user("g-ev-r", "Ri")
      driver = user("g-ev-d", "Dr")
      :ok = Approvals.approve(driver.id, "google:a")
      HoodrideWeb.Endpoint.subscribe("user_socket:#{rider.id}")
      HoodrideWeb.Endpoint.subscribe("user_socket:#{driver.id}")
      :ok = Approvals.after_ride(rider.id, driver.id)

      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: "user_socket:" <> r},
                     1_000

      assert r == "#{rider.id}"
      refute_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 200
    end

    test "turned down mid-ride: not stopped (the owner's 'never cut a ride')" do
      :ok = Approvals.set_mode("drivers", "google:a")
      rider = user("g-mid-r", "Ri")
      driver = user("g-mid-d", "Dr")
      :ok = Approvals.approve(driver.id, "google:a")
      {:ok, ride} = Hoodride.Rides.start_ride(rider.id, driver.id)
      HoodrideWeb.Endpoint.subscribe("user_socket:#{driver.id}")
      :ok = Approvals.reject(driver.id, nil, "google:a")
      refute_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 200
      # (its end checks again: stopped then)
      :ok = Hoodride.Rides.end_ride(ride, rider.id)
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 1_000
    end

    test "an admin removed: off — not stopped; no account — nothing; approved on the account — kept" do
      off = user("g-rm-off")
      HoodrideWeb.Endpoint.subscribe("user_socket:#{off.id}")
      assert Approvals.after_admin_removed("google:g-rm-off") == :ok
      refute_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 100

      :ok = Approvals.set_mode("everyone", "google:a")
      assert Approvals.after_admin_removed("google:g-nobody") == :ok
      assert Approvals.after_admin_removed("not-an-identity") == :ok

      kept = user("g-rm-kept")
      :ok = Approvals.approve(kept.id, "google:a")
      HoodrideWeb.Endpoint.subscribe("user_socket:#{kept.id}")
      assert Approvals.after_admin_removed("google:g-rm-kept") == :ok
      refute_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 100
    end
  end

  # (next batch, owner OK 2026-12-20 — an undo puts things back as they
  # were: the command pattern's undo, NN/g's user control) an approval of
  # someone turned down before, undone: turned down again, with the same
  # reason — never left "waiting" as if never decided. People's Take back
  # approval (a new decision, not an undo): waiting, as before
  describe "undo of an approval after a turn-down" do
    defp rejected_then_approved(name) do
      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})

      :ok = Approvals.reject(u.id, "Photo unclear", "google:g-ann")
      :ok = Approvals.approve(u.id, "google:g-ann")
      at = Repo.get!(Hoodride.Accounts.User, u.id).approved_at
      {u, at}
    end

    test "Undo: turned down again, with its reason — the same turn-down, its time too" do
      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "dev",
          provider_id: "Und-1",
          name: "Und-1"
        })

      :ok = Approvals.reject(u.id, "Photo unclear", "google:g-ann")
      # (its own time, an hour back: an Undo writing "now" can't pass)
      Repo.update_all(from(x in Hoodride.Accounts.User, where: x.id == ^u.id),
        set: [rejected_at: System.os_time(:second) - 3600]
      )

      was = Repo.get!(Hoodride.Accounts.User, u.id).rejected_at
      :ok = Approvals.approve(u.id, "google:g-ann")
      at = Repo.get!(Hoodride.Accounts.User, u.id).approved_at
      assert Approvals.take_back(u.id, "google:g-ann", undo: true, at: at) == :ok
      back = Repo.get!(Hoodride.Accounts.User, u.id)
      assert back.rejected_at == was
      assert back.reject_reason == "Photo unclear"
      assert is_nil(back.approved_at)
      # (what Undo kept: forgotten once used)
      assert is_nil(back.undo_rejected_at) and is_nil(back.undo_reject_reason)
    end

    # (review round N1 test gap) another admin decided after the approval:
    # the first admin's Undo — its approval no longer the one there — does
    # nothing; the newer turn-down stands
    test "Undo after another admin's newer Reject: nothing undone, the newer turn-down kept" do
      {u, at} = rejected_then_approved("Und-6")
      :ok = Approvals.reject(u.id, "Newer look", "google:g-bob")
      refute Approvals.take_back(u.id, "google:g-ann", undo: true, at: at) == :ok
      back = Repo.get!(Hoodride.Accounts.User, u.id)
      assert back.reject_reason == "Newer look"
      assert is_integer(back.rejected_at) and is_nil(back.approved_at)
    end

    # (review round N2 — OWASP's logging: what was done, as it was done)
    # the Undo that brought the turn-down back: Activity says rejected,
    # with that reason — never only "approval taken back" while the person
    # shows as rejected; an Undo with nothing to bring back: taken back
    test "Undo bringing a turn-down back: Activity says rejected, with its reason" do
      {u, at} = rejected_then_approved("Und-7")
      :ok = Approvals.take_back(u.id, "google:g-ann", undo: true, at: at)

      assert [%{action: "reject", note: "Photo unclear", by: "google:g-ann"} | _] =
               Hoodride.Admin.actions()

      {:ok, w} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "dev",
          provider_id: "Und-8",
          name: "Und-8"
        })

      :ok = Approvals.approve(w.id, "google:g-ann")
      at2 = Repo.get!(Hoodride.Accounts.User, w.id).approved_at
      :ok = Approvals.take_back(w.id, "google:g-ann", undo: true, at: at2)
      assert [%{action: "take_back", note: nil} | _] = Hoodride.Admin.actions()
    end

    # (review round N3) a turn-down without a reason (it's optional) brought
    # back by Undo: Activity says rejected too — what came back is the
    # turn-down, not its reason
    test "Undo bringing back a turn-down without a reason: Activity says rejected" do
      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "dev",
          provider_id: "Und-9",
          name: "Und-9"
        })

      :ok = Approvals.reject(u.id, "", "google:g-ann")
      :ok = Approvals.approve(u.id, "google:g-ann")
      at = Repo.get!(Hoodride.Accounts.User, u.id).approved_at
      :ok = Approvals.take_back(u.id, "google:g-ann", undo: true, at: at)
      assert is_integer(Repo.get!(Hoodride.Accounts.User, u.id).rejected_at)
      assert [%{action: "reject", note: nil} | _] = Hoodride.Admin.actions()
    end

    # (review round N5 — GDPR's data minimisation: nothing kept "just in
    # case") approved where no Undo is offered (People): the earlier
    # turn-down not kept at all
    test "approved without an Undo offered (People): the earlier turn-down not kept" do
      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "dev",
          provider_id: "Und-10",
          name: "Und-10"
        })

      :ok = Approvals.reject(u.id, "Blurry", "google:g-ann")
      :ok = Approvals.approve(u.id, "google:g-ann", undo: false)
      back = Repo.get!(Hoodride.Accounts.User, u.id)
      assert is_integer(back.approved_at)
      assert is_nil(back.undo_rejected_at) and is_nil(back.undo_reject_reason)
    end

    test "Take back approval (People): waiting, the old turn-down not brought back" do
      {u, _at} = rejected_then_approved("Und-2")
      assert Approvals.take_back(u.id, "google:g-ann") == :ok
      back = Repo.get!(Hoodride.Accounts.User, u.id)
      assert is_nil(back.rejected_at) and is_nil(back.reject_reason)
    end

    test "approved without a turn-down before: Undo leaves them waiting" do
      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "dev",
          provider_id: "Und-3",
          name: "Und-3"
        })

      :ok = Approvals.approve(u.id, "google:g-ann")
      at = Repo.get!(Hoodride.Accounts.User, u.id).approved_at
      assert Approvals.take_back(u.id, "google:g-ann", undo: true, at: at) == :ok
      back = Repo.get!(Hoodride.Accounts.User, u.id)
      assert is_nil(back.rejected_at) and is_nil(back.reject_reason)
    end

    test "a Reject after: the older turn-down forgotten (only the new one kept)" do
      {u, _at} = rejected_then_approved("Und-5")
      :ok = Approvals.reject(u.id, "Second look", "google:g-ann")
      back = Repo.get!(Hoodride.Accounts.User, u.id)
      assert back.reject_reason == "Second look"
      assert is_nil(back.undo_rejected_at) and is_nil(back.undo_reject_reason)
    end

    test "while approved, no turn-down shows (the Rejected filter, the person's status)" do
      {u, _at} = rejected_then_approved("Und-4")
      back = Repo.get!(Hoodride.Accounts.User, u.id)
      assert is_nil(back.rejected_at) and is_nil(back.reject_reason)
      {rows, _} = Hoodride.Moderation.people_page("Und-4", nil, 50, :rejected)
      assert rows == []
    end
  end
end
