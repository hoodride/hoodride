defmodule Hoodride.Approvals do
  @moduledoc """
  Approvals (admin batch 2 — owner, 2026-12-11): the admin's setting —
  "off" (anyone may ride and drive, as before), "drivers" (driving needs
  an admin's OK), "everyone" (using the app at all does) — Mastodon's
  "approval required" sign-up mode. Turned on, EVERY account needs it,
  those made before too (owner: no grandfathering); admins always count as
  approved (an admin can't lock themselves out).

  On the account (users): `applied_at` (asked — opening the app with
  Everyone on, or "Apply to be a driver"), `approved_at`/`approved_by`,
  `rejected_at`/`reject_reason` (the reason optional, shown to them).
  Turned down: no appeal (as Mastodon servers); an admin can still approve
  them later from People. Every decision and setting change is recorded
  (Hoodride.Admin.record!/4).

  Where it's checked: going online as a driver (Accounts.ready_to_drive?,
  the row it reads anyway); with Everyone, the app's state and its
  connection pass (AuthController — HoodrideWeb.BannedGate keeps a session
  told "waiting" to its screen). Changing the setting takes effect at once
  for those it stops: their connections closed (a ride in progress
  finishes first — the owner's "never cut a ride"); they come back to the
  waiting screen or, as drivers, to "Apply to be a driver".
  """
  import Ecto.Query
  alias Hoodride.{Accounts, Admin, Limits, Repo}
  alias Hoodride.Accounts.User

  @modes ~w(off drivers everyone)

  @doc "The setting: \"off\" | \"drivers\" | \"everyone\"."
  def mode do
    case Admin.setting("approval") do
      m when m in @modes -> m
      _ -> "off"
    end
  end

  @doc """
  Sets it, `by` an admin → :ok | {:error, :mode}. Recorded; those it stops
  are taken off at once (their connections closed — not mid-ride).
  """
  def set_mode(mode, by) when mode in @modes and is_binary(by) do
    :ok = save_mode(mode, by)
    # (saved: taking people off now is its own step — failing (the
    # database not answering), the setting still stands and is said so;
    # they're checked at their next reconnect: round 11)
    if mode != "off", do: stop_now()
    :ok
  end

  def set_mode(_mode, _by), do: {:error, :mode}

  # (the setting, its generation and its record: all or none — round 10)
  defp save_mode(mode, by) do
    {:ok, _} =
      Repo.transaction(fn ->
        # (the write lock first, then what was on — the database's: another
        # admin's save just before may not be in memory yet. SQLite's own
        # advice for read-then-write: BEGIN IMMEDIATE — a first write takes
        # the same lock)
        Repo.update_all(from(s in "settings", where: s.key == "approval"), set: [key: "approval"])
        _ = Admin.reload_settings()
        before = mode()
        :ok = Admin.put_setting("approval", mode)
        if before != mode, do: everyone_changed(before, mode)
        bump_epoch()
        Admin.record!(by, "approval_mode", nil, mode)
      end)

    :ok
  rescue
    e ->
      Admin.reload_settings()
      reraise e, __STACKTRACE__
  end

  # Everyone turned on: since when. Turned off: whoever asked since then,
  # undecided, did so only by opening the app (waiting_answer) — out of the
  # queue, or with Drivers only they'd stand in it as if they had asked to
  # drive (owner, 2026-12-31). They ask again by opening the app, were
  # Everyone turned on again; asked before it was on: to drive, kept.
  defp everyone_changed(_, "everyone"),
    do: Admin.put_setting("approval_everyone_at", Integer.to_string(System.os_time(:second)))

  defp everyone_changed("everyone", _) do
    since =
      case Admin.setting("approval_everyone_at") do
        nil -> everyone_since()
        at -> String.to_integer(at)
      end

    # (not known: nobody taken out on a guess) — and not only those waiting:
    # someone approved, banned or an admin now would stand in the queue once
    # that's undone; turned down, once approved and that taken back (they're
    # told why all the same: rejected_at). One pass over the accounts, only
    # as Everyone is left
    if since do
      from(u in User, where: u.applied_at >= ^since)
      |> Repo.update_all(set: [applied_at: nil])
    end

    Admin.delete_setting("approval_everyone_at")
  end

  defp everyone_changed(_, _), do: :ok

  # turned on before its time was kept (an older version, updated since):
  # from the activity log — the first "everyone" after the last other mode
  defp everyone_since do
    modes = from(a in "admin_actions", where: a.action == "approval_mode")
    other = Repo.one(from(a in modes, where: a.note != "everyone", select: max(a.id))) || 0
    Repo.one(from(a in modes, where: a.id > ^other, select: min(a.at)))
  end

  defp stop_now do
    stop_unapproved()
  rescue
    e ->
      if Repo.down?(e) do
        require Logger
        Logger.warning("approvals: not everyone stopped now (#{Exception.message(e)})")
      else
        reraise e, __STACKTRACE__
      end
  end

  # everyone connected now that the new setting stops: told to reconnect —
  # the connection pass (Everyone) or going online (Drivers only) checks
  # them again. A ride in progress: left alone (its connection too).
  # (…and everyone NOT connected who still has something out: a car, a ✋,
  # a request, or the grace — a phone locked a moment ago keeps them 5 min,
  # and the ✋ could still be taken: round 54; and a connection holding the
  # map's channel alone — its own left: the live map and drivers' names
  # kept. Both channels' lists, as a ban's close_connections: round 55;
  # and EVERY open connection, a channel held or not — all left, it could
  # join again later: SocketStamps, one per admitted socket for as long as
  # it lives — the complete list of live connections: round 56)
  defp stop_unapproved do
    ids =
      (Registry.select(Hoodride.SocketStamps, [{{:"$1", :_, :_}, [], [:"$1"]}]) ++
         Registry.select(Hoodride.UserChannels, [{{:"$1", :_, :_}, [], [:"$1"]}]) ++
         Registry.select(Hoodride.WorldChannels, [{{:"$1", :_, :_}, [], [:"$1"]}]) ++
         Hoodride.Geo.out_ids() ++ Hoodride.Requests.rider_ids())
      |> Enum.uniq()

    unless ids == [] do
      users = Repo.all(from(u in User, where: u.id in ^ids))

      for u <- users, not approved?(u), do: stop(u.id)
    end

    :ok
  end

  @doc """
  A ride over (Hoodride.Rides): its people stopped now if the setting
  stops them — skipped while the ride went on (the owner's "never cut a
  ride"; review round 1). Everyone: both; Drivers only: the driver alone —
  a rider may ride unapproved (review round 2). Off its own process: the
  ride's end never waits on the database.
  """
  def after_ride(rider_id, driver_id) do
    ids =
      case mode() do
        "everyone" -> [rider_id, driver_id]
        "drivers" -> [driver_id]
        _ -> []
      end

    unless ids == [] do
      Task.Supervisor.start_child(Hoodride.Rides.Lookups, fn ->
        for u <- Repo.all(from(u in User, where: u.id in ^ids)), not approved?(u), do: stop(u.id)
      end)
    end

    :ok
  end

  @doc """
  An admin removed (the panel — Hoodride.Admin.remove_admin/2): approvals
  on and not approved on the account — stopped now, as anyone the setting
  stops (round 3). → :ok
  """
  def after_admin_removed(identity) when is_binary(identity) do
    with mode when mode != "off" <- mode(),
         [p, id] <- String.split(identity, ":", parts: 2),
         %User{} = u <- Repo.get_by(User, provider: p, provider_id: id),
         false <- approved?(u) do
      stop(u.id)
    end

    :ok
  end

  # off the map and told to reconnect — not mid-ride (the owner's "never
  # cut a ride")
  # (Everyone: riding stops too — the ✋ down and a waiting request
  # withdrawn at once, the driver told; they stayed until the sweeper's
  # grace ran out: review round 2)
  # (Drivers only too, riders included: the disconnect is how a connected
  # app hears of the setting — it reloads where driving stands, so Drive
  # offers "Apply" instead of switching; they reconnect at once. Kept on
  # purpose — review round 3's "riders disconnected" is that.)
  defp stop(user_id) do
    if Hoodride.Rides.ride_id_of_user(user_id) == nil do
      Hoodride.Geo.driver_offline(user_id)

      if mode() == "everyone" do
        Hoodride.Geo.hand_down(user_id)
        Hoodride.Requests.cancel(user_id)
      end

      HoodrideWeb.UserSocket.cut_off(user_id)
    end
  end

  @doc """
  The checks' generation: a connection pass's "approved" note in a session
  holds for this one only — a new setting, or someone turned down, starts
  the next (AuthController.socket_token: no database read per connect for
  an approved account, read again once after a change).
  """
  def epoch, do: Admin.setting("approval_epoch", "0")

  defp bump_epoch,
    do:
      Admin.put_setting(
        "approval_epoch",
        # (a time — a counter from start-up began again at each restart,
        # and an old session's note matched again: round 3 — and a count,
        # the clock's own steps being as coarse as a millisecond: two
        # changes in one gave the same generation: round 4)
        "#{System.os_time(:nanosecond)}-#{System.unique_integer([:positive, :monotonic])}"
      )

  @doc """
  Approved by an admin (on the account) — not merely an admin: a session
  notes only this, so a removed admin is checked again (round 3).
  """
  def approved_on_account?(%{approved_at: at}), do: is_integer(at)
  def approved_on_account?(_), do: false

  @doc "Approved — or an admin (always)."
  def approved?(%{approved_at: at}) when is_integer(at), do: true
  def approved?(%{provider: p, provider_id: id}), do: Admin.admin?("#{p}:#{id}")
  def approved?(_), do: false

  @doc "May this account use the app (not \"everyone\", or approved)?"
  def may_use?(user), do: mode() != "everyone" or approved?(user)

  @doc "May this account drive (\"off\", or approved)?"
  def may_drive?(user), do: mode() == "off" or approved?(user)

  @doc """
  Where this account stands: `{:approved, nil}`, `{:waiting, nil}` (asked),
  `{:rejected, reason | nil}`, `{:none, nil}` (not asked yet).
  """
  def status(user) do
    cond do
      approved?(user) -> {:approved, nil}
      is_integer(user.rejected_at) -> {:rejected, user.reject_reason}
      is_integer(user.applied_at) -> {:waiting, nil}
      true -> {:none, nil}
    end
  end

  @doc "Asks for approval (once — asking again changes nothing) → :ok."
  def apply(user_id) do
    from(u in User, where: u.id == ^user_id and is_nil(u.applied_at))
    |> Repo.update_all(set: [applied_at: System.os_time(:second)])

    :ok
  end

  @doc """
  Opening the app with Everyone on asks by itself → :ok, or :off — no longer
  on (turned off since the caller looked): nothing asked. Asked first, the
  setting looked at after, in one transaction: SQLite writes one at a time,
  so the setting's own save is wholly before this or wholly after — and then
  takes it out itself (everyone_changed/2).
  """
  def apply_opening(user_id) do
    {_, answer} =
      Repo.transaction(fn ->
        __MODULE__.apply(user_id)
        if mode() == "everyone", do: :ok, else: Repo.rollback(:off)
      end)

    answer
  end

  @doc """
  Approves `user_id` (asked or not; turned down before too) → :ok | :none |
  :rejected | :already (approved already — another admin's, meanwhile). `seen:` the decision count (`decision_version`) the admin's
  page showed: turned down now by a decision the page didn't see (another
  admin's, meanwhile) refuses it, `:rejected`, nothing changed (cleanup
  batch — Fowler's optimistic offline lock, Rails' lock_version, HTTP's
  If-Match). `:none` (a value no page draws): nothing changes. Not given:
  unchecked.
  """
  def approve(user_id, by, opts \\ []) when is_binary(by) do
    now = System.os_time(:second)
    # (review round N5 — GDPR's data minimisation) the turn-down kept only
    # where an Undo is offered (the Approvals list); People's Approve offers
    # none: nothing kept
    keep = Keyword.get(opts, :undo, true)
    seen = Keyword.fetch(opts, :seen)

    {:ok, result} =
      Repo.transaction(fn ->
        # (when they asked kept — an undo puts them back where they were
        # in the queue, never at its end: round B3; and never made up for
        # someone who didn't ask, approved from People — an undo leaves
        # them as before, not "asked": round B5)
        # (only someone not approved yet — a stale page's Approve of a person
        # another admin approved meanwhile changes nothing, and so offers no
        # Undo that would take THAT approval back: round B4, Fowler's
        # optimistic offline lock)
        case from(u in User,
               where: u.id == ^user_id and is_nil(u.approved_at),
               update: [
                 set: [
                   approved_at: ^now,
                   approved_by: ^by,
                   rejected_at: nil,
                   reject_reason: nil,
                   applied_at: u.applied_at
                 ],
                 inc: [decision_version: 1]
               ]
             )
             # (a turn-down before it, kept for its Undo: next batch, owner OK
             # 2026-12-20 — only where one is offered; SQL reads it from the
             # row before this update)
             |> then(fn q ->
               if keep,
                 do:
                   update(q, [u],
                     set: [undo_rejected_at: u.rejected_at, undo_reject_reason: u.reject_reason]
                   ),
                 else: update(q, [u], set: [undo_rejected_at: nil, undo_reject_reason: nil])
             end)
             |> then(fn q ->
               case seen do
                 # (round C1 — a conflict only when the same thing changed,
                 # Hibernate/OpenEdge: not turned down now, or the very
                 # decision the page saw — its count, Rails' lock_version:
                 # two turn-downs in one second told apart, cleanup batch)
                 {:ok, v} when is_integer(v) ->
                   where(q, [u], is_nil(u.rejected_at) or u.decision_version == ^v)

                 # (a 'seen' no turn-down can have: nothing matches)
                 {:ok, :none} ->
                   where(q, false)

                 :error ->
                   q
               end
             end)
             |> Repo.update_all([]) do
          {1, _} ->
            Admin.record!(by, "approve", target(user_id))
            :ok

          _ ->
            now_row =
              Repo.one(
                from(u in User,
                  where: u.id == ^user_id,
                  select: {not is_nil(u.approved_at), not is_nil(u.rejected_at)}
                )
              )

            cond do
              # (cleanup batch — another admin approved them first: said as
              # the state it is, "Already approved.", never silence)
              match?({true, _}, now_row) ->
                :already

              # (still not approved, yet not changed: a turn-down now that the
              # page didn't see — said only when it IS turned down: facts,
              # not reasons, round C1; a value no page draws — `:none` — saw
              # nothing: never "meanwhile", round C2)
              match?({false, true}, now_row) and match?({:ok, v} when v != :none, seen) ->
                :rejected

              true ->
                :none
            end
        end
      end)

    result
  end

  @doc """
  An approval taken back (owner, 2026-12-19 — Approve is one tap, so it
  has an undo: NN/g, Gmail): the account waiting again, in its own place
  in the queue (when it asked kept); stopped at once where approvals are on, as Reject does. Only an
  account an admin approved (an admin counts as approved without it) →
  :ok | :none.
  """
  def take_back(user_id, by, opts \\ []) when is_binary(by) do
    # (round B6) the greyed row's Undo: only the very approval it was
    # offered for — this admin's, its stamp unchanged — however late; never
    # another admin's, never one made again since (Fowler's optimistic
    # offline lock: what was seen, compared with what is; Flutter/Material
    # 3: an action's message stays until acted on — no clock). People's
    # "Take back approval": any.
    undo = opts[:undo] == true
    at = opts[:at]

    {:ok, result} =
      Repo.transaction(fn ->
        # (as it was before — Gmail's undo: when they asked, as approving
        # kept it, their place in the queue; never asked: still not — round
        # B5)
        q = from(u in User, where: u.id == ^user_id and not is_nil(u.approved_at))

        q =
          cond do
            undo and is_integer(at) ->
              from(u in q, where: u.approved_by == ^by and u.approved_at == ^at)

            # (an Undo without its stamp: nothing)
            undo ->
              from(u in q, where: false)

            true ->
              q
          end

        # (next batch, owner OK 2026-12-20) the greyed row's Undo: as it was
        # before the approval — turned down again, with its reason, if it
        # was; People's Take back approval is a new decision: waiting
        case from(u in q,
               update: [
                 set: [
                   approved_at: nil,
                   approved_by: nil,
                   undo_rejected_at: nil,
                   undo_reject_reason: nil,
                   applied_at: u.applied_at
                 ],
                 inc: [decision_version: 1]
               ]
             )
             # (SQL reads every SET's values from the row before it: the
             # kept turn-down restored as it's cleared)
             |> then(fn uq ->
               if undo,
                 do:
                   update(uq, [u],
                     set: [rejected_at: u.undo_rejected_at, reject_reason: u.undo_reject_reason]
                   ),
                 else: uq
             end)
             # (the turn-down as it is now — an Undo's, brought back — and its
             # reason, if it had one: SQLite's RETURNING gives the row after)
             |> select([u], {u.rejected_at, u.reject_reason})
             |> Repo.update_all([]) do
          {1, [{rejected_at, reason}]} ->
            # (review round N2 — OWASP's logging: what was done) an Undo that
            # brought a turn-down back is logged as that — rejected, with its
            # reason if it had one (round N3: a reason is optional) — never
            # only "approval taken back"
            if undo and is_integer(rejected_at),
              do: Admin.record!(by, "reject", target(user_id), reason),
              else: Admin.record!(by, "take_back", target(user_id))

            bump_epoch()
            :ok

          _ ->
            :none
        end
      end)

    if result == :ok and mode() != "off" and not admin_account?(user_id), do: stop(user_id)
    result
  end

  # (round B4: an admin counts as approved without an approval — never
  # stopped by losing one; OWASP: checked on the server, not only hidden
  # in the page)
  defp admin_account?(user_id) do
    case Accounts.get_user(user_id) do
      %User{provider: p, provider_id: id} -> Admin.admin?("#{p}:#{id}")
      _ -> false
    end
  end

  @doc """
  Turns `user_id` down, `reason` optional (nil or blank: none) → :ok |
  :none | {:error, :reason} (too long) | {:error, :text} (a control
  character). Recorded.
  """
  def reject(user_id, reason, by) when is_binary(by) do
    # (a form's \r\n: one \n — round 5)
    reason =
      if is_binary(reason),
        do:
          reason
          |> String.replace(~r/\r\n?/, "\n")
          # (a pasted tab: a space — round 6)
          |> String.replace("\t", " ")
          # (format characters — Persian's joiners, emoji's, direction
          # marks: dropped, as a name's are — round 19)
          |> String.replace(~r/\p{Cf}/u, "")
          |> String.trim(),
        else: ""

    cond do
      String.length(reason) > Limits.reject_reason_chars() ->
        {:error, :reason}

      # (a control character: its own answer — "too long" for a short
      # reason misled: round 40)
      Regex.match?(~r/[^\P{Cc}\n]/u, reason) ->
        {:error, :text}

      true ->
        reason = if reason == "", do: nil, else: reason
        now = System.os_time(:second)

        {:ok, result} =
          Repo.transaction(fn ->
            case from(u in User, where: u.id == ^user_id)
                 |> Repo.update_all(
                   set: [
                     rejected_at: now,
                     reject_reason: reason,
                     approved_at: nil,
                     approved_by: nil,
                     # (a new decision: no older turn-down kept for an Undo)
                     undo_rejected_at: nil,
                     undo_reject_reason: nil
                   ],
                   inc: [decision_version: 1]
                 ) do
              {1, _} ->
                Admin.record!(by, "reject", target(user_id), reason)
                bump_epoch()
                :ok

              _ ->
                :none
            end
          end)

        # approved before and connected: stopped at once, as turning the
        # setting on does (review round 1) — never an admin (round B4)
        if result == :ok and mode() != "off" and not admin_account?(user_id), do: stop(user_id)
        result
    end
  end

  defp target(user_id) do
    case Accounts.get_user(user_id) do
      %User{provider: p, provider_id: id} -> "#{p}:#{id}"
      _ -> nil
    end
  end

  @doc """
  The queue: asked, not decided, not banned — oldest first:
  `%{id, name, photo, joined, applied_at}`.
  """
  # (an admin who had asked: approved as one — left out; turning them down
  # disconnected an admin: round 16)
  def waiting, do: Repo.all(waiting_query())

  @doc """
  The Approvals page's batch (owner, 2026-12-19): `n` of the queue, oldest
  first, after `last` (`{applied_at, id}` — the batch before's last; nil:
  the start) → `{people, next}`, `next` nil when none are left.
  """
  def waiting_page(last, n) when is_integer(n) and n > 0 do
    q = waiting_query() |> limit(^(n + 1))

    q =
      case last do
        {at, id} when is_integer(at) and is_integer(id) ->
          # (as a pair: Moderation.people_page/4)
          where(q, [u], fragment("(?, ?) > (?, ?)", u.applied_at, u.id, ^at, ^id))

        _ ->
          q
      end

    rows = Repo.all(q)
    page = Enum.take(rows, n)
    {page, if(length(rows) > n, do: page |> List.last() |> then(&{&1.applied_at, &1.id}))}
  end

  defp waiting_query do
    from(u in waiting_users(),
      order_by: [asc: u.applied_at, asc: u.id],
      select: %{
        id: u.id,
        name: u.name,
        photo: u.photo,
        joined: u.inserted_at,
        applied_at: u.applied_at,
        # (the decision count its Approve was seen with: cleanup batch)
        decision_version: u.decision_version
      }
    )
  end

  # who waits: read from the index of only them (users_waiting). SQLite uses
  # it for "applied_at IS NOT NULL" written so — not for Ecto's own
  # not is_nil, "NOT (applied_at IS NULL)" (AdminScansTest)
  defp waiting_users do
    from(u in User,
      where:
        fragment("? IS NOT NULL", u.applied_at) and is_nil(u.approved_at) and
          is_nil(u.rejected_at) and is_nil(u.banned_at) and
          fragment(
            "NOT EXISTS (SELECT 1 FROM admins a WHERE a.identity = ? || ':' || ?)",
            u.provider,
            u.provider_id
          )
    )
  end

  @doc "The waiting accounts' ids, in order (HoodrideWeb.AdminLists' marker)."
  def waiting_ids, do: Enum.map(waiting(), & &1.id)

  @doc "How many wait (the admin menu's badge)."
  def waiting_count, do: Repo.one(from(u in waiting_users(), select: count()))
end
