defmodule HoodrideWeb.ChatLimitsTest do
  @moduledoc """
  The chat fix (owner, 2026-11-12; abuse review: about 50 accounts chatting
  among themselves could fill the server's 1 GB — 50 messages × 20 KB kept
  per chat, any number of chats, each message also holding its whole
  frame). Now:

    * a chat holds at most #{Hoodride.Limits.chat_history()} messages
      AND #{Hoodride.Limits.chat_history_bytes()} bytes WAITING for one person
      — store and forward, 4b: past it the next is refused, never an older
      one dropped (Hoodride.ChatWaitingTest);
    * a message keeps only its own text, never the frame it came in;
    * at most #{Hoodride.Limits.chats_started_open()} open chats each person
      STARTED (a first message) — chats others start, and a ride's own chat,
      never count; the next is refused "too_many_chats";
    * "End chat": either person ends a chat — gone for both, the other told
      who ended it, a slot freed — except with your ride partner mid-ride.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint HoodrideWeb.Endpoint

  alias Hoodride.{Chat, Limits}

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Hoodride.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Hoodride.Repo, {:shared, self()})
    Hoodride.TestHelpers.scrub_live_state()
    :ok
  end

  defp users(prefix, n) do
    for i <- 1..n do
      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "dev",
          provider_id: "#{prefix}-#{i}",
          name: "#{prefix}#{i}"
        })

      u
    end
  end

  defp user(name), do: hd(users(name, 1))

  defp tab(user) do
    {:ok, s} =
      connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(user.id)}
      )

    {:ok, _, chan} = subscribe_and_join(s, "user:#{user.id}", %{})
    {s, chan}
  end

  defp reply(chan, event, payload) do
    ref = push(chan, event, payload)

    receive do
      %Phoenix.Socket.Reply{ref: ^ref, status: status, payload: p} -> {status, p}
    after
      1_000 -> flunk("no reply to #{event}")
    end
  end

  defp msg(chan, to, text \\ "hi"), do: reply(chan, "send_msg", %{"to" => to.id, "text" => text})

  # a cold contact must be on the sender's screen (HoodrideWeb.Reach)
  @cell "8a2a1072b59ffff"
  defp cars(us),
    do:
      for(
        u <- us,
        do: Hoodride.Geo.driver_update(%{id: u.id, name: u.name, photo: nil}, @cell, nil)
      )

  defp watching(socket) do
    {:ok, _, world} = subscribe_and_join(socket, "world", %{})
    assert {:ok, _} = reply(world, "sync", %{"geo" => [@cell]})
    world
  end

  # what waits for `b` from `a`
  defp kept(a, b) do
    {:ok, msgs} = Chat.conversation_messages(b.id, Integer.to_string(a.id))
    msgs
  end

  # ---------- what a chat keeps ----------

  # (what a chat keeps — its newest 20, 64 KB, trimmed — is gone with 4b:
  # a full waiting box refuses the next message instead, Hoodride
  # .ChatWaitingTest)
  test "one message as big as allowed fits in an empty box on its own" do
    [c, d] = users("cl-one", 2)
    {:ok, _} = Chat.send_message(c, d.id, String.duplicate("y", Limits.message_bytes()))
    assert [_] = kept(c, d)
  end

  test "a kept message holds only its own text, never the frame it came in" do
    [a, b] = users("cl-copy", 2)
    frame = String.duplicate("z", 64_000)
    # (over 64 bytes: the runtime copies smaller slices by itself)
    text = binary_part(frame, 0, 1_000)

    assert :binary.referenced_byte_size(text) == 64_000,
           "(the test's premise: a slice of the frame)"

    Chat.send_message(a, b.id, text)

    [{_, _, _, stored, _}] = :ets.lookup(:chat_messages, Chat.pair_key(a.id, b.id))
    assert stored == text
    assert :binary.referenced_byte_size(stored) == 1_000
  end

  # ---------- at most 10 chats you started ----------

  test "an 11th chat you start is refused; your open ones still work" do
    [me | others] = users("cl-cap", Limits.chats_started_open() + 2)
    cars(others)
    {s, chan} = tab(me)
    watching(s)

    {first10, [eleventh | _]} = Enum.split(others, Limits.chats_started_open())
    for o <- first10, do: assert({:ok, _} = msg(chan, o))
    assert Chat.started_open(me.id) == Limits.chats_started_open()

    assert {:error, %{reason: "too_many_chats"}} = msg(chan, eleventh)
    refute Chat.exists?(me.id, eleventh.id), "nothing made"
    assert {:ok, _} = msg(chan, hd(first10), "still talking"), "an open chat still works"
  end

  test "chats others start, and a ride's own chat, never count" do
    [me | others] = users("cl-incoming", Limits.chats_started_open() + 2)

    for o <- Enum.take(others, Limits.chats_started_open()),
        do: Chat.send_message(o, me.id, "hey")

    rider = List.last(others)
    Chat.open(me.id, rider.id)
    assert Chat.started_open(me.id) == 0

    cars([Enum.at(others, -2)])
    {s, chan} = tab(me)
    watching(s)
    assert {:ok, _} = msg(chan, Enum.at(others, -2)), "still free to start one"
  end

  # (owner, 2026-11-17: "A starts a chat with B, B is away 5 min, the
  # sweeper removes it — does A get the slot back?") Yes: the whole way
  test "someone you wrote to away past the grace: the sweeper ends that chat — your slot comes back" do
    [me | others] = users("cl-away", Limits.chats_started_open() + 2)
    cars(others)
    {s, chan} = tab(me)
    watching(s)
    {first10, [eleventh]} = Enum.split(others, Limits.chats_started_open())
    for o <- first10, do: assert({:ok, _} = msg(chan, o))
    assert {:error, %{reason: "too_many_chats"}} = msg(chan, eleventh)

    # nine still in the app; one gone past the 5 minutes
    [gone | here] = first10
    for o <- here, do: {:ok, _} = Registry.register(Hoodride.UserChannels, o.id, nil)
    grace = div(Limits.presence_grace_ms(), 1000)
    :ets.insert(:geo_presence, {gone.id, :grace, System.monotonic_time(:second) - grace - 5})

    Hoodride.Sweeper.sweep_empty_room_chats()
    refute Chat.exists?(me.id, gone.id), "the away person's chat ended"
    assert Enum.all?(here, &Chat.exists?(me.id, &1.id)), "the others kept"
    assert Chat.started_open(me.id) == Limits.chats_started_open() - 1
    assert {:ok, _} = msg(chan, eleventh), "a new chat allowed again"
  end

  test "a chat that ended frees its slot" do
    [me | others] = users("cl-free", Limits.chats_started_open() + 1)
    for o <- Enum.take(others, Limits.chats_started_open()), do: Chat.send_message(me, o.id, "hi")
    assert Chat.started_open(me.id) == Limits.chats_started_open()
    Chat.delete_conversation(Chat.pair_key(me.id, hd(others).id))
    assert Chat.started_open(me.id) == Limits.chats_started_open() - 1
  end

  # ---------- End chat ----------

  test "End chat: gone for both; the other told who ended it; you're told nothing more" do
    [a, b] = users("cl-end", 2)
    Chat.send_message(b, a.id, "hello")
    {_sa, ca} = tab(a)
    {_sb, _cb} = tab(b)
    a_id = a.id
    b_id = b.id

    assert {:ok, _} = reply(ca, "end_chat", %{"peer" => b.id})
    refute Chat.exists?(a.id, b.id)
    assert :ets.lookup(:chat_messages, Chat.pair_key(a.id, b.id)) == []
    assert_push "chat_closed", %{peer_id: ^a_id, ended_by: ^a_id}
    assert_push "chat_closed", %{peer_id: ^b_id, ended_by: ^a_id}
  end

  # (owner, 2026-12-08 — later list #10) a request between them ends with
  # their chat: she was left "Waiting for the driver…" with no chat to him,
  # and he still had her request. The driver ends it: declined (she's told,
  # as by his Decline; his list told it ended). The rider ends it: her
  # request withdrawn (he's told, as by her Cancel; her app quietly)
  test "End chat by the driver: her request to him declined — she's told, his list too" do
    [rider, driver] = users("cl-endreq-d", 2)
    Hoodride.Geo.user_connected(driver.id)

    :ok =
      Hoodride.Geo.driver_update(
        %{id: driver.id, name: driver.name, photo: nil},
        "882a1072c7fffff",
        "892a1072c63ffff",
        []
      )

    :ok = Hoodride.Requests.create(rider, driver.id)
    Chat.send_message(rider, driver.id, "can you take me?")
    {_sr, _cr} = tab(rider)
    {_sd, cd} = tab(driver)
    driver_id = driver.id
    rider_id = rider.id

    assert {:ok, _} = reply(cd, "end_chat", %{"peer" => rider.id})
    assert Hoodride.Requests.open_request_of(rider.id) == nil
    assert_push "request_declined", %{by_id: ^driver_id}
    assert_push "request_expired_driver", %{from_id: ^rider_id}
  end

  test "End chat by the rider: her request withdrawn — he's told, her app quietly" do
    [rider, driver] = users("cl-endreq-r", 2)
    Hoodride.Geo.user_connected(driver.id)

    :ok =
      Hoodride.Geo.driver_update(
        %{id: driver.id, name: driver.name, photo: nil},
        "882a1072c7fffff",
        "892a1072c63ffff",
        []
      )

    :ok = Hoodride.Requests.create(rider, driver.id)
    Chat.send_message(rider, driver.id, "can you take me?")
    {_sr, cr} = tab(rider)
    {_sd, _cd} = tab(driver)
    driver_id = driver.id
    rider_id = rider.id

    assert {:ok, _} = reply(cr, "end_chat", %{"peer" => driver.id})
    assert Hoodride.Requests.open_request_of(rider.id) == nil
    assert_push "request_cancelled", %{from_id: ^rider_id}
    assert_push "request_withdrawn", %{driver_id: ^driver_id}
  end

  test "End chat with someone else: a request to another driver stays" do
    [rider, driver, other] = users("cl-endreq-o", 3)
    Hoodride.Geo.user_connected(driver.id)

    :ok =
      Hoodride.Geo.driver_update(
        %{id: driver.id, name: driver.name, photo: nil},
        "882a1072c7fffff",
        "892a1072c63ffff",
        []
      )

    :ok = Hoodride.Requests.create(rider, driver.id)
    Chat.send_message(rider, other.id, "hi")
    {_sr, cr} = tab(rider)

    assert {:ok, _} = reply(cr, "end_chat", %{"peer" => other.id})
    assert %{driver_id: _} = Hoodride.Requests.open_request_of(rider.id)
  end

  test "End chat with your ride partner mid-ride: refused, the chat stays" do
    [a, b] = users("cl-ride", 2)
    Chat.open(a.id, b.id)
    :ets.insert(:rides_by_user, [{a.id, "ride-cl"}, {b.id, "ride-cl"}])
    {_s, ca} = tab(a)

    assert {:error, %{reason: "in_ride"}} = reply(ca, "end_chat", %{"peer" => b.id})
    assert Chat.exists?(a.id, b.id)
  end

  test "End chat with someone you have no chat with, or nonsense: nothing happens" do
    [a, b] = users("cl-none", 2)
    {_s, ca} = tab(a)
    assert {:error, %{reason: "none"}} = reply(ca, "end_chat", %{"peer" => b.id})
    assert {:error, %{reason: "bad_request"}} = reply(ca, "end_chat", %{"peer" => "x"})
    assert {:error, %{reason: "bad_request"}} = reply(ca, "end_chat", %{})
  end

  test "ending frees the slot of whoever started it" do
    me = user("cl-endfree")
    [o | _] = users("cl-endfree-o", 1)
    Chat.send_message(me, o.id, "hi")
    assert Chat.started_open(me.id) == 1
    {_s, co} = tab(o)
    assert {:ok, _} = reply(co, "end_chat", %{"peer" => me.id})
    assert Chat.started_open(me.id) == 0
  end

  test "the sweeper's repair drops a started-chat row whose chat is gone (a send racing a delete)" do
    [a, b] = users("cl-heal", 2)
    :ets.insert(:chat_started, {a.id, Chat.pair_key(a.id, b.id)})
    :ok = Chat.heal_index()
    assert :ets.lookup(:chat_started, a.id) == []
  end
end
