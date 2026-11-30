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

  NEXT, NOT BUILT (owner, 2026-11-22): the table to WITHOUT ROWID, with
  (blocker_id, blocked_id) as its primary key instead of the unused `id` —
  one copy of each pair, not two (table + unique index). SQLite's own
  advice (sqlite.org/withoutrowid.html): it suits a two-column key with
  small rows, it isn't a default — measure, and keep it where it helps.
  Measured on a scratch copy, 1,000,000 fake blocks: 76.6 → 51.5 bytes a
  block (−33%); "did A block B?" and adding a block the same; the
  Blocked list and "who blocked me" ~2x faster. Nothing here uses the row
  number (every read, insert and delete goes by the two ids), and no
  autoincrement or update hook needs it. SQLite can't switch a table in
  place: a NEW migration copies the rows into the new table and rebuilds
  the `blocked_id` index — cheap while the table is young. Built with the
  memory packing, with a test that every block and the newest-first order
  come through the copy. Nothing reads the row number any more (the
  Blocked list's pages break ties by the blocked id — 2026-11-27): the
  rebuild can ship in the NEXT release (expand, then contract).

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
      :go -> with_allowance(me, fn -> do_block(me, other) end)
      answer -> answer
    end
  end

  def block(_me, _other), do: {:error, :none}

  defp do_block(me, other) do
    locked([me, other], fn ->
      cond do
        row?(me, other) ->
          # already blocked: nothing done, nothing spent
          :again

        count(me) >= @cap ->
          {:error, :full}

        true ->
          # (tests: a pause just before the row is written)
          hook(:inserting)

          case insert_block(me, other) do
            :ok ->
              hook(:inserted)
              # (only MY list: the other's own list doesn't change)
              put_own(me, &[other | &1])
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
  blocked id, not the row number — the table can go WITHOUT ROWID in a
  later release: expand, then contract, owner 2026-11-11; feature #4a)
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
