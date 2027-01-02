defmodule HoodrideWeb.UserChannel do
  @moduledoc """
  Each client joins exactly one of these: its own. Carries the user's
  outbound actions (position updates, hand toggles) and doubles as the
  presence heartbeat — join marks online, terminate starts the grace clock.
  """
  use HoodrideWeb, :channel

  alias Hoodride.Geo

  # A request's answer goes through THIS channel, in line behind its replies
  # (R2, owner 2026-11-11). Phoenix sends a broadcast straight to the phone,
  # past the channel: a decline (or an end, or the ride starting) sent while
  # the channel was still answering the request arrived BEFORE "request
  # sent" — the app then showed "Requested…" for a request already gone.
  # Intercepted, each waits for the reply being made. (One for an OLDER
  # request was broadcast before the new push came in: still ahead of it.)
  intercept [
    "request_declined",
    "request_expired",
    "ride_started",
    "access_changed",
    "sign_in_ended"
  ]

  @impl true
  # (HoodrideWeb.UserSocket.cut_off) told, THEN closed — both from this
  # process to its connection, so in that order
  def handle_out("access_changed", _payload, socket) do
    push(socket, "access_changed", %{})

    send(socket.transport_pid, %Phoenix.Socket.Broadcast{
      topic: "user_socket:#{socket.assigns.user_id}",
      event: "disconnect",
      payload: %{}
    })

    {:noreply, socket}
  end

  # one of the account's sign-ins ended (Switch accounts — AuthController):
  # this connection's own? Off the map, told and closed. Another device's:
  # nothing
  def handle_out("sign_in_ended", _payload, socket) do
    %{user_id: id} = socket.assigns

    case HoodrideWeb.Auth.sign_in_state(id, socket.assigns[:token_hash]) do
      :out ->
        Geo.driver_offline(id)
        Geo.hand_down(id)
        handle_out("access_changed", %{}, socket)

      _ ->
        {:noreply, socket}
    end
  end

  def handle_out(event, payload, socket) do
    push(socket, event, payload)
    {:noreply, socket}
  end

  # The box stops at 160, counted as X counts (HoodChatList, HoodMsgCount);
  # this is a BACKSTOP at 640 characters — never reached by a message the
  # box allowed (owner, 2026-11-22)
  @max_msg_chars Hoodride.Limits.message_chars()
  # a "got" names at most a page of chats, each with at most its whole
  # waiting box
  @max_got Hoodride.Limits.chat_history()
  @max_got_chats Hoodride.Limits.chat_page()
  # …and 640 bytes: a full message fits in every language (160 × 3 bytes),
  # and the app checks the same bytes; one character can carry thousands of
  # stacked marks ("Zalgo"), and more than 30 marks in a row is no language
  # (Unicode's Stream-Safe Text Format: 30 is "significantly beyond what is
  # required for any linguistic usage")
  @max_msg_bytes Hoodride.Limits.message_bytes()
  @stacked_marks ~r/\p{M}{31}/u
  # …and marks split up by joiners, variation selectors or tags (not marks,
  # but part of the same character): at most this many bytes in ONE
  # character (crash review 2026-11-14)
  @max_char_bytes Hoodride.Limits.message_char_bytes()
  # H3 cells are ~16 chars; anything bigger is garbage, not geography
  @max_cell_bytes Hoodride.Limits.cell_bytes()

  defguardp valid_cell(cell) when is_binary(cell) and byte_size(cell) <= @max_cell_bytes

  # The sender's block, shared with whoever they message or ask for a ride
  # (ARCHITECTURE.md "Distances") — a well-formed block, and NEVER an online
  # driver's: drivers are public as cars already, and a driver's messages
  # must not carry more about them. Anything else: nil, the message still goes.
  # A REAL block (Hoodride.H3: a res-9 id) — anything else used to pass as
  # "their block": a made-up place, or a ~1 m² id far finer than a block
  # (crash review 2026-11-13; HoodrideWeb.SharedSpotTest)
  defp shareable_spot(socket, %{"spot" => spot}) when valid_cell(spot) and spot != "" do
    cond do
      Hoodride.H3.areas(spot) == :error -> nil
      Geo.driver_on_map?(socket.assigns.user_id) -> nil
      true -> spot
    end
  end

  defp shareable_spot(_socket, _payload), do: nil

  # EVENTS BUDGET: every inbound event spends from the user's one events
  # budget (Hoodride.RateBudget — per USER, so a rejoin or a second
  # connection can't refill it).
  # Honest peak: a driver moving nonstop sends ~40 position updates/min
  # (one per 1.5s tick) plus a few taps, so 120/min is ~3x headroom; the
  # burst of 30 covers reconnect flurries. A flooding script walls out in
  # about a second. Fire-and-forget updates are silently dropped when over;
  # events that expect a reply get "rate_limited". Never a hang-up: this
  # channel carries chat, requests and presence.
  @events_per_minute Hoodride.Limits.events_per_minute()
  @events_burst Hoodride.Limits.events_burst()
  @noreply_events ~w(driver_update driver_offline hand_up hand_down)

  # a socket that lost the session is refused first (HoodrideWeb.SessionGate);
  # then every join spends the user's join budget: a refused join does no
  # work at all (HoodrideWeb.JoinBudget)
  @impl true
  def join(topic, params, socket) do
    with :ok <- HoodrideWeb.SessionGate.check(socket),
         :ok <- HoodrideWeb.JoinBudget.check(socket),
         do: do_join(topic, params, socket)
  end

  # the EXACT id as text: "user:abc" used to crash the join, and "user:0<id>"
  # or "user:+<id>" joined a topic nothing is ever sent to (server review,
  # 2026-11-08)
  defp do_join("user:" <> id, params, socket) do
    if id == Integer.to_string(socket.assigns.user_id) do
      # the live-channel directory IS presence: this entry vanishes with the
      # process (clean close, crash, or dirty socket death alike), so a spare
      # tab closing can never mark a still-connected user as departing
      # the value is this channel's socket, so a NEW socket of this account
      # can tell which of its older sockets to hand over (HoodrideWeb.UserSocket)
      {:ok, _} =
        Registry.register(Hoodride.UserChannels, socket.assigns.user_id, socket.transport_pid)

      Geo.user_connected(socket.assigns.user_id)

      # a planned restart is announced here first (HoodrideWeb.RestartNotice)
      Phoenix.PubSub.subscribe(Hoodride.PubSub, HoodrideWeb.RestartNotice.topic())

      # this connection really opened: its stamp now counts — an automatic
      # reconnect with a lower one is told it moved (Hoodride.SessionStamp).
      # Not at connect: a connect can fail after it (UserSocket close_strays)
      if is_integer(socket.assigns[:stamp]),
        do: Hoodride.SessionStamp.saw(socket.assigns.user_id, socket.assigns.stamp)

      # NEWEST WINS: one live session per account. Register FIRST (so
      # presence never lapses during the hand-over), then kick every older
      # session. A reload's stale socket dies now instead of after a ~60s
      # heartbeat timeout; another device's session is told it moved.
      # this page's wire protocol (the app's PROTOCOL, on every join): a
      # driver still on a page from before details isn't sent requests with
      # them (Requests.sees_details?/1 — owner, 2026-12-05). Only the page
      # that STAYS says it: one stepping aside overwrote the newer page's
      # (round J2 review)
      # (no version sent: an old page — noted as that, never the last
      # page's note standing for it: round M3 review, 2026-12-05)
      if hand_over(socket) == :kept,
        do:
          Hoodride.Requests.note_protocol(
            socket.assigns.user_id,
            page_protocol(params)
          )

      # the tab's stamp: it carries it on every automatic reconnect
      # (Hoodride.SessionStamp)
      {:ok, %{stamp: socket.assigns[:stamp]}, socket}
    else
      {:error, %{reason: "not_yours"}}
    end
  end

  # the page's protocol from its join: a whole number, or 0 (an old page). A
  # join's payload needn't be a map — the wire takes any JSON: reading "v"
  # from [] or "x" crashed the join, after the other session had been told
  # it moved (round AB3 review, 2026-12-06)
  defp page_protocol(%{"v" => v}) when is_integer(v), do: v
  defp page_protocol(_), do: 0

  # "Older" by the tab's stamp (Hoodride.SessionStamp: the device chosen
  # last has the highest), not by which join lands last. On a quick refresh
  # the page just left is still running for a moment and its join can land
  # with — or after — the new page's (2026-11-01, the browser journeys):
  # each kicked the other, and the page in use was told it moved too. Now a
  # page that finds a NEWER one already joined steps aside itself. Equal or
  # unknown stamps (the same tab's own leftover, an old app): newest join
  # wins, as before.
  defp hand_over(socket) do
    user_id = socket.assigns.user_id
    mine = socket.assigns[:stamp]
    stamps = Map.new(Registry.lookup(Hoodride.SocketStamps, user_id))

    others =
      for {pid, transport} <- Registry.lookup(Hoodride.UserChannels, user_id),
          pid != self(),
          do: {pid, Map.get(stamps, transport)}

    if Enum.any?(others, fn {_pid, stamp} -> newer?(stamp, mine) end) do
      # told once its join reply is out (handle_info below)
      send(self(), :session_moved)
      :stepped_aside
    else
      for {pid, _} <- others, do: send(pid, :session_moved)
      :kept
    end
  end

  defp newer?(stamp, mine), do: is_integer(stamp) and is_integer(mine) and stamp > mine

  # Every action first: is this connection's sign-in still there? Signed
  # out (or the account deleted) a moment ago, its "disconnect" may not have
  # landed yet — a ✋ or a message queued meanwhile must not go through (it
  # left a ghost hand until the sweeper's grace). One memory lookup. Not in
  # memory and the database can't answer: "try_again", the connection kept
  # — never "signed_out" (it said so: sign-in review, 2026-12-05), and not
  # "busy", which to Accept means "you're on a ride" (round 1, 2026-12-06)
  @impl true
  def handle_in(name, payload, socket) do
    case HoodrideWeb.Auth.sign_in_state(socket.assigns.user_id, socket.assigns[:token_hash]) do
      :in -> budgeted(name, payload, socket)
      :out -> signed_out(socket)
      :unavailable -> {:reply, {:error, %{reason: "try_again"}}, socket}
    end
  end

  @doc """
  This connection's sign-in check, to be asked again AFTER a ride's seats
  or a request are saved (Rides.start_ride, Requests.create): the sign-out
  looks after it signs out — whichever is second sees the other (A1).
  """
  def still_signed_in(socket) do
    user_id = socket.assigns.user_id
    hash = socket.assigns[:token_hash]
    fn -> HoodrideWeb.Auth.signed_in?(user_id, hash) end
  end

  defp signed_out(socket) do
    send(socket.transport_pid, %Phoenix.Socket.Broadcast{
      topic: "user_socket:#{socket.assigns.user_id}",
      event: "disconnect",
      payload: %{}
    })

    {:reply, {:error, %{reason: "signed_out"}}, socket}
  end

  defp budgeted(name, payload, socket) do
    case Hoodride.RateBudget.spend(socket, :events, @events_per_minute, @events_burst) do
      {:ok, socket} -> event(name, payload, socket)
      {:deny, socket} when name in @noreply_events -> {:noreply, socket}
      {:deny, socket} -> {:reply, {:error, %{reason: "rate_limited"}}, socket}
    end
  end

  # A car or a ✋ on the map: the app sends only its block (`spot`, the
  # block-level display hex it chose) and the server works out every other
  # area from it (Hoodride.H3) — the neighborhood it's filed under and the
  # wider areas it's counted in. Anything else an older app still sends
  # (`cell`, `parents`, lat/lng) is ignored: it used to be believed, so one
  # car could count in 4 areas anywhere (step 5, owner 2026-11-13). Exact
  # positions travel only inside a ride (RideChannel).
  defp event(name, %{"spot" => spot}, socket) when name in ["driver_update", "hand_up"] do
    case Hoodride.H3.areas(spot) do
      {:ok, areas} -> place(name, areas, socket)
      :error -> {:reply, {:error, %{reason: "bad_request"}}, socket}
    end
  end

  defp event("driver_offline", _payload, socket) do
    Geo.driver_offline(socket.assigns.user_id)
    {:noreply, socket}
  end

  defp event("hand_down", _payload, socket) do
    Geo.hand_down(socket.assigns.user_id)
    {:noreply, socket}
  end

  # ----- chat: all messages route through the recipient's user channel -----
  defp event("send_msg", %{"to" => to_id, "text" => text} = payload, socket)
       when is_integer(to_id) and is_binary(text) and text != "" do
    cond do
      to_id == socket.assigns.user_id ->
        {:reply, {:error, %{reason: "self"}}, socket}

      # bytes first: cheap, and it bounds the counting below
      byte_size(text) > @max_msg_bytes or String.length(text) > @max_msg_chars ->
        {:reply, {:error, %{reason: "too_long"}}, socket}

      Regex.match?(@stacked_marks, text) or
          Enum.any?(String.graphemes(text), &(byte_size(&1) > @max_char_bytes)) ->
        {:reply, {:error, %{reason: "stacked_marks"}}, socket}

      # the same message again (the app's retry: its reply was lost): the
      # same receipt — never delivered twice, never counted twice
      (receipt = Hoodride.Chat.sent_receipt(socket.assigns.user_id, client_id(payload))) != nil ->
        {:reply, {:ok, receipt}, socket}

      true ->
        me = socket.assigns.user_id

        # no "does this user exist?" check up front: it told anyone which
        # ids are real. A missing id simply isn't reachable (HoodrideWeb.Reach).
        # the allowances TAKEN first (atomic: two live sessions can't both
        # pass the last one — Hoodride.Throttle), given back if it doesn't go
        with {:ok, cold?} <- reach(socket, to_id),
             :ok <-
               take([
                 {cold?, fn -> Hoodride.Throttle.take_new_conversation(me) end,
                  fn -> Hoodride.Throttle.give_back_new_conversation(me) end,
                  "too_many_new_chats"},
                 {true, fn -> Hoodride.Throttle.take_message(me, to_id) end,
                  fn -> Hoodride.Throttle.give_back_message(me, to_id) end, "rate_limited"}
               ]) do
          case room_for_chat(me, to_id) do
            :ok ->
              spot = shareable_spot(socket, payload)

              case Hoodride.Chat.send_message(socket.assigns.user, to_id, text, spot) do
                {:ok, receipt} ->
                  Hoodride.Chat.remember_sent(me, client_id(payload), receipt)
                  {:reply, {:ok, receipt}, socket}

                # blocked in the moment between the check and the write (the
                # send's own last look — Chat.send_message): as any refusal,
                # its allowances given back
                {:error, :unavailable} ->
                  Hoodride.Throttle.give_back_message(me, to_id)
                  if cold?, do: Hoodride.Throttle.give_back_new_conversation(me)
                  {:reply, {:error, %{reason: "unavailable"}}, socket}

                # (store and forward, 4b) "full": what this person already
                # sent them hasn't reached their phone — 20 messages or 6 KB
                # waiting; "busy": all waiting messages fill the server's
                # budget and they aren't connected. Nothing kept: try again
                {:error, why} when why in [:full, :busy] ->
                  Hoodride.Throttle.give_back_message(me, to_id)
                  if cold?, do: Hoodride.Throttle.give_back_new_conversation(me)
                  {:reply, {:error, %{reason: Atom.to_string(why)}}, socket}
              end

            {:error, reply} ->
              Hoodride.Throttle.give_back_message(me, to_id)
              if cold?, do: Hoodride.Throttle.give_back_new_conversation(me)
              {:reply, {:error, reply}, socket}
          end
        else
          {:error, reply} -> {:reply, {:error, reply}, socket}
        end
    end
  end

  # ----- requests: rider creates, driver answers -----
  defp event("request_ride", %{"to" => driver_id} = payload, socket) when is_integer(driver_id) do
    # its details (owner, 2026-12-04 — Hoodride.RequestDetails): checked
    # before anything is spent; an app from before them sends none
    case request_details(payload["details"]) do
      {:ok, details} ->
        request_ride(driver_id, payload, details, socket)

      :error ->
        {:reply, {:error, %{reason: "bad_request"}}, socket}
    end
  end

  # nothing to cancel because the driver's Accept just took it — the ride
  # starting: say so (it used to answer "ok", and the app said "Request
  # cancelled" just before the ride opened — HoodrideWeb.CancelAcceptRaceTest).
  # Nothing to cancel and no ride: "ok", nothing to undo.
  defp event("cancel_request", _payload, socket) do
    uid = socket.assigns.user_id

    # (the rider's own: it waits for an Accept at work on it — Requests.cancel_by_rider)
    # (an Accept still at work after its wait: "accepted" too — never
    # "cancelled" just before the ride starts)
    case Hoodride.Requests.cancel_by_rider(uid) do
      :ok ->
        {:reply, :ok, socket}

      {:error, :accepting} ->
        {:reply, {:error, %{reason: "accepted"}}, socket}

      # (nothing there: "ok", saying nothing was done — a decline, or the
      # request ending as its rider was gone, took it first; the app says "Request cancelled" only for a
      # real cancel: review round 20, 2026-11-26)
      {:error, :none} ->
        if is_nil(Hoodride.Rides.ride_id_of_user(uid)),
          do: {:reply, {:ok, %{done: false}}, socket},
          else: {:reply, {:error, %{reason: "accepted"}}, socket}
    end
  end

  # `req`: the stamp of the request the driver SAW — only that one is taken;
  # a newer one from the same rider (asked again while this was on its way)
  # is left alone, as a Decline does (round D2 review, 2026-12-05). Without
  # it (an app from before): whatever request of theirs stands
  defp event("accept_request", %{"rider_id" => rider_id, "req" => req}, socket)
       when is_integer(rider_id) and is_integer(req) do
    seen = Hoodride.Requests.ts_of(req)

    case Hoodride.Requests.accept(socket.assigns.user, rider_id, still_signed_in(socket), seen) do
      {:ok, _ride_id} -> {:reply, :ok, socket}
      {:error, reason} -> {:reply, {:error, %{reason: reason_word(reason)}}, socket}
    end
  end

  defp event("accept_request", %{"rider_id" => rider_id}, socket)
       when is_integer(rider_id) do
    case Hoodride.Requests.accept(socket.assigns.user, rider_id, still_signed_in(socket)) do
      {:ok, _ride_id} -> {:reply, :ok, socket}
      {:error, reason} -> {:reply, {:error, %{reason: reason_word(reason)}}, socket}
    end
  end

  # `req`: the stamp of the request the driver saw — a newer one from the
  # same rider is left alone (Requests.decline/3; bug list, 2026-11-22)
  # `done`: whether a request WAS declined — gone already (her cancel, a ride
  # started, a newer one of hers): false, and the app doesn't say "Request
  # declined" (round BG review, 2026-12-07)
  defp event("decline_request", %{"rider_id" => rider_id, "req" => req}, socket)
       when is_integer(rider_id) and is_integer(req) do
    result =
      Hoodride.Requests.decline(socket.assigns.user_id, rider_id, Hoodride.Requests.ts_of(req))

    {:reply, {:ok, %{done: result == :ok}}, socket}
  end

  defp event("decline_request", %{"rider_id" => rider_id}, socket)
       when is_integer(rider_id) do
    result = Hoodride.Requests.decline(socket.assigns.user_id, rider_id)
    {:reply, {:ok, %{done: result == :ok}}, socket}
  end

  # "End chat" (owner, 2026-11-12): either person ends a chat — gone for
  # both, the other told who ended it. Never your ride partner's mid-ride
  # (it ends with the ride). Spends the events budget like any action
  defp event("end_chat", %{"peer" => peer_id}, socket) when is_integer(peer_id) do
    me = socket.assigns.user_id

    cond do
      Hoodride.Rides.partners?(me, peer_id) ->
        {:reply, {:error, %{reason: "in_ride"}}, socket}

      Hoodride.Chat.exists?(me, peer_id) ->
        # (a request between them ends with it — owner, 2026-12-08 —
        # FIRST, as a block's: its "(request withdrawn)" line after the
        # chat's end brought the chat back on the driver's phone: round DA.
        # And first so no Accept can take it after: rounds SL/SM)
        Hoodride.Requests.end_with_chat(me, peer_id)
        end_chat_settled(me, peer_id, socket)

      true ->
        {:reply, {:error, %{reason: "none"}}, socket}
    end
  end

  # "I have these messages" (store and forward, 4b): the server's copies
  # go — only the recipient's word frees one (Hoodride.Chat.delivered/3).
  # Several chats in one (a reload brings every chat's waiting messages at
  # once: one push each spent the account's event burst) — at most a page
  # of chats, each at most its waiting box of ids; anything else refused
  # whole, nothing freed
  defp event("got", %{"chats" => chats}, socket)
       when is_list(chats) and length(chats) <= @max_got_chats do
    if Enum.all?(chats, &got_entry?/1) do
      for %{"peer" => peer_id, "ids" => ids} <- chats,
          do: Hoodride.Chat.delivered(socket.assigns.user_id, peer_id, ids)

      {:reply, :ok, socket}
    else
      {:reply, {:error, %{reason: "invalid"}}, socket}
    end
  end

  # Block / unblock (owner, 2026-11-15 — Hoodride.Blocks). Saved first, so
  # anything new between the two is refused; then what's between them ends
  # (Hoodride.BlockEffects). Refusals: "self", "none", "full" (unblock
  # someone first), "rate_limited" (the day's blocks and unblocks), "failed"
  # (the database busy).
  # (an id past 64 bits: someone nobody is — "none", as report's, round 48)
  defp event("block", %{"peer" => peer}, socket)
       when is_integer(peer) and (peer <= 0 or peer >= 9_223_372_036_854_775_807),
       do: {:reply, {:error, %{reason: "none"}}, socket}

  defp event("block", %{"peer" => peer}, socket) when is_integer(peer) do
    me = socket.assigns.user_id

    # (an account that's gone, made again with the same sign-in: the one
    # they use now — owner, 2026-12-18: Block from their old ended chat;
    # gone and not back: kept by its code (`kept`); kept no more: "none" —
    # the app says the account was deleted.
    # `peer` in the answer: the account blocked — round 17)
    case Hoodride.Blocks.block_person(me, peer) do
      {:ok, now} ->
        Hoodride.BlockEffects.apply(me, now)
        {:reply, {:ok, %{peer: now}}, socket}

      # (gone and not back: kept by the code — he comes back, blocked;
      # nothing of his here to end — owner, 2026-12-19, round 19)
      {:kept, _old} ->
        {:reply, {:ok, %{kept: true}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{reason: Atom.to_string(reason)}}, socket}
    end
  end

  # (they see each other again at once, if in view — a car or a ✋: parked,
  # they send no update of their own; Hoodride.BlockEffects.unblocked)
  # (an id past 64 bits: someone nobody is — as Block's, round 19)
  defp event("unblock", %{"peer" => peer}, socket)
       when is_integer(peer) and (peer <= 0 or peer >= 9_223_372_036_854_775_807),
       do: {:reply, {:error, %{reason: "none"}}, socket}

  defp event("unblock", %{"peer" => peer}, socket) when is_integer(peer) do
    me = socket.assigns.user_id

    # (the person: the account they use now — a Blocked list drawn before
    # they deleted theirs and made it again; `peer` in the answer: round 19)
    case Hoodride.Blocks.unblock_person(me, peer) do
      {:ok, now} ->
        Hoodride.BlockEffects.unblocked(me, now)
        # (their accounts from before: the app's old rows of them — round 17)
        {:reply, {:ok, %{peer: now, was: Hoodride.Blocks.old_ids(now)}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{reason: Atom.to_string(reason)}}, socket}
    end
  end

  # Report someone (admin batch 2 — Hoodride.Reports): a reason from the
  # list, details optional, and "Also block them" — Block itself, its
  # effects too. Refusals by name: "self", "reason", "details", "none",
  # "exists" (one open report per person), "rate_limited" (the day's),
  # "reports_off" (an admin turned their reporting off)
  # (an id past 64 bits — SQLite's integers: the driver refused it with an
  # error read as "busy"; someone nobody is: "none" — round 48)
  defp event("report", %{"peer" => peer}, socket)
       when is_integer(peer) and (peer <= 0 or peer >= 9_223_372_036_854_775_807),
       do: {:reply, {:error, %{reason: "none"}}, socket}

  defp event("report", %{"peer" => peer, "reason" => reason} = payload, socket)
       when is_integer(peer) and is_binary(reason) do
    me = socket.assigns.user_id
    details = if is_binary(payload["details"]), do: payload["details"], else: nil
    # (the chat with them, as this phone has it — Hoodride.Reports checks
    # each message's mark; none sent: none)
    chat = Map.get(payload, "chat", [])

    # (the database refusing: "busy" — never a crash taking the channel
    # down, as Block's own: round 5)
    case reported(me, peer, reason, details, chat) do
      :ok ->
        if payload["block"] == true and Hoodride.Blocks.block(me, peer) == :ok,
          do: Hoodride.BlockEffects.apply(me, peer)

        {:reply, :ok, socket}

      # (the day's limit by its own word: "rate_limited" is also the
      # channel's per-minute one — round 7)
      {:error, :rate_limited} ->
        {:reply, {:error, %{reason: "reports_today"}}, socket}

      {:error, why} ->
        {:reply, {:error, %{reason: Atom.to_string(why)}}, socket}
    end
  end

  # malformed payloads get an error reply, never a channel crash
  defp event(_event, _payload, socket) do
    {:reply, {:error, %{reason: "bad_request"}}, socket}
  end

  defp reported(me, peer, reason, details, chat) do
    Hoodride.Reports.report(me, peer, reason, details, chat)
  rescue
    e -> if Hoodride.Repo.down?(e), do: {:error, :busy}, else: reraise(e, __STACKTRACE__)
  end

  # An Accept that took the request BEFORE it was ended above may be
  # starting the ride now (rounds SL/SM review: the new ride's chat was
  # deleted, or "ended" said and then the ride came): looked at once it's
  # done — a ride: not ended; still at work after the wait: not ended
  # either, the app says "Couldn't end the chat"
  defp end_chat_settled(me, peer_id, socket) do
    cond do
      not Hoodride.Requests.accepts_settled?(me, peer_id) ->
        {:reply, {:error, %{reason: "busy"}}, socket}

      Hoodride.Rides.partners?(me, peer_id) ->
        {:reply, {:error, %{reason: "in_ride"}}, socket}

      true ->
        # (an Accept that took the request and couldn't start the ride put
        # it back meanwhile: ended now too — never a request left without
        # its chat: round SN review)
        Hoodride.Requests.end_with_chat(me, peer_id)

        if Hoodride.Chat.end_chat(me, peer_id) == :ok,
          do: {:reply, :ok, socket},
          else: {:reply, {:error, %{reason: "none"}}, socket}
    end
  end

  defp sees_details(nil, _driver_id), do: :ok

  defp sees_details(_details, driver_id),
    do:
      if(Hoodride.Requests.sees_details?(driver_id),
        do: :ok,
        else: {:error, %{reason: "unavailable"}}
      )

  # no details: a page from before them (protocol < 6), open across the
  # deploy — taken as before, for ONE release (WorldChannel @protocol 6)
  defp request_details(nil), do: {:ok, nil}

  defp request_details(d) do
    case Hoodride.RequestDetails.clean(d) do
      {:ok, details} -> {:ok, details}
      {:error, _} -> :error
    end
  end

  defp request_ride(driver_id, payload, details, socket) do
    me = socket.assigns.user_id

    # reachability FIRST: a stranger's id learns nothing from the cooldown
    # or the request's own refusals
    # a new contact TAKEN first (atomic — Hoodride.Throttle); given back on
    # any refusal after it (the cooldown, waiting on another driver, the
    # driver gone): a refusal spends nothing
    with {:ok, cold?} <- reach(socket, driver_id),
         :ok <-
           take([
             {cold?, fn -> Hoodride.Throttle.take_new_conversation(me) end,
              fn -> Hoodride.Throttle.give_back_new_conversation(me) end, "too_many_new_chats"}
           ]) do
      result =
        with :ok <- request_cooldown(me, driver_id),
             # a driver still on a page from before details can't show them —
             # the rider's form says he does: unavailable till his page
             # updates (owner, 2026-12-05). AFTER reachability: a stranger's
             # id learns nothing (round J4 review)
             :ok <- sees_details(details, driver_id) do
          case Hoodride.Requests.create(
                 socket.assigns.user,
                 driver_id,
                 shareable_spot(socket, payload),
                 still_signed_in(socket),
                 details
               ) do
            :ok -> :ok
            {:error, reason} -> {:error, %{reason: reason_word(reason)}}
          end
        end

      case result do
        :ok ->
          {:reply, :ok, socket}

        {:error, reply} ->
          if cold?, do: Hoodride.Throttle.give_back_new_conversation(me)
          {:reply, {:error, reply}, socket}
      end
    else
      {:error, reply} -> {:reply, {:error, reply}, socket}
    end
  end

  defp got_entry?(%{"peer" => peer_id, "ids" => ids})
       when is_integer(peer_id) and is_list(ids) and length(ids) <= @max_got,
       do: Enum.all?(ids, &is_integer/1)

  defp got_entry?(_), do: false

  # mid-ride users don't appear on the browse map, whatever their client says
  # (tests only: a moment between the channel's sign-in check and the map —
  # SignInTokensTest's sign-out in that window)
  defp placing_hook do
    if f = Application.get_env(:hoodride, :user_channel_hook), do: f.(:placing)
    :ok
  end

  defp place(name, areas, socket) do
    me = socket.assigns.user_id

    cond do
      Hoodride.Rides.ride_id_of_user(me) != nil ->
        {:noreply, socket}

      name == "hand_up" ->
        placing_hook()
        Geo.hand_up(me, areas.cell, areas.spot, areas.parents, still_signed_in(socket))
        {:noreply, socket}

      # a car needs a car on file — the app asks for one before going
      # online; the server never checked (step 5). Asked of the DATABASE
      # (a car saved after connecting counts) until it says yes, then
      # remembered for this connection (a car can't be removed): the
      # every-few-seconds update, and going online again, read nothing
      # (the database busy: "busy" and when to try again — never a crash)
      true ->
        # a car AND a way to pay (owner, 2026-12-02: as the car) — kept
        # on the connection once true: neither can be removed once saved
        case ready_to_drive(socket, me) do
          true ->
            placing_hook()

            Geo.driver_update(
              socket.assigns.user,
              areas.cell,
              areas.spot,
              areas.parents,
              still_signed_in(socket)
            )

            # ("ok": placed — the app tries again on no answer, so a silence
            # here made every update time out and go twice: final review,
            # 2026-11-26. Not placed — signed out or a ride started in the
            # moment: no answer, as before — never "ok" for a car not there)
            socket = assign(socket, :ready, true)

            if Geo.driver_on_map?(me), do: {:reply, :ok, socket}, else: {:noreply, socket}

          :no_car ->
            {:reply, {:error, %{reason: "no_car"}}, socket}

          :no_payment ->
            {:reply, {:error, %{reason: "no_payment"}}, socket}

          # approvals on, and no admin's OK yet (Hoodride.Approvals): the app
          # offers "Apply to be a driver" — or says it was turned down, and
          # why: where driving stands goes with it (review round 2)
          :not_approved ->
            {status, why} =
              case Hoodride.Accounts.get_user(me) do
                nil -> {:none, nil}
                u -> Hoodride.Approvals.status(u)
              end

            {:reply,
             {:error,
              %{reason: "not_approved", drive: %{status: Atom.to_string(status), reason: why}}},
             socket}

          {:error, :unavailable} ->
            # (said in the log: a car not placed — the app tries again when
            # told; the rare missed car in a precommit, 2026-11-26)
            require Logger
            Logger.warning("driver_update: car check busy — not placed, the app retries")

            {:reply, {:error, %{reason: "busy", retry_ms: Hoodride.Accounts.retry_spread_ms()}},
             socket}
        end
    end
  end

  # a car AND a way to pay (Accounts.ready_to_drive?/1), kept on the
  # connection once true. (The one-release pass for pages from before
  # payment methods — owner, 2026-12-02 — ended with protocol 6.)
  defp ready_to_drive(socket, me) do
    socket.assigns[:ready] == true or Hoodride.Accounts.ready_to_drive?(me)
  end

  # An older session being replaced: tell the app FIRST (so it turns off
  # auto-reconnect — otherwise two devices would keep kicking each other),
  # then close this whole socket. Both messages go to the same transport
  # process, so the push is delivered before the disconnect.
  @impl true
  def handle_info(:session_moved, socket) do
    # (its own version note goes — never a newer page's: two pages joining
    # with equal stamps both counted as kept, the old one's late note stood
    # over the new one's: round K2 review, 2026-12-05)
    Hoodride.Requests.forget_protocol(socket.assigns.user_id)
    push(socket, "session_moved", %{})

    send(socket.transport_pid, %Phoenix.Socket.Broadcast{
      topic: socket.topic,
      event: "disconnect",
      payload: %{}
    })

    {:noreply, socket}
  end

  # a planned restart: the app reconnects once inside this window
  # (HoodrideWeb.RestartNotice, sync.js restartWait)
  def handle_info({:restarting, window}, socket) do
    push(socket, "restarting", window)
    {:noreply, socket}
  end

  # anything else (nothing known sends one — a stray reply, a leftover
  # timer): ignored, never a dropped connection (crash hardening,
  # 2026-11-13; Hoodride.HardeningTest)
  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  # only a channel that JOINED: Phoenix calls this after a refused join too
  # (Phoenix.Channel.Server: {:error, reply} → {:stop, :shutdown}) — the
  # grace started for someone never on, told "busy" once (memory short) and
  # let in at the next try as "back within the grace" (journey memorybusy,
  # 2026-12-01)
  def terminate(_reason, %Phoenix.Socket{joined: true} = socket) do
    # (its protocol note KEPT: a dropped socket is common, the car stays
    # through the grace — the sweeper clears it once they're gone: rounds
    # J2/J4, 2026-12-05)
    Geo.user_disconnected(socket.assigns.user_id)
    :ok
  end

  def terminate(_reason, _socket), do: :ok

  # Cold contact = reaching someone you have NO conversation and NO open
  # request with. It must be someone on your screen (HoodrideWeb.Reach), and
  # only that spends the new-conversation budget; replies and follow-ups are
  # free. (Checking both stops a request-then-message from being charged
  # twice — a request doesn't create a conversation.) A refused contact
  # spends nothing: the budget is only LOOKED AT here, and charged once the
  # request or message has gone (Hoodride.Throttle).
  # → {:ok, cold?} | {:error, reply}
  defp reach(socket, other) do
    case HoodrideWeb.Reach.check(socket, other) do
      :related -> {:ok, false}
      :cold -> {:ok, true}
      {:error, reply} -> {:error, reply}
    end
  end

  # a NEW chat needs room: at most Hoodride.Limits.chats_started_open open
  # chats you started (abuse review, 2026-11-12) — an existing one always
  defp room_for_chat(me, to_id) do
    if Hoodride.Chat.can_start?(me, to_id),
      do: :ok,
      else: {:error, %{reason: "too_many_chats"}}
  end

  # a refusal's reason as the app reads it: a plain word as it is; anything
  # else — a ride whose start-up crashed ({:start_failed, why}) — is
  # "unavailable". `to_string` on that tuple crashed the driver's connection
  # (crash review 2026-11-12; HoodrideWeb.AcceptStartFailedTest)
  defp reason_word(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp reason_word(_), do: "unavailable"

  # each applying limit TAKEN ({applies?, take, give_back, reason}); if any
  # refuses, those taken are given back (a refused take took nothing) and
  # the one lifting LAST is named — its wait is the real one
  defp take(limits) do
    results = for {true, take, back, reason} <- limits, do: {take.(), back, reason}

    case for({{:deny, ms}, _, reason} <- results, do: {ms, reason}) do
      [] ->
        :ok

      refused ->
        for {:ok, back, _} <- results, do: back.()
        {ms, reason} = Enum.max_by(refused, &elem(&1, 0))
        {:error, %{reason: reason, retry_ms: ms}}
    end
  end

  # The cooldown is STARTED when a request to this driver ends with a decline
  # or a cancel (in Requests), so "no" sticks for a full minute after the
  # answer. Here it's only read. A second request while one is still open
  # never reaches a cooldown — Requests refuses it as already_requested.
  defp request_cooldown(me, driver_id) do
    throttle(Hoodride.Throttle.request_cooldown(me, driver_id), "request_cooldown")
  end

  defp throttle(:ok, _reason), do: :ok
  defp throttle({:deny, retry_ms}, reason), do: {:error, %{reason: reason, retry_ms: retry_ms}}

  # a message's client id: a short string, else none (then each send is new)
  defp client_id(%{"cid" => cid}) when is_binary(cid) and byte_size(cid) in 1..64, do: cid
  defp client_id(_), do: nil
end
