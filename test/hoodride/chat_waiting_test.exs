defmodule Hoodride.ChatWaitingTest do
  @moduledoc """
  Store-and-forward (feature 4b, owner 2026-11-21/30): the server keeps a
  message only until the recipient's phone says it has it ("got") — then
  it's gone from the server; the history lives on the phones. Never deleted
  on the push alone: a connection can look open after the phone is gone
  (XEP-0198, Signal: the queue is cleared only by the receiver's ack).

    * per chat, at most #{Hoodride.Limits.chat_history()} messages and
      #{Hoodride.Limits.chat_history_bytes()} bytes waiting for one person;
      past it a new one is refused ("full") — never an older one dropped;
    * all chats together, at most `chat_waiting_bytes` of memory: past it,
      a message to someone NOT connected is refused ("busy"); to someone
      connected it goes (it's confirmed and freed in moments);
    * no "read up to" kept on the server any more (the phone counts unread
      from its own history).
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint HoodrideWeb.Endpoint

  alias Hoodride.{Chat, Limits}

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Hoodride.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Hoodride.Repo, {:shared, self()})
    Hoodride.TestHelpers.scrub_live_state()
    on_exit(fn -> Application.delete_env(:hoodride, :chat_waiting_bytes) end)
    :ok
  end

  defp user(name) do
    {:ok, u} =
      Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: name, name: name})

    u
  end

  defp me(u), do: %{id: u.id, name: u.name, photo: nil}

  defp waiting(user, peer), do: Chat.waiting_for(user.id, peer.id) |> Enum.map(& &1.text)

  defp tab(user) do
    {:ok, s} =
      connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(user.id)}
      )

    # (today's app: it confirms what it's sent)
    {:ok, _, chan} =
      subscribe_and_join(s, "user:#{user.id}", %{"v" => HoodrideWeb.WorldChannel.protocol()})

    chan
  end

  test "a message waits until the recipient's phone says it has it — then it's gone from the server" do
    [ann, bob] = [user("cw-ann"), user("cw-bob")]
    {:ok, %{id: id}} = Chat.send_message(me(ann), bob.id, "hi")

    # pushed, not yet confirmed: still kept (the push alone proves nothing)
    assert waiting(bob, ann) == ["hi"]
    # (the sender's own copy is on the sender's phone — nothing for her here)
    assert waiting(ann, bob) == []

    :ok = Chat.delivered(bob.id, ann.id, [id])
    assert waiting(bob, ann) == []
    assert :ets.lookup(:chat_messages, Chat.pair_key(ann.id, bob.id)) == []
    # the chat itself stays (who, who started it) — only the text went
    assert Chat.exists?(ann.id, bob.id)
  end

  test "only the recipient can confirm: the sender's 'got' (or anyone's) frees nothing" do
    [ann, bob, cat] = [user("cw-ann2"), user("cw-bob2"), user("cw-cat2")]
    {:ok, %{id: id}} = Chat.send_message(me(ann), bob.id, "hi")

    :ok = Chat.delivered(ann.id, bob.id, [id])
    :ok = Chat.delivered(cat.id, ann.id, [id])
    assert waiting(bob, ann) == ["hi"]
  end

  test "a 'got' for some: only those go; the rest still wait, in order" do
    [ann, bob] = [user("cw-ann3"), user("cw-bob3")]
    ids = for t <- ~w(one two three), do: elem(Chat.send_message(me(ann), bob.id, t), 1).id

    :ok = Chat.delivered(bob.id, ann.id, [Enum.at(ids, 1)])
    assert waiting(bob, ann) == ["one", "three"]
  end

  test "a full waiting box for one chat: the next is refused ('full') — never an older one dropped" do
    [ann, bob] = [user("cw-ann4"), user("cw-bob4")]
    cap = Limits.chat_history()

    for i <- 1..cap, do: assert({:ok, _} = Chat.send_message(me(ann), bob.id, "m#{i}"))
    assert Chat.send_message(me(ann), bob.id, "one more") == {:error, :full}
    assert length(waiting(bob, ann)) == cap
    assert hd(waiting(bob, ann)) == "m1", "the oldest kept"

    # (Bob's own messages to Ann are another box: not full)
    assert {:ok, _} = Chat.send_message(me(bob), ann.id, "hey")

    # confirmed: room again
    :ok = Chat.delivered(bob.id, ann.id, Enum.map(Chat.waiting_for(bob.id, ann.id), & &1.id))
    assert {:ok, _} = Chat.send_message(me(ann), bob.id, "now it fits")
  end

  test "the box's bytes too: past #{Hoodride.Limits.chat_history_bytes()} waiting bytes, 'full'" do
    [ann, bob] = [user("cw-ann5"), user("cw-bob5")]
    big = String.duplicate("x", 600)
    n = div(Limits.chat_history_bytes(), 600)

    for _ <- 1..n, do: assert({:ok, _} = Chat.send_message(me(ann), bob.id, big))
    assert Chat.send_message(me(ann), bob.id, big) == {:error, :full}
    # (a small one that still fits goes)
    assert {:ok, _} = Chat.send_message(me(ann), bob.id, "ok")
  end

  test "all chats' waiting memory over the budget: refused for someone NOT connected; someone connected still gets it" do
    [ann, bob, cat] = [user("cw-ann6"), user("cw-bob6"), user("cw-cat6")]
    _ = tab(cat)
    {:ok, _} = Chat.send_message(me(ann), bob.id, "before")
    # (the budget: already used up)
    Application.put_env(:hoodride, :chat_waiting_bytes, 1)

    assert Chat.send_message(me(ann), bob.id, "to Bob, offline") == {:error, :busy}
    assert {:ok, _} = Chat.send_message(me(ann), cat.id, "to Cat, connected")
  end

  # (one "got" for several chats: a reload brings every chat's waiting
  # messages at once — one push each spent the account's 30-event burst,
  # its car updates and messages then refused)
  test "'got' on the user channel: the recipient's phone confirms, several chats at once; answered ok" do
    [ann, bob, cy] = [user("cw-ann7"), user("cw-bob7"), user("cw-cy7")]
    chan = tab(bob)
    {:ok, %{id: id}} = Chat.send_message(me(ann), bob.id, "hi")
    {:ok, %{id: id2}} = Chat.send_message(me(cy), bob.id, "yo")
    {:ok, %{id: id3}} = Chat.send_message(me(cy), bob.id, "still there?")
    assert_push "msg", %{id: ^id}

    ref =
      push(chan, "got", %{
        "chats" => [%{"peer" => ann.id, "ids" => [id]}, %{"peer" => cy.id, "ids" => [id2]}]
      })

    assert_reply ref, :ok
    assert waiting(bob, ann) == []
    assert waiting(bob, cy) == ["still there?"]

    # (nonsense: refused, nothing freed — and never a crash)
    too_many_chats = for _ <- 1..(Limits.chat_page() + 1), do: %{"peer" => cy.id, "ids" => [id3]}
    too_many_ids = [%{"peer" => cy.id, "ids" => List.duplicate(id3, Limits.chat_history() + 1)}]

    for bad <- [
          %{"chats" => [%{"peer" => "x", "ids" => [id3]}]},
          %{"chats" => [%{"peer" => cy.id, "ids" => "x"}]},
          %{"chats" => [%{"peer" => cy.id, "ids" => ["x"]}]},
          %{"chats" => [%{"peer" => cy.id}]},
          %{"chats" => "x"},
          %{"chats" => too_many_chats},
          %{"chats" => too_many_ids},
          %{"peer" => cy.id, "ids" => [id3]},
          %{}
        ] do
      ref = push(chan, "got", bad)
      assert_reply ref, :error, _
    end

    assert waiting(bob, cy) == ["still there?"]
  end

  test "an old app's 'read' is still answered ok (one release), and nothing is kept for it" do
    [ann, bob] = [user("cw-ann8"), user("cw-bob8")]
    chan = tab(bob)
    {:ok, %{id: id, ts: ts}} = Chat.send_message(me(ann), bob.id, "hi")
    ref = push(chan, "read", %{"peer" => ann.id, "ts" => ts, "id" => id})
    assert_reply ref, :ok
    assert :ets.whereis(:chat_reads) == :undefined, "no read marks kept on the server"
  end

  test "send_msg on the channel: a full box answers 'full', the budget 'busy'" do
    [ann, bob] = [user("cw-ann9"), user("cw-bob9")]
    # (bob a car on ann's screen: the first message may go)
    Hoodride.Geo.driver_update(%{id: bob.id, name: bob.name, photo: nil}, "cellW", nil)

    {:ok, s} =
      connect(HoodrideWeb.UserSocket, %{},
        connect_info: %{session: Hoodride.TestHelpers.session_for(ann.id)}
      )

    {:ok, _, chan} = subscribe_and_join(s, "user:#{ann.id}", %{})
    {:ok, _, world} = subscribe_and_join(s, "world", %{})
    ref = push(world, "sync", %{"geo" => ["cellW"]})
    assert_reply ref, :ok

    # (the box filled straight, all but one — over the channel, 20 in a
    # minute would meet the pair's own rate first)
    for i <- 1..(Limits.chat_history() - 1),
        do: {:ok, _} = Chat.send_message(me(ann), bob.id, "m#{i}")

    ref = push(chan, "send_msg", %{"to" => bob.id, "text" => "the last that fits"})
    assert_reply ref, :ok

    ref = push(chan, "send_msg", %{"to" => bob.id, "text" => "one more"})
    assert_reply ref, :error, %{reason: "full"}

    Chat.delivered(bob.id, ann.id, Enum.map(Chat.waiting_for(bob.id, ann.id), & &1.id))
    Application.put_env(:hoodride, :chat_waiting_bytes, 1)
    {:ok, _} = Chat.send_message(me(bob), ann.id, "keeps the table non-empty")
    ref = push(chan, "send_msg", %{"to" => bob.id, "text" => "budget"})
    assert_reply ref, :error, %{reason: "busy"}
  end

  # where a chat begins (`since`): a phone keeps the history, and a chat
  # that ended while it was away must not run into a new one with the same
  # person — what it kept from before `since` is the old chat's
  describe "where a chat begins" do
    test "a chat begun by a message: that message's id; later ones keep it" do
      [ann, bob] = [user("sn-ann"), user("sn-bob")]
      {:ok, %{id: first}} = Chat.send_message(me(ann), bob.id, "hi")
      {:ok, _} = Chat.send_message(me(bob), ann.id, "hey")
      assert Chat.since(ann.id, bob.id) == first
      assert Chat.since(bob.id, ann.id) == first
    end

    test "a ride's chat: begun before any message of it; opened again, it keeps where it began" do
      [ann, bob] = [user("sn-ann2"), user("sn-bob2")]
      :ok = Chat.open(ann.id, bob.id)
      since = Chat.since(ann.id, bob.id)
      {:ok, %{id: m}} = Chat.send_message(me(ann), bob.id, "on my way")
      assert since > 0 and m > since
      :ok = Chat.open(ann.id, bob.id)
      assert Chat.since(ann.id, bob.id) == since
    end

    test "ended, then a new chat with the same person: it begins after every message of the old one" do
      [ann, bob] = [user("sn-ann3"), user("sn-bob3")]
      {:ok, %{id: old}} = Chat.send_message(me(ann), bob.id, "old chat")
      :ok = Chat.end_chat(ann.id, bob.id)
      assert Chat.since(ann.id, bob.id) == 0

      {:ok, _} = Chat.send_message(me(bob), ann.id, "new chat")
      assert Chat.since(ann.id, bob.id) > old
      # …a ride's too
      :ok = Chat.end_chat(ann.id, bob.id)
      :ok = Chat.open(ann.id, bob.id)
      assert Chat.since(ann.id, bob.id) > old
    end

    test "no chat, my own id, or not ids: 0" do
      ann = user("sn-ann4")
      assert Chat.since(ann.id, ann.id + 999_999) == 0
      assert Chat.since(ann.id, "x") == 0
    end

    test "gone with its chat — and one left by a race goes at the repair pass" do
      [ann, bob] = [user("sn-ann5"), user("sn-bob5")]
      {:ok, _} = Chat.send_message(me(ann), bob.id, "hi")
      key = Chat.pair_key(ann.id, bob.id)
      :ok = Chat.end_chat(ann.id, bob.id)
      assert :ets.lookup(:chat_since, key) == []

      :ets.insert(:chat_since, {key, 5})
      :ok = Chat.heal_index()
      assert :ets.lookup(:chat_since, key) == []
    end
  end

  # where a ride request sits among the messages (Chat.newest_id) and
  # whether the driver answered after it (Chat.sent_after?) read the
  # messages the server held — gone once confirmed: the note went to the
  # top after a reload, an answered request looked unanswered
  # (requestedge journey, 2026-11-30)
  describe "the newest message, confirmed or not" do
    test "newest_id: the pair's newest message, after every one is confirmed too" do
      [ann, bob] = [user("nw-ann"), user("nw-bob")]
      {:ok, _} = Chat.send_message(me(ann), bob.id, "x1")
      {:ok, %{id: x2}} = Chat.send_message(me(bob), ann.id, "x2")
      Chat.delivered(bob.id, ann.id, Enum.map(Chat.waiting_for(bob.id, ann.id), & &1.id))
      Chat.delivered(ann.id, bob.id, Enum.map(Chat.waiting_for(ann.id, bob.id), & &1.id))
      assert Chat.waiting_for(ann.id, bob.id) == [] and Chat.waiting_for(bob.id, ann.id) == []
      assert Chat.newest_id(ann.id, bob.id) == x2
    end

    test "sent_after?: what this person sent after a message — confirmed or not" do
      [ann, bob] = [user("nw-ann2"), user("nw-bob2")]
      {:ok, %{id: x1}} = Chat.send_message(me(ann), bob.id, "x1")
      refute Chat.sent_after?(bob.id, ann.id, x1)
      {:ok, _} = Chat.send_message(me(bob), ann.id, "reply")
      Chat.delivered(ann.id, bob.id, Enum.map(Chat.waiting_for(ann.id, bob.id), & &1.id))
      assert Chat.sent_after?(bob.id, ann.id, x1)
      assert Chat.sent_after?(bob.id, ann.id, nil)
      refute Chat.sent_after?(ann.id, bob.id, x1)
    end

    test "gone with the chat: a new one starts with none" do
      [ann, bob] = [user("nw-ann3"), user("nw-bob3")]
      {:ok, _} = Chat.send_message(me(ann), bob.id, "x1")
      :ok = Chat.end_chat(ann.id, bob.id)
      assert Chat.newest_id(ann.id, bob.id) == nil
      refute Chat.sent_after?(ann.id, bob.id, nil)
    end
  end

  # (review of 4b, 2026-11-30) a ride's chat opened (Chat.open/2) while a
  # first message is being written: open ran outside the pair's lock and
  # wrote a NEWER start over it — both phones then dropped that message
  # (nothing kept from before `since`)
  describe "a ride's chat and a first message at once" do
    test "the chat's start is never after its first message" do
      [ann, bob] = [user("op-ann"), user("op-bob")]
      me = self()

      # the first message written just as the ride's chat is being opened
      Application.put_env(:hoodride, :chat_hook, fn
        :open_checked ->
          t = Task.async(fn -> Chat.send_message(me(ann), bob.id, "first") end)
          # (a moment for it to go — or to wait for the pair's lock)
          send(me, {:sender, t, Task.yield(t, 200)})

        _ ->
          :ok
      end)

      on_exit(fn -> Application.delete_env(:hoodride, :chat_hook) end)
      :ok = Chat.open(ann.id, bob.id)
      Application.delete_env(:hoodride, :chat_hook)
      assert_received {:sender, t, done}
      {:ok, %{id: id}} = if(done, do: elem(done, 1), else: Task.await(t))
      assert Chat.since(ann.id, bob.id) <= id
      assert [%{text: "first"}] = Chat.waiting_for(bob.id, ann.id)
    end

    test "a chat with no start known (0): opened again, still none — never one newer than its messages" do
      [ann, bob] = [user("op-ann2"), user("op-bob2")]
      {:ok, _} = Chat.send_message(me(ann), bob.id, "hi")
      :ets.delete(:chat_since, Chat.pair_key(ann.id, bob.id))
      :ok = Chat.open(ann.id, bob.id)
      assert Chat.since(ann.id, bob.id) == 0
    end
  end

  # (review of 4b, 2026-11-30) the budget counted only the table's own
  # memory: a text over 64 bytes lives outside it (a shared binary), so
  # 640-byte messages added ~150 bytes each — memory could reach many times
  # the budget before "busy"
  test "the budget counts the texts too, not only the table's rows" do
    [ann, cy] = [user("bg-ann"), user("bg-cy")]
    Application.put_env(:hoodride, :chat_waiting_bytes, 60_000)
    text = String.duplicate("x", 600)

    # 200 senders × 1 message of 600 bytes = 120 KB of text, to someone
    # not connected: past 60 KB they're refused
    results =
      for i <- 1..200 do
        Chat.send_message(%{id: ann.id + i * 7919, name: "s#{i}", photo: nil}, cy.id, text)
      end

    assert {:error, :busy} in results
    refused = Enum.count(results, &(&1 == {:error, :busy}))
    assert refused >= 80, "only #{refused} of 200 refused"
  end

  # (review of 4b, 2026-11-30) an app page from before store and forward —
  # left open across the deploy (an online driver's isn't reloaded for him)
  # — never says "got": what was pushed to it waited for ever, and 20 later
  # its sender was told it hadn't been received (it was on screen). Such a
  # page joins without the protocol: a message pushed to it counts as
  # delivered, as it did before; the map's join reply tells it to update
  describe "an app page from before (no protocol on its join)" do
    defp eventually(check, until \\ System.monotonic_time(:millisecond) + 2_000) do
      cond do
        check.() -> true
        System.monotonic_time(:millisecond) > until -> false
        true -> eventually(check, until)
      end
    end

    defp tab_with(user, params) do
      {:ok, s} =
        connect(HoodrideWeb.UserSocket, %{},
          connect_info: %{session: Hoodride.TestHelpers.session_for(user.id)}
        )

      {:ok, _, chan} = subscribe_and_join(s, "user:#{user.id}", params)
      chan
    end

    # (review of 4b, rounds 3–4) delivered at once, it was gone before the
    # old page's own reload read it (the old app reloads on every join, and
    # on news like a push): delivered a while later instead — read by then
    test "a message pushed to it: still there for its reload, delivered a while later" do
      [ann, bob] = [user("old-ann"), user("old-bob")]
      chan = tab_with(bob, %{})
      {:ok, %{id: id}} = Chat.send_message(me(ann), bob.id, "hi")
      assert_push "msg", %{id: ^id}
      _ = :sys.get_state(chan.channel_pid)
      assert waiting(bob, ann) == ["hi"]
      # (the while: its timer's message, sent now)
      send(chan.channel_pid, {:old_page_got, ann.id, [id]})
      _ = :sys.get_state(chan.channel_pid)
      assert waiting(bob, ann) == []
    end

    test "what waited while it was away: still there for its reload, then delivered — what came later stays" do
      [ann, bob] = [user("old-ann3"), user("old-bob3")]
      for i <- 1..3, do: {:ok, _} = Chat.send_message(me(ann), bob.id, "m#{i}")
      chan = tab_with(bob, %{})
      assert length(waiting(bob, ann)) == 3
      send(chan.channel_pid, {:old_page_got_all, Chat.waiting_ids_for(bob.id)})
      _ = :sys.get_state(chan.channel_pid)
      assert waiting(bob, ann) == []
    end

    test "the while: its timers are set — at the join, and with each push" do
      [ann, bob] = [user("old-ann4"), user("old-bob4")]
      Application.put_env(:hoodride, :old_page_ack_ms, 0)
      on_exit(fn -> Application.delete_env(:hoodride, :old_page_ack_ms) end)
      {:ok, _} = Chat.send_message(me(ann), bob.id, "before")
      chan = tab_with(bob, %{})
      {:ok, _} = Chat.send_message(me(ann), bob.id, "after")
      assert_push "msg", %{text: "after"}
      # (a 0 ms timer still comes as a message of its own: looked for, 2 s at most)
      assert eventually(fn ->
               _ = :sys.get_state(chan.channel_pid)
               waiting(bob, ann) == []
             end)
    end

    test "today's app (protocol #{HoodrideWeb.WorldChannel.protocol()}): it waits for the phone's 'got'" do
      [ann, bob] = [user("old-ann2"), user("old-bob2")]
      chan = tab_with(bob, %{"v" => HoodrideWeb.WorldChannel.protocol()})
      {:ok, %{id: id}} = Chat.send_message(me(ann), bob.id, "hi")
      assert_push "msg", %{id: ^id}
      _ = :sys.get_state(chan.channel_pid)
      assert waiting(bob, ann) == ["hi"]
    end
  end
end
