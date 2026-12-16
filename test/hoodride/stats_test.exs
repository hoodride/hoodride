defmodule Hoodride.StatsTest do
  @moduledoc """
  The admin's numbers (admin batch 2, part 5 — owner, 2026-12-11;
  Hoodride.Stats): accounts, drivers online now, rides today and this
  week, requests waiting — counts only, nobody named. Rides counted as
  they start: a number per day, nothing about who or where.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{Accounts, Repo, Stats}

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("ride_counts")
    :ok
  end

  defp user(sub) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: "N"})
    u
  end

  test "a ride starting is counted — the day's number, nothing else" do
    r = user("s-r")
    d = user("s-d")
    {:ok, _} = Hoodride.Rides.start_ride(r.id, d.id)
    # (counted off the ride's own way — round 8: waited for here)
    counts = fn -> Repo.all(from(c in "ride_counts", select: %{day: c.day, rides: c.rides})) end
    assert_eventually(fn -> counts.() != [] end)
    assert [%{day: day, rides: 1}] = counts.()
    assert day == Date.to_iso8601(Date.utc_today())
  end

  # (round 8) the count's own write waiting on a busy database never holds
  # the ride's start (the driver's Accept answer) up
  test "a slow count never holds a ride's start up" do
    on_exit(fn ->
      Application.delete_env(:hoodride, :stats_write)
      Application.put_env(:hoodride, :count_ride_inline, true)
    end)

    # (as in production: in its own process)
    Application.put_env(:hoodride, :count_ride_inline, false)

    Application.put_env(:hoodride, :stats_write, fn ->
      Process.sleep(1_500)
      :ok
    end)

    r = user("s-r")
    d = user("s-d")
    {us, {:ok, _}} = :timer.tc(fn -> Hoodride.Rides.start_ride(r.id, d.id) end)
    assert div(us, 1000) < 500
  end

  test "today and the last seven days" do
    today = Date.utc_today()

    rows =
      for {ago, n} <- [{0, 3}, {1, 2}, {6, 1}, {7, 50}],
          do: %{day: Date.to_iso8601(Date.add(today, -ago)), rides: n}

    Repo.insert_all("ride_counts", rows)
    s = Stats.summary()
    assert s.rides_today == 3
    assert s.rides_week == 6
  end

  test "accounts, drivers online now, requests waiting" do
    for i <- 1..3, do: user("s-#{i}")
    s = Stats.summary()
    assert s.accounts >= 3
    assert s.drivers_online == 0
    assert s.requests_waiting == 0
  end

  test "the database refusing the count never stops a ride (the count is skipped, logged)" do
    assert Stats.count_ride(fn -> raise Exqlite.Error, message: "database is locked" end) ==
             :skipped
  end

  defp assert_eventually(fun, tries \\ 50) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("never came true")
      true -> Process.sleep(20) && assert_eventually(fun, tries - 1)
    end
  end
end
