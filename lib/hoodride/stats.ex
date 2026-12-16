defmodule Hoodride.Stats do
  @moduledoc """
  The admin's numbers (admin batch 2 — owner, 2026-12-11; the Home page's
  "Today" card): accounts, drivers online now, rides today and in the last
  seven days, requests waiting — counts only, nobody named.

  Drivers online and requests waiting are what the server holds in memory
  now (Hoodride.Geo, Hoodride.Requests). Rides are counted as they start
  (Hoodride.Rides.start_ride/4): a number per UTC day in `ride_counts` —
  nothing about who or where; trips themselves stay on the phones. A count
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
      [Date.to_iso8601(Date.utc_today())]
    )
  end

  @doc """
  `%{accounts, drivers_online, rides_today, rides_week, requests_waiting}`
  — the week: today and the six days before.
  """
  def summary do
    today = Date.utc_today()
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
      requests_waiting: :ets.info(:ride_requests, :size)
    }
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
