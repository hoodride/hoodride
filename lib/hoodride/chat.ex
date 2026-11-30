defmodule Hoodride.Chat do
  require Logger

  @moduledoc """
  Ephemeral conversations. A conversation exists once a message is sent, or
  once a ride starts between the two (open/2) — never just because a chat
  window was opened. It lives in ETS while BOTH people are around: the
  sweeper deletes it once EITHER has been offline past grace, unless the
  two share a ride (owner's rule, 2026-10-23 — before, it took both).
  Deleting it tells both people ("chat_closed").

  Delivery model: all messages route through the recipient's user channel
  ("user:<id>"), so there are no per-conversation topics to join and no
  missed messages for conversations you didn't know you had yet.

  STORE AND FORWARD (feature 4b, owner 2026-11-21/30): the server keeps a
  message only until the RECIPIENT's phone says it has it ("got" —
  delivered/3); the history lives on the phones. Never deleted on the push
  alone: a connection can look open after the phone is gone, and what was
  pushed into it vanishes (XEP-0198 stream management, Signal: the queue is
  cleared only by the receiver's ack). Until then it comes again with every
  reload (/api/state, the chat's opening); the phone keeps one copy per id.
  Per chat, at most @max_history messages and @max_history_bytes waiting
  for one person: past it the next is refused (:full) — never an older one
  dropped, it was never seen. All chats together, at most
  `chat_waiting_bytes` of memory: past it a message to someone not
  connected is refused (:busy); to someone connected it still goes (it's
  confirmed and freed in moments). What a chat's partner hasn't received
  goes with the chat when it ends — as everything of it always has.
  """

  @conversations :chat_conversations
  @messages :chat_messages
  # per-user index: {{user_id, pair_key}}, two rows per conversation. The
  # ordered_set keeps a user's rows adjacent, so "my conversations" is a
  # bound-prefix range read — O(log n + k) — not a copy of every chat.
  #
  # Write order makes the harmful drift impossible: a send writes the
  # conversation THEN its index rows; a delete removes the index rows THEN
  # the conversation. Any interleaving can leave an index row without its
  # conversation (harmless: every hit is confirmed), never a conversation
  # without its index rows (it would vanish from a reload). The sweeper
  # removes the harmless kind and re-adds any missing ones.
  @by_user :chat_by_user

  # THE SENDER'S BLOCK (ARCHITECTURE.md "Distances"): someone not driving
  # shares their rough area — a ~170 m block, never a position — with whoever
  # they message. {{pair_key, sender_id}, spot, at_ms}: the LATEST per sender
  # per conversation, sent only with a message (never streamed), deleted
  # with the conversation; a stray from a send racing a delete goes at the
  # sweeper's repair pass (heal_index).
  @spots :chat_spots
  # {{sender, cid}, receipt, at}: a message the app may send again (its reply
  # lost) — the same id gets the same receipt, never a second delivery
  @sent_ids :chat_sent_ids
  @sent_id_ttl div(Hoodride.Limits.message_id_keep_ms(), 1000)

  # what may WAIT in one chat for one person (not yet on their phone) —
  # past it the next is refused, never an older one dropped (owner,
  # 2026-11-22)
  @max_history Hoodride.Limits.chat_history()
  # …and at most this many bytes of text
  @max_history_bytes Hoodride.Limits.chat_history_bytes()

  # who STARTED a conversation (its first message): {starter_id, pair_key},
  # a bag — "chats you started" is one lookup (Hoodride.Limits
  # chats_started_open). A ride's own chat (open/2) has no starter. Removed
  # with the conversation; a stray from a send racing a delete goes at the
  # sweeper's repair pass (heal_index)
  @started :chat_started
  # (no "read up to" on the server any more — 4b, owner 2026-11-30: it was
  # only for the reader's own unread count, which the phone now counts from
  # its own history and HoodReadStore)
  # a pair's send and delete, one at a time ({key, holder pid}) — pair_locked/2
  @pair_locks :chat_pair_locks
  # where a chat begins (store and forward, 4b): {pair_key, id} — every
  # message of THIS chat has an id at least this (its first message's id;
  # a ride's chat: an id taken when it opened). A phone keeps a chat's
  # history; one that ended while the phone was away, and a new one with the
  # same person since, must not run together: what the phone kept from
  # before `since` is the old chat's. Deleted with the conversation
  @since :chat_since
  # each sender's newest message in a chat: {{pair_key, sender_id}, id} —
  # where a ride request sits (newest_id/2) and whether someone wrote after
  # it (sent_after?/3), confirmed ("got") or not: the messages themselves
  # leave the server once on the phone. Deleted with the conversation
  @newest :chat_newest

  def init_tables do
    Hoodride.ETS.new(@conversations, [:named_table, :public, :set])
    Hoodride.ETS.new(@messages, [:named_table, :public, :duplicate_bag])
    Hoodride.ETS.new(@by_user, [:named_table, :public, :ordered_set])
    Hoodride.ETS.new(@spots, [:named_table, :public, :set])
    Hoodride.ETS.new(@sent_ids, [:named_table, :public, :set])
    Hoodride.ETS.new(@started, [:named_table, :public, :bag])
    Hoodride.ETS.new(@pair_locks, [:named_table, :public, :set])
    Hoodride.ETS.new(@since, [:named_table, :public, :set])
    Hoodride.ETS.new(@newest, [:named_table, :public, :set])
    # the last message id handed out (next_id/0)
    :persistent_term.put({__MODULE__, :last_id}, :atomics.new(1, signed: true))
    # the bytes of every waiting message's text (over_budget?/0)
    :persistent_term.put({__MODULE__, :waiting_bytes}, :atomics.new(1, signed: true))
    :ok
  end

  # A message's id: the time it's sent, in microseconds — one more than the
  # last if two land in the same instant (or the clock steps back). In order
  # (the app sorts and pages by it), and it tells only the time, which the
  # message's `ts` already says. It was one counter for the whole server:
  # two of your own ids told how many messages EVERYONE sent in between
  # (leftovers review, 2026-11-13; Hoodride.MessageIdTest). Fits a
  # JavaScript number exactly until the year 2255.
  @doc false
  def next_id do
    ref = :persistent_term.get({__MODULE__, :last_id})
    claim_id(ref, :atomics.get(ref, 1))
  end

  defp claim_id(ref, last) do
    id = max(System.os_time(:microsecond), last + 1)

    case :atomics.compare_exchange(ref, 1, last, id) do
      :ok -> id
      newer -> claim_id(ref, newer)
    end
  end

  def pair_key(a, b), do: {min(a, b), max(a, b)}

  @doc """
  The newest message id between `a` and `b` now, or nil — where a ride
  request sits among their messages (Hoodride.Requests: the driver's app
  puts its note right after it; ids only grow, so this is exact where the
  request's whole-second time isn't — review, 2026-11-24).
  """
  def newest_id(a, b) do
    # (under the pair's lock: a message whose id is taken but not stored yet
    # — mid-write — is waited for, never missed: placed before it, a reload
    # put the note above his message and counted it answered — review,
    # 2026-11-25)
    pair_locked(pair_key(a, b), fn -> newest_id_of(a, b) end)
  end

  @doc """
  Has `from` written to `to` after message `after_id` (nil: at all)? — a
  driver's reply after a ride request means he saw it, even from another
  phone — whose messages never reach this one (review, 2026-11-25; store
  and forward, 4b).
  """
  def sent_after?(from, to, after_id) do
    case newest_of(pair_key(from, to), from) do
      nil -> false
      id -> id > (after_id || -1)
    end
  end

  defp newest_id_of(a, b) do
    key = pair_key(a, b)

    case Enum.reject([newest_of(key, a), newest_of(key, b)], &is_nil/1) do
      [] -> nil
      ids -> Enum.max(ids)
    end
  end

  # `sender`'s newest message in this chat (@newest), or nil
  defp newest_of(key, sender) do
    case :ets.lookup(@newest, {key, sender}) do
      [{_, id}] -> id
      [] -> nil
    end
  end

  defp forget_newest({a, b} = key) do
    :ets.delete(@newest, {key, a})
    :ets.delete(@newest, {key, b})
  end

  def exists?(a, b), do: :ets.member(@conversations, pair_key(a, b))

  @doc """
  The receipt of a message this sender already sent with this client id (a
  retry after its reply was lost), or nil. Ids live 10 minutes.
  """
  def sent_receipt(_from_id, nil), do: nil

  def sent_receipt(from_id, cid) do
    case :ets.lookup(@sent_ids, {from_id, cid}) do
      [{_, receipt, at}] -> if steady_s() - at <= @sent_id_ttl, do: receipt
      [] -> nil
    end
  end

  @doc "Remember a sent message's client id (see sent_receipt/2)."
  def remember_sent(_from_id, nil, _receipt), do: :ok

  def remember_sent(from_id, cid, receipt),
    do: :ets.insert(@sent_ids, {{from_id, cid}, receipt, steady_s()})

  # how long an id is kept is a LENGTH of time: the steady clock, which
  # never jumps — by the wall clock, a forward jump made a retry of a lost
  # reply "never seen": the message delivered twice (ClockJumpTest)
  defp steady_s, do: System.monotonic_time(:second)

  @doc "Forget client ids past their 10 minutes (the sweeper)."
  def sweep_sent_ids do
    cutoff = steady_s() - @sent_id_ttl
    :ets.select_delete(@sent_ids, [{{:_, :_, :"$1"}, [{:<, :"$1", cutoff}], [true]}])
    :ok
  end

  @doc """
  Send `text` to `to_id`. `spot`: the sender's block, or nil — the CALLER
  decides whether it may be shared (HoodrideWeb.UserChannel: never an
  online driver's, only a well-formed one).
  """
  def send_message(from, to_id, text, spot \\ nil) do
    key = pair_key(from.id, to_id)

    pair_locked(key, fn ->
      cond do
        box_full?(key, from.id, byte_size(text)) -> {:error, :full}
        over_budget?() and not connected?(to_id) -> {:error, :busy}
        true -> write_message(key, from, to_id, text, spot)
      end
    end)
  end

  # this sender's messages still waiting for the other in this chat: room
  # for one more of `size` bytes? (under the pair's lock: nothing slips in)
  defp box_full?(key, from_id, size) do
    {n, bytes} =
      @messages
      |> :ets.lookup(key)
      |> Enum.reduce({0, 0}, fn
        {_, _, ^from_id, text, _}, {n, b} -> {n + 1, b + byte_size(text)}
        _, acc -> acc
      end)

    n >= @max_history or bytes + size > @max_history_bytes
  end

  # all waiting messages' memory: the table's own (its rows) AND their texts
  # — a text over 64 bytes lives outside the table (a shared binary), which
  # the table's size doesn't count: 640-byte messages added ~150 bytes each
  # (review of 4b, 2026-11-30). The texts' bytes kept as they come and go,
  # counted again from the table at each repair pass (heal_index)
  defp over_budget? do
    :ets.info(@messages, :memory) * :erlang.system_info(:wordsize) + waiting_bytes() >
      Application.get_env(:hoodride, :chat_waiting_bytes, Hoodride.Limits.chat_waiting_bytes())
  end

  defp waiting_ref, do: :persistent_term.get({__MODULE__, :waiting_bytes})
  defp waiting_bytes, do: :atomics.get(waiting_ref(), 1)
  defp count_waiting(n), do: :atomics.add(waiting_ref(), 1, n)

  # these message rows are going: their texts' bytes with them
  defp uncount(rows),
    do: count_waiting(-Enum.reduce(rows, 0, fn {_, _, _, text, _}, n -> n + byte_size(text) end))

  defp connected?(user_id), do: Registry.lookup(Hoodride.UserChannels, user_id) != []

  defp write_message(key, from, to_id, text, spot) do
    now = System.system_time(:second)
    id = next_id()

    # a NEW conversation: this message started it (counted against the
    # sender's open chats — the caller checked room first, can_start?/2)
    # An existing one is touched IN PLACE: writing its row again brought
    # back a chat ended in that same instant ("End chat", the cleanup), and
    # uncounted — no "started by" row (review 2026-11-14). Ended between
    # the two checks: this message starts a new one after all, counted.
    cond do
      :ets.insert_new(@conversations, {key, now}) -> begun(from.id, key, id)
      :ets.update_element(@conversations, key, {2, now}) -> :ok
      :ets.insert_new(@conversations, {key, now}) -> begun(from.id, key, id)
      true -> :ets.update_element(@conversations, key, {2, now})
    end

    index(key)
    # (tests: a pause between the conversation's write and its message's)
    hook(:indexed)
    # only the text's own bytes: a slice of the incoming frame kept the WHOLE
    # frame (up to 64 KB) alive in memory for as long as the message was
    :ets.insert(@messages, {key, id, from.id, :binary.copy(text), now})
    count_waiting(byte_size(text))
    # (ids only grow, and a pair's writes are one at a time: the newest)
    :ets.insert(@newest, {{key, from.id}, id})
    if spot, do: :ets.insert(@spots, {{key, from.id}, spot, System.system_time(:millisecond)})

    # its chat gone AFTER it was found above, BEFORE this message was
    # written: the message would go to the other person for a chat the
    # server no longer has — their app made a ghost of it, "none" when
    # opened (review, 2026-11-20). A delete can't land here any more (the
    # pair's lock: pair_locked/2) — kept as the net for anything that takes
    # a conversation without delete_conversation. It starts a new chat:
    # counted, indexed again (past the caller's new-contact and room checks,
    # which a message sent a moment later would meet — at most one more).
    # (A block's: undone just below, as any message after a block)
    if not :ets.member(@conversations, key) do
      if :ets.insert_new(@conversations, {key, now}), do: begun(from.id, key, id)
      index(key)
    end

    # the last look (review of the block journeys, 2026-11-20): the caller's
    # block check ran BEFORE this write — a block saved in between deleted
    # their chat, and this message started it again and reached the one who
    # blocked. A block saves, then deletes; a send writes, then looks: one
    # always sees the other. From memory only (the caller's check just loaded
    # the sender's blocks; a block saved since is written there) — never a
    # database read here, and so never "unknown": a hiccup can't delete a
    # chat that may be theirs
    if Hoodride.Blocks.known_blocked?(from.id, to_id) do
      forget_blocked(key)
      {:error, :unavailable}
    else
      HoodrideWeb.Endpoint.broadcast("user:#{to_id}", "msg", %{
        id: id,
        from: %{id: from.id, name: from.name, photo: from.photo},
        text: text,
        ts: now,
        spot: spot
      })

      {:ok, %{id: id, ts: now}}
    end
  end

  # a message written after its pair was blocked: their chat gone again, both
  # told plainly (as a block's own close) — and everything of the pair
  # removed even when the block's delete took the conversation first (its
  # messages, spots, "started by" rows written after it would be left behind)
  defp forget_blocked({a, b} = key) do
    delete_conversation(key, :neutral)
    :ets.delete(@by_user, {a, key})
    :ets.delete(@by_user, {b, key})
    uncount(:ets.lookup(@messages, key))
    :ets.delete(@messages, key)
    :ets.delete(@spots, {key, a})
    :ets.delete(@spots, {key, b})
    :ets.delete_object(@started, {a, key})
    :ets.delete_object(@started, {b, key})
    :ets.delete(@since, key)
    forget_newest(key)
    :ok
  end

  @doc """
  `user_id`'s phone has these messages from `peer_id` (a "got"): gone from
  the server. Only the RECIPIENT's word frees one — anyone else's "got"
  matches nothing. Ids not found (confirmed already, or the chat gone): fine.
  """
  def delivered(user_id, peer_id, ids)
      when is_integer(user_id) and is_integer(peer_id) and user_id != peer_id and is_list(ids) do
    key = pair_key(user_id, peer_id)

    # (under the pair's lock: two "got"s for one message never take its
    # bytes off twice)
    pair_locked(key, fn ->
      for id <- ids, is_integer(id) do
        pattern = {key, id, peer_id, :_, :_}
        uncount(:ets.match_object(@messages, pattern))
        :ets.match_delete(@messages, pattern)
      end
    end)

    :ok
  end

  def delivered(_user_id, _peer_id, _ids), do: :ok

  @doc """
  What waits for `user_id` now, in every chat: `[{peer_id, [id]}]` — an app
  page from before store and forward joining (HoodrideWeb.UserChannel):
  these count delivered a while later, once its reload has read them.
  """
  def waiting_ids_for(user_id) when is_integer(user_id) do
    for {{^user_id, {a, b} = key}} <- :ets.match_object(@by_user, {{user_id, :_}}),
        peer = if(a == user_id, do: b, else: a),
        ids = :ets.select(@messages, [{{key, :"$1", peer, :_, :_}, [], [:"$1"]}]),
        ids != [],
        do: {peer, ids}
  end

  @doc """
  The waiting texts' bytes counted again from the table (the repair pass;
  tests, after emptying it).
  """
  def recount_waiting do
    import Hoodride.ETS, only: [fold_match: 4]

    total =
      fold_match(@messages, [{{:_, :_, :_, :_, :_}, [], [:"$_"]}], 0, fn {_, _, _, text, _}, n ->
        n + byte_size(text)
      end)

    :atomics.put(waiting_ref(), 1, total)
    :ok
  end

  @doc "The messages waiting for `user_id` from `peer_id`, oldest first."
  def waiting_for(user_id, peer_id), do: waiting_of(pair_key(user_id, peer_id), peer_id)

  @doc """
  A ride's conversation, with no message in it. Called at ride start, so
  the ride's own chat is a relationship from the first second: the first
  message is never a cold contact, and a silent ride stays reachable after
  it ends (while both are around, like any chat). Same write order as a
  send: the conversation, THEN its index rows.
  """
  def open(a, b) do
    key = pair_key(a, b)

    # (under the pair's lock, as a send and a delete: a first message
    # written between the look and the write got a start AFTER it — both
    # phones then dropped it; review of 4b, 2026-11-30)
    pair_locked(key, fn ->
      fresh = not :ets.member(@conversations, key)
      # (tests: a moment between that look and the write)
      hook(:open_checked)
      :ets.insert(@conversations, {key, System.system_time(:second)})
      # (a new one begins now — over anything a deleted one's race left
      # behind; one there already keeps where it began, none known staying
      # none)
      if fresh, do: :ets.insert(@since, {key, next_id()})
      index(key)
    end)

    :ok
  end

  # a NEW conversation, begun by `from_id`'s message `id`: counted as theirs,
  # and where it begins (@since)
  defp begun(from_id, key, id) do
    :ets.insert(@since, {key, id})
    mark_started(from_id, key)
  end

  @doc """
  Where this chat begins: every message of it has an id at least this
  (@since). 0 when unknown — then nothing a phone kept is dropped.
  """
  def since(user_id, peer_id) when is_integer(user_id) and is_integer(peer_id),
    do: since_of(pair_key(user_id, peer_id))

  def since(_user_id, _peer_id), do: 0

  defp since_of(key) do
    case :ets.lookup(@since, key) do
      [{_, id}] -> id
      [] -> 0
    end
  end

  @doc """
  How many of `user_id`'s open conversations they started (by a first
  message) — the ones Hoodride.Limits.chats_started_open caps.
  """
  def started_open(user_id) do
    Enum.count(:ets.lookup(@started, user_id), fn {_, key} -> :ets.member(@conversations, key) end)
  end

  @doc """
  May `from_id` send to `to_id`? Always into a chat they already have; a
  NEW one only while they've started fewer than chats_started_open.
  """
  def can_start?(from_id, to_id),
    do: exists?(from_id, to_id) or started_open(from_id) < Hoodride.Limits.chats_started_open()

  @doc """
  "End chat": `user_id` ends their conversation with `peer_id` — gone for
  both, the other told who ended it. `:ok`, or `:none` (no such chat). The
  caller refuses a ride partner's (HoodrideWeb.UserChannel).
  """
  def end_chat(user_id, peer_id) do
    key = pair_key(user_id, peer_id)
    if :ets.member(@conversations, key), do: delete_conversation(key, user_id), else: :none
  end

  def conversations_for(user_id) do
    for {{^user_id, key}} <- :ets.match_object(@by_user, {{user_id, :_}}),
        [{^key, last}] <- [:ets.lookup(@conversations, key)] do
      {a, b} = key
      peer_id = if a == user_id, do: b, else: a

      # (what waits for me only: the rest is on the phones)
      messages = waiting_of(key, peer_id)

      %{
        peer_id: peer_id,
        last_activity: last,
        since: since_of(key),
        messages: messages,
        peer_spot: spot_of(key, peer_id)
      }
    end
  end

  @doc """
  One conversation's messages, for its opening (`GET /api/chat`): `peer` is
  the request's text, compared with the caller's own conversations' partner
  ids as text — "012", "12abc" or a list never match. What waits there for
  the caller (the partner's, not yet on the caller's phone — store and
  forward, 4b), oldest first. `:none` for anything that
  isn't the caller's conversation now (the index row and the conversation
  itself are both checked: an index row can outlive its conversation for a
  moment, see @by_user). No copy of any other conversation.
  """
  def conversation_messages(user_id, peer) when is_binary(peer) do
    found =
      for {{^user_id, {a, b} = key}} <- :ets.match_object(@by_user, {{user_id, :_}}),
          Integer.to_string(if a == user_id, do: b, else: a) == peer,
          do: key

    case found do
      [key] ->
        if :ets.member(@conversations, key),
          do: {:ok, waiting_of(key, peer_of(key, user_id))},
          else: :none

      _ ->
        :none
    end
  end

  def conversation_messages(_user_id, _peer), do: :none

  # ---------- the chat list in pages (owner, 2026-11-14) ----------

  @doc """
  One page of `user_id`'s chats, the most recent first — by last activity,
  then the partner's id (two chats in the same second keep one order).
  `before`: `{last_activity, peer_id}` — only chats older than that one;
  nil for the first page. `open_peer` (an id or nil): the chat on screen,
  added even when it's older than the page.

  → `%{conversations: [as conversations_for/1], more: cursor | nil,
  unread_rest: %{peer_id => n}, rest: [[peer_id, since, ids]]}` — `more`:
  where the next page starts (this page's last chat); `unread_rest`: what
  still waits for you in each chat after this page that has any (an app
  from before store and forward counts its 💬 from it); `rest`: every chat
  after this page, where it begins and the ids waiting there. Only the
  page's chats are read in full; the rest by their ids.
  """
  def page(user_id, before, limit, open_peer \\ nil) do
    mine =
      for {{^user_id, {a, b} = key}} <- :ets.match_object(@by_user, {{user_id, :_}}),
          [{^key, last}] <- [:ets.lookup(@conversations, key)] do
        {last, if(a == user_id, do: b, else: a), key}
      end
      |> Enum.sort(:desc)

    after_cursor =
      case before do
        nil -> mine
        cursor -> Enum.filter(mine, fn {last, peer, _} -> {last, peer} < cursor end)
      end

    {shown, rest} = Enum.split(after_cursor, limit)

    extra =
      for {_, peer, _} = c <- mine, peer == open_peer, c not in shown, do: c

    %{
      conversations: Enum.map(shown ++ extra, &conversation(user_id, &1)),
      more:
        case {rest, List.last(shown)} do
          {[], _} -> nil
          {_, {last, peer, _}} -> {last, peer}
        end,
      # per chat, only those with any: a chat not loaded that gets a new
      # message takes its own over in the app, and they go when it's read
      # (owner, 2026-11-14 — one total stayed after that chat was read)
      # (not the chat on screen: it comes in full — `extra` — and its unread
      # with it; counted here too, the app's 💬 kept them after it was read:
      # review of the older chats, 2026-11-20)
      unread_rest:
        for(
          {_, peer, key} = c <- rest,
          c not in extra,
          n = unread(user_id, peer, key),
          n > 0,
          into: %{},
          do: {peer, n}
        ),
      # (store and forward, 4b) every chat past this page: `[peer, since,
      # waiting ids]` — what's on my phone but unread my phone counts
      # itself, from its own copy (nothing kept from before `since` is
      # this chat's), with what still waits (by id: nothing counted twice).
      # Ids only, a chat's box at most
      rest:
        for(
          {_, peer, key} = c <- rest,
          c not in extra,
          do: [peer, since_of(key), Enum.map(waiting_of(key, peer), & &1.id)]
        )
    }
  end

  defp conversation(_user_id, {last, peer_id, key}) do
    %{
      peer_id: peer_id,
      last_activity: last,
      since: since_of(key),
      # (what waits for me only: the rest is on the phones)
      messages: waiting_of(key, peer_id),
      peer_spot: spot_of(key, peer_id)
    }
  end

  # what waits for me in this chat: every one unread (it isn't on my phone yet)
  defp unread(_user_id, peer_id, key), do: length(waiting_of(key, peer_id))

  defp hook(step) do
    if f = Application.get_env(:hoodride, :chat_hook), do: f.(step)
    :ok
  end

  # A pair's send and its chat's delete, one at a time (the 2026-11-08
  # server review's "ghost empty chat around a deletion", done 2026-11-20):
  # a send between a delete's take and its wipe made the chat again, the wipe
  # took its message — an empty chat left, the message lost though "sent".
  # No check by either side alone closes it; both short write sections run
  # under this. Held a few microseconds. Re-entered by its holder (a send
  # undoing itself after a block deletes inside its own section); a holder
  # that died never blocks the pair (its row taken over)
  defp pair_locked(key, fun) do
    me = self()

    case :ets.lookup(@pair_locks, key) do
      [{^key, ^me}] ->
        fun.()

      _ ->
        take_pair_lock(key, me, 0)

        try do
          fun.()
        after
          :ets.delete_object(@pair_locks, {key, me})
        end
    end
  end

  defp take_pair_lock(key, me, tries) do
    cond do
      :ets.insert_new(@pair_locks, {key, me}) ->
        :ok

      true ->
        case :ets.lookup(@pair_locks, key) do
          # its holder died holding it: taken over
          [{^key, pid}] when is_pid(pid) ->
            if not Process.alive?(pid), do: :ets.delete_object(@pair_locks, {key, pid})

          _ ->
            :ok
        end

        # (first a few quick tries: it's held for microseconds)
        if tries < 50, do: :erlang.yield(), else: Process.sleep(1)
        take_pair_lock(key, me, tries + 1)
    end
  end

  # the messages from `sender` in this chat still waiting for the other,
  # oldest first
  defp waiting_of(key, sender) do
    for(
      {_k, id, ^sender, text, ts} <- :ets.lookup(@messages, key),
      do: %{id: id, from: sender, text: text, ts: ts}
    )
    |> Enum.sort_by(& &1.id)
  end

  defp peer_of({a, b}, user_id), do: if(a == user_id, do: b, else: a)

  # the peer's latest block in this conversation, with its age — counted on
  # the SERVER's clock, so a phone's wrong clock can't skew it
  defp spot_of(key, sender) do
    case :ets.lookup(@spots, {key, sender}) do
      [{_, spot, at}] -> %{spot: spot, age_ms: max(System.system_time(:millisecond) - at, 0)}
      [] -> nil
    end
  end

  # this sender started it — unless an End chat or the sweeper deleted it in
  # the moment between (its delete found no row to remove): then the row
  # goes too, never charged for a chat the other person starts next (review,
  # 2026-11-12; what still slips through, heal_index drops)
  defp mark_started(starter, key) do
    :ets.insert(@started, {starter, key})
    unless :ets.member(@conversations, key), do: :ets.delete_object(@started, {starter, key})
  end

  defp index({a, b} = key) do
    :ets.insert(@by_user, [{{a, key}}, {{b, key}}])
  end

  @doc """
  Deletes a conversation and tells BOTH people, so whoever is still in the
  app clears it at once (the other one rebuilds from /api/state on return).
  `by`: who ended it ("End chat"), told to both (`ended_by`) — the other
  person sees "{name} ended the chat"; nil: the sweeper (someone away).
  The conversation row is TAKEN atomically: only the call that really
  removed it announces it — two racing deletes (or a delete of a chat that
  is already gone) never say "closed" twice. Write order as documented
  above: the index rows, THEN the conversation.
  """
  def delete_conversation(key, by \\ nil),
    do: pair_locked(key, fn -> delete_locked(key, by) end)

  defp delete_locked({a, b} = key, by) do
    :ets.delete(@by_user, {a, key})
    :ets.delete(@by_user, {b, key})

    case :ets.take(@conversations, key) do
      [] ->
        :ok

      [_] ->
        # (tests: a pause just after the take)
        hook(:taken)
        uncount(:ets.lookup(@messages, key))
        :ets.delete(@messages, key)
        :ets.delete(@spots, {key, a})
        :ets.delete(@spots, {key, b})
        :ets.delete_object(@started, {a, key})
        :ets.delete_object(@started, {b, key})
        :ets.delete(@since, key)
        forget_newest(key)
        # `by`: who tapped End chat (told); `:neutral`: no reason given — a
        # block (owner, 2026-11-15: "away" wasn't true, and who blocked isn't
        # said); nil: the cleanup, someone away (the app says so)
        extra =
          case by do
            nil -> %{}
            :neutral -> %{reason: "ended"}
            id -> %{ended_by: id}
          end

        HoodrideWeb.Endpoint.broadcast("user:#{a}", "chat_closed", Map.put(extra, :peer_id, b))
        HoodrideWeb.Endpoint.broadcast("user:#{b}", "chat_closed", Map.put(extra, :peer_id, a))
        :ok
    end
  end

  def all_conversations, do: :ets.tab2list(@conversations)

  @doc """
  Sweeper repair for the per-user index, in one pass when healthy.

  It walks the index rows, checking each belongs to one of its own
  conversation's two people and that the conversation exists (a hash
  lookup). If every row passes, each conversation has at most its two
  rows; if the index also holds exactly 2 × conversations rows, each has
  exactly two. So the index is whole, and nothing else runs.

  Otherwise the bad rows are dropped and missing ones re-added. A send
  racing a stale-row removal is re-indexed next sweep. Reads in pages
  (Hoodride.ETS): nothing copies a whole table.
  """
  def heal_index do
    import Hoodride.ETS, only: [each_match: 3, fold_match: 4]

    bad =
      fold_match(@by_user, [{:"$1", [], [:"$1"]}], [], fn {{user, {a, b} = key}} = row, acc ->
        if (user == a or user == b) and :ets.member(@conversations, key),
          do: acc,
          else: [row | acc]
      end)

    unless bad == [] and :ets.info(@by_user, :size) == 2 * :ets.info(@conversations, :size) do
      # (the repair log — Hoodride.Sweeper)
      Logger.warning("repair: chat index ×1")
      # re-checked: a row's conversation may have been (re)created since
      for {{user, {a, b} = key}} = row <- bad,
          (user != a and user != b) or not :ets.member(@conversations, key) do
        :ets.delete_object(@by_user, row)
      end

      each_match(@conversations, [{{:"$1", :_}, [], [:"$1"]}], fn {a, b} = key ->
        unless :ets.member(@by_user, {a, key}) and :ets.member(@by_user, {b, key}),
          do: index(key)
      end)
    end

    # a block whose conversation is gone (a send racing a delete) goes too
    each_match(@spots, [{{{:"$1", :_}, :_, :_}, [], [:"$_"]}], fn {{key, _}, _, _} = row ->
      unless :ets.member(@conversations, key), do: :ets.delete_object(@spots, row)
    end)

    # …and a sender's newest, its conversation gone
    each_match(@newest, [{{{:"$1", :_}, :_}, [], [:"$_"]}], fn {{key, _}, _} = row ->
      unless :ets.member(@conversations, key), do: :ets.delete_object(@newest, row)
    end)

    # …and where a chat began, its conversation gone
    each_match(@since, [{{:_, :_}, [], [:"$_"]}], fn {key, _} = row ->
      unless :ets.member(@conversations, key), do: :ets.delete_object(@since, row)
    end)

    # …and a "who started it" row whose conversation is gone
    each_match(@started, [{{:_, :_}, [], [:"$_"]}], fn {_, key} = row ->
      unless :ets.member(@conversations, key), do: :ets.delete_object(@started, row)
    end)

    # …and so does a MESSAGE whose conversation is gone: the same race can
    # write it after the chat and its messages were removed. Losing it is
    # the accepted trade-off; its text staying in memory until a restart
    # broke the privacy page's "gone soon after" (ChatOrphanTest). The exact
    # row only — a re-created chat's newer messages are other rows
    each_match(@messages, [{{:_, :_, :_, :_, :_}, [], [:"$_"]}], fn {key, _, _, _, _} = row ->
      unless :ets.member(@conversations, key), do: :ets.delete_object(@messages, row)
    end)

    # …and the waiting texts' bytes, counted again (anything that slipped)
    recount_waiting()
    :ok
  end
end
