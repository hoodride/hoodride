defmodule HoodrideWeb.ReportChannelTest do
  # Reporting from the app (admin batch 2, part 4 — Hoodride.Reports): the
  # "report" event on your own channel — a reason, details optional, "Also
  # block them" (Hoodride.Blocks, as Block itself). Refusals said by name.
  use HoodrideWeb.ConnCase, async: false

  import Phoenix.ChannelTest, only: [subscribe_and_join: 3, assert_reply: 2, assert_reply: 3]
  @endpoint HoodrideWeb.Endpoint

  alias Hoodride.{Accounts, Blocks, Reports}

  setup do
    Hoodride.TestHelpers.scrub_live_state()

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "rc-ann", name: "Ann"})

    {:ok, bo} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "rc-bo", name: "Bo"})

    :ok = Accounts.agree_to_terms(ann.id)

    {:ok, socket} =
      Phoenix.ChannelTest.connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(ann.id)}
      )

    {:ok, _, chan} =
      subscribe_and_join(socket, "user:#{ann.id}", %{"v" => HoodrideWeb.WorldChannel.protocol()})

    %{ann: ann, bo: bo, chan: chan}
  end

  test "sent — and blocked too when asked", %{ann: ann, bo: bo, chan: chan} do
    ref =
      Phoenix.ChannelTest.push(chan, "report", %{
        "peer" => bo.id,
        "reason" => "harassment",
        "details" => "rude",
        "block" => true
      })

    assert_reply ref, :ok
    assert [%{target_id: tid}] = Reports.open()
    assert tid == bo.id
    assert Blocks.blocked?(ann.id, bo.id)
  end

  test "not blocked unless asked", %{ann: ann, bo: bo, chan: chan} do
    ref =
      Phoenix.ChannelTest.push(chan, "report", %{
        "peer" => bo.id,
        "reason" => "scam",
        "block" => false
      })

    assert_reply ref, :ok
    refute Blocks.blocked?(ann.id, bo.id)
  end

  test "refusals by name: a second open one, a reason not on the list", %{bo: bo, chan: chan} do
    ref = Phoenix.ChannelTest.push(chan, "report", %{"peer" => bo.id, "reason" => "scam"})
    assert_reply ref, :ok
    ref = Phoenix.ChannelTest.push(chan, "report", %{"peer" => bo.id, "reason" => "scam"})
    assert_reply ref, :error, %{reason: "exists"}
    ref = Phoenix.ChannelTest.push(chan, "report", %{"peer" => bo.id, "reason" => "why"})
    assert_reply ref, :error, %{reason: "reason"}
  end

  # (round 5) the database refusing: "busy" — the channel never crashes
  # (round 48) a crafted id past 64 bits: the database's driver refused
  # it as an error the app reads as "busy" — someone nobody is: "none"
  test "a person id past 64 bits: none — never busy", %{chan: chan} do
    ref =
      Phoenix.ChannelTest.push(chan, "report", %{
        "peer" => 99_999_999_999_999_999_999,
        "reason" => "scam"
      })

    assert_reply ref, :error, %{reason: "none"}
  end

  test "the database refusing: busy, never a crash", %{bo: bo, chan: chan} do
    Hoodride.Repo.query!(
      "CREATE TRIGGER refuse_rep BEFORE INSERT ON reports BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    ref = Phoenix.ChannelTest.push(chan, "report", %{"peer" => bo.id, "reason" => "scam"})
    assert_reply ref, :error, %{reason: "busy"}
    assert Process.alive?(chan.channel_pid)
  end

  # (round 7) the day's limit said as that — "rate_limited" is also the
  # channel's per-minute word, and the app said "today" for it
  test "the day's limit: its own word", %{ann: ann, chan: chan} do
    for i <- 1..Hoodride.Limits.reports_per_day() do
      {:ok, t} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "google",
          provider_id: "g-r#{i}",
          name: "R#{i}"
        })

      :ok = Hoodride.Reports.report(ann.id, t.id, "other", nil)
    end

    {:ok, last} =
      Hoodride.Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-rl", name: "RL"})

    ref = Phoenix.ChannelTest.push(chan, "report", %{"peer" => last.id, "reason" => "scam"})
    assert_reply ref, :error, %{reason: "reports_today"}
  end

  test "crafted payloads: refused, never a crash", %{chan: chan} do
    for bad <- [%{"peer" => "1", "reason" => "scam"}, %{"peer" => 1, "reason" => %{}}, %{}] do
      ref = Phoenix.ChannelTest.push(chan, "report", bad)
      assert_reply ref, :error, %{reason: _}
    end
  end
end
