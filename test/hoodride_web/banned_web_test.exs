defmodule HoodrideWeb.BannedWebTest do
  # A banned account signing in (admin batch 2, part 2 — owner,
  # 2026-12-11): a session that only reaches its banned screen — the
  # reason, one appeal, delete the account, sign out. The server refuses
  # everything else (the map's connection, chats, the car…), not just the
  # screen (HoodrideWeb.BannedGate).
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  import Hoodride.TestHelpers, only: [post_json: 3]
  alias Hoodride.{Accounts, Moderation, Repo}
  require Phoenix.ChannelTest

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("bans")
    # (the settings' copy in memory — a test turns approvals on: forgotten
    # after, or "Drivers only" outlived it — every later ride test's driver
    # refused "not_approved": round 43, seed 933870)
    Hoodride.Admin.forget_settings()
    on_exit(&Hoodride.Admin.forget_settings/0)

    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-bo", name: "Bo"})
    :ok = Accounts.agree_to_terms(u.id)
    :ok = Moderation.ban(u.id, "Spam in chats", "google:a")
    %{u: Accounts.get_user(u.id)}
  end

  # signed in again after the ban: the session as signing in makes it
  defp banned_conn(u), do: init_test_session(build_conn(), Hoodride.TestHelpers.session_for(u.id))

  test "signing in banned: the session is marked banned", %{u: u} do
    assert Hoodride.TestHelpers.session_for(u.id)["banned"] == true
    conn = Plug.Test.init_test_session(build_conn(), %{})
    {:ok, conn} = HoodrideWeb.Auth.sign_in(conn, u)
    assert get_session(conn, :banned) == true
  end

  # a ban landing while a sign-in is under way: the sign-in read the
  # account before the ban and made its token after the ban's sign-out —
  # it must still come out banned (review round 1)
  test "a sign-in that read the account just before its ban: marked banned all the same",
       %{u: u} do
    before_ban = %{u | banned_at: nil, ban_reason: nil}

    {:ok, conn} =
      HoodrideWeb.Auth.sign_in(Plug.Test.init_test_session(build_conn(), %{}), before_ban)

    assert get_session(conn, :banned) == true
  end

  # (review round 2) a socket can also be given the session cookie (with
  # a CSRF token — the admin pages render one): a banned session gets no
  # connection that way either
  test "the socket from the session cookie: refused for a banned session", %{u: u} do
    session = Hoodride.TestHelpers.session_for(u.id)
    assert session["banned"] == true

    assert Phoenix.ChannelTest.connect(HoodrideWeb.UserSocket, %{},
             connect_info: %{session: session}
           ) == :error
  end

  # (round 41) the app's own answers about the person: never stored by any
  # cache (OWASP REST Security cheat sheet; RFC 9111 §5.2.2.5) — the
  # offline copy (sw.js) passes by every no-store answer, whatever its address
  test "the app's API answers are marked no-store, an error too", %{u: u} do
    conn = u |> banned_conn() |> get("/api/state")
    assert get_resp_header(conn, "cache-control") == ["no-store"]

    # every API address, signed out and signed in (refused or answered)
    paths =
      ~w(/api/state /api/me /api/car /api/socket_token /api/chats /api/blocks /api/chat /api/health)

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    ann_conn = init_test_session(build_conn(), Hoodride.TestHelpers.session_for(ann.id))

    for p <- paths, conn <- [build_conn(), ann_conn] do
      conn = conn |> put_req_header("accept", "application/json") |> get(p)
      assert get_resp_header(conn, "cache-control") == ["no-store"], "#{p} (#{conn.status})"
    end

    # (round 41) the gates' refusals (banned: 403) and the POSTs too
    for {method, p} <- [
          {:get, "/api/chats"},
          {:get, "/api/car"},
          {:post, "/api/apply"},
          {:post, "/api/appeal"}
        ] do
      conn =
        u
        |> banned_conn()
        |> put_req_header("accept", "application/json")
        |> put_req_header("content-type", "application/json")
        |> dispatch(@endpoint, method, p, ~s({"message":"sorry"}))

      assert get_resp_header(conn, "cache-control") == ["no-store"],
             "#{method} #{p} (#{conn.status})"
    end

    statuses =
      for p <- ["/api/chats", "/api/apply"] do
        u
        |> banned_conn()
        |> put_req_header("accept", "application/json")
        |> get(p)
        |> Map.get(:status)
      end

    assert 403 in statuses
  end

  test "/api/state: the ban only — the reason, no appeal yet; nothing else of the app", %{u: u} do
    body = u |> banned_conn() |> get("/api/state") |> json_response(200)
    assert body["banned"] == %{"reason" => "Spam in chats", "appeal" => nil}
    assert body["user"]["name"] == "Bo"
    refute Map.has_key?(body, "conversations")
    refute Map.has_key?(body, "ride")
  end

  test "everything else refused by the server — the connection pass, chats, blocks, the car", %{
    u: u
  } do
    conn = banned_conn(u)
    assert conn |> get("/api/socket_token") |> json_response(403) == %{"error" => "banned"}
    assert conn |> get("/api/chats") |> json_response(403) == %{"error" => "banned"}
    assert conn |> get("/api/blocks") |> json_response(403) == %{"error" => "banned"}
    assert conn |> get("/api/car") |> json_response(403) == %{"error" => "banned"}

    assert conn
           |> post_json("/api/car", %{"color" => "Blue", "make" => "A", "model" => "B"})
           |> json_response(403) ==
             %{"error" => "banned"}

    # (round 40) applying to drive is the waiting screen's, never the banned
    # one's: a crafted apply left them in the queue once the ban was lifted
    :ok = Hoodride.Approvals.set_mode("drivers", "google:a")

    assert conn |> post_json("/api/apply", %{}) |> json_response(403) == %{"error" => "banned"}
    assert Accounts.get_user(u.id).applied_at == nil
  end

  test "the appeal: sent once; the screen then says it waits", %{u: u} do
    conn = banned_conn(u)

    assert conn |> post_json("/api/appeal", %{"message" => "I didn't spam"}) |> json_response(200) ==
             %{"ok" => true}

    assert conn |> post_json("/api/appeal", %{"message" => "again"}) |> json_response(409) == %{
             "error" => "exists"
           }

    body = conn |> get("/api/state") |> json_response(200)
    assert body["banned"]["appeal"] == "waiting"
  end

  test "an appeal that isn't text, empty or too long: refused", %{u: u} do
    conn = banned_conn(u)

    assert conn |> post_json("/api/appeal", %{"message" => %{"x" => 1}}) |> json_response(422) ==
             %{"error" => "message"}

    assert conn |> post_json("/api/appeal", %{"message" => " "}) |> json_response(422) == %{
             "error" => "message"
           }

    long = String.duplicate("x", Hoodride.Limits.appeal_chars() + 1)

    assert conn |> post_json("/api/appeal", %{"message" => long}) |> json_response(422) == %{
             "error" => "message"
           }
  end

  test "kept: the screen says the decision stands", %{u: u} do
    :ok = Moderation.appeal(u.id, "sorry")
    [a] = Moderation.waiting_appeals()
    :ok = Moderation.decide(a.id, :keep, "google:a")
    body = u |> banned_conn() |> get("/api/state") |> json_response(200)
    assert body["banned"]["appeal"] == "kept"
  end

  test "lifted while the banned session is open: /api/state is the app again, the mark gone", %{
    u: u
  } do
    conn = banned_conn(u)
    :ok = Moderation.unban(u.id, "google:a")
    conn = get(conn, "/api/state")
    body = json_response(conn, 200)
    refute Map.has_key?(body, "banned")
    assert Map.has_key?(body, "conversations")
    assert get_session(conn, :banned) == nil
    # and the rest opens with it
    assert conn |> recycle() |> get("/api/socket_token") |> json_response(200)
  end

  test "signing out and deleting the account still work", %{u: u} do
    conn = banned_conn(u)

    assert conn
           |> post_json("/api/account/delete", %{"confirm" => "DELETE"})
           |> json_response(200)

    assert Accounts.get_user(u.id) == nil
  end

  # (journey adminban caught it: `nil && … and …` raised — every request of
  # someone signed out crashed)
  test "someone signed out: the gate lets their requests through, as before" do
    assert build_conn() |> get("/api/state") |> json_response(200) == %{"user" => nil}
    assert build_conn() |> get("/api/me") |> json_response(200)
  end

  test "an appeal from someone not banned: refused" do
    {:ok, free} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-free", name: "Fe"})

    conn = init_test_session(build_conn(), Hoodride.TestHelpers.session_for(free.id))

    assert conn |> post_json("/api/appeal", %{"message" => "hi"}) |> json_response(409) == %{
             "error" => "not_banned"
           }
  end
end
