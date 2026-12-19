defmodule Hoodride.BlocksCarryTest do
  @moduledoc """
  A block follows the person (owner, 2026-12-19): kept by the deleted
  account's sign-in code (`blocked_codes`), handed to the account made
  again with it inside the keep window. Round 19: a hand-over missed at
  sign-up (a busy database after the account was written) is done at the
  next sign-in; the window is carry's own, not only the daily prune's; a
  hand-over uses its rows up; the daily pass prunes them.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{AccountDeletion, Accounts, Blocks, Repo}
  import Ecto.Query, only: [from: 2]

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    on_exit(fn -> Hoodride.RaceHooks.clear() end)
    :ok
  end

  defp gone_bob(key) do
    ann = user(key <> "-ann")
    old = user(key <> "-bob")
    :ok = AccountDeletion.delete(old.id)
    {ann, old}
  end

  defp user(key) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "dev", provider_id: key, name: key})
    Accounts.get_user(u.id)
  end

  defp kept, do: Repo.one(from(c in "blocked_codes", select: count()))

  # (round 19) the account written, the hand-over failed (the database busy
  # — the sign-in said "try again"): the next sign-in finds the account and
  # hands it over then
  test "a hand-over missed at sign-up: done at the next sign-in" do
    ann = user("bc1-ann")
    old = user("bc1-bob")
    :ok = Blocks.block(ann.id, old.id)
    :ok = AccountDeletion.delete(old.id)
    # (the state a failed hand-over leaves: the new account, its code row
    # still waiting)
    waiting = Repo.all(from(c in "blocked_codes", select: {c.blocker_id, c.hash, c.at}))
    again = user("bc1-bob")
    Repo.delete_all(from(b in "blocks", where: b.blocked_id == ^again.id))
    Blocks.reset_memory()

    Repo.insert_all(
      "blocked_codes",
      Enum.map(waiting, fn {b, h, at} -> %{blocker_id: b, hash: h, at: at} end)
    )

    refute Blocks.blocked?(ann.id, again.id)
    _ = user("bc1-bob")
    assert Blocks.blocked?(ann.id, again.id)
    assert kept() == 0
  end

  test "outside the window: not handed over, even before the daily prune" do
    ann = user("bc2-ann")
    old = user("bc2-bob")
    :ok = Blocks.block(ann.id, old.id)
    :ok = AccountDeletion.delete(old.id)
    old_at = System.os_time(:second) - div(Hoodride.Limits.ended_chat_keep_ms(), 1000) - 10
    Repo.update_all("blocked_codes", set: [at: old_at])
    again = user("bc2-bob")
    refute Blocks.blocked?(ann.id, again.id)
  end

  test "the daily pass: a kept block inside the window stays; past it, gone" do
    ann = user("bc3-ann")
    old = user("bc3-bob")
    :ok = Blocks.block(ann.id, old.id)
    :ok = AccountDeletion.delete(old.id)
    # (a minute old: a prune that took everything up to now caught by it)
    Repo.update_all("blocked_codes", set: [at: System.os_time(:second) - 60])
    assert Blocks.prune_kept() == 0
    Hoodride.TokenPrune.daily()
    assert kept() == 1
    old_at = System.os_time(:second) - div(Hoodride.Limits.ended_chat_keep_ms(), 1000) - 10
    Repo.update_all("blocked_codes", set: [at: old_at])
    Hoodride.TokenPrune.daily()
    assert kept() == 0
  end

  # (owner, 2026-12-19 — round 19) Block on the old chat of someone who
  # deleted and hasn't come back: kept by the code, as a block made before
  # the deletion — he comes back within the window: blocked
  test "a block after he deleted: kept — he comes back, blocked" do
    ann = user("bc5-ann")
    old = user("bc5-bob")
    :ok = AccountDeletion.delete(old.id)
    assert Blocks.block_person(ann.id, old.id) == {:kept, old.id}
    # (again: kept still, nothing new)
    assert Blocks.block_person(ann.id, old.id) == {:kept, old.id}
    assert kept() == 1
    assert Blocks.blocking_person(ann.id, old.id) == {:ok, %{blocking: true, kept: true}}
    # (someone else: not blocking)
    cy = user("bc5-cy")

    assert Blocks.blocking_person(cy.id, old.id) ==
             {:ok, %{blocking: false, gone: true, keepable: true}}

    again = user("bc5-bob")
    assert Blocks.blocked?(ann.id, again.id)
  end

  # (the window from his deletion, as the rest kept of him: a block a week
  # after it lasts the week left, never 14 days of its own)
  test "a block after he deleted: kept only to the end of his window" do
    ann = user("bc6-ann")
    old = user("bc6-bob")
    :ok = AccountDeletion.delete(old.id)
    week = System.os_time(:second) - 7 * 86_400
    Repo.update_all("deleted_accounts", set: [at: week])
    assert Blocks.block_person(ann.id, old.id) == {:kept, old.id}
    assert Repo.one(from(c in "blocked_codes", select: c.at)) == week
  end

  # (round 19) his window over, nothing of him kept: asked again (a lost
  # answer's settle) — gone, as the Block's own "none" (the app: "That
  # account was deleted"), never only "not blocking" (it asked until
  # "Couldn't confirm")
  test "past his window: the settle's answer says gone" do
    ann = user("bc7-ann")
    old = user("bc7-bob")
    :ok = AccountDeletion.delete(old.id)
    Repo.delete_all("deleted_accounts")
    assert Blocks.block_person(ann.id, old.id) == {:error, :none}
    assert Blocks.blocking_person(ann.id, old.id) == {:ok, %{blocking: false, gone: true}}
  end

  # (round 19) handed over once: the rows used up — an unblock of the new
  # account isn't undone by the next return
  test "handed over: its rows gone — her unblock stands after he returns again" do
    ann = user("bc4-ann")
    old = user("bc4-bob")
    :ok = Blocks.block(ann.id, old.id)
    :ok = AccountDeletion.delete(old.id)
    again = user("bc4-bob")
    assert Blocks.blocked?(ann.id, again.id)
    assert kept() == 0
    :ok = Blocks.unblock(ann.id, again.id)
    :ok = AccountDeletion.delete(again.id)
    third = user("bc4-bob")
    refute Blocks.blocked?(ann.id, third.id)
  end

  describe "round 20" do
    # (the hand-over at a later sign-in: a chat started meanwhile — a second
    # tab's — ended, as a block's)
    test "a hand-over at sign-in ends a chat started meanwhile" do
      ann = user("r20a-ann")
      old = user("r20a-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      waiting = Repo.all(from(c in "blocked_codes", select: {c.blocker_id, c.hash, c.at}))
      again = user("r20a-bob")
      Repo.delete_all(from(b in "blocks", where: b.blocked_id == ^again.id))
      Blocks.reset_memory()

      Repo.insert_all(
        "blocked_codes",
        Enum.map(waiting, fn {b, h, at} -> %{blocker_id: b, hash: h, at: at} end)
      )

      {:ok, _} = Hoodride.Chat.send_message(%{id: again.id, name: "b", photo: nil}, ann.id, "hi")
      assert Hoodride.Chat.exists?(ann.id, again.id)
      _ = user("r20a-bob")
      assert Blocks.blocked?(ann.id, again.id)
      refute Hoodride.Chat.exists?(ann.id, again.id)
    end

    # (a row written between carry's read and its clean-up — a deletion or a
    # Block landing then: never taken with the ones handed over)
    test "a kept row written while a hand-over runs: left for the next" do
      {ann, old} = gone_bob("r20b")
      cy = user("r20b-cy")
      {:kept, _} = Blocks.block_person(ann.id, old.id)
      hash = Repo.one(from(c in "blocked_codes", select: c.hash))

      Hoodride.RaceHooks.set(:carry_read, fn ->
        Hoodride.RaceHooks.clear()

        Repo.insert_all("blocked_codes", [
          %{blocker_id: cy.id, hash: hash, at: System.os_time(:second)}
        ])
      end)

      again = user("r20b-bob")
      assert Blocks.blocked?(ann.id, again.id)
      # (Cy's: still waiting — the next sign-in hands it over)
      assert kept() == 1
      _ = user("r20b-bob")
      assert Blocks.blocked?(cy.id, again.id)
      assert kept() == 0
    end

    # (Unblock of someone who deleted since the list was drawn: their kept
    # block goes too — "done" said, and it would have come back with him)
    test "an unblock by an id that's gone: its kept block gone too" do
      ann = user("r20d-ann")
      old = user("r20d-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      assert kept() == 1
      assert {:ok, _} = Blocks.unblock_person(ann.id, old.id)
      assert kept() == 0
      again = user("r20d-bob")
      refute Blocks.blocked?(ann.id, again.id)
    end

    # (deleted, back, deleted again: kept to the end of his LATEST window)
    test "a block after he deleted twice: kept from his latest deletion" do
      {ann, old} = gone_bob("r20e")
      _back = user("r20e-bob")

      :ok =
        AccountDeletion.delete(
          Repo.one(
            from(u in Hoodride.Accounts.User, where: u.provider_id == "r20e-bob", select: u.id)
          )
        )

      day = 86_400
      now = System.os_time(:second)

      Repo.update_all(from(d in "deleted_accounts", where: d.user_id == ^old.id),
        set: [at: now - 10 * day]
      )

      assert {:kept, _} = Blocks.block_person(ann.id, old.id)
      assert Repo.one(from(c in "blocked_codes", select: c.at)) >= now - day
    end

    # (the Blocked list's cap: kept blocks counted with the rest)
    test "at the cap, kept blocks counted: full" do
      {ann, old} = gone_bob("r20f")
      cap = Hoodride.Limits.blocks_per_person()

      Repo.insert_all(
        "blocked_codes",
        for(i <- 1..cap, do: %{blocker_id: ann.id, hash: "x#{i}", at: System.os_time(:second)})
      )

      assert Blocks.block_person(ann.id, old.id) == {:error, :full}
    end

    # (a hand-over within the Blocked list's cap, as any block)
    test "a hand-over at the cap: not over it" do
      ann = user("r20o-ann")
      old = user("r20o-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      cap = Hoodride.Limits.blocks_per_person()
      now = System.system_time(:millisecond)

      Repo.insert_all(
        "blocks",
        for(
          i <- 1..cap,
          do: %{blocker_id: ann.id, blocked_id: user("r20o-#{i}").id, inserted_at: now + i}
        )
      )

      again = user("r20o-bob")
      refute Blocks.blocked?(ann.id, again.id)
      # (round 21: her kept row stays — a place freed, the next sign-in
      # hands it over; never dropped unused)
      assert kept() == 1
      # (round 22: skipped — nothing of a block's effects either: their chat
      # stays)
      {:ok, _} = Hoodride.Chat.send_message(%{id: again.id, name: "b", photo: nil}, ann.id, "hi")
      _ = user("r20o-bob")
      assert Hoodride.Chat.exists?(ann.id, again.id)
    end

    # (only an open report holds his code — his window over: nothing kept)
    test "his window over, a report still open: none, nothing kept" do
      ann = user("r20g-ann")
      old = user("r20g-bob")
      :ok = Hoodride.Reports.report(ann.id, old.id, "other", nil)
      :ok = AccountDeletion.delete(old.id)
      Repo.delete_all("deleted_accounts")
      assert {:gone, _} = Hoodride.Reports.now_of(old.id)
      assert Blocks.block_person(ann.id, old.id) == {:error, :none}
      assert kept() == 0
      assert Blocks.blocking_person(ann.id, old.id) == {:ok, %{blocking: false, gone: true}}
    end

    # (the day's allowance: a kept block spends one; kept again spends none)
    test "a kept block: one of the day's blocks; again, none" do
      {ann, old} = gone_bob("r20h")
      others = for i <- 1..(Hoodride.Limits.block_actions_per_day() - 1), do: user("r20h-#{i}")
      for o <- others, do: :ok = Blocks.block(ann.id, o.id)
      assert {:kept, _} = Blocks.block_person(ann.id, old.id)
      assert {:kept, _} = Blocks.block_person(ann.id, old.id)
      assert Blocks.block(ann.id, user("r20h-over").id) == {:error, :rate_limited}
    end

    test "the day's blocks used up: a kept block refused, nothing kept" do
      {ann, old} = gone_bob("r20i")
      others = for i <- 1..Hoodride.Limits.block_actions_per_day(), do: user("r20i-#{i}")
      for o <- others, do: :ok = Blocks.block(ann.id, o.id)
      assert Blocks.block_person(ann.id, old.id) == {:error, :rate_limited}
      assert kept() == 0
    end

    # (he signs up again while her Block of his old row is on its way: the
    # block reaches the account he now has)
    test "a Block of his old row as he signs up again: his new account blocked" do
      {ann, old} = gone_bob("r20j")

      Hoodride.RaceHooks.set(:keep_checked, fn ->
        Hoodride.RaceHooks.clear()
        _ = user("r20j-bob")
      end)

      assert {:kept, _} = Blocks.block_person(ann.id, old.id)
      again = Repo.one(from(u in Hoodride.Accounts.User, where: u.provider_id == "r20j-bob"))
      assert Blocks.blocked?(ann.id, again.id)
    end

    # (gone, his code still kept: "gone" — but a block can still be kept, the
    # app asks on — a slow Block's save landing after the first look)
    test "gone, still keepable: said so" do
      {ann, old} = gone_bob("r20k")

      assert Blocks.blocking_person(ann.id, old.id) ==
               {:ok, %{blocking: false, gone: true, keepable: true}}
    end

    # (two tabs signing up at once: the one that finds the other's account
    # made hands over too — the other's may not have yet)
    test "two tabs at sign-up: the one that lost the race hands over too" do
      ann = user("r20m-ann")
      old = user("r20m-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      attrs = %{provider: "dev", provider_id: "r20m-bob", name: "b"}

      other_tab = fn ->
        %Hoodride.Accounts.User{
          id: Accounts.random_id(),
          sign_in_hash: Hoodride.Moderation.sign_in_hash("dev", "r20m-bob")
        }
        |> Hoodride.Accounts.User.oauth_changeset(attrs)
        |> Repo.insert!()

        Accounts.random_id()
      end

      {:ok, u} = Accounts.upsert_oauth_user(attrs, other_tab)
      assert Blocks.blocked?(ann.id, u.id)
    end

    # (past his 14 days, the daily pass not run yet: nothing kept, nothing
    # said kept — as carry's own window)
    test "past his window, before the daily pass: none, and not said kept" do
      {ann, old} = gone_bob("r20n")
      {:kept, _} = Blocks.block_person(ann.id, old.id)
      late = System.os_time(:second) - div(Hoodride.Limits.ended_chat_keep_ms(), 1000) - 60
      Repo.update_all("deleted_accounts", set: [at: late])
      Repo.update_all("blocked_codes", set: [at: late])
      assert Blocks.blocking_person(ann.id, old.id) == {:ok, %{blocking: false, gone: true}}
      Repo.delete_all("blocked_codes")
      assert Blocks.block_person(ann.id, old.id) == {:error, :none}
      assert kept() == 0
    end

    # (round 21) an unblock whose kept look the database refuses: failed —
    # never "none", which the app reads as done
    test "an unblock of a gone id, the kept look refused: failed" do
      ann = user("r21a-ann")
      old = user("r21a-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)

      Hoodride.RaceHooks.set(:kept_code, fn ->
        raise Exqlite.Error, message: "database is locked"
      end)

      assert Blocks.unblock_person(ann.id, old.id) == {:error, :failed}
      Hoodride.RaceHooks.clear()
      assert kept() == 1
    end

    # (round 21) he signs up while her unblock of his old id is on its way:
    # the account he now has unblocked too — never "done" with it blocked
    test "an unblock of a gone id as he signs up again: his new account unblocked" do
      ann = user("r21b-ann")
      old = user("r21b-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)

      Hoodride.RaceHooks.set(:kept_code, fn ->
        Hoodride.RaceHooks.clear()
        _ = user("r21b-bob")
      end)

      result = Blocks.unblock_person(ann.id, old.id)
      again = Repo.one(from(u in Hoodride.Accounts.User, where: u.provider_id == "r21b-bob"))
      # (round 22: the account unblocked named — the channel shows it again)
      assert result == {:ok, again.id}
      refute Blocks.blocked?(ann.id, again.id)
    end

    # (round 21) the cap counts kept blocks for a new block too — at the cap
    # with one kept, a new block refused, the kept one handed over later
    test "a new block at the cap, one kept: full — and the kept one still follows him" do
      ann = user("r21c-ann")
      old = user("r21c-bob")
      cap = Hoodride.Limits.blocks_per_person()
      now = System.system_time(:millisecond)

      Repo.insert_all(
        "blocks",
        for(
          i <- 1..(cap - 1),
          do: %{blocker_id: ann.id, blocked_id: user("r21c-#{i}").id, inserted_at: now + i}
        )
      )

      Blocks.reset_memory()
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      assert Blocks.block(ann.id, user("r21c-new").id) == {:error, :full}
      again = user("r21c-bob")
      assert Blocks.blocked?(ann.id, again.id)
    end

    # (an unblock drops only MY kept row — another's of him stays)
    test "an unblock of a gone id: only my kept block goes" do
      ann = user("r21d-ann")
      cy = user("r21d-cy")
      old = user("r21d-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = Blocks.block(cy.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      assert {:ok, _} = Blocks.unblock_person(ann.id, old.id)
      assert kept() == 1
      again = user("r21d-bob")
      assert Blocks.blocked?(cy.id, again.id)
      refute Blocks.blocked?(ann.id, again.id)
    end

    # (a full Blocked list: no kept block on top of it)
    test "a full Blocked list: a kept block refused" do
      {ann, old} = gone_bob("r21e")
      cap = Hoodride.Limits.blocks_per_person()
      now = System.system_time(:millisecond)

      Repo.insert_all(
        "blocks",
        for(
          i <- 1..cap,
          do: %{blocker_id: ann.id, blocked_id: user("r21e-#{i}").id, inserted_at: now + i}
        )
      )

      Blocks.reset_memory()
      assert Blocks.block_person(ann.id, old.id) == {:error, :full}
      assert kept() == 0
    end

    # (an unblock of a kept block: one of the day's, as any)
    test "the day's used up: an unblock of a kept block refused, still kept" do
      ann = user("r21f-ann")
      old = user("r21f-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      others = for i <- 1..(Hoodride.Limits.block_actions_per_day() - 1), do: user("r21f-#{i}")
      for o <- others, do: :ok = Blocks.block(ann.id, o.id)
      assert Blocks.unblock_person(ann.id, old.id) == {:error, :rate_limited}
      assert kept() == 1
    end

    # (a stale kept row of his code, past an earlier window and not pruned
    # yet: a new Block keeps it afresh — never "Blocked." with nothing kept)
    test "a stale kept row: a new Block renews it" do
      {ann, old} = gone_bob("r21g")
      hash = Repo.one(from(d in "deleted_accounts", where: d.user_id == ^old.id, select: d.hash))
      late = System.os_time(:second) - div(Hoodride.Limits.ended_chat_keep_ms(), 1000) - 60
      Repo.insert_all("blocked_codes", [%{blocker_id: ann.id, hash: hash, at: late}])
      assert {:kept, _} = Blocks.block_person(ann.id, old.id)
      assert Blocks.blocking_person(ann.id, old.id) == {:ok, %{blocking: true, kept: true}}
    end

    # (round 22) her unblock lands while his sign-up's hand-over is between
    # its read and its write: the hand-over sees her row gone — never her
    # block put back after "done"
    test "an unblock during a hand-over: the hand-over doesn't put it back" do
      ann = user("r22a-ann")
      old = user("r22a-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      # (round 23: another kept row of hers — the check is of HIS code)
      Repo.insert_all("blocked_codes", [
        %{blocker_id: ann.id, hash: "other", at: System.os_time(:second)}
      ])

      Hoodride.RaceHooks.set(:carry_read, fn ->
        Hoodride.RaceHooks.clear()
        _ = Blocks.unblock_person(ann.id, old.id)
      end)

      again = user("r22a-bob")
      refute Blocks.blocked?(ann.id, again.id)
      assert kept() == 1
    end

    # (round 22) a kept row outliving his return (a hand-over skipped or
    # missed): her unblock of him drops it — never back at his next sign-in
    test "an unblock of his new account: a kept row left over goes too" do
      ann = user("r22b-ann")
      old = user("r22b-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      waiting = Repo.all(from(c in "blocked_codes", select: {c.blocker_id, c.hash, c.at}))
      again = user("r22b-bob")
      Repo.delete_all(from(b in "blocks", where: b.blocked_id == ^again.id))
      Blocks.reset_memory()

      Repo.insert_all(
        "blocked_codes",
        Enum.map(waiting, fn {b, h, at} -> %{blocker_id: b, hash: h, at: at} end)
      )

      _ = Blocks.unblock_person(ann.id, again.id)
      assert kept() == 0
      _ = user("r22b-bob")
      refute Blocks.blocked?(ann.id, again.id)
    end

    # (round 22) the kept row written, the look after it refused: kept all
    # the same — never "failed" for a block that stands
    test "a kept block, the look after the save refused: kept, not failed" do
      {ann, old} = gone_bob("r22c")

      Hoodride.RaceHooks.set(:now_of, fn ->
        if Process.get(:r22c_seen) do
          raise Exqlite.Error, message: "database is locked"
        else
          Process.put(:r22c_seen, true)
        end
      end)

      assert {:kept, _} = Blocks.block_person(ann.id, old.id)
      assert kept() == 1
    end

    # (round 22) found live, he deletes before her unblock reaches the row:
    # the block his deletion kept dropped too — never back with him
    test "an unblock as he deletes: the block his deletion kept goes too" do
      ann = user("r22d-ann")
      bob = user("r22d-bob")
      :ok = Blocks.block(ann.id, bob.id)

      Hoodride.RaceHooks.set(:unblock_found, fn ->
        Hoodride.RaceHooks.clear()
        :ok = AccountDeletion.delete(bob.id)
      end)

      _ = Blocks.unblock_person(ann.id, bob.id)
      assert kept() == 0
      again = user("r22d-bob")
      refute Blocks.blocked?(ann.id, again.id)
    end

    # (round 23) the second look refused: the unblock done stands — never a
    # crash taking the channel down
    test "an unblock, its second look refused: done, as said" do
      ann = user("r23a-ann")
      bob = user("r23a-bob")
      :ok = Blocks.block(ann.id, bob.id)

      Hoodride.RaceHooks.set(:now_of, fn ->
        if Process.get(:r23a_seen),
          do: raise(Exqlite.Error, message: "database is locked"),
          else: Process.put(:r23a_seen, true)
      end)

      assert Blocks.unblock_person(ann.id, bob.id) == {:ok, bob.id}
      refute Blocks.blocked?(ann.id, bob.id)
    end

    # (round 23) an unblock of his new account drops only MY kept row of HIS
    # code — my kept blocks of others, and others' of him, stay
    test "an unblock of his new account: only my kept row of him goes" do
      ann = user("r23b-ann")
      dee = user("r23b-dee")
      old = user("r23b-bob")
      cy = user("r23b-cy")
      :ok = Blocks.block(ann.id, old.id)
      :ok = Blocks.block(dee.id, old.id)
      :ok = Blocks.block(ann.id, cy.id)
      :ok = AccountDeletion.delete(old.id)
      :ok = AccountDeletion.delete(cy.id)
      waiting = Repo.all(from(c in "blocked_codes", select: {c.blocker_id, c.hash, c.at}))
      again = user("r23b-bob")
      Repo.delete_all(from(b in "blocks", where: b.blocked_id == ^again.id))
      Blocks.reset_memory()
      Repo.delete_all("blocked_codes")

      Repo.insert_all(
        "blocked_codes",
        Enum.map(waiting, fn {b, h, at} -> %{blocker_id: b, hash: h, at: at} end)
      )

      _ = Blocks.unblock_person(ann.id, again.id)
      assert kept() == 2
      cy2 = user("r23b-cy")
      assert Blocks.blocked?(ann.id, cy2.id)
    end

    # (round 23) a Block kept while he signs up, the hand-over after it
    # refused: "failed" — the app asks again and blocks his new account;
    # never "Blocked." with him unblocked until a sign-in that may not come
    test "a kept block whose hand-over is refused: failed, not 'Blocked.'" do
      {ann, old} = gone_bob("r23c")

      Hoodride.RaceHooks.set(:keep_checked, fn ->
        Hoodride.RaceHooks.clear()
        _ = user("r23c-bob")

        Hoodride.RaceHooks.set(:carry_read, fn ->
          raise Exqlite.Error, message: "database is locked"
        end)
      end)

      assert Blocks.block_person(ann.id, old.id) == {:error, :failed}
    end

    # (round 23) his deletion renewing my kept row while a hand-over of his
    # last account runs: the renewed row stays — the block follows him again
    test "a kept row renewed during a hand-over: not deleted with the old one" do
      ann = user("r23d-ann")
      old = user("r23d-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      Repo.update_all("blocked_codes", set: [at: System.os_time(:second) - 100])
      Repo.update_all("deleted_accounts", set: [at: System.os_time(:second) - 100])

      Hoodride.RaceHooks.set(:carry_read, fn ->
        Hoodride.RaceHooks.clear()
        Repo.update_all("blocked_codes", set: [at: System.os_time(:second)])
      end)

      _again = user("r23d-bob")
      assert kept() == 1
    end

    # (round 23) at the cap with her own kept row of HIM: blocking him —
    # back, his hand-over missed — isn't "full"
    test "at the cap, her kept row his: blocking his new account allowed" do
      ann = user("r23e-ann")
      old = user("r23e-bob")
      cap = Hoodride.Limits.blocks_per_person()
      now = System.system_time(:millisecond)

      Repo.insert_all(
        "blocks",
        for(
          i <- 1..(cap - 1),
          do: %{blocker_id: ann.id, blocked_id: user("r23e-#{i}").id, inserted_at: now + i}
        )
      )

      Blocks.reset_memory()
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      waiting = Repo.all(from(c in "blocked_codes", select: {c.blocker_id, c.hash, c.at}))
      again = user("r23e-bob")
      Repo.delete_all(from(b in "blocks", where: b.blocked_id == ^again.id))
      Blocks.reset_memory()

      Repo.insert_all(
        "blocked_codes",
        Enum.map(waiting, fn {b, h, at} -> %{blocker_id: b, hash: h, at: at} end)
      )

      assert Blocks.block(ann.id, again.id) == :ok
    end

    # (round 24) blocking his new account directly: my kept row of him goes
    # — never counted twice against my cap — and it spends none of the
    # day's blocks (he was blocked already, kept)
    test "blocking his new account with my kept row of him: the row goes, nothing spent" do
      ann = user("r24a-ann")
      old = user("r24a-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      waiting = Repo.all(from(c in "blocked_codes", select: {c.blocker_id, c.hash, c.at}))
      again = user("r24a-bob")
      Repo.delete_all(from(b in "blocks", where: b.blocked_id == ^again.id))
      Blocks.reset_memory()

      Repo.insert_all(
        "blocked_codes",
        Enum.map(waiting, fn {b, h, at} -> %{blocker_id: b, hash: h, at: at} end)
      )

      # (the day's blocks all spent — hers of him counted)
      others = for i <- 1..(Hoodride.Limits.block_actions_per_day() - 1), do: user("r24a-#{i}")
      for o <- others, do: :ok = Blocks.block(ann.id, o.id)
      assert Blocks.block(ann.id, again.id) == :ok
      assert kept() == 0
    end

    # (round 24) the kept Block "failed" at its hand-over, the day's last
    # block spent on it: asked again, his new account blocked — never "too
    # many today" with him free
    test "a kept Block failed at the hand-over, at the day's limit: the retry blocks him" do
      {ann, old} = gone_bob("r24b")
      others = for i <- 1..(Hoodride.Limits.block_actions_per_day() - 1), do: user("r24b-#{i}")
      for o <- others, do: :ok = Blocks.block(ann.id, o.id)

      Hoodride.RaceHooks.set(:keep_checked, fn ->
        Hoodride.RaceHooks.clear()
        _ = user("r24b-bob")

        Hoodride.RaceHooks.set(:carry_read, fn ->
          raise Exqlite.Error, message: "database is locked"
        end)
      end)

      assert Blocks.block_person(ann.id, old.id) == {:error, :failed}
      Hoodride.RaceHooks.clear()
      again = Repo.one(from(u in Hoodride.Accounts.User, where: u.provider_id == "r24b-bob"))
      assert Blocks.block_person(ann.id, old.id) == {:ok, again.id}
      assert Blocks.blocked?(ann.id, again.id)
    end

    # (round 25) blocking him as he deletes: the row his deletion keeps
    # stays — never dropped by the block's own clean-up
    test "a block of him as he deletes: the kept row stays" do
      ann = user("r25a-ann")
      bob = user("r25a-bob")

      Hoodride.RaceHooks.set(:drop_kept_of, fn ->
        Hoodride.RaceHooks.clear()
        :ok = AccountDeletion.delete(bob.id)
      end)

      _ = Blocks.block(ann.id, bob.id)
      assert kept() == 1
      again = user("r25a-bob")
      assert Blocks.blocked?(ann.id, again.id)
    end

    # (round 25) the free block (my kept row of him): a busy database →
    # failed, never a crash
    test "blocking him with my kept row of him, the database refusing: failed" do
      ann = user("r25b-ann")
      old = user("r25b-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      waiting = Repo.all(from(c in "blocked_codes", select: {c.blocker_id, c.hash, c.at}))
      again = user("r25b-bob")
      Repo.delete_all(from(b in "blocks", where: b.blocked_id == ^again.id))
      Blocks.reset_memory()

      Repo.insert_all(
        "blocked_codes",
        Enum.map(waiting, fn {b, h, at} -> %{blocker_id: b, hash: h, at: at} end)
      )

      Application.put_env(:hoodride, :blocks_hook, fn
        :inserting -> raise Exqlite.Error, message: "database is locked"
        _ -> :ok
      end)

      try do
        assert Blocks.block(ann.id, again.id) == {:error, :failed}
      after
        Application.delete_env(:hoodride, :blocks_hook)
      end
    end

    # (round 26) the block written, its kept-row clean-up refused: blocked,
    # in force at once — never written but not enforced
    test "a block written, its clean-up refused: blocked, enforced" do
      ann = user("r26a-ann")
      bob = user("r26a-bob")
      # (her list loaded in memory, as when she's online)
      refute Blocks.blocked?(ann.id, bob.id)

      Hoodride.RaceHooks.set(:drop_kept_of, fn ->
        raise Exqlite.Error, message: "database is locked"
      end)

      assert Blocks.block(ann.id, bob.id) == :ok
      Hoodride.RaceHooks.clear()
      assert Blocks.blocked?(ann.id, bob.id)
    end

    # (round 27) a kept row of someone I block already (its clean-up
    # refused) never counts toward my cap
    test "a leftover kept row of someone I block: not counted toward the cap" do
      ann = user("r27a-ann")
      old = user("r27a-bob")
      cap = Hoodride.Limits.blocks_per_person()
      now = System.system_time(:millisecond)
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      waiting = Repo.all(from(c in "blocked_codes", select: {c.blocker_id, c.hash, c.at}))
      again = user("r27a-bob")
      assert Blocks.blocked?(ann.id, again.id)
      # (his row put back, as a refused clean-up leaves it)
      Repo.insert_all(
        "blocked_codes",
        Enum.map(waiting, fn {b, h, at} -> %{blocker_id: b, hash: h, at: at} end)
      )

      Repo.insert_all(
        "blocks",
        for(
          i <- 1..(cap - 2),
          do: %{blocker_id: ann.id, blocked_id: user("r27a-#{i}").id, inserted_at: now + i}
        )
      )

      Blocks.reset_memory()
      assert Blocks.block(ann.id, user("r27a-last").id) == :ok
    end

    # (round 28) someone I block from before the sign-in codes (no code yet):
    # my kept rows still counted — a NULL in the list never hides them
    test "a blocked account with no code yet: my kept rows still counted" do
      {ann, old} = gone_bob("r28a")
      legacy = user("r28a-legacy")
      :ok = Blocks.block(ann.id, legacy.id)

      Repo.update_all(from(u in Hoodride.Accounts.User, where: u.id == ^legacy.id),
        set: [sign_in_hash: nil]
      )

      cap = Hoodride.Limits.blocks_per_person()

      Repo.insert_all(
        "blocked_codes",
        for(
          i <- 1..(cap - 1),
          do: %{blocker_id: ann.id, hash: "x#{i}", at: System.os_time(:second)}
        )
      )

      Blocks.reset_memory()
      assert Blocks.block_person(ann.id, old.id) == {:error, :full}
      assert Blocks.block(ann.id, user("r28a-new").id) == {:error, :full}
    end

    # (round 30) the daily pass keeps a kept block to the end of its window —
    # a day before it: kept, and he's still blocked coming back
    test "the daily pass: a kept block a day before its window ends — kept" do
      ann = user("r30a-ann")
      old = user("r30a-bob")
      :ok = Blocks.block(ann.id, old.id)
      :ok = AccountDeletion.delete(old.id)
      almost = System.os_time(:second) - div(Hoodride.Limits.ended_chat_keep_ms(), 1000) + 86_400
      Repo.update_all("blocked_codes", set: [at: almost])
      Repo.update_all("deleted_accounts", set: [at: almost])
      Hoodride.TokenPrune.daily()
      assert kept() == 1
      again = user("r30a-bob")
      assert Blocks.blocked?(ann.id, again.id)
    end

    # (the kept look among the database's: busy → failed, never a crash)
    test "the kept look, the database refusing: failed" do
      {ann, old} = gone_bob("r20l")

      Hoodride.RaceHooks.set(:kept_code, fn ->
        raise Exqlite.Error, message: "database is locked"
      end)

      assert Blocks.blocking_person(ann.id, old.id) == {:error, :failed}
    end
  end
end
