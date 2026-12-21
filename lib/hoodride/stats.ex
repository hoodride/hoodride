defmodule Hoodride.Stats do
  @moduledoc """
  The admin's numbers (admin batch 2 — owner, 2026-12-11; the Home page's
  "Today" card): accounts, drivers online now, rides today and in the last
  seven days, requests waiting — counts only, nobody named.

  Drivers online and requests waiting are what the server holds in memory
  now (Hoodride.Geo, Hoodride.Requests). Rides are counted as they start
  (Hoodride.Rides.start_ride/4): a number per day in `ride_counts` —
  nothing about who or where; trips themselves stay on the phones. The day
  is the admin's time zone's (Admin.stats_zone — owner, 2026-12-19: one
  zone for the counts, as Google Analytics' reporting time zone; a change
  of zone leaves the days before counted in the old one). A count
  the database refuses is skipped (logged) — never a ride held up for it.
  """
  import Ecto.Query
  require Logger
  alias Hoodride.Repo

  @doc "A ride started: today's count up by one → :ok | :skipped."
  def count_ride(write \\ Application.get_env(:hoodride, :stats_write, &write_count/0)) do
    write.()
    :ok
  rescue
    e in [Exqlite.Error, DBConnection.ConnectionError] ->
      Logger.warning("stats: a ride not counted (#{Exception.message(e)})")
      :skipped
  catch
    # (no connection to be had — a pool timeout, its owner gone: the same)
    :exit, reason ->
      Logger.warning("stats: a ride not counted (#{inspect(reason, limit: 3)})")
      :skipped
  end

  defp write_count do
    Repo.query!(
      "INSERT INTO ride_counts (day, rides) VALUES (?1, 1) ON CONFLICT(day) DO UPDATE SET rides = rides + 1",
      [Date.to_iso8601(today())]
    )
  end

  @doc """
  `%{accounts, drivers_online, rides_today, rides_week, requests_waiting}`
  — the week: today and the six days before.
  """
  def summary do
    today = today()
    week = for ago <- 0..6, do: Date.to_iso8601(Date.add(today, -ago))

    counts =
      Map.new(Repo.all(from(c in "ride_counts", where: c.day in ^week, select: {c.day, c.rides})))

    %{
      # (constant time: the triggers' counter — count(*) walks every page of
      # an index; owner, 2026-12-12)
      accounts: accounts(),
      drivers_online: :ets.info(:geo_drivers, :size),
      rides_today: Map.get(counts, Date.to_iso8601(today), 0),
      rides_week: counts |> Map.values() |> Enum.sum(),
      requests_waiting: :ets.info(:ride_requests, :size),
      # (the card's title says it — refreshed with the numbers: another
      # admin's change of zone, a daylight-saving change — round B1)
      zone: zone_label()
    }
  end

  @doc """
  The counts' zone as the Today card says it: its place and its short name
  now — "Kolkata, IST", "Los Angeles, PST" (round B1: IST alone is India's,
  Israel's or Ireland's); UTC as "UTC".
  """
  def zone_label(zone \\ Hoodride.Admin.stats_zone()) do
    place = zone |> String.split("/") |> List.last() |> String.replace("_", " ")

    case DateTime.now(zone) do
      # (UTC by any of its names — Universal, Zulu, UCT: plain "UTC": round B2)
      {:ok, %{zone_abbr: "UTC"}} -> "UTC"
      {:ok, %{zone_abbr: abbr}} when abbr == place -> abbr
      {:ok, %{zone_abbr: abbr}} -> place <> ", " <> abbr
      # (a zone the rules stopped knowing: counted by the UTC day)
      _ -> place <> ", UTC"
    end
  end

  @doc "Today's date in the counts' time zone (Admin.stats_zone)."
  def today(zone \\ Hoodride.Admin.stats_zone()), do: day_of(DateTime.utc_now(), zone)

  @doc """
  The date the moment `at` (UTC) falls on in `zone` — daylight saving's
  days included (the zone's rules: the `tz` library). A zone the rules
  don't know (renamed in a later release): the UTC date, never a ride left
  uncounted.
  """
  def day_of(%DateTime{} = at, zone) do
    case DateTime.shift_zone(at, zone) do
      {:ok, local} -> DateTime.to_date(local)
      _ -> DateTime.to_date(at)
    end
  end

  defp accounts do
    case Repo.query!("SELECT n FROM row_counts WHERE name = 'users'") do
      %{rows: [[n]]} -> n
      # (no counter row — never expected: its migration seeds it and runs at
      # every start, Ecto.Migrator in the release; if it's ever gone, the
      # right number counted the slow way rather than a wrong one)
      _ -> Repo.aggregate("users", :count)
    end
  end
end
