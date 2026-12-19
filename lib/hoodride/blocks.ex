defmodule Hoodride.Blocks do
  @moduledoc """
  Blocks (owner, 2026-11-15). Ann blocks Bob: EITHER WAY the two don't see
  each other on the map and can't message or ask each other for a ride;
  their chat, any request between them and a ride together end (the block
  itself: HoodrideWeb.UserChannel). Bob isn't told — every refusal is the
  ordinary "can't reach them".

  THE DATABASE IS THE RECORD (`blocks`): a block survives a restart, until
  the one who blocked unblocks, or either account is deleted (the
  database's cascade). Only who and when.

  WITHOUT ROWID (owner, 2026-11-22; built 2026-12-01 — migration
  20261202030507): (blocker_id, blocked_id) is the primary key, no `id` —
  one copy of each pair, not two (table + unique index). SQLite's own
  advice (sqlite.org/withoutrowid.html): it suits a two-column key with
  small rows. Measured on a scratch copy, 1,000,000 fake blocks: 76.6 →
  51.5 bytes a block (−33%); "did A block B?" and adding a block the same;
  the Blocked list and "who blocked me" ~2x faster. Nothing uses a row
  number (every read, insert and delete goes by the two ids; the Blocked
  list's pages break ties by the blocked id). The migration copies the
  rows into the new table and rebuilds the `blocked_id` index
  (Hoodride.BlocksWithoutRowidTest: every block and the newest-first order
  come through the copy).

  MEMORY HOLDS THE BLOCKS OF PEOPLE IN USE — "cache-aside": a person's OWN
  list (whom they blocked, ≤ `Limits.blocks_per_person`) is read from the
  database the first time it's needed and dropped once they're GONE by the app's own
  presence (the Sweeper): not connected, past the grace a leaver gets
  (`Limits.presence_grace_ms` — the one their car, ✋ and chats get), and
  in no ride or request. A person who comes back is read again. Checked on every map update a viewer receives, so it must be a
  memory lookup; but memory grows with who's in use, not with every block
  ever made. A person NOT in memory is never "not blocked": their list is
  read first.

  PACKED, OWN LISTS ONLY (owner, 2026-11-27 — feature #4a): one row per
  person, `{user_id, <<blocked ids, sorted, 8 bytes each>>}`, looked up by
  binary search. "Did either block the other?" is "b in a's list, or a in
  b's" — both are in use whenever it's asked (each loaded first). Memory no
  longer holds the rows naming someone: 5,000 accounts blocking one person
  cost her nothing (each carries its own list, while it's in use). Bound:
  people in use × the 200 cap — about 1.6 KB each at the cap, nothing for
  most (they block nobody). One row, written and read whole: a check never
  sees half a person. The database unable to answer: blocked (closed, not open) —
  for that moment nobody unknown is shown or reached.

  Every change takes both people's locks (as Hoodride.SessionTokens): the
  database first, then memory. A load takes the person's lock too, so a
  block can't slip in between a load's database read and its memory write
  (BlocksTest "a load and a block at the same moment").

  At most `Limits.blocks_per_person` blocked people each; at most
  `Limits.block_actions_per_day` blocks or unblocks a day, together
  (Hoodride.Throttle) — a refusal costs nothing.
  """
  import Ecto.Query
  require Logger

  alias Hoodride.{Repo, Throttle}

  # {user_id, packed}: this person's OWN blocks in memory — the ids they
  # blocked, sorted, 8 bytes each (pack/1); a row with <<>>: blocks nobody.
  # Only people AROUND are kept (Hoodride.Presence.around?): a check reads
  # the OTHER person's list too, and kept it for anyone — 1,000 made-up ids
  # messaged left a row each (self-review, 2026-11-29: memory an attacker
  # drives). Someone not around is read for that check alone
  @loaded :block_loaded
  @cap Hoodride.Limits.blocks_per_person()

  def init_table do
    # (one call per table: Hoodride.EtsTablesTest counts them)
    Hoodride.ETS.new(@loaded, [:named_table, :public, :set, read_concurrency: true])
    :ok
  end

  # ---------- the check (every map update, message, request) ----------

  @doc "Did either block the other? Never false for someone not in memory: read first."
  def blocked?(a, b) when a == b, do: false

  def blocked?(a, b), do: check(a, b) != false

  @doc """
  The same, telling the database being unable to answer apart: `true`,
  `false`, or `:unknown` (treated as blocked; the map channel tries again
  and sends what it held back — HoodrideWeb.WorldChannel).
  """
  def check(a, b) when a == b, do: false

  def check(a, b) when is_integer(a) and is_integer(b), do: check_loaded(a, b, 3)
  def check(_a, _b), do: false

  # `a` (the one asking — around: they're connected) loaded; `b`'s list from
  # memory, or loaded if they're around, else read for this check alone. Each
  # row whole, in one step. One dropped between its load and its read (the
  # Sweeper): again; three times running (never seen): :unknown — treated as
  # blocked
  defp check_loaded(_a, _b, 0), do: :unknown

  defp check_loaded(a, b, tries) do
    with :ok <- ensure(a), {:ok, lb} <- other_list(b) do
      # (tests: a pause between "loaded" and the read)
      hook(:checked)

      case own(a) do
        la when is_binary(la) and is_binary(lb) ->
          blocked = has?(la, b) or has?(lb, a)
          # (tests: a pause after the read)
          hook(:read_done)
          blocked

        _ ->
          check_loaded(a, b, tries - 1)
      end
    else
      :unavailable -> :unknown
    end
  end

  # the other person's list: in memory; or loaded (kept) if they're around;
  # or read once, not kept — {:ok, packed}, nil (dropped meanwhile: again),
  # or :unavailable (the database)
  defp other_list(b) do
    cond do
      loaded?(b) ->
        {:ok, own(b)}

      Hoodride.Presence.around?(b) ->
        with :ok <- load(b), do: {:ok, own(b)}

      true ->
        read_once(b)
    end
  end

  defp read_once(user_id) do
    hook(:read)
    {:ok, pack(own_ids(user_id))}
  rescue
    e ->
      if Repo.down?(e) do
        Logger.warning(
          "blocks: couldn't read someone's from the database — treated as blocked for now"
        )

        :unavailable
      else
        reraise(e, __STACKTRACE__)
      end
  end

  # this person's packed list in memory, or nil: not loaded
  defp own(user_id) do
    case :ets.lookup(@loaded, user_id) do
      [{_, list}] -> list
      _ -> nil
    end
  end

  @doc """
  From memory ONLY (no database read): a block between them that's already
  known — for a last look right after `check/2` loaded `a` (a message's
  write: Hoodride.Chat.send_message). A block saved since is in memory: it's
  written there for anyone loaded (do_block). Not loaded: false.
  """
  def known_blocked?(a, b) when a == b, do: false
  def known_blocked?(a, b), do: has?(own(a) || <<>>, b) or has?(own(b) || <<>>, a)

  @doc "This person's blocks into memory now (a map joining): `:ok` or `:unavailable`."
  def preload(user_id) when is_integer(user_id), do: ensure(user_id)

  @doc false
  def loaded?(user_id), do: :ets.member(@loaded, user_id)

  defp ensure(user_id), do: if(loaded?(user_id), do: :ok, else: load(user_id))

  # under the person's lock: a change can't land between the read and the write
  defp load(user_id) do
    locked([user_id], fn ->
      if loaded?(user_id) do
        :ok
      else
        hook(:read)

        ids = own_ids(user_id)

        hook(:loaded)
        :ets.insert(@loaded, {user_id, pack(ids)})
        :ok
      end
    end)
  rescue
    e ->
      if Repo.down?(e) do
        Logger.warning(
          "blocks: couldn't read someone's from the database — treated as blocked for now"
        )

        :unavailable
      else
        reraise(e, __STACKTRACE__)
      end
  end

  @doc false
  # The warm start (Hoodride.WarmStart): many people's lists in ONE query,
  # as load/1 for each (someone with none is known to have none). Start-up
  # only, before the Sweeper and the web server: nothing else reads or
  # changes blocks yet, so no locks. Anyone already in memory is left as
  # is. Raises if the database can't answer.
  def preload_many(ids) do
    case Enum.reject(ids, &loaded?/1) do
      [] ->
        :ok

      ids ->
        hook(:read)

        by_blocker =
          from(b in "blocks", where: b.blocker_id in ^ids, select: {b.blocker_id, b.blocked_id})
          |> Repo.all()
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

        :ets.insert(@loaded, for(id <- ids, do: {id, pack(Map.get(by_blocker, id, []))}))
        :ok
    end
  end

  # whom this person blocked, from the database (the blocker_id index)
  defp own_ids(user_id),
    do: from(b in "blocks", where: b.blocker_id == ^user_id, select: b.blocked_id) |> Repo.all()

  # ---------- the packed list: sorted 64-bit ids, binary search ----------

  @doc false
  def pack(ids),
    do: for(id <- ids |> Enum.uniq() |> Enum.sort(), into: <<>>, do: <<id::unsigned-64>>)

  @doc false
  def unpack(list), do: for(<<id::unsigned-64 <- list>>, do: id)

  @doc false
  def has?(list, id) when is_binary(list) and is_integer(id) and id >= 0,
    do: search(list, id, 0, div(byte_size(list), 8) - 1)

  def has?(_list, _id), do: false

  defp search(_list, _id, lo, hi) when lo > hi, do: false

  defp search(list, id, lo, hi) do
    mid = div(lo + hi, 2)
    skip = mid * 8
    <<_::binary-size(^skip), v::unsigned-64, _::binary>> = list

    cond do
      v == id -> true
      v < id -> search(list, id, mid + 1, hi)
      true -> search(list, id, lo, mid - 1)
    end
  end

  # this person's list, changed (≤ 200 ids, ≤ 20 changes a day): written
  # whole, only if it's in memory (not loaded: the next load reads it)
  defp put_own(user_id, fun) do
    case own(user_id) do
      nil -> :ok
      list -> :ets.insert(@loaded, {user_id, pack(fun.(unpack(list)))})
    end
  end

  # ---------- changes ----------

  @doc """
  `me` blocks `other`: `:ok` (also when already blocked), or `{:error,
  :self | :none | :full | :rate_limited | :failed}` — nothing changed.
  """
  def block(me, other) when is_integer(me) and is_integer(other) do
    # (the first looks read the database too: one that can't is "failed",
    # never a crash taking the channel down — round 9)
    readable(fn ->
      cond do
        me == other -> {:error, :self}
        not exists?(other) -> {:error, :none}
        # already blocked: "ok" as ever, the day's allowance not asked — the
        # app's retry of a block whose answer was lost asks exactly this, and
        # at the limit it heard "too many today" (cross-feature review round
        # 8, 2026-11-25). (Raced: do_block looks again, under the lock)
        row?(me, other) -> :ok
        true -> :go
      end
    end)
    |> case do
      # (my kept row of him — he was blocked already, by his code: none of
      # the day's blocks spent — round 24: a kept Block "failed" at its
      # hand-over had spent the day's last, and asking again said "too many
      # today" with him free)
      :go ->
        if readable(fn -> kept_of(me, other) end) == 1,
          do: readable(fn -> normal(do_block(me, other)) end),
          else: with_allowance(me, fn -> do_block(me, other) end)

      answer ->
        answer
    end
  end

  def block(_me, _other), do: {:error, :none}

  defp normal(:again), do: :ok
  defp normal(answer), do: answer

  @doc """
  Block a person by any id of theirs (owner, 2026-12-18): an account that's
  gone, made again with the same sign-in — the one they use now
  (Hoodride.Reports.now_of; Block from their old ended chat) → `{:ok, id}`
  (the account blocked), or block/2's errors; gone and not back: `:none`.
  The lookup as block/2's own: a busy database "failed" (round 17).
  """
  # (owner, 2026-12-19 — round 19) gone and not back, its code still kept
  # (`deleted_accounts`): the block kept by that code as one made before the
  # deletion — `{:kept, id}`; he comes back within the window: blocked
  # (carry/1). Kept no longer (only an open report holds the code): `:none`
  def block_person(me, other) when is_integer(me) and is_integer(other) do
    case readable(fn -> {:ok, Hoodride.Reports.now_of(other)} end) do
      {:ok, {:live, now}} ->
        with :ok <- block(me, now), do: {:ok, now}

      {:ok, {:gone, hash}} ->
        case readable(fn -> keep_gone(me, other, hash) end) do
          :ok -> {:kept, other}
          :again -> {:kept, other}
          error -> error
        end

      {:ok, _} ->
        {:error, :none}

      error ->
        error
    end
  end

  def block_person(_me, _other), do: {:error, :none}

  # kept from his LATEST deletion's own time — the window the rest of him is
  # kept (never 14 days of its own from the block; round 20: deleted, back,
  # deleted again — the first deletion's ended it early); a day's block, as
  # any (the allowance), and within the Blocked list's cap, kept ones
  # counted (round 20) — kept already: nothing spent. Then asked again: back
  # meanwhile (signed up between the look and this) — handed over now
  # (round 20: told "Blocked." while his new account could write her)
  defp keep_gone(me, old, hash) do
    Hoodride.RaceHooks.run(:keep_checked)

    case window_at(hash) do
      nil ->
        {:error, :none}

      at ->
        cond do
          kept_code?(me, hash) ->
            :again

          count(me) + kept_count(me) >= @cap ->
            {:error, :full}

          true ->
            with :ok <-
                   with_allowance(me, fn ->
                     # (a stale row of this code — past an earlier window, not
                     # pruned yet: renewed, never left saying "kept" with
                     # nothing kept — round 21)
                     Repo.insert_all("blocked_codes", [%{blocker_id: me, hash: hash, at: at}],
                       on_conflict: {:replace, [:at]},
                       conflict_target: [:blocker_id, :hash]
                     )

                     :ok
                   end) do
              # (round 22: this look refused — he's still gone as far as
              # anyone knows, the block kept: never "failed". Round 23: back,
              # his hand-over refused — "failed", the app asks again and
              # blocks the account he has now; never "Blocked." with him
              # free until a sign-in that may not come)
              now =
                try do
                  Hoodride.Reports.now_of(old)
                rescue
                  e -> if Repo.down?(e), do: :unknown, else: reraise(e, __STACKTRACE__)
                end

              case now do
                {:live, live} -> carry(Hoodride.Accounts.get_user(live))
                _ -> 0
              end

              :ok
            end
        end
    end
  end

  # the newest deletion of this sign-in still inside the window (the daily
  # pass may not have run yet — round 20: kept past it, never handed over)
  defp window_at(hash) do
    Repo.one(
      from(d in "deleted_accounts",
        where: d.hash == ^hash and d.at >= ^window_start(),
        select: max(d.at)
      )
    )
  end

  defp window_start,
    do: System.os_time(:second) - div(Hoodride.Limits.ended_chat_keep_ms(), 1000)

  defp kept_code?(me, hash) do
    # (tests: the database refusing this look — round 20)
    Hoodride.RaceHooks.run(:kept_code)

    Repo.exists?(
      from(c in "blocked_codes",
        where: c.blocker_id == ^me and c.hash == ^hash and c.at >= ^window_start()
      )
    )
  end

  defp kept_row?(me, hash),
    do: Repo.exists?(from(c in "blocked_codes", where: c.blocker_id == ^me and c.hash == ^hash))

  # (one statement — round 25: read then deleted, a deletion between wrote
  # the row this took, the block lost; his account gone by then: nothing
  # found, the row his deletion kept stays)
  defp drop_kept_of(me, other) do
    Hoodride.RaceHooks.run(:drop_kept_of)
    his = from(u in Hoodride.Accounts.User, where: u.id == ^other, select: u.sign_in_hash)

    from(c in "blocked_codes", where: c.blocker_id == ^me and c.hash in subquery(his))
    |> Repo.delete_all()

    :ok
  end

  defp kept_of(me, other) do
    case Repo.one(
           from(u in Hoodride.Accounts.User, where: u.id == ^other, select: u.sign_in_hash)
         ) do
      hash when is_binary(hash) -> if kept_row?(me, hash), do: 1, else: 0
      _ -> 0
    end
  end

  # (my kept rows — never one of someone I block already: round 27, a
  # clean-up refused left it, counted twice against my cap)
  defp kept_count(me) do
    blocked_codes =
      from(b in "blocks",
        join: u in Hoodride.Accounts.User,
        on: u.id == b.blocked_id,
        where: b.blocker_id == ^me and not is_nil(u.sign_in_hash),
        select: u.sign_in_hash
      )

    from(c in "blocked_codes",
      where: c.blocker_id == ^me and c.hash not in subquery(blocked_codes),
      select: count()
    )
    |> Repo.one()
  end

  @doc """
  Unblock a person by any id of theirs (round 19): the account they use now
  — an Unblock from a Blocked list drawn before they deleted theirs and
  made it again (the block followed them: carry/1) → `{:ok, id unblocked}`,
  or unblock/2's errors; gone and not back: as unblock/2 of that id.
  """
  # (gone and not back: my block kept by his code ends too — round 20: the
  # list drawn before he deleted, "done" said, and the block came back with
  # him; a day's unblock, as any)
  # (round 21: a kept look the database refuses — failed, never "none",
  # which the app reads as done; then asked again — he signed up, or
  # deleted, while it ran: that account unblocked too, or its kept row
  # dropped — never "done" with the block standing)
  def unblock_person(me, other) when is_integer(me) and is_integer(other) do
    result =
      case readable(fn -> {:ok, Hoodride.Reports.now_of(other)} end) do
        {:ok, {:live, now}} ->
          # (tests: he deletes just now — round 22)
          Hoodride.RaceHooks.run(:unblock_found)
          with :ok <- unblock(me, now), do: {:ok, now}

        {:ok, {:gone, hash}} ->
          case readable(fn -> kept_code?(me, hash) end) do
            true ->
              with :ok <- with_allowance(me, fn -> drop_kept(me, hash) end), do: {:ok, other}

            false ->
              with :ok <- unblock(me, other), do: {:ok, other}

            error ->
              error
          end

        {:ok, _} ->
          with :ok <- unblock(me, other), do: {:ok, other}

        error ->
          error
      end

    case result do
      {:error, :failed} -> result
      {:error, :rate_limited} -> result
      _ -> unblock_again(me, other, result)
    end
  end

  # the second look: whatever is there now, unblocked (no allowance — the
  # same unblock); an account found unblocked here named in the answer.
  # Live: my kept row of HIS code dropped too, under the same lock as a
  # hand-over's — a hand-over between its read and its write, or one
  # missed or skipped, never puts my block back after "done" (round 22).
  # The database refusing here: the first answer stands (round 22: raised)
  defp unblock_again(me, other, result) do
    case readable(fn -> {:ok, Hoodride.Reports.now_of(other)} end) do
      {:ok, {:live, now}} ->
        case readable(fn -> unblock_live_again(me, now) end) do
          true -> {:ok, now}
          _ -> result
        end

      {:ok, {:gone, hash}} ->
        readable(fn -> drop_kept(me, hash) end)
        result

      _ ->
        result
    end
  end

  # → true when a block of him was undone here (a kept row dropped alone
  # changes no answer: "none" is done to the app)
  defp unblock_live_again(me, now) do
    hash =
      Repo.one(from(u in Hoodride.Accounts.User, where: u.id == ^now, select: u.sign_in_hash))

    locked([me, now], fn ->
      if is_binary(hash),
        do:
          Repo.delete_all(
            from(c in "blocked_codes", where: c.blocker_id == ^me and c.hash == ^hash)
          )

      blocked = row?(me, now)
      if blocked, do: do_unblock(me, now)
      blocked
    end)
  end

  defp drop_kept(me, hash) do
    from(c in "blocked_codes", where: c.blocker_id == ^me and c.hash == ^hash)
    |> Repo.delete_all()

    :ok
  end

  @doc """
  An account being deleted (Hoodride.AccountDeletion, inside its
  transaction, before the cascade takes its rows — owner, 2026-12-19,
  "block follows"): each block ON it kept by its sign-in's code
  (`blocked_codes`) for Limits.ended_chat_keep_ms — a new account made
  with the same sign-in is blocked by them again (carry/1).
  """
  def keep_about_deleted(%Hoodride.Accounts.User{id: id, provider: p, provider_id: pid}) do
    hash = Hoodride.Moderation.sign_in_hash(p, pid)
    at = System.os_time(:second)

    rows =
      from(b in "blocks", where: b.blocked_id == ^id, select: b.blocker_id)
      |> Repo.all()
      |> Enum.map(&%{blocker_id: &1, hash: hash, at: at})

    if rows != [],
      do:
        Repo.insert_all("blocked_codes", rows,
          on_conflict: {:replace, [:at]},
          conflict_target: [:blocker_id, :hash]
        )

    :ok
  end

  @doc """
  A new account (Hoodride.Accounts): blocked again by whoever blocked an
  account of the same sign-in that was deleted within the window — the
  same person (owner, 2026-12-19). Not a new block of theirs: no day's
  allowance, no cap. → how many.
  """
  def carry(%Hoodride.Accounts.User{id: id, sign_in_hash: hash}) when is_binary(hash) do
    read =
      from(c in "blocked_codes",
        where: c.hash == ^hash and c.at >= ^window_start(),
        select: {c.blocker_id, c.at}
      )
      |> Repo.all()

    # (tests: a row written between this read and the clean-up — round 20)
    Hoodride.RaceHooks.run(:carry_read)

    if read != [],
      do:
        hand_over(
          id,
          hash,
          Enum.map(read, &elem(&1, 0)),
          read |> Enum.map(&elem(&1, 1)) |> Enum.max()
        )

    length(read)
  end

  def carry(_), do: 0

  # (round 20: only the rows read go — one written meanwhile, by a deletion
  # or a Block landing then, waits for the next sign-in, never taken unused;
  # nothing read: nothing written — a sign-in never takes the write lock for
  # nothing. Within the Blocked list's cap, as any block)
  defp hand_over(id, hash, blockers, read_at) do
    for me <- blockers, me != id do
      # (round 22: her row still there, under the lock an unblock's second
      # look takes — her unblock between carry's read and here: not put back)
      locked([me, id], fn ->
        unless row?(me, id) or count(me) >= @cap or not kept_row?(me, hash) do
          if insert_block(me, id) == :ok, do: put_own(me, &[id | &1])
        end
      end)
    end

    # (round 19: handed over at a later sign-in, or while a second tab's
    # sign-in already had the account — a chat or request since: ended as
    # any block's; nothing there at a first sign-up)
    handed = for me <- blockers, me == id or row?(me, id), do: me
    for me <- handed, me != id, do: Hoodride.BlockEffects.apply(me, id)

    # (round 21: a blocker skipped at the cap keeps the row — never dropped
    # unused, the block lost for good)
    # (round 23: one renewed since the read — he deleted again meanwhile —
    # stays: it's for his next return)
    from(c in "blocked_codes",
      where: c.hash == ^hash and c.blocker_id in ^handed and c.at <= ^read_at
    )
    |> Repo.delete_all()
  end

  @doc "Kept blocks past Limits.ended_chat_keep_ms → how many gone (the daily pass)."
  def prune_kept(now \\ System.os_time(:second)) do
    before = now - div(Hoodride.Limits.ended_chat_keep_ms(), 1000)
    {n, _} = from(c in "blocked_codes", where: c.at < ^before) |> Repo.delete_all()
    n
  end

  @doc """
  The accounts `user_id`'s person had before — deleted, made again with the
  same sign-in, while kept (`deleted_accounts`) → ids, oldest first. An
  unblock names them: the app's old ended rows of them say "You blocked"
  no more (round 17). A busy database: none.
  """
  def old_ids(user_id) when is_integer(user_id) do
    case readable(fn ->
           {:ok,
            Repo.all(
              from(d in "deleted_accounts",
                join: u in Hoodride.Accounts.User,
                on: u.sign_in_hash == d.hash,
                where: u.id == ^user_id,
                order_by: d.at,
                select: d.user_id
              )
            )}
         end) do
      {:ok, ids} -> ids
      _ -> []
    end
  end

  def old_ids(_), do: []

  # (who their accounts are — `peer`, `was` — only to someone who blocks
  # them: never a lookup for anyone who asks — round 18)
  defp blocking_answer(false, _now, _other), do: %{blocking: false}

  defp blocking_answer(true, now, other),
    do:
      Map.merge(
        %{blocking: true, was: old_ids(now)},
        if(now != other, do: %{peer: now}, else: %{})
      )

  @doc """
  Do I block this person (GET /api/blocks?peer=) — by any id of theirs, as
  block_person/2 → `{:ok, %{blocking: bool}}`, with `gone: true` (gone and
  not back), `kept: true` (gone, my block kept by the code — round 19); to someone who blocks them, `was: [ids]` (their accounts from
  before) and `peer` (the account blocked, when another). An unblock's
  settle gets none of these (no longer a blocker): the app's own list row
  names the old accounts (round 19)
  """
  def blocking_person(me, other) when is_integer(me) and is_integer(other) do
    with {:ok, who} <- readable(fn -> {:ok, Hoodride.Reports.now_of(other)} end) do
      case who do
        {:live, now} ->
          with {:ok, b} <- blocking(me, now),
               do: {:ok, blocking_answer(b, now, other)}

        # (a block kept by the code — made after he deleted: round 19);
        # not kept, his code still in its window: `keepable` — a Block's save
        # may still land, the app asks on (round 20: "That account was
        # deleted" said while a slow save was on its way). Its looks among
        # the database's: busy → failed (round 20)
        {:gone, hash} ->
          readable(fn ->
            cond do
              kept_code?(me, hash) -> {:ok, %{blocking: true, kept: true}}
              window_at(hash) != nil -> {:ok, %{blocking: false, gone: true, keepable: true}}
              true -> {:ok, %{blocking: false, gone: true}}
            end
          end)

        # (no account by that id, nothing kept of one: gone — as the Block's
        # own "none"; a block can't name an account that isn't (its rows go
        # with it). Round 19: "not blocking" alone, and the app asked until
        # "Couldn't confirm")
        :none ->
          {:ok, %{blocking: false, gone: true}}
      end
    end
  end

  defp do_block(me, other) do
    locked([me, other], fn ->
      cond do
        row?(me, other) ->
          # already blocked: nothing done, nothing spent
          :again

        # (kept blocks counted — round 21: a new block at the cap took the
        # place a kept one needed when he came back; never my kept row of
        # HIM — round 23: back, his hand-over missed, blocking him "full")
        count(me) + kept_count(me) - kept_of(me, other) >= @cap ->
          {:error, :full}

        true ->
          # (tests: a pause just before the row is written)
          hook(:inserting)

          case insert_block(me, other) do
            :ok ->
              hook(:inserted)
              # (only MY list: the other's own list doesn't change — in force
              # before anything else can fail: round 26)
              put_own(me, &[other | &1])
              # (my kept row of him: the block is his account's now — round
              # 24. Refused: left, harmless — the cap never counts my kept row
              # of the one I block, carry finds him blocked; round 26: a
              # failure here left the block written but not enforced)
              try do
                drop_kept_of(me, other)
              rescue
                e -> if Repo.down?(e), do: :ok, else: reraise(e, __STACKTRACE__)
              end

              :ok

            :gone ->
              {:error, :none}
          end
      end
    end)
  end

  # `:gone`: the database refused the row because `other`'s account was
  # deleted after block/2 found it (its foreign key) — "not there", as it
  # would have said a moment later. It read as "the database is down: try
  # again" (eleventh review, 2026-11-19). Any other error goes on as before
  defp insert_block(me, other) do
    # (a time of its own among mine — never two the same: the Blocked list
    # is newest first, and with no row number to break a tie (2026-11-27)
    # two blocks in one millisecond came out in either order. Under my lock)
    newest =
      from(b in "blocks", where: b.blocker_id == ^me, select: max(b.inserted_at)) |> Repo.one()

    at = max(now(), (newest || 0) + 1)

    Repo.insert_all("blocks", [%{blocker_id: me, blocked_id: other, inserted_at: at}],
      on_conflict: :nothing
    )

    :ok
  rescue
    e in Exqlite.Error ->
      if e.message =~ "FOREIGN KEY", do: :gone, else: reraise(e, __STACKTRACE__)
  end

  @doc """
  `me` unblocks `other` (only the one who blocked can): `:ok`, or
  `{:error, :self | :none | :rate_limited | :failed}`. If `other` blocked
  `me` too, that block stays.
  """
  def unblock(me, other) when is_integer(me) and is_integer(other) do
    readable(fn ->
      cond do
        me == other -> {:error, :self}
        # not blocked: "none" as ever, the allowance not asked (as block/2)
        not row?(me, other) -> {:error, :none}
        true -> :go
      end
    end)
    |> case do
      :go -> with_allowance(me, fn -> do_unblock(me, other) end)
      answer -> answer
    end
  end

  def unblock(_me, _other), do: {:error, :none}

  @doc "Does `me` block `other`? `{:ok, bool}`, or `{:error, :failed}` (the database) — read from the database, as block/2's first look."
  def blocking(me, other) when is_integer(me) and is_integer(other),
    do: readable(fn -> {:ok, row?(me, other)} end)

  # a look at the database that can't be made: "failed" (as with_allowance's)
  defp readable(fun) do
    fun.()
  rescue
    e -> if Repo.down?(e), do: {:error, :failed}, else: reraise(e, __STACKTRACE__)
  end

  defp do_unblock(me, other) do
    locked([me, other], fn ->
      {n, _} =
        from(b in "blocks", where: b.blocker_id == ^me and b.blocked_id == ^other)
        |> Repo.delete_all()

      cond do
        n == 0 ->
          {:error, :none}

        # (only MY list: the other's own block of me, if any, is theirs)
        true ->
          put_own(me, &List.delete(&1, other))
          :ok
      end
    end)
  end

  # one of the day's allowance taken first; given back unless something changed
  defp with_allowance(me, fun) do
    case Throttle.take_block_action(me) do
      :ok ->
        result =
          try do
            fun.()
          rescue
            e -> if Repo.down?(e), do: {:error, :failed}, else: reraise(e, __STACKTRACE__)
          end

        case result do
          :ok ->
            :ok

          :again ->
            Throttle.give_back_block_action(me)
            :ok

          error ->
            Throttle.give_back_block_action(me)
            error
        end

      {:deny, _} ->
        {:error, :rate_limited}
    end
  end

  # ---------- reads (the database: the Blocked people list, rare) ----------

  @doc "The people `me` blocked, newest first (all of them)."
  def list(me), do: page(me, nil, @cap).ids

  @doc """
  One page of the people `me` blocked, newest first (owner, 2026-11-15:
  in pages, as the chat list). `before`: `{inserted_at, blocked_id}` —
  only older blocks than that one; nil for the first page. → `%{ids, more}`,
  `more` the cursor of this page's last block, or nil. (Ties broken by the
  blocked id — the table has no row number: WITHOUT ROWID since
  2026-12-01)
  """
  def page(me, before, limit) do
    older =
      case before do
        nil ->
          dynamic(true)

        {at, other} ->
          dynamic([b], b.inserted_at < ^at or (b.inserted_at == ^at and b.blocked_id < ^other))
      end

    rows =
      from(b in "blocks",
        where: b.blocker_id == ^me,
        where: ^older,
        order_by: [desc: b.inserted_at, desc: b.blocked_id],
        limit: ^(limit + 1),
        select: {b.blocked_id, b.inserted_at}
      )
      |> Repo.all()

    {shown, rest} = Enum.split(rows, limit)

    %{
      ids: Enum.map(shown, &elem(&1, 0)),
      more:
        case {rest, List.last(shown)} do
          {[], _} -> nil
          {_, {other, at}} -> {at, other}
        end
    }
  end

  # how many `me` blocked (the cap; nothing outside needs it since the
  # drawer's link stopped waiting on it — 2026-11-18)
  defp count(me),
    do: from(b in "blocks", where: b.blocker_id == ^me, select: count()) |> Repo.one()

  defp row?(blocker, blocked),
    do:
      from(b in "blocks", where: b.blocker_id == ^blocker and b.blocked_id == ^blocked)
      |> Repo.exists?()

  defp exists?(user_id), do: from(u in "users", where: u.id == ^user_id) |> Repo.exists?()

  # ---------- memory upkeep ----------

  @doc """
  The Sweeper: the blocks of people who are GONE leave memory — not
  connected, past the presence grace (their car, ✋ and chats go then
  too), and in no ride or request. Read again when next needed.
  `now`: seconds, the presence clock.
  """
  def sweep(now \\ System.monotonic_time(:second)) do
    # a page at a time (Hoodride.ETS.each_match) — never a copy of everyone
    # loaded (SweeperMemoryTest, 2026-11-18)
    Hoodride.ETS.each_match(@loaded, [{{:"$1", :_}, [], [:"$1"]}], fn user_id ->
      # a person whose lock is busy (a read on a slow database holds it):
      # skipped, caught next pass — waiting stalled the whole pass and every
      # step after it (independent review, 2026-11-18)
      if not Hoodride.Presence.around?(user_id, now),
        do: :global.trans({{__MODULE__, user_id}, self()}, fn -> drop(user_id) end, [node()], 0)
    end)
  end

  @doc """
  A deleted account: gone from memory, both sides (its rows went with it).
  `partners`: everyone it blocked or was blocked by, read before its rows
  were deleted (partners/1) — the others' rows naming it are found by
  their keys: {anyone, it} has no leading key, and finding them read every
  block row of everyone in memory (full-scan audit, 2026-11-19). Its own
  rows, if loaded, name them too.
  """
  # (each partner's row under that partner's lock: their load holds it
  # from its database read to its memory write — one that read before the
  # deletion committed and wrote after would put back a row naming the
  # deleted account. Waiting for it, the row is removed after it lands; a
  # load after reads none. 2026-11-19: it used to stay until the partner
  # was dropped. ONE lock at a time, each only for its own row — all of
  # them at once held up every other partner's load while waiting for a
  # busy one (the standard advice: never hold several when each step needs
  # one). Rare — a deletion — one local lock per partner)
  def forget(user_id, partners) when is_list(partners) do
    locked([user_id], fn -> drop(user_id) end)

    # (its id out of the lists of those who blocked it)
    for o <- Enum.uniq(partners), o != user_id do
      locked([o], fn ->
        hook({:forgetting, o})
        put_own(o, &List.delete(&1, user_id))
      end)
    end

    :ok
  end

  @doc "Everyone `user_id` blocked or was blocked by, from the database (both indexed)."
  def partners(user_id) do
    from(b in "blocks",
      where: b.blocker_id == ^user_id or b.blocked_id == ^user_id,
      select: {b.blocker_id, b.blocked_id}
    )
    |> Repo.all()
    |> Enum.map(fn {x, y} -> if x == user_id, do: y, else: x end)
  end

  @doc false
  # (tests: memory as after a restart)
  def reset_memory do
    :ets.delete_all_objects(@loaded)
    :ok
  end

  # one row, gone in one step: a check reads it whole or finds it gone (and
  # loads it again — check_loaded)
  defp drop(user_id) do
    # (tests: a pause before it)
    hook(:dropping)
    :ets.delete(@loaded, user_id)
  end

  # both people's locks, always in the same order (no deadlock)
  defp locked(ids, fun) do
    ids
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.reduce(fun, fn id, inner ->
      fn -> :global.trans({{__MODULE__, id}, self()}, inner, [node()]) end
    end)
    |> then(& &1.())
  end

  defp hook(step) do
    if f = Application.get_env(:hoodride, :blocks_hook), do: f.(step)
    :ok
  end

  defp now, do: System.system_time(:millisecond)
end
