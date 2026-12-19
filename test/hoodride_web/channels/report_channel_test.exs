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

  # The chat with the report (owner, 2026-12-16): as the phone sends it —
  # each message checked by Hoodride.Reports; not a list: refused by name
  describe "the chat with it" do
    test "the phone's messages reach the report; a made-up one doesn't", %{
      ann: ann,
      bo: bo,
      chan: chan
    } do
      {:ok, r} = Hoodride.Chat.send_message(bo, ann.id, "pay up")

      real = %{"id" => r.id, "ts" => r.ts, "mine" => false, "text" => "pay up", "tag" => r.tag}
      fake = %{real | "text" => "I'll hurt you"}

      ref =
        Phoenix.ChannelTest.push(chan, "report", %{
          "peer" => bo.id,
          "reason" => "payment",
          "chat" => [real, fake]
        })

      assert_reply ref, :ok
      assert [%{reports: [%{chat: [%{mine: false, text: "pay up"}]}]}] = Reports.open()
    end

    test ~s(not a list, or too long: "chat" — nothing kept), %{bo: bo, chan: chan} do
      for chat <- ["x", nil, %{}, List.duplicate(%{}, Hoodride.Limits.report_chat_messages() + 1)] do
        ref =
          Phoenix.ChannelTest.push(chan, "report", %{
            "peer" => bo.id,
            "reason" => "scam",
            "chat" => chat
          })

        assert_reply ref, :error, %{reason: "chat"}
      end

      assert Reports.open() == []
    end

    # the biggest report a phone can send — its chat at the app's byte
    # budget (HoodChatStore.forReport: test_js/chatstore.test.mjs), the
    # longest details in characters JSON writes six bytes each (\u0001 — the
    # server refuses them only once they've come) — fits one message on the live
    # connection; and a chat's worth of messages of control characters
    # (six times their size as JSON) would NOT, without that budget
    test "the biggest report fits the connection's frame" do
      alias Hoodride.Limits

      details = String.duplicate(<<1>>, Limits.report_details_chars())

      payload = %{
        "peer" => 9_007_199_254_740_991,
        "reason" => "unsafe_driving",
        "details" => details,
        "block" => false,
        "chat" => []
      }

      # (Phoenix's frame: [join_ref, ref, topic, event, payload])
      rest = byte_size(Jason.encode!(["1", "99999", "user:9007199254740991", "report", payload]))
      assert rest + Limits.report_chat_bytes() < Limits.ws_frame_bytes()

      worst = %{
        "id" => 9_007_199_254_740_991,
        "ts" => 9_999_999_999,
        "mine" => false,
        "text" => String.duplicate("\x01", Limits.message_bytes()),
        "tag" => String.duplicate("A", 43)
      }

      assert byte_size(Jason.encode!(List.duplicate(worst, Limits.chat_history()))) >
               Limits.ws_frame_bytes()
    end
  end
end
