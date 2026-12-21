defmodule Hoodride.StatsZoneTest do
  # (owner, 2026-12-19) the counts' time zone — one for the app, as Google
  # Analytics' reporting time zone: rides counted by the day in the zone an
  # admin picked (Admin.stats_zone; UTC until one is), its rules the `tz`
  # library's — daylight saving's days, half- and quarter-hour zones
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  import Ecto.Query

  alias Hoodride.{Accounts, Admin, Repo, Stats}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("ride_counts")
    Repo.delete_all("settings")
    Repo.delete_all("admins")
    Repo.delete_all("admin_actions")
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    Repo.insert_all("admins", [%{identity: "google:g-ann", inserted_at: System.os_time(:second)}])
    %{ann: Accounts.get_user(ann.id)}
  end

  defp admin_conn(u) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:" <> u.provider_id, now, now))

    init_test_session(build_conn(), session)
  end

  defp at(iso), do: iso |> DateTime.from_iso8601() |> elem(1)

  describe "the day a moment falls on" do
    test "daylight saving's days — Los Angeles, spring forward and fall back" do
      # (2026-03-08: 2 am PST becomes 3 am PDT, 10:00 UTC)
      assert Stats.day_of(at("2026-03-08T07:59:59Z"), "America/Los_Angeles") == ~D[2026-03-07]
      assert Stats.day_of(at("2026-03-08T08:00:00Z"), "America/Los_Angeles") == ~D[2026-03-08]
      assert Stats.day_of(at("2026-03-09T06:59:59Z"), "America/Los_Angeles") == ~D[2026-03-08]
      assert Stats.day_of(at("2026-03-09T07:00:00Z"), "America/Los_Angeles") == ~D[2026-03-09]
      # (2026-11-01: 2 am PDT becomes 1 am PST, 09:00 UTC)
      assert Stats.day_of(at("2026-11-01T06:59:59Z"), "America/Los_Angeles") == ~D[2026-10-31]
      assert Stats.day_of(at("2026-11-01T07:00:00Z"), "America/Los_Angeles") == ~D[2026-11-01]
      assert Stats.day_of(at("2026-11-02T07:59:59Z"), "America/Los_Angeles") == ~D[2026-11-01]
      assert Stats.day_of(at("2026-11-02T08:00:00Z"), "America/Los_Angeles") == ~D[2026-11-02]
    end

    test "half- and quarter-hour zones: India (+5:30), Nepal (+5:45)" do
      assert Stats.day_of(at("2026-12-18T18:29:59Z"), "Asia/Kolkata") == ~D[2026-12-18]
      assert Stats.day_of(at("2026-12-18T18:30:00Z"), "Asia/Kolkata") == ~D[2026-12-19]
      assert Stats.day_of(at("2026-12-18T18:14:59Z"), "Asia/Kathmandu") == ~D[2026-12-18]
      assert Stats.day_of(at("2026-12-18T18:15:00Z"), "Asia/Kathmandu") == ~D[2026-12-19]
    end

    test "a zone the rules don't know: the UTC day" do
      assert Stats.day_of(at("2026-12-18T23:00:00Z"), "Mars/Olympus") == ~D[2026-12-18]
    end
  end

  describe "the zone setting" do
    test "UTC until an admin picks one" do
      assert Admin.stats_zone() == "UTC"
      assert Stats.today() == Date.utc_today()
    end

    test "a time zone: one the rules know, by its IANA name — an old name too" do
      assert Admin.zone?("America/Los_Angeles")
      assert Admin.zone?("Asia/Kolkata")
      # (an old name a browser may still give — Chrome's "Asia/Calcutta")
      assert Admin.zone?("Asia/Calcutta")
      assert Admin.zone?("UTC")
      refute Admin.zone?("Mars/Olympus")
      # (round B2) never Etc/GMT+5 (IANA's signs backwards: five hours
      # BEHIND) nor EST and the like (no daylight saving)
      refute Admin.zone?("Etc/GMT+5")
      refute Admin.zone?("Etc/GMT-14")
      refute Admin.zone?("EST")
      refute Admin.zone?("MST7MDT")
      assert Admin.zone?("Etc/UTC")
      refute Admin.zone?("../../etc/passwd")
      refute Admin.zone?("")
      refute Admin.zone?(" America/Los_Angeles")
      refute Admin.zone?(String.duplicate("A", 65))
      refute Admin.zone?(nil)
      refute Admin.zone?(%{"x" => "y"})
    end

    test "a ride counted on the zone's day, never UTC's; the card counts it" do
      # (one of these two is on another date than UTC's right now: +14 is
      # tomorrow from 10:00 UTC, -11 yesterday until 11:00 UTC)
      utc = Date.utc_today()

      zone =
        Enum.find(["Pacific/Kiritimati", "Pacific/Pago_Pago"], &(Stats.today(&1) != utc))

      :ok = Admin.save_setting("stats_zone", zone, "google:g-ann", "stats_zone")
      assert Stats.count_ride() == :ok
      local = Date.to_iso8601(Stats.today(zone))

      assert [%{day: ^local, rides: 1}] =
               Repo.all(from(c in "ride_counts", select: %{day: c.day, rides: c.rides}))

      refute local == Date.to_iso8601(utc)
      assert %{rides_today: 1, rides_week: 1} = Stats.summary()
    end

    test "the week: the zone's today and the six days before" do
      # (a zone on another date than UTC's right now — round B1: Kolkata
      # shares UTC's date most of the day, the test proving nothing then)
      zone =
        Enum.find(
          ["Pacific/Kiritimati", "Pacific/Pago_Pago"],
          &(Stats.today(&1) != Date.utc_today())
        )

      :ok = Admin.save_setting("stats_zone", zone, "google:g-ann", "stats_zone")
      today = Stats.today(zone)

      Repo.insert_all(
        "ride_counts",
        for(ago <- 0..7, do: %{day: Date.to_iso8601(Date.add(today, -ago)), rides: 1})
      )

      assert %{rides_today: 1, rides_week: 7} = Stats.summary()
    end

    # (round B1) the card says the zone's place and its short name — IST
    # alone is India's, Israel's or Ireland's
    test "the zone as the card says it" do
      assert Stats.zone_label("Etc/UTC") == "UTC"
      assert Stats.zone_label("UTC") == "UTC"
      assert Stats.zone_label("Asia/Kolkata") == "Kolkata, IST"
      assert Stats.zone_label("America/Argentina/Buenos_Aires") =~ ~r/^Buenos Aires, /
      assert Stats.zone_label("Mars/Olympus") == "Olympus, UTC"
      # (round B2) UTC by any of its names
      assert Stats.zone_label("Etc/Universal") == "UTC"
      assert Stats.zone_label("Zulu") == "UTC"
    end
  end

  describe "the page" do
    test "saved: the card says the zone's short name; the log says what changed", %{ann: ann} do
      conn = ann |> admin_conn() |> post("/admin/zone", %{"zone" => " Asia/Kolkata "})
      assert redirected_to(conn) == "/admin?saved=zone"
      assert Admin.stats_zone() == "Asia/Kolkata"

      body = ann |> admin_conn() |> get("/admin?saved=zone") |> html_response(200)
      assert body =~ "<h2>Today (\u2068Kolkata, IST\u2069)</h2>"
      # (round B1) the card's own refresh says it too — another admin's
      # change of zone shown with the numbers
      assert %{"zone" => "Kolkata, IST"} =
               ann |> admin_conn() |> get("/admin/stats") |> json_response(200)

      assert body =~ "data-title=\"Today ({zone})\""
      assert body =~ ~s(value="Asia/Kolkata")
      refute body =~ "data-unset"

      log = ann |> admin_conn() |> get("/admin/activity") |> html_response(200)
      assert log =~ "Time zone for counts"
    end

    test "never saved: UTC, the browser asked to suggest its own", %{ann: ann} do
      body = ann |> admin_conn() |> get("/admin") |> html_response(200)
      assert body =~ "<h2>Today (\u2068UTC\u2069)</h2>"
      assert body =~ ~r{<input id="zone-name" name="zone"[^>]*value="UTC"[^>]*data-unset}
    end

    test "not a zone, or crafted: refused, nothing saved", %{ann: ann} do
      for params <- [%{"zone" => "Mars/Olympus"}, %{"zone" => %{"x" => "1"}}, %{}] do
        conn = ann |> admin_conn() |> post("/admin/zone", params)
        assert redirected_to(conn) == "/admin?error=zone"
      end

      assert Admin.stats_zone() == "UTC"
      body = ann |> admin_conn() |> get("/admin?error=zone") |> html_response(200)
      assert body =~ "Not a time zone — pick one from the list."
    end

    test "admins only", %{ann: _ann} do
      conn = build_conn() |> post("/admin/zone", %{"zone" => "Asia/Kolkata"})
      refute conn.status == 302 and redirected_to(conn) == "/admin?saved=zone"
      assert Admin.stats_zone() == "UTC"
    end
  end
end
