defmodule Hoodride.Requests do
  require Logger

  @moduledoc """
  The request state machine. One open request per rider (it's the table key).
  Open states are held, terminal states are deleted — resolution leaves nothing.
  Precondition-checked transitions via atomic :ets.take — first action wins.
  """

  @requests :ride_requests
  # an Accept at work on a rider's request ({rider_id, work}, below): a
  # Cancel that finds no request waits for it (accepting?/1); End chat
  # waits for one between its two people (accepts_settled?/2)
  @accepting :ride_requests_accepting
  # a rider's Cancel that gave up waiting for the Accepts still at work: each
  # of THOSE Accepts, failing, cancels the request instead of putting it
  # back ({rider_id, work} — work: {pid, {ref, driver_id}}, ONE Accept's
  # (its driver kept for End chat: round SN), never reused:
  # a mark the rider's alone was wiped by any other Accept on them; one the
  # accepting process's (a driver's connection, which lives on) cancelled
  # its later Accept's request — reviews, 2026-11-20; cancel_by_rider/1,
  # accept/3). @accepting holds the same: {rider_id, work}
  @cancel_wanted :ride_requests_cancel_wanted
  # per-driver index: {{driver_id, rider_id}, ts}, ts = the request's own.
  # "Who is waiting on me" is a bound-prefix range read — O(log n + k) —
  # instead of a copy of every open request in town.
  #
  # The main table stays the single arbiter (its atomic take decides every
  # race); the index only answers "where to look", and every hit is
  # confirmed against the main table. A create writes its index row FIRST;
  # whoever consumes a request deletes exactly {{driver, rider}, ts} AFTER —
  # so a newer request between the same pair keeps its own row. The only
  # gap (a re-request inside the same second, which the 60 s cooldown makes
  # near-impossible) is re-indexed by the sweeper's heal_index.
  @by_driver :requests_by_driver

  # THE RIDER'S BLOCK (ARCHITECTURE.md "Distances"): a request shares the
  # rider's rough area — a ~170 m block — with that one driver.
  # {rider_id, driver_id, ts, spot, at_ms}, stamped with its request: it's
  # served ONLY while that same request (rider, driver, ts) is open, so every
  # way a request ends hides it at once; the repair pass removes the row.
  @spots :request_spots
  # THE REQUEST'S DETAILS (owner, 2026-12-04 — Hoodride.RequestDetails):
  # {{rider_id, driver_id, ts}, details}: keyed by its request, first
  # writer wins (as its place among the messages) — a refused second
  # request (one already waiting) never touches the waiting one's
  # (review, 2026-12-04) — served only while that same request is open (the driver
  # gets RequestDetails.preview/1; the ride, on Accept, exact/1); the
  # repair pass removes the row
  @details :request_details
  # each signed-in page's wire protocol ({user_id, v, channel pid}): a driver
  # still on a page from before details can't show them — owner, 2026-12-05
  @protocols :client_protocols
  # where each request sits among the pair's messages: the newest message id
  # when it was made (Chat.newest_id) — {{rider_id, driver_id, ts}, after_id},
  # keyed by the request itself (a rider's second, refused create never
  # touches the open one's), written BEFORE the request is saved (a state
  # read between the save and the announce read "no message before it":
  # the note above them all — review, 2026-11-24); served only while that
  # same request is open, as the block above
  @after_ids :request_after

  def init_tables do
    Hoodride.ETS.new(@requests, [:named_table, :public, :set])
    Hoodride.ETS.new(@accepting, [:named_table, :public, :bag])
    Hoodride.ETS.new(@cancel_wanted, [:named_table, :public, :bag])
    Hoodride.ETS.new(@by_driver, [:named_table, :public, :ordered_set])
    Hoodride.ETS.new(@spots, [:named_table, :public, :set])
    Hoodride.ETS.new(@details, [:named_table, :public, :set])
    Hoodride.ETS.new(@protocols, [:named_table, :public, :set])
    Hoodride.ETS.new(@after_ids, [:named_table, :public, :set])
    init_req_offset()
    :ok
  end

  @doc false
  # the request stamp's offset (req_of/1), fixed ONCE at boot, before any
  # request: computed at first use, two first requests a moment apart could
  # disagree by a second (the two clocks tick at different moments) — a
  # Decline then named a request that never existed (review, 2026-11-25)
  def init_req_offset do
    :persistent_term.put({__MODULE__, :req_offset}, System.system_time(:second) - steady_s())
  end

  # a request left the main table for good — drop its own index row
  defp consumed(rider_id, driver_id, ts),
    do: :ets.delete_object(@by_driver, {{driver_id, rider_id}, ts})

  # `spot`: the rider's block, or nil — the caller decides whether it may be
  # shared (HoodrideWeb.UserChannel)
  def create(rider, driver_id, spot \\ nil, still_signed_in \\ fn -> true end, details \\ nil) do
    cond do
      rider.id == driver_id -> {:error, :self}
      Hoodride.Rides.ride_id_of_user(rider.id) != nil -> {:error, :in_ride}
      Hoodride.Rides.ride_id_of_user(driver_id) != nil -> {:error, :driver_busy}
      # unavailable means unaskable too: no new requests toward an off-map
      # driver (they'd just wait on someone who can't come)
      not Hoodride.Geo.driver_on_map?(driver_id) -> {:error, :driver_offline}
      true -> do_create(rider, driver_id, spot, still_signed_in, details)
    end
  end

  defp do_create(rider, driver_id, spot, still_signed_in, details) do
    # a request's age is a length of time: the steady clock (wall_ts/1 for
    # anything shown — ClockJumpTest, 2026-11-18)
    now = steady_s()
    # (tests: a pause after create/4's checks, before the save)
    hook(:saving)

    # its place among their messages, before it exists (above). The FIRST
    # writer of a key wins (insert_new): a twin create — another tab, the
    # same second — never overwrites the place the winner announced, and a
    # refused create never deletes one: a place is only ever served while a
    # request with its exact key is open, and the repair pass takes strays
    # past request_repair_after_ms (5 min; reviews, 2026-11-24/25)
    place = {rider.id, driver_id, now}
    :ets.insert_new(@after_ids, {place, Hoodride.Chat.newest_id(rider.id, driver_id)})
    # …and its details, before it exists too: a reload or an Accept the
    # moment it does finds them (review, 2026-12-04 — written in announce,
    # a request read in between had none: a ride with no destination)
    if details, do: :ets.insert_new(@details, {place, details})
    # (tests: a pause between the place's write and the save)
    hook(:placed)
    # index first: the request is findable the instant it exists
    :ets.insert(@by_driver, {{driver_id, rider.id}, now})

    saved = :ets.insert_new(@requests, place)
    # the request saved carries ITS details: a twin's (another tab, the same
    # second) or a withdrawn try's, left under the same key, lost to the
    # insert_new above — the driver saw this one's, the ride carried the
    # other (round B2 review, 2026-12-04)
    if saved && details, do: :ets.insert(@details, {place, details})
    # (…and one saved WITHOUT details — an old page, this release — never
    # carries a twin's left under its key: round G2 review, 2026-12-05)
    if saved && details == nil, do: :ets.delete(@details, place)

    cond do
      not saved ->
        # (a refused try's own details go at once — not left for the repair
        # pass, piling up while a rider is refused again and again: B4)
        if details && :ets.match_object(@requests, place) == [] do
          # (tests: a pause between the look and the delete)
          hook(:lost_check)
          :ets.delete_object(@details, {place, details})
          # …and a twin saved under this key meanwhile, with these same
          # details: theirs put back (round C3 review, 2026-12-05)
          if :ets.match_object(@requests, place) != [],
            do: :ets.insert_new(@details, {place, details})
        end

        lost_create(rider, driver_id, now)

      # FIRST: the two are already in a STARTED ride
      # together — this driver's Accept of an earlier request, made since
      # create/4's checks. It went through: :ok, not "finish your ride
      # first" (review, 2026-11-22), nor "gone offline" — its start takes
      # the car off the map (third review). This request, saved anyway (a
      # second tab), taken back quietly, never left standing through the
      # ride (second review)
      riding_together?(rider.id, driver_id) ->
        taken_back_quietly(rider.id, driver_id, now, details)

      # the driver went offline between the check and this save: withdraw
      # it at once, before telling them (Geo.offline_core declines again
      # after the car is off the map — together, nothing waits on an offline
      # driver for the 60 s repair)
      # (tests: a pause after the first look)
      hook(:looked) == :never ->
        :ok

      not Hoodride.Geo.driver_on_map?(driver_id) ->
        withdraw(rider.id, driver_id, now, :driver_offline, details)

      # saved — THEN: still signed in? Signed out since the channel's
      # check, the sign-out may have looked for a request before this (A1,
      # Rides.after_sign_out): withdrawn, never shown
      not still_signed_in.() ->
        withdraw(rider.id, driver_id, now, :signed_out, details)

      # the rider's OWN ride started since create/4's check (another
      # driver's Accept): that ride's start cancels the rider's other
      # request — but it may have looked before this save and found
      # nothing. Saved first, then this look: whichever comes second sees
      # the other (bug list; 2026-11-22 — it showed until the 60 s repair)
      in_started_ride?(rider.id) ->
        withdraw(rider.id, driver_id, now, :in_ride, details)

      # the DRIVER's ride started since create/4's check (another rider):
      # its start declines what it finds waiting, maybe before this save —
      # the same look, the driver's side (second review, 2026-11-22)
      in_started_ride?(driver_id) ->
        withdraw(rider.id, driver_id, now, :driver_busy, details)

      # a block between them saved since the channel's check — the block's
      # own look (BlockEffects) may have come before this save and found
      # nothing: withdrawn, never shown — whichever is second sees the
      # other (review, 2026-11-24). Refused as any unreachable person is
      Hoodride.Blocks.blocked?(driver_id, rider.id) ->
        withdraw(rider.id, driver_id, now, :unavailable, details)

      true ->
        hook(:saved)
        announce(rider, driver_id, now, spot, details)
    end
  end

  # Every look after the save that takes this request back goes through
  # here: a ride between these same two, started at ANY moment since the
  # first look (its start also takes the car off the map), means
  # it went through — quietly, :ok — never "offline", "busy" or "finish
  # your ride first" for the ride that's opening (fourth review, 2026-11-22)
  defp withdraw(rider_id, driver_id, ts, reason, details) do
    if riding_together?(rider_id, driver_id) do
      taken_back_quietly(rider_id, driver_id, ts, details)
    else
      withdraw_unsent(rider_id, driver_id, ts, details)
      {:error, reason}
    end
  end

  # this request, saved as a ride between the same two started: gone, no
  # word (the ride is the news) — :ok, it went through
  defp taken_back_quietly(rider_id, driver_id, ts, details) do
    if :ets.select_delete(@requests, [{{rider_id, driver_id, ts}, [], [true]}]) == 1 do
      consumed(rider_id, driver_id, ts)
      # (never sent: ITS details go with it — never a twin's saved under
      # the same key meanwhile: B4/C3 reviews)
      if details, do: :ets.delete_object(@details, {{rider_id, driver_id, ts}, details})
    end

    :ok
  end

  # After the save, only a STARTED ride counts — never seats merely claimed
  # by a start that can still fail (fifth review, 2026-11-22: a request
  # taken back for one, the start then failing and its put-back finding
  # this request in the slot, left the rider with none and no word). The
  # sweeper's rule too (heal_unlawful_requests). A start that succeeds
  # withdraws what it must itself (Rides started/6: the rider's other
  # request, the driver's waiting ones), after taking its seats over.
  # (a ride takes its two seats over one at a time — ETS swaps each row
  # alone: for an instant one seat has the ride and the other still this
  # pair's claim. That IS a started ride between them; eighth review)
  defp riding_together?(rider_id, driver_id) do
    {rs, ds} = seats(rider_id, driver_id)
    together?(rs, ds, rider_id, driver_id)
  end

  defp seats(rider_id, driver_id),
    do: {Hoodride.Rides.ride_id_of_user(rider_id), Hoodride.Rides.ride_id_of_user(driver_id)}

  defp together?(rs, ds, rider_id, driver_id),
    do:
      (is_binary(rs) and (ds == rs or claim_of?(ds, rider_id, driver_id))) or
        (is_binary(ds) and claim_of?(rs, rider_id, driver_id))

  # seats claimed by a start between exactly these two
  defp claim_of?({:pending, _, rider_id, driver_id}, rider_id, driver_id), do: true
  defp claim_of?(_, _, _), do: false

  defp in_started_ride?(user_id), do: is_binary(Hoodride.Rides.ride_id_of_user(user_id))

  # this very request, saved but not announced, taken back — and the driver
  # told: for that moment it was in their waiting list (/api/state reads
  # it), so an app loading its state then shows it (bug list; 2026-11-22).
  # (The app ignores the word for a request it never showed.)
  defp withdraw_unsent(rider_id, driver_id, ts, details) do
    if :ets.select_delete(@requests, [{{rider_id, driver_id, ts}, [], [true]}]) == 1 do
      consumed(rider_id, driver_id, ts)
      # (tests: a pause between the request's undo and its details')
      hook(:withdrawn)
      # (never sent: ITS details go with it — never a twin's saved under the
      # same key meanwhile: B4/C3 reviews, 2026-12-04/05)
      if details, do: :ets.delete_object(@details, {{rider_id, driver_id, ts}, details})

      HoodrideWeb.Endpoint.broadcast("user:#{driver_id}", "request_cancelled", %{
        from_id: rider_id
      })
    end

    :ok
  end

  defp announce(rider, driver_id, now, spot, details) do
    if spot,
      do:
        :ets.insert(@spots, {rider.id, driver_id, now, spot, System.monotonic_time(:millisecond)})

    after_id = after_of(rider.id, driver_id, now)

    HoodrideWeb.Endpoint.broadcast("user:#{driver_id}", "request", %{
      from: %{id: rider.id, name: rider.name, photo: rider.photo},
      spot: spot,
      # where from, where to, the note, the amount — before an Accept the
      # typed addresses and areas, never an exact point (nil: an app from
      # before details)
      details: details && Hoodride.RequestDetails.preview(details),
      # which request this is: a Decline names it (decline/3)
      req: req_of(now),
      # where it sits among their messages (the driver's note after it)
      after_id: after_id
    })

    # ended between the save's checks and the line above (a sign-out's
    # cancel): its "request_cancelled" went out BEFORE this "request", and
    # the driver would show a request that's gone. Said again, after —
    # from this process, so in order (bug list; 2026-11-22). Not when an
    # Accept took it (at work, or their ride starting): a ride, not a cancel
    # (review, 2026-11-22)
    # (an Accept at work counts only while the rider isn't in a started
    # ride: one with ANOTHER driver started meanwhile, and its start-up's
    # cancel of this request came first — the driver kept it on screen
    # until a reload; sixth review)
    # "Accept at work" read FIRST, "riding together" after: an Accept's
    # mark goes only once its ride has started, so one of the two always
    # sees it — read the other way round, one finishing in between was
    # missed by both (seventh review, 2026-11-22)
    # The pair's seats read once, after: THIS pair's ride in any stage —
    # claimed, half taken over, started — is never "another ride" (eighth
    # review: a third read after "together" let a finishing Accept through)
    gone = :ets.match_object(@requests, {rider.id, driver_id, now}) == []
    # (tests: a pause between the first two reads)
    hook(:resend_gone)
    at_work = accepting?(rider.id)
    # …and gone STILL: an Accept that failed puts the request back, THEN
    # drops its mark — between the two reads above it was neither "there"
    # nor "at work" (full review, 2026-11-22). (Gone at the first read
    # because an Accept took it: its mark was set before the take, so
    # "at work" saw it, unless it had already finished)
    gone = gone and :ets.match_object(@requests, {rider.id, driver_id, now}) == []
    # (tests: a pause between the reads)
    hook(:resend_reads)
    {rs, ds} = seats(rider.id, driver_id)

    ours =
      together?(rs, ds, rider.id, driver_id) or claim_of?(rs, rider.id, driver_id) or
        claim_of?(ds, rider.id, driver_id)

    # in a started ride with someone else
    other_ride = is_binary(rs) and not ours

    if gone and not ours and (not at_work or other_ride) do
      HoodrideWeb.Endpoint.broadcast("user:#{driver_id}", "request_cancelled", %{
        from_id: rider.id
      })
    end

    :ok
  end

  # lost (a request already stands): undo our index row, or restore the
  # standing request's own ts if it targets the same driver (we just
  # overwrote it)
  defp lost_create(rider, driver_id, now) do
    case :ets.lookup(@requests, rider.id) do
      [{_, ^driver_id, ts}] -> :ets.insert(@by_driver, {{driver_id, rider.id}, ts})
      _ -> :ets.delete_object(@by_driver, {{driver_id, rider.id}, now})
    end

    {:error, :already_requested}
  end

  # (tests only: env :requests_hook — a pause, or an answer given; nil: none)
  defp hook(step) do
    if f = Application.get_env(:hoodride, :requests_hook), do: f.(step)
  end

  # how long a Cancel waits for an Accept at work (a few microseconds, or a
  # ride starting: well under this; tests shorten it: env :accept_wait_ms)
  @accept_wait_ms 5_000

  @doc """
  The rider's OWN Cancel (the app's button — HoodrideWeb.UserChannel): as
  cancel/1, but finding nothing while an Accept is at work on it, waits for
  that Accept, then looks again — a ride now: the caller says "accepted";
  put back: cancelled after all; still at work after the wait,
  `{:error, :accepting}`. Never used by the server's own cancels (a
  ride starting cancels its people's other asks — waiting there for the
  Accept that is starting it would wait for itself).
  """
  def cancel_by_rider(rider_id) do
    case take_to_cancel(rider_id) do
      :none ->
        if accepting?(rider_id) do
          wait = Application.get_env(:hoodride, :accept_wait_ms, @accept_wait_ms)
          wait_accepting(rider_id, System.monotonic_time(:millisecond) + wait)

          # still at work when the wait ran out (a stalled database): not
          # "cancelled" — the ride may start any moment (the app waits for
          # it, else asks the server what's true)
          if accepting?(rider_id),
            do: leave_cancel(rider_id),
            else: take_to_cancel(rider_id) |> cancelled(rider_id)
        else
          {:error, :none}
        end

      found ->
        cancelled(found, rider_id)
    end
  end

  # The Cancel left with the Accepts at work now: each, failing, cancels
  # instead of putting the request back. The marks first, THEN the request
  # looked for again — one put back before they were there is here now
  # (taken: cancelled); one put back after, its Accept sees its mark. Marks
  # of Accepts no longer at work are dropped, then looked once more: one put
  # back by an Accept that ended meanwhile is here by then (it puts back
  # BEFORE it stops counting as at work) — its mark taken by it, or dropped
  # here: one or the other, never neither.
  defp leave_cancel(rider_id) do
    drop_done_marks(rider_id)
    marks = for {_, work} <- :ets.lookup(@accepting, rider_id), do: {rider_id, work}
    # (tests: a pause before the marks, and after the look again)
    hook(:marking)
    :ets.insert(@cancel_wanted, marks)

    case take_to_cancel(rider_id) do
      :none ->
        hook(:relooked)
        at_work = Enum.any?(marks, fn {_, work} -> at_work?(rider_id, work) end)
        drop_done_marks(rider_id)

        case take_to_cancel(rider_id) do
          # still at work: "accepted" (the ride may start); all done: a ride
          # (the caller says "accepted"), or the request ended (declined, or
          # cancelled by its mark)
          :none -> if at_work, do: {:error, :accepting}, else: {:error, :none}
          found -> cancelled(found, rider_id)
        end

      found ->
        drop_done_marks(rider_id)
        cancelled(found, rider_id)
    end
  end

  # (killed Accepts' too — their clean-up never ran)
  defp drop_done_marks(rider_id) do
    for {_, work} = mark <- :ets.lookup(@cancel_wanted, rider_id),
        not at_work?(rider_id, work),
        do: :ets.delete_object(@cancel_wanted, mark)
  end

  defp at_work?(rider_id, {pid, _} = work),
    do: Process.alive?(pid) and :ets.match_object(@accepting, {rider_id, work}) != []

  @doc "The rider's request withdrawn now (the driver told): `:ok` or `{:error, :none}`."
  def cancel(rider_id), do: take_to_cancel(rider_id) |> cancelled(rider_id)

  @doc """
  THIS request withdrawn — the rider's to `driver_id`, made at `ts` (as
  `open_request_of/1` saw it) — never another one made since: `:ok` or
  `{:error, :none}`. For a block (Hoodride.BlockEffects): `cancel/1` would
  take whatever the rider has by then, a newer request to another driver
  too (review, 2026-11-24).
  """
  def withdraw(rider_id, driver_id, ts),
    do: cancel_exact(rider_id, driver_id, ts) || {:error, :none}

  @doc """
  A chat between them ended (End chat — HoodrideWeb.UserChannel): a
  request between them ends with it (owner, 2026-12-08). She was left
  "Waiting for the driver…" with no chat to him, and he still had her
  request. Ended by the driver: declined — she's told as by his Decline,
  his list as by any request gone (`decline_for_driver/3`, its decline
  saying `with_chat_end: true`: her app keeps its line over the chat's
  close). Ended by the
  rider: THIS request withdrawn — he's told as by her Cancel, her app
  quietly (as a block's, Hoodride.BlockEffects). A request to anyone else
  stays.
  """
  def end_with_chat(actor_id, other_id) do
    for {rider, driver} <- [{actor_id, other_id}, {other_id, actor_id}] do
      case open_request_of(rider) do
        %{driver_id: ^driver, ts: ts} ->
          if rider == actor_id do
            with :ok <- withdraw(rider, driver, ts),
                 do:
                   HoodrideWeb.Endpoint.broadcast("user:#{rider}", "request_withdrawn", %{
                     driver_id: driver
                   })
          else
            # (her app keeps the decline's line over the chat's close: SR)
            decline_for_driver(driver, rider, %{with_chat_end: true})
          end

        _ ->
          :ok
      end
    end

    :ok
  end

  defp take_to_cancel(rider_id) do
    case :ets.take(@requests, rider_id) do
      [row] -> row
      [] -> :none
    end
  end

  @doc """
  Waits (as long as a Cancel does) for an Accept at work between these two
  people — either one's request, the other accepting it; `true` once none
  is, `false` if one still is after the wait. For End chat (rounds SL/SN
  review, 2026-12-09): it checked "ride partners?" before an Accept at work
  had started the ride, and deleted the new ride partners' chat — now it
  looks after the Accept is done. An Accept with someone else isn't waited
  for (it made End chat wait, and say "busy" after it had ended things).
  """
  def accepts_settled?(a, b) do
    wait = Application.get_env(:hoodride, :accept_wait_ms, @accept_wait_ms)
    deadline = System.monotonic_time(:millisecond) + wait
    wait_between(a, b, deadline)
    settled = not accepting_between?(a, b)
    # (tests: a pause just after the look — an Accept beginning there)
    hook(:settled)
    settled
  end

  defp accepting_between?(a, b), do: accepting_by?(a, b) or accepting_by?(b, a)

  # an Accept by `driver_id` at work on `rider_id`'s request (alive)
  defp accepting_by?(rider_id, driver_id) do
    Enum.any?(:ets.lookup(@accepting, rider_id), fn
      {_, {pid, {_, ^driver_id}}} -> Process.alive?(pid)
      _ -> false
    end)
  end

  defp wait_between(a, b, deadline) do
    if accepting_between?(a, b) and System.monotonic_time(:millisecond) < deadline do
      Process.sleep(1)
      wait_between(a, b, deadline)
    end
  end

  # an Accept at work on this rider's request (its process alive)
  defp accepting?(rider_id),
    do: Enum.any?(:ets.lookup(@accepting, rider_id), fn {_, {pid, _}} -> Process.alive?(pid) end)

  defp wait_accepting(rider_id, deadline) do
    if accepting?(rider_id) and System.monotonic_time(:millisecond) < deadline do
      Process.sleep(1)
      wait_accepting(rider_id, deadline)
    end
  end

  defp cancelled(:none, _rider_id), do: {:error, :none}

  defp cancelled({_, driver_id, ts}, rider_id) do
    consumed(rider_id, driver_id, ts)
    # no request -> cancel -> request loop popping up on the driver's screen
    Hoodride.Throttle.start_request_cooldown(rider_id, driver_id)

    HoodrideWeb.Endpoint.broadcast("user:#{driver_id}", "request_cancelled", %{
      from_id: rider_id
    })

    :ok
  end

  # this very request (rider, driver, ts) cancelled, if it's still there —
  # never a newer one the rider made since
  defp cancel_exact(rider_id, driver_id, ts) do
    if :ets.select_delete(@requests, [{{rider_id, driver_id, ts}, [], [true]}]) == 1,
      do: cancelled({rider_id, driver_id, ts}, rider_id)
  end

  # Take the rider's request ONLY if it's this driver's — one atomic step.
  # It used to take any request, then put back one that wasn't theirs; in
  # that gap the rider's cancel found nothing (and the put-back revived the
  # cancelled request), or a new request filled the slot and the put-back
  # overwrote it — 151–192 lost cancels and 41–48 overwritten requests in
  # 300 truly parallel rounds (RequestsPutBackTest, 2026-10-29). Now another
  # driver's request is never touched: the exact row is deleted only if it
  # is still there (`select_delete`), else read again.
  # → {:ok, ts} | :not_yours | :none
  # the ride's look (accept/3): the accepting connection, and the rider —
  # any sign-in left (a sign-out or a deletion removes every one BEFORE it
  # looks for a ride: Rides.after_sign_out)
  # (and no block either way since the request: a block made in the moment
  # of the accept — Hoodride.BlockEffects ends what it can see, this the rest)
  defp ride_look(nil, rider_id, driver_id),
    do: fn -> not Hoodride.Blocks.blocked?(driver_id, rider_id) end

  defp ride_look(still_signed_in, rider_id, driver_id),
    do: fn ->
      still_signed_in.() and Hoodride.SessionTokens.any?(rider_id) and
        not Hoodride.Blocks.blocked?(driver_id, rider_id)
    end

  defp take_seen(rider_id, driver_id, nil), do: take_if_ours(rider_id, driver_id)

  defp take_seen(rider_id, driver_id, ts) do
    if :ets.select_delete(@requests, [{{rider_id, driver_id, ts}, [], [true]}]) == 1,
      do: {:ok, ts},
      else: :none
  end

  defp take_if_ours(rider_id, driver_id) do
    case :ets.lookup(@requests, rider_id) do
      [{^rider_id, ^driver_id, ts} = row] ->
        if :ets.select_delete(@requests, [{row, [], [true]}]) == 1,
          do: {:ok, ts},
          else: take_if_ours(rider_id, driver_id)

      [{^rider_id, _other_driver, _}] ->
        :not_yours

      [] ->
        :none
    end
  end

  @doc """
  The driver's Decline of the request they SAW — `ts`, its stamp (the
  "request" broadcast's and the waiting list's `req`). A newer request
  from the same rider is left alone: the first ended (cancelled, or its
  rider gone), the rider asked again, and the Decline was on its way, or
  queued on a bad connection (bug list; 2026-11-22 — it wiped the newer one
  and started the cooldown). (Stamps are whole seconds: a new request in
  the same second as the old one's end is the one gap.)
  """
  def decline(driver_id, rider_id, ts) when is_integer(ts) do
    if :ets.select_delete(@requests, [{{rider_id, driver_id, ts}, [], [true]}]) == 1 do
      declined(driver_id, rider_id, ts)
    else
      case :ets.lookup(@requests, rider_id) do
        [{_, other, _}] when other != driver_id -> {:error, :not_yours}
        _ -> {:error, :none}
      end
    end
  end

  # (an app from before the stamp: whatever request of theirs stands)
  def decline(driver_id, rider_id) do
    case take_if_ours(rider_id, driver_id) do
      {:ok, ts} ->
        declined(driver_id, rider_id, ts)

      :not_yours ->
        {:error, :not_yours}

      :none ->
        {:error, :none}
    end
  end

  @doc """
  The server declines a request the driver never saw answered (the repair
  pass: the driver off the map or in a ride), or ends it with his End chat
  (`end_with_chat/2`) — the rider told as by a Decline, and the driver's app
  too: with no timer, its Requests list showed the request waiting until a
  reload (full review, 2026-12-04). `extra` goes into the rider's
  "request_declined" (End chat's: `%{with_chat_end: true}` — round SR).
  """
  def decline_for_driver(driver_id, rider_id, extra \\ %{}) do
    case take_if_ours(rider_id, driver_id) do
      {:ok, ts} ->
        declined(driver_id, rider_id, ts, extra)

        HoodrideWeb.Endpoint.broadcast("user:#{driver_id}", "request_expired_driver", %{
          from_id: rider_id,
          req: req_of(ts)
        })

        :ok

      :not_yours ->
        {:error, :not_yours}

      :none ->
        {:error, :none}
    end
  end

  # (`extra`: End chat's decline says so — `with_chat_end: true` — her app
  # then lets its line stand over the chat's close right after: round SR)
  defp declined(driver_id, rider_id, ts, extra \\ %{}) do
    consumed(rider_id, driver_id, ts)
    # "no" sticks for a full minute from the moment it's said
    Hoodride.Throttle.start_request_cooldown(rider_id, driver_id)

    HoodrideWeb.Endpoint.broadcast(
      "user:#{rider_id}",
      "request_declined",
      Map.merge(%{by_id: driver_id}, extra)
    )

    :ok
  end

  @doc """
  The driver accepts the rider's request: `{:ok, ride_id}` or an error.
  `still_signed_in` — the accepting connection's own sign-in check (the
  channel's) — makes the ride look once its seats are its own (A1): that
  connection still signed in AND the rider still signed in anywhere (their
  sign-out deletes every sign-in, THEN looks for a ride: whichever is second
  sees the other). nil (the default: tests, server tools): no look.
  """
  # The Accept TAKES the request, then claims the seats: a Cancel in between
  # found neither — "ok", "Request cancelled", then the ride opened; and if
  # the ride couldn't start the request was put back after the Cancel had
  # answered — the Cancel lost (the 2026-11-08 server review's note, still
  # open until 2026-11-20). Now the Accept leaves a mark while it works; a
  # Cancel finding nothing but the mark waits for it, then answers by what
  # it did (cancel/1)
  def accept(driver, rider_id, still_signed_in \\ nil, ts \\ nil) do
    # (the driver kept in the mark: End chat waits only for an Accept
    # between ITS two people — accepts_settled?/2, round SN review)
    work = {self(), {make_ref(), driver.id}}
    :ets.insert(@accepting, {rider_id, work})
    # (tests: a pause with the Accept marked at work, nothing taken yet)
    hook(:accepting)

    try do
      accept_marked(driver, rider_id, still_signed_in, work, ts)
    after
      :ets.delete_object(@accepting, {rider_id, work})
      # (a Cancel left with THIS Accept: done with — another's untouched)
      :ets.delete_object(@cancel_wanted, {rider_id, work})
    end
  end

  defp accept_marked(driver, rider_id, still_signed_in, work, seen_ts) do
    driver_id = driver.id
    look = ride_look(still_signed_in, rider_id, driver_id)

    # (`seen_ts`: the request the driver SAW — only that one is taken; a
    # newer one from the same rider, asked again while this Accept was on
    # its way, is left alone, as a Decline does: round D2 review,
    # 2026-12-05. nil: an app from before the stamp)
    case take_seen(rider_id, driver_id, seen_ts) do
      {:ok, ts} ->
        # (tests: a pause between the take and the seats)
        hook(:taken)

        cond do
          Hoodride.Rides.ride_id_of_user(driver.id) != nil ->
            # driver already busy — busy means unavailable: decline, don't
            # reinsert (a put-back could race past decline_all and linger)
            consumed(rider_id, driver_id, ts)
            decline_consumed(rider_id, driver.id)
            {:error, :busy}

          Hoodride.Rides.ride_id_of_user(rider_id) != nil ->
            # rider got into another ride somehow — the request is stale, drop it
            consumed(rider_id, driver_id, ts)
            {:error, :gone}

          true ->
            # (tests: a ride start's answer given instead)
            # (its details go with the ride: everything as sent — read
            # before the start, whose own clean-up ends this request)
            trip = details_of(rider_id, driver_id, ts)

            started =
              hook(:start) || Hoodride.Rides.start_ride(rider_id, driver.id, look, trip)

            case started do
              {:ok, ride_id} ->
                consumed(rider_id, driver_id, ts)
                {:ok, ride_id}

              {:error, :busy} ->
                # lost the seat-claim race on another socket — same rule: the
                # winner made someone busy, so this request dies with notice
                consumed(rider_id, driver_id, ts)
                decline_consumed(rider_id, driver.id)
                {:error, :busy}

              {:error, reason} when reason in [:signed_out, :no_such_user] ->
                # one of them signed out meanwhile, or the rider's account
                # is gone (A1): the request ends here — declined, as for a
                # busy driver — never put back for someone no longer there
                consumed(rider_id, driver_id, ts)
                decline_consumed(rider_id, driver.id)
                # …and the driver: with no timer, his list showed it waiting
                # (round E review, 2026-12-05)
                ended_for_driver(rider_id, driver_id, ts)
                {:error, reason}

              error ->
                # the ride couldn't start: the request stands again — but
                # only into an EMPTY slot (insert_new), never over a request
                # the rider made in the meantime. Its index row too: a
                # second request in that moment (another tab) replaced and
                # removed it, and the driver's list missed this one (third
                # review, 2026-11-22). Only once it's back — never over a
                # newer request's own row
                # (fourth review) and if it isn't back after all — the slot
                # taken, or a cancel in between — this exact row undone
                # (consumed/3: never another request's)
                if :ets.insert_new(@requests, {rider_id, driver_id, ts}) do
                  :ets.insert(@by_driver, {{driver_id, rider_id}, ts})

                  if :ets.match_object(@requests, {rider_id, driver_id, ts}) == [],
                    do: consumed(rider_id, driver_id, ts)
                else
                  consumed(rider_id, driver_id, ts)
                  # (not back — the rider asked someone else meanwhile: the
                  # driver who tapped Accept told it ended; his app keeps a
                  # failed Accept's request — round G1 review, 2026-12-05)
                  ended_for_driver(rider_id, driver_id, ts)
                end

                # put back — THEN: the rider's Cancel, given up waiting for
                # this, left with it? Cancelled now (the mark looked at only
                # once this Accept no longer counts as at work: a Cancel
                # that saw it at work had marked first)
                :ets.delete_object(@accepting, {rider_id, work})
                # (tests: a pause here — no longer at work, its mark not looked at)
                hook(:done_working)

                # (taken in one step: it, or the Cancel's drop — never both)
                # (…and the RIDER told: her Cancel was answered "accepted" —
                # done after all, her app says so; it couldn't know — round 18)
                if :ets.select_delete(@cancel_wanted, [{{rider_id, work}, [], [true]}]) == 1 and
                     cancel_exact(rider_id, driver_id, ts),
                   do:
                     HoodrideWeb.Endpoint.broadcast("user:#{rider_id}", "cancel_done", %{
                       driver_id: driver_id
                     })

                # …and: either of them signed out meanwhile (their
                # sign-out may have looked for a request before this — A1)?
                # Or the driver gone off the map (their going offline found
                # nothing to decline: this Accept held it — sixth review,
                # 2026-11-22: the rider waited a minute for the sweeper)?
                # Taken back: declined, never left for someone gone
                unless look.() and Hoodride.Geo.driver_on_map?(driver_id) do
                  case take_if_ours(rider_id, driver_id) do
                    {:ok, back} ->
                      consumed(rider_id, driver_id, back)
                      decline_consumed(rider_id, driver_id)
                      ended_for_driver(rider_id, driver_id, back)

                    _ ->
                      :ok
                  end
                end

                error
            end
        end

      :not_yours ->
        {:error, :not_yours}

      :none ->
        # ended first (withdrawn, its rider gone, asked again elsewhere) —
        # the race, resolved
        {:error, :gone}
    end
  end

  # the driver's app told a request ended — by its stamp (only that one)
  defp ended_for_driver(rider_id, driver_id, ts) do
    HoodrideWeb.Endpoint.broadcast("user:#{driver_id}", "request_expired_driver", %{
      from_id: rider_id,
      req: req_of(ts)
    })
  end

  # the request is already consumed (taken) — tell the rider so they re-shop
  defp decline_consumed(rider_id, driver_id) do
    HoodrideWeb.Endpoint.broadcast("user:#{rider_id}", "request_declined", %{by_id: driver_id})
  end

  @doc "A request already taken, told to its rider as declined (Rides.abandoned_start/2)."
  def declined_by(rider_id, driver_id) do
    taken(rider_id, driver_id)
    decline_consumed(rider_id, driver_id)
  end

  @doc """
  A request an Accept took, its own clean-up never reached (the accepting
  connection gone mid-start): its index row goes — unless the rider has
  asked this driver again since (then the row is that request's). Left, the
  index repair called it a bug for 5 minutes (the third and fourth reviews,
  2026-11-18).
  """
  def taken(rider_id, driver_id) do
    unless match?([{_, ^driver_id, _}], :ets.lookup(@requests, rider_id)),
      do: :ets.delete(@by_driver, {driver_id, rider_id})

    :ok
  end

  @doc """
  A driver who becomes unavailable — goes offline, is grace-reaped, or enters
  a ride — declines everyone still waiting on them, each rider notified
  instantly so they can re-shop. Same atomic take as a manual decline.
  """
  def decline_all_for_driver(driver_id) do
    for {{^driver_id, rider_id}, _ts} <- :ets.match_object(@by_driver, {{driver_id, :_}, :_}) do
      case take_if_ours(rider_id, driver_id) do
        {:ok, ts} ->
          consumed(rider_id, driver_id, ts)

          HoodrideWeb.Endpoint.broadcast("user:#{rider_id}", "request_declined", %{
            by_id: driver_id
          })

          # …and the driver: their own app may still be up (a frozen car
          # reaped, a repair) — with no timer, it showed the request waiting
          # until a reload (full review, 2026-12-04)
          HoodrideWeb.Endpoint.broadcast("user:#{driver_id}", "request_expired_driver", %{
            from_id: rider_id,
            req: req_of(ts)
          })

        # raced: the rider withdrew and re-asked someone else — not ours,
        # and never touched (no take-and-put-back)
        :not_yours ->
          :ok

        :none ->
          :ok
      end
    end

    :ok
  end

  @doc """
  The protocol a user's page said on joining (UserChannel) — `v` an integer;
  a page that said none is noted 0 (an old page). One page per account: the
  page that stays notes it; one told it moved forgets only its own row
  (`pid`), never a newer page's; the sweeper clears people gone past grace.
  """
  def note_protocol(user_id, v, pid \\ self()) when is_integer(v),
    do: :ets.insert(@protocols, {user_id, v, pid})

  def forget_protocol(user_id, pid \\ self()),
    do: :ets.match_delete(@protocols, {user_id, :_, pid})

  def protocol_of(user_id), do: :ets.lookup_element(@protocols, user_id, 2, nil)

  @doc "The version notes of everyone `gone?` (the sweeper: gone past the grace)."
  def forget_protocols_of(gone?) do
    import Hoodride.ETS, only: [each_match: 3]

    # (read a page at a time, as the other repairs: never the whole table
    # copied — round K2 review, 2026-12-05)
    each_match(@protocols, [{:"$1", [], [:"$1"]}], fn {user_id, _, _} = row ->
      if gone?.(user_id), do: :ets.delete_object(@protocols, row)
    end)

    :ok
  end

  @doc """
  May a request WITH details go to this driver? Not to a page from before
  them (protocol < 6, open across the deploy): it can't show them while the
  rider's form says "the driver sees this" (owner, 2026-12-05 — round G4
  review). A page that said nothing is noted 0 and refused (an old page);
  an account with no note at all isn't (no false refusals).
  """
  def sees_details?(driver_id) do
    case protocol_of(driver_id) do
      v when is_integer(v) and v < 6 -> false
      _ -> true
    end
  end

  def open_request_of(rider_id) do
    case :ets.lookup(@requests, rider_id) do
      [{_, driver_id, ts}] -> %{driver_id: driver_id, ts: ts}
      [] -> nil
    end
  end

  def pending_for_driver(driver_id) do
    for {{^driver_id, rider_id}, _} <- :ets.match_object(@by_driver, {{driver_id, :_}, :_}),
        [{^rider_id, ^driver_id, ts}] <- [:ets.lookup(@requests, rider_id)] do
      %{
        rider_id: rider_id,
        ts: ts,
        spot: spot_of(rider_id, driver_id, ts),
        details: preview_of(rider_id, driver_id, ts),
        after_id: after_of(rider_id, driver_id, ts)
      }
    end
  end

  # THIS request's details (same rider, driver and time) — or nil
  defp details_of(rider_id, driver_id, ts) do
    case :ets.lookup(@details, {rider_id, driver_id, ts}) do
      [{_, details}] -> details
      _ -> nil
    end
  end

  defp preview_of(rider_id, driver_id, ts) do
    case details_of(rider_id, driver_id, ts) do
      nil -> nil
      d -> Hoodride.RequestDetails.preview(d)
    end
  end

  # the newest message id between them when THIS request was made — or nil
  defp after_of(rider_id, driver_id, ts) do
    case :ets.lookup(@after_ids, {rider_id, driver_id, ts}) do
      [{_, after_id}] -> after_id
      _ -> nil
    end
  end

  # the block sent with THIS request (same rider, driver and time), with its
  # age on the server's clock — or nil
  defp spot_of(rider_id, driver_id, ts) do
    case :ets.lookup(@spots, rider_id) do
      [{_, ^driver_id, ^ts, spot, at}] ->
        %{spot: spot, age_ms: max(System.monotonic_time(:millisecond) - at, 0)}

      _ ->
        nil
    end
  end

  def open_between?(a, b) do
    case :ets.lookup(@requests, a) do
      [{_, ^b, _}] ->
        true

      _ ->
        case :ets.lookup(@requests, b) do
          [{_, ^a, _}] -> true
          _ -> false
        end
    end
  end

  @doc """
  Sweeper repair for the per-driver index, in one pass when healthy.

  It walks the index rows, checking each one's rider has an open request
  to that driver (a one-field hash lookup). Riders are the request table's
  key, so passing rows map to distinct requests. If they all pass and the
  index holds exactly as many rows as there are requests, every request
  has its row and nothing else runs.

  Otherwise it re-adds missing rows and drops rows matching no open
  request once they're older than `ttl` — younger ones may belong to a
  create still in flight (index written, main row not yet). Reads in pages (Hoodride.ETS): nothing
  copies a whole table.
  """
  def heal_index(ttl) do
    import Hoodride.ETS, only: [each_match: 3, fold_match: 4]

    clean? =
      fold_match(@by_driver, [{{{:"$1", :"$2"}, :_}, [], [{{:"$1", :"$2"}}]}], true, fn
        {driver_id, rider_id}, ok ->
          ok and :ets.lookup_element(@requests, rider_id, 2, nil) == driver_id
      end)

    unless clean? and :ets.info(@by_driver, :size) == :ets.info(@requests, :size) do
      # (the repair log — Hoodride.Sweeper)
      Logger.warning("repair: request index ×1")

      each_match(@requests, [{:"$1", [], [:"$1"]}], fn {rider_id, driver_id, ts} ->
        unless :ets.member(@by_driver, {driver_id, rider_id}),
          do: :ets.insert(@by_driver, {{driver_id, rider_id}, ts})
      end)

      drop_stale_index(ttl)
    end

    # a block whose request is no longer open goes
    # (an Accept with the request out keeps it too — put back after a failed
    # start, the request stood with no block: round B2 review, 2026-12-04)
    each_match(@spots, [{:"$1", [], [:"$1"]}], fn {rider_id, driver_id, ts, _, _} = row ->
      unless held?(rider_id, driver_id, ts), do: :ets.delete_object(@spots, row)
    end)

    # …and its details (written just BEFORE their request: a young one may
    # still be saving — left, as its place among the messages is)
    details_cutoff = steady_s() - ttl

    # (a dead Accept's mark first: killed mid-way, its `after` never ran —
    # it kept a rider's leftovers for good: server-races review, 2026-12-04)
    each_match(@accepting, [{:"$1", [], [:"$1"]}], fn {_, {pid, _}} = row ->
      unless Process.alive?(pid), do: :ets.delete_object(@accepting, row)
    end)

    each_match(@details, [{:"$1", [], [:"$1"]}], fn {{rider_id, driver_id, ts}, _} = row ->
      unless ts > details_cutoff or held?(rider_id, driver_id, ts),
        do: :ets.delete_object(@details, row)
    end)

    # …and its place among the messages
    # (one young enough that its request may still stand is left: a create
    # still saving — written just BEFORE its request — or an Accept that took
    # the request out and will put it back: reviews, 2026-11-24/25)
    recent = steady_s() - ttl

    # (nor one whose rider has an Accept at work — the request taken out
    # while the ride starts, put back if that fails: requests have no timer
    # now, so an old one can be out for an Accept — review, 2026-12-04)
    each_match(@after_ids, [{:"$1", [], [:"$1"]}], fn {{rider_id, driver_id, ts}, _} = row ->
      unless ts > recent or held?(rider_id, driver_id, ts),
        do: :ets.delete_object(@after_ids, row)
    end)

    :ok
  end

  # a request's leftovers are still needed: its request stands, or a LIVE
  # Accept has it out. Read as announce/5 does — the request, then the
  # mark, then the request again: an Accept sets its mark BEFORE it takes
  # the request (so a take after the first read is seen as "at work"), and
  # a failed one puts the request back BEFORE it drops its mark (the third
  # read). Read mark-first, an Accept taking it in between was missed: the
  # details went and the ride started with no trip (server-races review,
  # 2026-12-04)
  defp held?(rider_id, driver_id, ts) do
    open? = fn -> match?([{_, ^driver_id, ^ts}], :ets.lookup(@requests, rider_id)) end

    open?.() or
      (
        hook(:heal_between)
        accepting?(rider_id) or open?.()
      )
  end

  defp drop_stale_index(ttl) do
    import Hoodride.ETS, only: [fold_match: 4]
    cutoff = steady_s() - ttl

    # the age test runs inside ETS: only rows old enough to be stale are
    # copied out and checked against the main table
    stale =
      fold_match(@by_driver, [{{:_, :"$1"}, [{:<, :"$1", cutoff}], [:"$_"]}], [], fn
        {{driver_id, rider_id}, _ts} = row, acc ->
          if match?([{_, ^driver_id, _}], :ets.lookup(@requests, rider_id)),
            do: acc,
            else: [row | acc]
      end)

    Enum.each(stale, &:ets.delete_object(@by_driver, &1))
  end

  @doc """
  No timer (owner, 2026-12-04): a request ends as a chat does. The sweeper
  ends those whose RIDER is gone past the presence grace (`gone?`, asked
  again just before each one ends: they may be back); a driver gone past it
  is reaped from the map, and that declines theirs. Both are told, as an
  expiry used to tell them.
  """
  def end_for_gone_riders(gone?) do
    Hoodride.ETS.each_match(@requests, [{:"$1", [], [:"$1"]}], fn {rider_id, _, _} = row ->
      if gone?.(rider_id), do: end_row(row)
    end)
  end

  @doc "Every rider with an open request (Hoodride.Approvals: round 54)."
  def rider_ids, do: :ets.select(@requests, [{:"$1", [], [{:element, 1, :"$1"}]}])

  @doc "Ends every request older than `seconds` (tests: a quick way to end them all)."
  def expire_older_than(seconds) do
    cutoff = steady_s() - seconds

    # the age test runs inside ETS: only requests that old are copied out
    Hoodride.ETS.each_match(
      @requests,
      [{{:_, :_, :"$1"}, [{:<, :"$1", cutoff}], [:"$_"]}],
      &end_row/1
    )
  end

  # exact-row delete: only THIS request ends, never a fresh re-request the
  # same rider made since the page was read
  defp end_row({rider_id, driver_id, ts} = row) do
    if :ets.select_delete(@requests, [{row, [], [true]}]) == 1 do
      consumed(rider_id, driver_id, ts)
      HoodrideWeb.Endpoint.broadcast("user:#{rider_id}", "request_expired", %{})

      # (which request: a rider back at once and asking again — a late
      # word must not end the new one: server-races review, 2026-12-04)
      HoodrideWeb.Endpoint.broadcast("user:#{driver_id}", "request_expired_driver", %{
        from_id: rider_id,
        req: req_of(ts)
      })
    end
  end

  defp steady_s, do: System.monotonic_time(:second)

  @doc """
  A request's time (the steady clock) as the wall clock's seconds — for
  anything sent out (/api/state). Its age is exact even across a jump.
  """
  def wall_ts(ts), do: System.system_time(:second) - (steady_s() - ts)

  @doc """
  A request's stamp as the apps see it (`req`: a Decline names it, the
  driver's app keys "seen" and "withdrawn" by it) — and back. The steady
  clock starts at the SAME value every boot, so its seconds alone came back
  after a restart: a driver's app that kept "withdrawn: X" ignored a new
  request X (review, 2026-11-25). Shifted by the wall clock at boot — fixed
  for the boot (a clock jump moves nothing; set by init_tables/0), new at
  the next.
  """
  def req_of(ts), do: ts + req_offset()
  def ts_of(req), do: req - req_offset()

  defp req_offset, do: :persistent_term.get({__MODULE__, :req_offset})
end
