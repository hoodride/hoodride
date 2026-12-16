defmodule HoodrideWeb.ReportsOffTest do
  @moduledoc """
  An account's reporting turned off by an admin, and on again (owner,
  2026-12-12: "this person can't report anymore, and can report again when
  allowed"; the EU DSA's article 23). Every path, end to end:

    * the app's own channel refuses a report as "reports_off" — nothing
      kept, never a crash; the block asked for is the app's to send;
    * /api/state says so ("reports_off"), so the app tells them on tap
      (UX: a temporary limit explained where it's tried — Smashing/NN);
    * People: the switch, the tag, the notes; never for a banned account;
      admins only, with the form's token; crafted values do nothing;
    * Activity names each change;
    * roles: each report notes riding/driving as sent — escaped on the page.
  """
  use HoodrideWeb.ConnCase, async: false

  import Phoenix.ChannelTest, only: [subscribe_and_join: 3, assert_reply: 3, assert_reply: 2]
  @endpoint HoodrideWeb.Endpoint

  import Ecto.Query, only: [from: 2]

  alias Hoodride.{Accounts, Admin, Blocks, Reports, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    # (the in-memory reporting-off set: never left to a later test file —
    # account ids repeat after a rollback: round 65)
    on_exit(&Hoodride.Reports.forget_off/0)
    Repo.delete_all("admins")
    Repo.delete_all("admin_actions")

    {:ok, adm} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "ro-adm", name: "Adm"})

    :ok = Accounts.agree_to_terms(adm.id)

    Repo.insert_all("admins", [%{identity: "google:ro-adm", inserted_at: System.os_time(:second)}])

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "ro-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)

    {:ok, bo} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "ro-bo", name: "Bo <b>"})

    %{adm: Accounts.get_user(adm.id), ann: Accounts.get_user(ann.id), bo: bo}
  end

  defp channel(u) do
    {:ok, socket} =
      Phoenix.ChannelTest.connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(u.id)}
      )

    {:ok, _, chan} =
      subscribe_and_join(socket, "user:#{u.id}", %{"v" => HoodrideWeb.WorldChannel.protocol()})

    chan
  end

  defp admin_conn(u) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:" <> u.provider_id, now, now))

    init_test_session(build_conn(), session)
  end

  defp token_from(html),
    do: Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html) |> List.last()

  defp page_then_post(conn, page, path, fields) do
    conn = get(conn, page)
    html = html_response(conn, 200)

    conn
    |> recycle()
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post(path, URI.encode_query(Map.put(fields, "_csrf_token", token_from(html))))
  end

  describe "the app's channel" do
    test "refused as reports_off — nothing kept, nothing blocked by the server", %{
      ann: ann,
      bo: bo
    } do
      :ok = Reports.stop_reports(ann.id, "google:a")
      chan = channel(ann)

      ref =
        Phoenix.ChannelTest.push(chan, "report", %{
          "peer" => bo.id,
          "reason" => "harassment",
          "block" => true
        })

      assert_reply ref, :error, %{reason: "reports_off"}
      assert Reports.open() == []
      # (the app sends its own Block on this answer — journey adminreport)
      refute Blocks.blocked?(ann.id, bo.id)
    end

    test "on again: reported as before", %{ann: ann, bo: bo} do
      :ok = Reports.stop_reports(ann.id, "google:a")
      :ok = Reports.allow_reports(ann.id, "google:a")
      chan = channel(ann)
      ref = Phoenix.ChannelTest.push(chan, "report", %{"peer" => bo.id, "reason" => "scam"})
      assert_reply ref, :ok
      assert [%{target_id: tid}] = Reports.open()
      assert tid == bo.id
    end

    test "off: refused before the day's limit is touched — on again, the full day's allowance", %{
      ann: ann,
      bo: bo
    } do
      :ok = Reports.stop_reports(ann.id, "google:a")

      for _ <- 1..3,
          do: assert(Reports.report(ann.id, bo.id, "other", nil) == {:error, :reports_off})

      :ok = Reports.allow_reports(ann.id, "google:a")
      assert Reports.report(ann.id, bo.id, "other", nil) == :ok
    end

    test "reporting yourself is still :self, off or not", %{ann: ann} do
      :ok = Reports.stop_reports(ann.id, "google:a")
      assert Reports.report(ann.id, ann.id, "other", nil) == {:error, :self}
    end
  end

  # (round 63) the app's state reads it from memory — its budget is one
  # query for everyone it names (HotPathsTest): kept in step by the switch,
  # read from the database once after a start
  describe "in memory" do
    test "follows the switch", %{ann: ann} do
      refute Reports.reports_off_now?(ann.id)
      :ok = Reports.stop_reports(ann.id, "google:a")
      assert Reports.reports_off_now?(ann.id)
      :ok = Reports.allow_reports(ann.id, "google:a")
      refute Reports.reports_off_now?(ann.id)
    end

    test "after a start (nothing in memory): read from the database, once", %{ann: ann} do
      Repo.update_all(from(u in Hoodride.Accounts.User, where: u.id == ^ann.id),
        set: [reports_off_at: 1]
      )

      Reports.forget_off()
      assert Reports.reports_off_now?(ann.id)
      # (then memory only: the database changed behind it is not re-read)
      Repo.update_all(from(u in Hoodride.Accounts.User, where: u.id == ^ann.id),
        set: [reports_off_at: nil]
      )

      assert Reports.reports_off_now?(ann.id)
    end

    # (round 63) a fill after a start, and the switch turned back on while
    # it read the database: the fill's older list written after the switch's
    # memory step left "off" until a restart. They take turns now
    test "a switch made while memory is being filled: memory ends as the database", %{ann: ann} do
      Repo.update_all(from(u in Hoodride.Accounts.User, where: u.id == ^ann.id),
        set: [reports_off_at: 1]
      )

      Reports.forget_off()
      parent = self()

      Application.put_env(:hoodride, :reports_off_fill_hook, fn ->
        send(parent, :filling)
        receive do: (:go -> :ok)
      end)

      on_exit(fn -> Application.delete_env(:hoodride, :reports_off_fill_hook) end)
      filler = Task.async(fn -> Reports.reports_off_now?(ann.id) end)
      assert_receive :filling, 2000
      # (the fill read "off"; now an admin turns it back on — its memory
      # step waits for the fill)
      allow = Task.async(fn -> Reports.allow_reports(ann.id, "google:a") end)
      # (the switch's database step done, its memory step held)
      wait = fn wait ->
        if Reports.reports_off?(ann.id),
          do:
            (
              Process.sleep(5)
              wait.(wait)
            ),
          else: :ok
      end

      :ok = wait.(wait)
      send(filler.pid, :go)
      Task.await(filler)
      assert Task.await(allow) == :ok
      Application.delete_env(:hoodride, :reports_off_fill_hook)
      refute Reports.reports_off_now?(ann.id)
    end

    # (round 63) two admins at once — A's "off" committed, then B's "on";
    # B's memory step first, A's after: memory said off, the database on.
    # Each memory step now sets what the database says, under the lock
    test "a memory step after a newer switch: memory ends as the database", %{ann: ann} do
      :ok = Reports.stop_reports(ann.id, "google:a")
      # (B's "on" committed; its memory step not yet run)
      Repo.update_all(from(u in Hoodride.Accounts.User, where: u.id == ^ann.id),
        set: [reports_off_at: nil]
      )

      # (A's memory step, late: reads the database, not its own "off")
      Reports.sync_off(ann.id)
      refute Reports.reports_off_now?(ann.id)
    end

    # (round 63) the first look after a start with the database busy: "not
    # off" for now — a crash page was the answer (/api/state 500); the
    # server still refuses a report itself, and the next look reads again
    test "memory filled while the database is busy: not off for now, read again next time", %{
      ann: ann
    } do
      :ok = Reports.stop_reports(ann.id, "google:a")
      Reports.forget_off()

      Application.put_env(:hoodride, :reports_off_fill_hook, fn ->
        raise DBConnection.ConnectionError, "busy"
      end)

      on_exit(fn -> Application.delete_env(:hoodride, :reports_off_fill_hook) end)

      conn = build_conn() |> init_test_session(Hoodride.TestHelpers.session_for(ann.id))
      assert (conn |> get("/api/state") |> json_response(200))["reports_off"] == false
      refute :ets.member(:reports_off, :loaded)

      Application.delete_env(:hoodride, :reports_off_fill_hook)
      assert Reports.reports_off_now?(ann.id)
    end

    test "/api/state: no query of its own for it — a reload's budget kept", %{ann: ann} do
      :ok = Reports.stop_reports(ann.id, "google:a")
      conn = build_conn() |> init_test_session(Hoodride.TestHelpers.session_for(ann.id))
      ref = make_ref()
      parent = self()
      handler = fn _e, _m, meta, _ -> send(parent, {ref, meta.query}) end
      :telemetry.attach("ro-q", [:hoodride, :repo, :query], handler, nil)
      body = conn |> get("/api/state") |> json_response(200)
      :telemetry.detach("ro-q")
      assert body["reports_off"] == true
      qs = for {^ref, q} <- Process.info(self(), :messages) |> elem(1), do: q
      refute Enum.any?(qs, &(&1 =~ "reports_off_at")), inspect(qs)
    end
  end

  # (round 63) the app open meanwhile hears it at once — "off" said on tap
  # after "Allow reports again" until a reload, untrue (a server push, as a
  # closed chat's)
  describe "told live" do
    test "each switch: the account's own channel told — off, then on", %{ann: ann} do
      HoodrideWeb.Endpoint.subscribe("user:#{ann.id}")
      :ok = Reports.stop_reports(ann.id, "google:a")
      assert_receive %Phoenix.Socket.Broadcast{event: "reports_off", payload: %{off: true}}
      :ok = Reports.allow_reports(ann.id, "google:a")
      assert_receive %Phoenix.Socket.Broadcast{event: "reports_off", payload: %{off: false}}
    end

    # (round 64) the database busy just after the switch committed: told
    # all the same — the admin's committed choice (the app kept "off" after
    # "Allow reports again", untrue, until a reload)
    test "the database busy after a switch: still told, as committed", %{ann: ann} do
      :ok = Reports.stop_reports(ann.id, "google:a")
      HoodrideWeb.Endpoint.subscribe("user:#{ann.id}")

      Application.put_env(:hoodride, :reports_off_sync_hook, fn ->
        raise DBConnection.ConnectionError, "busy"
      end)

      on_exit(fn -> Application.delete_env(:hoodride, :reports_off_sync_hook) end)
      assert Reports.allow_reports(ann.id, "google:a") == :ok
      assert_receive %Phoenix.Socket.Broadcast{event: "reports_off", payload: %{off: false}}
      Application.delete_env(:hoodride, :reports_off_sync_hook)
      # (memory forgotten: read again — the database says on)
      refute Reports.reports_off_now?(ann.id)
    end

    test "nothing changed (already so): nobody told", %{ann: ann} do
      HoodrideWeb.Endpoint.subscribe("user:#{ann.id}")
      assert Reports.allow_reports(ann.id, "google:a") == :none
      refute_receive %Phoenix.Socket.Broadcast{event: "reports_off"}, 100
    end
  end

  describe "/api/state" do
    test "says whether reporting is off — and when it's on again", %{ann: ann} do
      state = fn ->
        build_conn()
        |> init_test_session(Hoodride.TestHelpers.session_for(ann.id))
        |> get("/api/state")
        |> json_response(200)
      end

      assert state.()["reports_off"] == false
      :ok = Reports.stop_reports(ann.id, "google:a")
      assert state.()["reports_off"] == true
      :ok = Reports.allow_reports(ann.id, "google:a")
      assert state.()["reports_off"] == false
    end
  end

  describe "People" do
    test "a banned account: no switch and no tag (it can't report at all)", %{adm: adm, bo: bo} do
      :ok = Reports.stop_reports(bo.id, "google:ro-adm")
      :ok = Hoodride.Moderation.ban(bo.id, "Spam", "google:ro-adm")
      body = adm |> admin_conn() |> get("/admin/people?q=Bo") |> html_response(200)
      # (the row is there — never a pass on an empty search)
      assert body =~ "Bo &lt;b&gt;"
      assert body =~ ~s(<span class="admin-tag">Banned</span>)
      refute body =~ ~s(action="/admin/people/reports")
      refute body =~ "Can&#39;t report"
    end

    # (round 63) nothing to say, no search: the page's own address — no
    # trailing "?" (plain/1)
    test "Allow reports again with no search, nothing changed: the plain address", %{
      adm: adm,
      bo: bo
    } do
      conn =
        adm
        |> admin_conn()
        |> page_then_post("/admin/people", "/admin/people/reports", %{
          "user_id" => "#{bo.id}",
          "what" => "on"
        })

      assert redirected_to(conn) == "/admin/people"
    end

    test "not an admin: refused, nothing changed", %{ann: ann, bo: bo} do
      conn =
        build_conn()
        |> init_test_session(Hoodride.TestHelpers.session_for(ann.id))
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post(
          "/admin/people/reports",
          URI.encode_query(%{"user_id" => "#{bo.id}", "what" => "off"})
        )

      assert conn.status in [302, 403]
      refute Reports.reports_off?(bo.id)
    end

    test "without the form's token: refused, nothing changed", %{adm: adm, bo: bo} do
      # (Phoenix refuses it: raised in a test, 403 as served. Phoenix.ConnTest
      # skips the check by default — put back, as served)
      result =
        try do
          adm
          |> admin_conn()
          |> Plug.Conn.put_private(:plug_skip_csrf_protection, false)
          |> put_req_header("content-type", "application/x-www-form-urlencoded")
          |> post(
            "/admin/people/reports",
            URI.encode_query(%{"user_id" => "#{bo.id}", "what" => "off"})
          )
        rescue
          Plug.CSRFProtection.InvalidCSRFTokenError -> :refused
        end

      assert result == :refused or result.status == 403,
             inspect(
               if is_map(result),
                 do: {result.status, Plug.Conn.get_resp_header(result, "location")},
                 else: result
             )

      refute Reports.reports_off?(bo.id)
    end

    test "crafted values: nothing changed", %{adm: adm, bo: bo} do
      for fields <- [
            %{"user_id" => "x", "what" => "off"},
            %{"user_id" => "#{bo.id}", "what" => "maybe"},
            %{"user_id" => "99999999999999999999", "what" => "off"},
            %{"what" => "off"}
          ] do
        conn =
          adm
          |> admin_conn()
          |> page_then_post("/admin/people?q=Bo", "/admin/people/reports", fields)

        assert redirected_to(conn) =~ "/admin/people"
      end

      refute Reports.reports_off?(bo.id)
    end

    test "turned off twice (an old page): said once, recorded once", %{adm: adm, bo: bo} do
      post = fn ->
        adm
        |> admin_conn()
        |> page_then_post("/admin/people?q=Bo", "/admin/people/reports", %{
          "user_id" => "#{bo.id}",
          "what" => "off",
          "q" => "Bo"
        })
      end

      assert redirected_to(post.()) =~ "done=reports_off"
      refute redirected_to(post.()) =~ "done="
      assert Enum.count(Admin.actions(10), &(&1.action == "reports_off")) == 1
    end

    test "Activity names the account each change was about", %{adm: adm, bo: bo} do
      :ok = Reports.stop_reports(bo.id, "google:ro-adm")
      :ok = Reports.allow_reports(bo.id, "google:ro-adm")
      log = adm |> admin_conn() |> get("/admin/activity") |> html_response(200)
      rows = Regex.scan(~r{<li>(.*?)</li>}s, log) |> Enum.map(&List.last/1)
      # (each row: its own label AND the account it was about)
      assert Enum.any?(rows, &(&1 =~ "Reporting turned off" and &1 =~ "Bo &lt;b&gt;"))
      assert Enum.any?(rows, &(&1 =~ "Reporting turned back on" and &1 =~ "Bo &lt;b&gt;"))
      refute log =~ "Bo <b>"
    end
  end

  describe "roles on the Reports page" do
    test "in a ride: the reporter rides, the reported drives — names escaped", %{
      adm: adm,
      ann: ann,
      bo: bo
    } do
      {:ok, _} = Hoodride.Rides.start_ride(ann.id, bo.id)
      :ok = Reports.report(ann.id, bo.id, "unsafe_driving", nil)
      body = adm |> admin_conn() |> get("/admin/reports") |> html_response(200)
      assert body =~ "<bdi>Ann</bdi> (rider) reported <bdi>Bo &lt;b&gt;</bdi> (driver)"
      refute body =~ "Bo <b>"
    end

    test "each report keeps its own roles — the same person, a rider once and a driver later", %{
      adm: adm,
      ann: ann,
      bo: bo
    } do
      {:ok, cy} =
        Accounts.upsert_oauth_user(%{provider: "google", provider_id: "ro-cy", name: "Cy"})

      :ok = Reports.report(ann.id, bo.id, "harassment", nil)
      Hoodride.Geo.user_connected(cy.id)
      Hoodride.Geo.driver_update(%{id: cy.id, name: "Cy", photo: nil}, "roC", "roC-s", [])

      _ =
        :sys.get_state(
          GenServer.whereis({:via, PartitionSupervisor, {Hoodride.GeoWriters, cy.id}})
        )

      :ok = Reports.report(cy.id, bo.id, "scam", nil)
      body = adm |> admin_conn() |> get("/admin/reports") |> html_response(200)
      assert body =~ "<bdi>Ann</bdi> (rider) reported <bdi>Bo &lt;b&gt;</bdi> (rider)"
      assert body =~ "<bdi>Cy</bdi> (driver) reported <bdi>Bo &lt;b&gt;</bdi> (rider)"
    end
  end
end
