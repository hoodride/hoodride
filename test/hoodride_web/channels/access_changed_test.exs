defmodule HoodrideWeb.AccessChangedTest do
  @moduledoc """
  Access changed (next batch, owner OK 2026-12-20): an account cut off —
  banned, deleted, signed out, or no longer allowed by the approvals
  setting — is TOLD before its connection closes, and the word comes
  FIRST: the channel sends both to its connection, one sender, in order
  (HoodrideWeb.UserSocket.cut_off). The app then asks at once whether it
  may still connect (journey `accesschanged`).
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint HoodrideWeb.Endpoint

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Hoodride.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Hoodride.Repo, {:shared, self()})
    Hoodride.TestHelpers.scrub_live_state()
    :ok
  end

  defp user(name) do
    {:ok, u} =
      Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})

    u
  end

  defp tab(user) do
    {:ok, s} =
      connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(user.id)}
      )

    {:ok, _, chan} = subscribe_and_join(s, "user:#{user.id}", %{})
    chan
  end

  # the next two things this test process — the connection — got
  defp next_two do
    for _ <- 1..2 do
      receive do
        %Phoenix.Socket.Message{event: e} ->
          {:push, e}

        %Phoenix.Socket.Broadcast{event: "disconnect"} ->
          :disconnect
          # (well under the 2 s backstop — its close never stands in for the
          # channel's own: review round N3)
      after
        1000 -> :nothing
      end
    end
  end

  # (review round N2) no connection at the cut — approvals turned on stops
  # thousands, most not connected: no backstop timer for nothing
  test "no connection at the cut: no backstop timer" do
    me = self()
    Application.put_env(:hoodride, :cut_off_hook, fn -> send(me, :backstop_set) end)
    on_exit(fn -> Application.delete_env(:hoodride, :cut_off_hook) end)
    u = user("AcT-none")
    assert HoodrideWeb.UserSocket.cut_off(u.id) == :ok
    refute_received :backstop_set
    # (the control: an account with a connection gets its backstop)
    w = user("AcT-some")
    _ = tab(w)
    HoodrideWeb.UserSocket.cut_off(w.id)
    assert_received :backstop_set
  end

  # (review round N1) a device JOINING as the cut comes: its channel is in
  # the joined list (hand_over) but Phoenix subscribes it to `user:<id>`
  # only once join/3 returns — the word reaches no one, and close_strays
  # skips it as joined. A backstop closes every connection that was there
  # at the cut, a moment later (Limits.cut_off_close_ms); one made AFTER
  # the cut — a device still signed in, reconnecting — is left alone
  test "a device joining as the cut comes: closed a moment later; one made after: left alone" do
    u = user("AcT-join")
    topic = "user_socket:#{u.id}"
    me = self()
    # this test process: the joining device's connection (subscribed to its
    # socket's own topic at connect, as Phoenix does) …
    :ok = Phoenix.PubSub.subscribe(Hoodride.PubSub, topic)
    # … its channel registered as joined, not yet subscribed to user:<id>
    chan =
      spawn_link(fn ->
        {:ok, _} = Registry.register(Hoodride.UserChannels, u.id, me)
        send(me, :registered)
        Process.sleep(:infinity)
      end)

    assert_receive :registered
    cut_at = System.monotonic_time(:millisecond)
    HoodrideWeb.UserSocket.cut_off(u.id)

    # (a connection made after the cut: never closed by it)
    later =
      spawn_link(fn ->
        :ok = Phoenix.PubSub.subscribe(Hoodride.PubSub, topic)
        send(me, :later_subscribed)

        receive do
          %Phoenix.Socket.Broadcast{event: "disconnect"} -> send(me, :later_closed)
        end
      end)

    assert_receive :later_subscribed
    wait = Hoodride.Limits.cut_off_close_ms()
    # (not at once — a device in use is closed by its own channel, after the
    # word; only the backstop, later, closes one the word missed: round N2)
    # (timed from the cut itself — a slow spawn above never eats into it:
    # round N3)
    left = cut_at + wait - 300 - System.monotonic_time(:millisecond)

    assert left > 500,
           "the setup took most of the backstop's wait (else this proves nothing): #{left} ms"

    refute_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, left
    assert_receive %Phoenix.Socket.Broadcast{topic: ^topic, event: "disconnect"}, 1500
    refute_receive :later_closed, 300
    Process.unlink(chan)
    Process.exit(chan, :kill)
    Process.unlink(later)
    Process.exit(later, :kill)
  end

  # (review round N1 test gap) signed out on another device — the real
  # sign-out request: this tab told first, then closed
  test "signed out on another device: told first, then closed" do
    u = user("AcT-out")
    _ = tab(u)

    conn =
      Phoenix.ConnTest.build_conn()
      |> Plug.Test.init_test_session(Hoodride.TestHelpers.session_for(u.id))
      |> Phoenix.ConnTest.dispatch(@endpoint, :post, "/api/logout", %{})

    assert conn.status == 200
    assert next_two() == [{:push, "access_changed"}, :disconnect]
  end

  test "cut off: told, THEN closed — in that order" do
    u = user("AcT-1")
    _ = tab(u)
    HoodrideWeb.UserSocket.cut_off(u.id)
    assert next_two() == [{:push, "access_changed"}, :disconnect]
  end

  # (a ban's or deletion's shutdown stops a channel whose connection doesn't
  # close in time — here the connection is this test, which never closes:
  # its stop must not take the test with it). Each: the word FIRST
  for {name, act} <- [
        {"a ban", quote(do: :ok = Hoodride.Moderation.ban(var!(id), "spam", "test"))},
        {"a deletion", quote(do: :ok = Hoodride.AccountDeletion.delete(var!(id)))},
        {"approvals turned on (never approved)",
         quote(do: :ok = Hoodride.Approvals.set_mode("everyone", "test"))}
      ] do
    test "#{name}: told first, then closed" do
      Process.flag(:trap_exit, true)
      u = user("AcT-" <> String.slice(unquote(name), 0, 6))
      _ = tab(u)
      var!(id) = u.id
      _ = var!(id)

      try do
        unquote(act)
        assert next_two() == [{:push, "access_changed"}, :disconnect]
      after
        Hoodride.Approvals.set_mode("off", "test")
      end
    end
  end

  test "someone else's cut-off says nothing here" do
    me = user("AcT-me")
    other = user("AcT-other")
    _ = tab(me)
    HoodrideWeb.UserSocket.cut_off(other.id)
    refute_receive %Phoenix.Socket.Message{event: "access_changed"}, 300
    refute_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 100
  end
end
