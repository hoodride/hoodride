defmodule Hoodride.Reports do
  @moduledoc """
  Reports (admin batch 2 — owner, 2026-12-11): someone tells the admins
  about someone else — from that person's card or their chat. A reason
  from a short list (`reasons/0`), details optional (Limits.
  report_details_chars). How Mastodon, Discord and Instagram do it; under
  the EU's DSA it is the "notice" mechanism (art. 16) a hosting service
  offers.

    * one OPEN report per reporter per person (the database's partial
      unique index — a second waits until an admin has dealt with the
      first, so one angry person can't stack up reports);
    * Limits.reports_per_day a day per reporter (Hoodride.Throttle — a
      refused report costs nothing);
    * the admins see each reported person once, with how many DIFFERENT
      people reported them and each report (who sent it, why, when) —
      never chats or positions; they ban (Hoodride.Moderation — the
      person's open reports decided with the ban) or dismiss;
    * the reported person is never told (the ban's own reason, if one
      comes, is the admin's — "don't name who reported them");
    * decided reports are deleted Limits.report_keep_ms after
      (Hoodride.TokenPrune's daily pass); both accounts' deletion takes
      theirs with it.

  "Also block them" is the app's: Hoodride.Blocks, as its own Block.
  """
  import Ecto.Query
  alias Hoodride.{Admin, Limits, Repo, Throttle}
  alias Hoodride.Accounts.User

  @reasons ~w(harassment unsafe_driving scam fake_profile other)

  @doc "The reasons one can pick."
  def reasons, do: @reasons

  @doc """
  `reporter` reports `target` → :ok, or `{:error, :self | :reason |
  :details | :none | :exists | :rate_limited | :reports_off}` — nothing
  kept. `:reports_off`: an admin turned the reporter's reporting off
  (stop_reports/2).
  """
  def report(reporter, target, reason, details)
      when is_integer(reporter) and is_integer(target) do
    # (a pasted tab: a space; a form's \r\n: one \n — round 6)
    details =
      if is_binary(details),
        do:
          details
          |> String.replace(~r/\r\n?/, "\n")
          |> String.replace("\t", " ")
          # (format characters — Persian's joiners, emoji's, direction
          # marks: dropped, as a name's are; refused, "try again" never
          # worked — round 19)
          |> String.replace(~r/\p{Cf}/u, "")
          |> String.trim(),
        else: ""

    cond do
      reporter == target -> {:error, :self}
      reports_off?(reporter) -> {:error, :reports_off}
      reason not in @reasons -> {:error, :reason}
      String.length(details) > Limits.report_details_chars() -> {:error, :details}
      Regex.match?(~r/[^\P{Cc}\n]/u, details) -> {:error, :details}
      not Repo.exists?(from(u in User, where: u.id == ^target)) -> {:error, :none}
      true -> keep(reporter, target, reason, if(details == "", do: nil, else: details))
    end
  end

  def report(_reporter, _target, _reason, _details), do: {:error, :none}

  defp keep(reporter, target, reason, details) do
    case Throttle.take_report(reporter) do
      :ok ->
        {n, _} =
          insert_or_give_back(reporter, fn ->
            Repo.insert_all(
              "reports",
              [
                %{
                  reporter_id: reporter,
                  target_id: target,
                  reason: reason,
                  details: details,
                  at: System.os_time(:second),
                  # (whether each side was riding or driving, as sent:
                  # owner, 2026-12-12)
                  reporter_role: role(reporter),
                  target_role: role(target)
                }
              ],
              on_conflict: :nothing
            )
          end)

        if n == 1 do
          :ok
        else
          Throttle.give_back_report(reporter)
          {:error, :exists}
        end

      # (one already open on them — a resend whose answer was lost, say:
      # "already reported", which is true; the day's limit said instead
      # skipped the block asked for with it — round 15)
      {:deny, _} ->
        if open_on?(reporter, target), do: {:error, :exists}, else: {:error, :rate_limited}
    end
  end

  defp open_on?(reporter, target),
    do:
      Repo.exists?(
        from(r in "reports",
          where: r.reporter_id == ^reporter and r.target_id == ^target and is_nil(r.decided_at)
        )
      )

  # the database refusing: the day's count given back, then raised as
  # before (review round 2: it was spent with nothing kept)
  defp insert_or_give_back(reporter, insert) do
    insert.()
  rescue
    e ->
      Throttle.give_back_report(reporter)
      reraise e, __STACKTRACE__
  end

  @doc """
  The open reports, by reported person — the most people first:
  `%{target_id, name, photo, banned, reporters, reports: [%{reporter,
  reason, details, at}]}`. Every one, reports about the admin reading
  included (owner, 2026-12-12: "admins should be able to do anything" —
  the privacy page says admins see every report).
  """
  def open do
    Repo.all(
      from(r in "reports",
        join: t in User,
        on: t.id == r.target_id,
        join: by in User,
        on: by.id == r.reporter_id,
        where: is_nil(r.decided_at),
        order_by: [asc: r.at, asc: r.id],
        select: %{
          target_id: t.id,
          name: t.name,
          photo: t.photo,
          banned: not is_nil(t.banned_at),
          reporter: by.name,
          reporter_id: by.id,
          id: r.id,
          reason: r.reason,
          reporter_role: r.reporter_role,
          target_role: r.target_role,
          details: r.details,
          at: r.at
        }
      )
    )
    |> Enum.group_by(& &1.target_id)
    |> Enum.map(fn {tid, [first | _] = rs} ->
      %{
        target_id: tid,
        name: first.name,
        photo: first.photo,
        banned: first.banned,
        reporters: rs |> Enum.map(& &1.reporter_id) |> Enum.uniq() |> length(),
        # (the newest report shown — Dismiss decides up to it: round 65)
        upto: rs |> Enum.map(& &1.id) |> Enum.max(),
        reports:
          Enum.map(
            rs,
            &Map.take(&1, [:reporter, :reason, :details, :at, :reporter_role, :target_role])
          )
      }
    end)
    |> Enum.sort_by(&{-&1.reporters, hd(&1.reports).at})
  end

  @doc """
  Whether `user_id` was riding or driving now ("rider" | "driver"): in a
  ride, its role there; else a car on the map is driving, anyone else
  riding (owner, 2026-12-12 — shown on the admins' Reports).
  """
  def role(user_id) do
    case Hoodride.Rides.ride_id_of_user(user_id) do
      id when is_binary(id) ->
        # (in a ride its process can't answer — busy, or just ending:
        # unknown, never guessed from the map, where a driver in a ride
        # isn't — they were stored "rider": round 63)
        case Hoodride.Rides.get(id) do
          {:ok, %{driver: ^user_id}} -> "driver"
          {:ok, %{rider: ^user_id}} -> "rider"
          _ -> nil
        end

      _ ->
        if Hoodride.Geo.driver_on_map?(user_id), do: "driver", else: "rider"
    end
  end

  @doc "Has an admin turned `user_id`'s reporting off? (the database: refusing a report)"
  def reports_off?(user_id),
    do: Repo.exists?(from(u in User, where: u.id == ^user_id and not is_nil(u.reports_off_at)))

  # The accounts with reporting off, in memory too — for /api/state, read on
  # every load of the app, whose budget is ONE query for everyone it names
  # (HoodrideWeb.HotPathsTest): read once from the database (the first
  # look after start-up), then kept in step by stop_reports/allow_reports.
  # The database stays the word: a report itself is checked there.
  @off :reports_off

  @doc false
  def init_table,
    do: Hoodride.ETS.new(@off, [:named_table, :public, :set, read_concurrency: true])

  @doc "As reports_off?/1, from memory — the app's state (round 63)."
  def reports_off_now?(user_id) do
    unless :ets.member(@off, :loaded), do: load_off()
    :ets.member(@off, user_id)
  rescue
    # (the database busy at the first look after a start: "not off" for now
    # — never a crash page for /api/state; a report itself is still checked
    # in the database, and the next look reads again: round 63)
    e -> if Repo.down?(e), do: false, else: reraise(e, __STACKTRACE__)
  end

  # (the fill and the switch's memory step take turns — one lock: a switch
  # committed while a fill read the database landed BEFORE the fill wrote
  # its older list, and memory said "off" until a restart. Cache-aside's
  # stale fill — Facebook's memcache, NSDI 2013 §3.2.1: round 63)
  defp load_off do
    off_lock(fn ->
      unless :ets.member(@off, :loaded) do
        ids = Repo.all(from(u in User, where: not is_nil(u.reports_off_at), select: u.id))
        if hook = Application.get_env(:hoodride, :reports_off_fill_hook), do: hook.()
        :ets.insert(@off, Enum.map(ids, &{&1}))
        :ets.insert(@off, {:loaded})
      end
    end)
  end

  defp off_lock(fun), do: :global.trans({{__MODULE__, :off}, self()}, fun, [node()])

  @doc false
  # a switch's memory step: what the database says NOW, under the lock — two
  # admins at once committed in one order and stepped memory in the other
  # (memory "off", the database "on": round 63). The database busy: memory
  # forgotten, read again at the next look
  def sync_off(user_id, committed \\ nil) do
    off_lock(fn ->
      try do
        if hook = Application.get_env(:hoodride, :reports_off_sync_hook), do: hook.()
        off = reports_off?(user_id)
        if off, do: :ets.insert(@off, {user_id}), else: :ets.delete(@off, user_id)
        # (the app open meanwhile told at once — "off" said on tap after it
        # was turned back on, until a reload: round 63)
        HoodrideWeb.Endpoint.broadcast("user:#{user_id}", "reports_off", %{off: off})
      rescue
        # (busy: memory forgotten, read again at the next look — and the
        # app told all the same, as the switch committed: it kept "off"
        # after "Allow reports again", untrue, until a reload — round 64.
        # Inside the lock: a fill under way wrote its list after this
        # forgot it, memory marked loaded but empty — round 65)
        e ->
          if Repo.down?(e) do
            forget_off()

            if is_boolean(committed),
              do:
                HoodrideWeb.Endpoint.broadcast("user:#{user_id}", "reports_off", %{off: committed})
          else
            reraise(e, __STACKTRACE__)
          end
      end
    end)
  end

  @doc false
  # tests: forgotten — the next look reads the database again
  def forget_off, do: :ets.delete_all_objects(@off)

  @doc """
  An admin (`by`) turns `user_id`'s reporting off → :ok (recorded), or
  :none (no such account, or off already). Their reports already sent
  stay for an admin to decide (owner, 2026-12-12: "this person can't
  report anymore… can report again when allowed"; the EU DSA's article 23:
  suspend the notices of someone who often sends unfounded ones).
  """
  def stop_reports(user_id, by) when is_integer(user_id) and is_binary(by),
    do: set_reports_off(user_id, by, System.os_time(:second), "reports_off")

  @doc "…and on again → :ok (recorded), or :none (no such account, or on already)."
  def allow_reports(user_id, by) when is_integer(user_id) and is_binary(by),
    do: set_reports_off(user_id, by, nil, "reports_on")

  # (the change and its record: one transaction — never one without the other)
  defp set_reports_off(user_id, by, at, action) do
    {:ok, result} =
      Repo.transaction(fn ->
        q = from(u in User, where: u.id == ^user_id)

        q =
          if at,
            do: where(q, [u], is_nil(u.reports_off_at)),
            else: where(q, [u], not is_nil(u.reports_off_at))

        case Repo.update_all(q, set: [reports_off_at: at]) do
          {1, _} ->
            Admin.record!(by, action, identity(user_id))
            :ok

          _ ->
            :none
        end
      end)

    # (memory in step once committed — never ahead of the database)
    if result == :ok, do: sync_off(user_id, at != nil)

    result
  end

  @doc "The open reports' ids, in order (HoodrideWeb.AdminLists' marker)."
  def open_ids,
    do: Repo.all(from(r in "reports", where: is_nil(r.decided_at), order_by: r.id, select: r.id))

  @doc "How many people have open reports (the admin menu's badge)."
  def waiting_count do
    Repo.one(
      from(r in "reports", where: is_nil(r.decided_at), select: count(r.target_id, :distinct))
    )
  end

  @doc """
  Dismisses `target`'s open reports, `by` an admin → `:ok` (recorded), or
  `:none` when nothing was open (dismissed meanwhile, or never reported).
  """
  # (dismissed and recorded in one transaction: never one without the
  # other — review round 2)
  # (`upto`: the newest report the admin's page showed — a report sent after
  # it stays open; a safety report was dismissed unseen with the rest. As
  # Unban's ban_at: an old page never decides something newer — round 65.
  # nil: a page from before this, every open one)
  def dismiss(target, by, upto \\ nil) when is_integer(target) and is_binary(by) do
    {:ok, result} =
      Repo.transaction(fn ->
        if decide(target, "dismissed", by, upto) > 0 do
          Admin.record!(by, "dismiss_reports", identity(target))
          :ok
        else
          :none
        end
      end)

    result
  end

  @doc false
  # (Hoodride.Moderation.ban/3: banned — the person's open reports decided)
  def decide(target, decision, by, upto \\ nil) do
    q = from(r in "reports", where: r.target_id == ^target and is_nil(r.decided_at))
    q = if is_integer(upto), do: where(q, [r], r.id <= ^upto), else: q

    {n, _} =
      q
      |> Repo.update_all(
        set: [decided_at: System.os_time(:second), decision: decision, decided_by: by]
      )

    n
  end

  defp identity(user_id) do
    case Repo.get(User, user_id) do
      %User{provider: p, provider_id: id} -> "#{p}:#{id}"
      _ -> nil
    end
  end

  @doc """
  Deletes reports decided more than Limits.report_keep_ms before `now`
  (seconds) → how many. Open ones: never.
  """
  def prune(now \\ System.os_time(:second)) do
    before = now - div(Limits.report_keep_ms(), 1000)
    {n, _} = Repo.delete_all(from(r in "reports", where: r.decided_at < ^before))
    n
  end
end
