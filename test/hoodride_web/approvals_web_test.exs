defmodule HoodrideWeb.ApprovalsWebTest do
  # Approvals in the app (admin batch 2, part 3 — owner, 2026-12-11):
  # Everyone — an account not approved opens on its waiting screen (asking
  # by opening the app), the server refusing the rest; Drivers only — the
  # app told where the account stands, "Apply to be a driver" one tap.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  import Hoodride.TestHelpers, only: [post_json: 3]
  alias Hoodride.{Accounts, Admin, Approvals, Repo}

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("settings")
    Repo.delete_all("admins")
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-bo", name: "Bo"})
    :ok = Accounts.agree_to_terms(u.id)
    %{u: Accounts.get_user(u.id)}
  end

  require Phoenix.ChannelTest

  defp socket_connect(token),
    do:
      Phoenix.ChannelTest.connect(HoodrideWeb.UserSocket, %{}, connect_info: %{auth_token: token})

  defp conn_for(u), do: init_test_session(build_conn(), Hoodride.TestHelpers.session_for(u.id))

  describe "Everyone" do
    setup do
      :ok = Approvals.set_mode("everyone", "google:a")
      :ok
    end

    test "/api/state: the waiting screen only — and opening it asks", %{u: u} do
      body = u |> conn_for() |> get("/api/state") |> json_response(200)
      assert body["approval"] == %{"status" => "waiting", "reason" => nil}
      refute Map.has_key?(body, "conversations")
      assert [%{id: id}] = Approvals.waiting()
      assert id == u.id
    end

    # (the owner's Bobby, 2026-12-31) joined with Everyone on, the setting
    # then Off, then Drivers only: never asked to drive — not in the queue,
    # the app offers Apply; his own Apply puts him there; Everyone on again:
    # opening the app asks again
    test "joined under Everyone, then Off, then Drivers only: not waiting until he applies", %{
      u: u
    } do
      state = fn -> u |> conn_for() |> get("/api/state") |> json_response(200) end
      assert state.()["approval"]["status"] == "waiting"
      :ok = Approvals.set_mode("off", "google:a")
      :ok = Approvals.set_mode("drivers", "google:a")
      assert Approvals.waiting() == []
      assert state.()["drive"]["status"] == "none"
      assert Approvals.waiting() == [], "opening the app under Drivers only asks nothing"

      :ok = Approvals.apply(u.id)
      assert [_] = Approvals.waiting()
      assert state.()["drive"]["status"] == "waiting"

      Hoodride.Repo.update_all(Hoodride.Accounts.User, set: [applied_at: nil])
      :ok = Approvals.set_mode("everyone", "google:a")
      assert state.()["approval"]["status"] == "waiting"
      assert [_] = Approvals.waiting()
    end

    test "Everyone turned off as the app opens: answered as the setting is, nobody queued", %{
      u: u
    } do
      on_exit(&Hoodride.RaceHooks.clear/0)

      for mode <- ["drivers", "off"] do
        :ok = Approvals.set_mode("everyone", "google:a")
        Hoodride.RaceHooks.set(:opening, fn -> Approvals.set_mode(mode, "google:a") end)
        conn = u |> conn_for() |> get("/api/state")
        body = json_response(conn, 200)
        Hoodride.RaceHooks.clear()
        refute Map.has_key?(body, "approval")
        assert body["drive"]["status"] == if(mode == "drivers", do: "none")
        refute get_session(conn, :approval_pending)
        assert Accounts.get_user(u.id).applied_at == nil
      end
    end

    test "turned down: the screen says so, with the reason", %{u: u} do
      :ok = Approvals.reject(u.id, "Not from our area", "google:a")
      body = u |> conn_for() |> get("/api/state") |> json_response(200)
      assert body["approval"] == %{"status" => "rejected", "reason" => "Not from our area"}
    end

    test "the server refuses the rest: the connection pass, chats", %{u: u} do
      conn = conn_for(u)
      assert conn |> get("/api/socket_token") |> json_response(403) == %{"error" => "approval"}
      conn = get(conn, "/api/state")

      assert conn |> recycle() |> get("/api/chats") |> json_response(403) == %{
               "error" => "approval"
             }
    end

    # (review round 2) a session never told "waiting" — it skipped
    # /api/state — is refused all the same; an approved one passes
    test "a fresh session that skipped /api/state: refused too", %{u: u} do
      assert u |> conn_for() |> get("/api/chats") |> json_response(403) == %{
               "error" => "approval"
             }

      assert (u |> conn_for() |> post_json("/api/car", %{})).status == 403
      :ok = Approvals.approve(u.id, "google:a")
      refute (u |> conn_for() |> get("/api/chats")).status == 403
    end

    # (round 12) the database refusing the ask: "busy" — never a crash page
    test "the database refusing: busy, never a crash", %{u: u} do
      Repo.query!(
        "CREATE TRIGGER refuse_upd BEFORE UPDATE ON users BEGIN SELECT RAISE(ABORT, 'busy'); END"
      )

      state = u |> conn_for() |> get("/api/state")
      assert json_response(state, 503) == %{"error" => "busy"}
      applied = u |> conn_for() |> post_json("/api/apply", %{})
      assert json_response(applied, 503) == %{"error" => "busy"}
      # (round 44: when to try again, 2 or 3 s — as every "busy")
      for c <- [state, applied], do: assert(get_resp_header(c, "retry-after") in [["2"], ["3"]])
    end

    # (round 12) waiting with a ride request still open (Everyone turned on
    # while away): withdrawn — it held sign-out and delete back, "try again"
    test "waiting with an open ride request: withdrawn; signing out works", %{u: u} do
      {:ok, d} =
        Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dd", name: "Dd"})

      Hoodride.Geo.user_connected(d.id)
      :ok = Hoodride.Geo.driver_update(%{id: d.id, name: "Dd", photo: nil}, "aqC", "aqC-s", [])
      :ok = Hoodride.Requests.create(%{id: u.id, name: "Bo", photo: nil}, d.id)
      assert Hoodride.Requests.open_request_of(u.id)
      conn = get(conn_for(u), "/api/state")
      assert json_response(conn, 200)["approval"]
      refute Hoodride.Requests.open_request_of(u.id)
      assert conn |> recycle() |> post_json("/api/logout", %{}) |> json_response(200)
    end

    # (round 14) the session route into the socket: a session never marked
    # waiting (an ex-admin's, say) is checked like the pass route — the
    # account read; approved, an admin or in a ride connects, else refused
    test "the session route: not approved and never marked — refused; approved — in", %{u: u} do
      session = Hoodride.TestHelpers.session_for(u.id)
      sock = %Phoenix.Socket{}
      assert :error = HoodrideWeb.UserSocket.connect(%{}, sock, %{session: session})
      :ok = Approvals.approve(u.id, "google:a")
      assert {:ok, _} = HoodrideWeb.UserSocket.connect(%{}, sock, %{session: session})
    end

    # (round 15) the database not answering on the session route: refused
    # quietly — never a crash
    test "the session route, the database not answering: refused, no crash", %{u: u} do
      session = Hoodride.TestHelpers.session_for(u.id)
      Hoodride.SessionTokens.forget(u.id)
      Repo.query!("ALTER TABLE user_tokens RENAME TO user_tokens_away")
      assert :error = HoodrideWeb.UserSocket.connect(%{}, %Phoenix.Socket{}, %{session: session})
    end

    test "approved: the app, the connection pass", %{u: u} do
      conn = get(conn_for(u), "/api/state")
      :ok = Approvals.approve(u.id, "google:a")
      conn = conn |> recycle() |> get("/api/state")
      body = json_response(conn, 200)
      refute Map.has_key?(body, "approval")
      assert Map.has_key?(body, "conversations")
      assert conn |> recycle() |> get("/api/socket_token") |> json_response(200)
    end

    # turned on mid-ride, then the page reloaded: the ride is never cut
    # (the owner's rule) — the app and its connection until it ends
    # (review round 1)
    # (round 49) not approved, in a ride: the gate let it through, and the
    # pass asked "an admin?" again — not rescued: a busy database between
    # the two was a crash page. The gate's own reading passed on, for every
    # outcome: who's an admin read once
    test "not approved but in a ride: who's an admin read once, by the gate", %{u: u} do
      {:ok, d} =
        Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dan2", name: "Dan"})

      {:ok, _ride} = Hoodride.Rides.start_ride(u.id, d.id)
      conn = conn_for(u)
      me = self()
      id = {__MODULE__, make_ref()}

      :telemetry.attach(
        id,
        [:hoodride, :repo, :query],
        fn _, _, meta, _ ->
          if me in [self() | Process.get(:"$callers", [])] and meta.query =~ ~s("admins"),
            do: send(me, :admins_read)
        end,
        nil
      )

      res = get(conn, "/api/socket_token")
      :telemetry.detach(id)
      assert json_response(res, 200)["token"]

      reads =
        Stream.repeatedly(fn -> receive do: (:admins_read -> 1), after: (0 -> nil) end)
        |> Enum.take_while(& &1)
        |> length()

      assert reads == 1
    end

    test "not approved but in a ride: the app and the connection pass until it ends", %{u: u} do
      {:ok, d} =
        Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dan", name: "Dan"})

      {:ok, ride} = Hoodride.Rides.start_ride(u.id, d.id)
      conn = get(conn_for(u), "/api/state")
      body = json_response(conn, 200)
      refute Map.has_key?(body, "approval")
      assert Map.has_key?(body, "conversations")
      pass = json_response(conn |> recycle() |> get("/api/socket_token"), 200)["token"]
      assert {:ok, _} = socket_connect(pass)
      # (not refused "approval" — its own answer)
      assert (conn |> recycle() |> get("/api/chats")).status != 403

      # the ride over: stopped, as turning the setting on would have — told
      # to reconnect, the ride's pass no longer connects, the waiting screen
      HoodrideWeb.Endpoint.subscribe("user_socket:#{u.id}")
      :ok = Hoodride.Rides.end_ride(ride, u.id)
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 1_000
      assert socket_connect(pass) == :error

      assert conn |> recycle() |> get("/api/socket_token") |> json_response(403) ==
               %{"error" => "approval"}

      assert json_response(conn |> recycle() |> get("/api/state"), 200)["approval"]
    end

    test "an admin: never waiting", %{u: u} do
      Repo.insert_all("admins", [%{identity: "google:g-bo", inserted_at: 1}])
      body = u |> conn_for() |> get("/api/state") |> json_response(200)
      refute Map.has_key?(body, "approval")
    end

    # (review round 3) an admin counts as approved only while an admin:
    # removed (the panel, or the server's emergency command — which can't
    # reach the running app's memory), the app and the connection end
    test "an admin removed: no app, no connection — the old pass refused", %{u: u} do
      Repo.insert_all("admins", [%{identity: "google:g-bo", inserted_at: 1}])
      conn = get(conn_for(u), "/api/state")
      refute Map.has_key?(json_response(conn, 200), "approval")
      pass = json_response(conn |> recycle() |> get("/api/socket_token"), 200)["token"]
      assert {:ok, _} = socket_connect(pass)

      :ok = Admin.remove_admin_from_server("google:g-bo")

      assert socket_connect(pass) == :error

      assert conn |> recycle() |> get("/api/chats") |> json_response(403) == %{
               "error" => "approval"
             }
    end

    # (review round 4) the database not answering: an admin's pass is
    # refused for now and a request told "busy" — never a crash
    test "an admin while the database can't answer: busy, never a crash", %{u: u} do
      Repo.insert_all("admins", [%{identity: "google:g-bo", inserted_at: 1}])
      conn = get(conn_for(u), "/api/state")
      pass = json_response(conn |> recycle() |> get("/api/socket_token"), 200)["token"]
      Repo.query!("ALTER TABLE admins RENAME TO admins_away")
      assert socket_connect(pass) == :error
      chats = conn |> recycle() |> get("/api/chats")
      assert chats.status == 503
      # (round 44: when to try again, 2 or 3 s — as every "busy")
      assert get_resp_header(chats, "retry-after") in [["2"], ["3"]]
    end

    test "turned off again: the app at once", %{u: u} do
      conn = get(conn_for(u), "/api/state")
      :ok = Approvals.set_mode("off", "google:a")
      assert conn |> recycle() |> get("/api/socket_token") |> json_response(200)
      body = conn |> recycle() |> get("/api/state") |> json_response(200)
      refute Map.has_key?(body, "approval")
    end

    test "approved once, then turned down by an admin: the connection pass checked again", %{u: u} do
      :ok = Approvals.approve(u.id, "google:a")
      conn = get(conn_for(u), "/api/socket_token")
      assert json_response(conn, 200)
      :ok = Approvals.reject(u.id, nil, "google:a")

      assert conn |> recycle() |> get("/api/socket_token") |> json_response(403) == %{
               "error" => "approval"
             }
    end
  end

  # Everyone turned on while someone not approved was connected: they were
  # told to reconnect — and reconnected on the pass they held (it lives a
  # day), never asked again (review round 1). A pass from before a change
  # connects no more; the app fetches a new one — refused "approval" when
  # not approved, given at once when approved.
  test "Everyone turned on: a pass from before connects no more; a fresh one only when approved",
       %{u: u} do
    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    :ok = Approvals.approve(ann.id, "google:a")
    conn_bo = get(conn_for(u), "/api/socket_token")
    conn_ann = get(conn_for(ann), "/api/socket_token")
    old_bo = json_response(conn_bo, 200)["token"]
    old_ann = json_response(conn_ann, 200)["token"]

    assert {:ok, _} = socket_connect(old_bo)

    :ok = Approvals.set_mode("everyone", "google:a")

    assert socket_connect(old_bo) == :error
    assert socket_connect(old_ann) == :error

    assert conn_bo |> recycle() |> get("/api/socket_token") |> json_response(403) ==
             %{"error" => "approval"}

    fresh = json_response(conn_ann |> recycle() |> get("/api/socket_token"), 200)["token"]
    assert {:ok, _} = socket_connect(fresh)
  end

  # (review round 2) an approved account's "checked" note in the session
  # must not carry over to another account signed in on the same browser
  test "Everyone: signing in as someone else keeps no approval note from before", %{u: u} do
    :ok = Approvals.set_mode("everyone", "google:a")

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    :ok = Approvals.approve(ann.id, "google:a")
    conn = get(conn_for(ann), "/api/socket_token")
    assert json_response(conn, 200)["token"]
    assert get_session(conn, :approval_ok) == Approvals.epoch()

    # the same browser's session, then a sign-in as Bo (not approved)
    carried = %{"approval_ok" => get_session(conn, :approval_ok), "approval_pending" => true}
    {:ok, conn} = HoodrideWeb.Auth.sign_in(init_test_session(build_conn(), carried), u)
    refute get_session(conn, :approval_ok)
    refute get_session(conn, :approval_pending)
  end

  describe "Drivers only" do
    setup do
      :ok = Approvals.set_mode("drivers", "google:a")
      :ok
    end

    test "/api/state: the app as usual, and where driving stands", %{u: u} do
      body = u |> conn_for() |> get("/api/state") |> json_response(200)
      assert Map.has_key?(body, "conversations")
      assert body["drive"] == %{"status" => "none", "reason" => nil}
      assert u |> conn_for() |> get("/api/socket_token") |> json_response(200)
    end

    test "Apply to be a driver: one tap — it waits", %{u: u} do
      conn = conn_for(u)

      assert conn |> post_json("/api/apply", %{}) |> json_response(200) == %{
               "status" => "waiting",
               "reason" => nil
             }

      body = conn |> get("/api/state") |> json_response(200)
      assert body["drive"]["status"] == "waiting"
    end

    # (review round 2) turned down: Apply says so WITH the admin's reason —
    # the app showed the sheet without it
    test "turned down: asking again answers rejected, with the reason", %{u: u} do
      :ok = Approvals.reject(u.id, "Not from our area", "google:a")

      assert u |> conn_for() |> post_json("/api/apply", %{}) |> json_response(200) ==
               %{"status" => "rejected", "reason" => "Not from our area"}
    end

    test "approved: driving's status says so", %{u: u} do
      :ok = Approvals.approve(u.id, "google:a")
      body = u |> conn_for() |> get("/api/state") |> json_response(200)
      assert body["drive"]["status"] == "approved"
    end
  end

  test "off: no approval news at all in the state", %{u: u} do
    body = u |> conn_for() |> get("/api/state") |> json_response(200)
    refute Map.has_key?(body, "approval")
    refute Map.has_key?(body, "drive")
  end

  # a drive sheet left open while the admin turned approvals off: Apply
  # says "approved" (the app then drives) — never "waiting", never into
  # the queue (review round 1)
  test "off: Apply answers approved — nobody queued", %{u: u} do
    assert u |> conn_for() |> post_json("/api/apply", %{}) |> json_response(200) ==
             %{"status" => "approved", "reason" => nil}

    assert Approvals.waiting() == []
  end

  # (round 40: the branches no test reached) the account read again as the
  # request is answered — the database not answering then: busy, never a
  # crash (`:user_lookup`, Accounts.profile/1's seam: only that read fails)
  describe "the database not answering the account's second read" do
    setup do
      on_exit(fn -> Application.delete_env(:hoodride, :user_lookup) end)
      :ok
    end

    defp down!,
      do:
        Application.put_env(:hoodride, :user_lookup, fn _ ->
          raise DBConnection.ConnectionError, "connection not available"
        end)

    test "Everyone, /api/state: busy", %{u: u} do
      :ok = Approvals.set_mode("everyone", "google:a")
      down!()
      conn = u |> conn_for() |> get("/api/state")
      assert json_response(conn, 503) == %{"error" => "busy"}
      # (round 43: when to try again — 2 or 3 s, as every "busy": owner, 2026-11-20)
      assert get_resp_header(conn, "retry-after") in [["2"], ["3"]]
    end

    # (an admin: passed by the gate unnoted, read again for the pass)
    # (round 48) an admin's pass: the gate's reading of this request used —
    # the account's second read gone, so its being busy refuses nothing
    test "Everyone, an admin's connection pass: the gate's reading used — no second read to be busy",
         %{u: u} do
      :ok = Approvals.set_mode("everyone", "google:a")
      Repo.insert_all("admins", [%{identity: "google:g-bo", inserted_at: 1}])
      down!()
      conn = u |> conn_for() |> get("/api/socket_token")
      assert json_response(conn, 200)["token"]
    end

    # (round 48) an admin's pass with Everyone on: "is this an admin?" read
    # twice — the gate (BannedGate, rescued), then the pass (not rescued: a
    # busy database between them, a crash page). Read once: the gate's
    # answer passed on
    test "Everyone, an admin's connection pass: who's an admin read once, by the gate", %{u: u} do
      :ok = Approvals.set_mode("everyone", "google:a")
      Repo.insert_all("admins", [%{identity: "google:g-bo", inserted_at: 1}])
      conn = u |> conn_for()
      me = self()
      id = {__MODULE__, make_ref()}

      :telemetry.attach(
        id,
        [:hoodride, :repo, :query],
        fn _, _, meta, _ ->
          if me in [self() | Process.get(:"$callers", [])] and meta.query =~ ~s("admins"),
            do: send(me, :admins_read)
        end,
        nil
      )

      res = get(conn, "/api/socket_token")
      :telemetry.detach(id)
      assert json_response(res, 200)["token"]

      reads =
        Stream.repeatedly(fn -> receive do: (:admins_read -> 1), after: (0 -> nil) end)
        |> Enum.take_while(& &1)
        |> length()

      assert reads == 1
    end

    test "banned, /api/state: busy — never the app", %{u: u} do
      :ok = Hoodride.Moderation.ban(u.id, "Spam", "google:a")
      down!()

      conn =
        init_test_session(build_conn(), Hoodride.TestHelpers.session_for(u.id))
        |> get("/api/state")

      assert json_response(conn, 503) == %{"error" => "busy"}
      assert get_resp_header(conn, "retry-after") in [["2"], ["3"]]
    end

    test "Everyone, the account gone meanwhile: the plain answer, no waiting screen", %{u: u} do
      :ok = Approvals.set_mode("everyone", "google:a")
      Application.put_env(:hoodride, :user_lookup, fn _ -> nil end)
      body = u |> conn_for() |> get("/api/state") |> json_response(200)
      refute Map.has_key?(body, "approval")
    end
  end

  test "signed out: Apply and Appeal answer 401" do
    assert build_conn() |> post_json("/api/apply", %{}) |> json_response(401) == %{
             "error" => "signed_out"
           }

    assert build_conn() |> post_json("/api/appeal", %{"message" => "hi"}) |> json_response(401) ==
             %{"error" => "signed_out"}
  end
end
