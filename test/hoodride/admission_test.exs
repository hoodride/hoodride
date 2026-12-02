defmodule Hoodride.AdmissionTest do
  @moduledoc """
  New people turned away while memory is short (Hoodride.Admission — owner,
  2026-11-30: a cap that follows the server's memory, not a fixed number).

  The standard (researched 2026-11-30): shed cheaply and early, keep who's
  already served (Google SRE "Handling overload", AWS "Using load shedding
  to avoid overload"); new connections refused on memory (Envoy's overload
  manager, RabbitMQ's memory watermark); a margin AND a minimum time on, so
  it doesn't flap (Kubernetes' evictionMinimumReclaim and
  eviction-pressure-transition-period); two readings — the memory the app
  uses (falls as people leave: an RSS reading can stay up after they've
  gone, the VM keeps freed memory) and what the machine still has (Linux
  MemAvailable: what the first misses) — and a fixed backstop (Envoy's edge
  best practices: both).
  """
  use Hoodride.DataCase, async: false

  import ExUnit.CaptureLog

  alias Hoodride.{Accounts, Admission, Geo, Rides}

  @mb 1024 * 1024

  # 50% / 40% of RAM; under 100 MB / over 150 MB available; on ≥ 60 s
  @s %{
    refuse_share: 50,
    resume_share: 40,
    refuse_available: 100 * @mb,
    resume_available: 150 * @mb,
    hold_ms: 60_000
  }

  @off %{on: false, since: nil}

  defp r(used_mb, total_mb, avail_mb),
    do: %{
      used: used_mb && used_mb * @mb,
      total: total_mb && total_mb * @mb,
      available: avail_mb && avail_mb * @mb
    }

  setup do
    Hoodride.TestHelpers.scrub_live_state()

    saved =
      Hoodride.TestHelpers.save_env([
        :admission_reading,
        :memory_refuse_hold_ms,
        :connections_max
      ])

    on_exit(fn ->
      Hoodride.TestHelpers.restore_env(saved)
      Admission.reset()
    end)

    :ok
  end

  defp user(key) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "dev", provider_id: key, name: key})
    u
  end

  # ---------- reading Linux's memory file ----------

  test "/proc/meminfo: the machine's total and what it still has, in bytes" do
    text = """
    MemTotal:         984320 kB
    MemFree:          243712 kB
    MemAvailable:     567296 kB
    Buffers:           40960 kB
    """

    assert Admission.parse_meminfo(text) == %{total: 984_320 * 1024, available: 567_296 * 1024}
    # no such file (not Linux): nothing known — only what the app uses counts
    assert Admission.parse_meminfo("") == %{total: nil, available: nil}
    # an older kernel without MemAvailable: the total alone
    assert Admission.parse_meminfo("MemTotal: 1000 kB\n") == %{total: 1_024_000, available: nil}
  end

  # ---------- the decision ----------

  test "turns on when the app uses half the RAM — or the machine has under 100 MB" do
    assert %{on: false} = Admission.decide(@off, r(470, 960, 500), 0, @s)
    assert %{on: true, since: 7} = Admission.decide(@off, r(480, 960, 500), 7, @s)
    assert %{on: true} = Admission.decide(@off, r(200, 960, 99), 0, @s)
    refute Admission.decide(@off, r(200, 960, 100), 0, @s).on
  end

  test "stays on between the two levels (the margin): off only under 40% AND over 150 MB" do
    on = %{on: true, since: 0}
    later = 10 * 60_000
    # used back under 50% but not under 40%: still on
    assert Admission.decide(on, r(400, 960, 500), later, @s).on
    # used under 40% but the machine still short: still on
    assert Admission.decide(on, r(300, 960, 120), later, @s).on
    # both clear: off
    assert Admission.decide(on, r(300, 960, 200), later, @s) == @off
  end

  test "stays on at least a minute, however fast memory falls (the hold)" do
    on = %{on: true, since: 1_000}
    assert Admission.decide(on, r(100, 960, 800), 1_000 + 59_999, @s).on
    refute Admission.decide(on, r(100, 960, 800), 1_000 + 60_000, @s).on
  end

  test "what isn't known doesn't count (no /proc: the app's share alone can't be judged)" do
    refute Admission.decide(@off, r(900, nil, nil), 0, @s).on
    assert Admission.decide(@off, r(nil, nil, 50), 0, @s).on
    assert Admission.decide(%{on: true, since: 0}, r(100, nil, nil), 60_000, @s) == @off
  end

  # ---------- the check, as the server runs it ----------

  test "a check reads, decides, and says so in the log — once each way" do
    Application.put_env(:hoodride, :memory_refuse_hold_ms, 0)
    Application.put_env(:hoodride, :admission_reading, fn -> r(600, 960, 400) end)

    log = capture_log(fn -> Admission.check_now() end)
    assert Admission.shedding?()
    assert log =~ "memory: refusing new connections"
    assert log =~ "used 600 MB of 960 MB, 400 MB available"

    # still high: no second line
    assert capture_log(fn -> Admission.check_now() end) == ""

    Application.put_env(:hoodride, :admission_reading, fn -> r(300, 960, 600) end)
    log = capture_log(fn -> Admission.check_now() end)
    refute Admission.shedding?()
    assert log =~ "memory: accepting new connections again"
  end

  # the flag outlives the checker (it's made once, before it starts): a
  # checker restarted while on began "off" and never wrote the flag again —
  # everyone new told busy until the next deploy (review 2026-12-01)
  test "the checker restarted while on: the next check puts the flag right" do
    Application.put_env(:hoodride, :admission_reading, fn -> r(100, 960, 800) end)
    Admission.force(true)
    pid = Process.whereis(Admission)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    wait_restarted(pid)

    Admission.check_now()
    refute Admission.shedding?()
  end

  defp wait_restarted(old, n \\ 100) do
    case Process.whereis(Admission) do
      pid when is_pid(pid) and pid != old -> :ok
      _ when n > 0 -> Process.sleep(10) && wait_restarted(old, n - 1)
    end
  end

  test "a reading that fails never turns it on (nor crashes the check)" do
    Application.put_env(:hoodride, :admission_reading, fn -> raise "no" end)
    capture_log(fn -> Admission.check_now() end)
    refute Admission.shedding?()
  end

  # ---------- who's turned away ----------

  test "on: someone new is refused — someone still around never" do
    Admission.force(true)
    stranger = user("ad-new")
    assert Admission.refuse?(stranger.id)

    # back within the grace (a dropped signal): their things are still held
    back = user("ad-grace")
    Geo.user_disconnected(back.id)
    refute Admission.refuse?(back.id)

    # in a ride, rider and driver
    [rider, driver] = [user("ad-ride-r"), user("ad-ride-d")]
    {:ok, _} = Rides.start_ride(rider.id, driver.id)
    refute Admission.refuse?(rider.id)
    refute Admission.refuse?(driver.id)

    # connected already (another tab, a device swap)
    here = user("ad-here")
    {:ok, _} = Registry.register(Hoodride.UserChannels, here.id, nil)
    refute Admission.refuse?(here.id)
  end

  test "off: nobody is refused" do
    refute Admission.shedding?()
    refute Admission.refuse?(user("ad-off").id)
  end

  test "the backstop: at the most connections, someone new is refused even with memory to spare" do
    # (other tests' connections may still be registered: counted from here)
    Application.put_env(:hoodride, :connections_max, Registry.count(Hoodride.SocketStamps) + 1)
    stranger = user("ad-cap")
    refute Admission.refuse?(stranger.id)
    {:ok, _} = Registry.register(Hoodride.SocketStamps, user("ad-cap-other").id, 1)
    assert Admission.refuse?(stranger.id)
    # someone around still gets in
    back = user("ad-cap-back")
    Geo.user_disconnected(back.id)
    refute Admission.refuse?(back.id)
  end

  test "the wait it suggests: a window, the app picks a moment in it" do
    assert {min, max} = Admission.retry_window()
    assert min > 0 and max > min
  end
end
