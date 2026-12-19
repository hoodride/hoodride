defmodule HoodrideWeb.BlocksReturnedTest do
  @moduledoc """
  Blocks and someone who deleted their account and made it again with the
  same sign-in (owner, 2026-12-18 — round 17): Block from their old ended
  chat reaches the account they use now; a lost answer is settled by the
  same person (`GET /api/blocks?peer=`); an unblock names their old
  accounts (the app's old rows lose "You blocked"); a busy database is
  "failed", never a crash.
  """
  use HoodrideWeb.ConnCase, async: false

  alias Hoodride.{AccountDeletion, Accounts, Blocks}

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    :ok
  end

  defp user(key) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "dev", provider_id: key, name: key})
    :ok = Accounts.agree_to_terms(u.id)
    Accounts.get_user(u.id)
  end

  defp signed_in(u) do
    session =
      Hoodride.TestHelpers.session_for(u.id) |> Map.put("terms_version", Hoodride.Terms.version())

    init_test_session(build_conn(), session)
  end

  defp without_repo(fun) do
    pid = Process.whereis(Hoodride.Repo)
    Process.unregister(Hoodride.Repo)

    try do
      fun.()
    after
      Process.register(pid, Hoodride.Repo)
    end
  end

  # (round 17) the person looked up with the rest: a busy database "failed"
  test "block_person: a busy database — failed, never a crash" do
    [ann, bob] = [user("br-ann"), user("br-bob")]
    without_repo(fn -> assert Blocks.block_person(ann.id, bob.id) == {:error, :failed} end)
  end

  test "block_person: an old id → the account made again; gone → none" do
    ann = user("br2-ann")
    old = user("br2-bob")
    :ok = AccountDeletion.delete(old.id)
    # (gone, not back: kept by his code — owner, 2026-12-19, round 19)
    assert Blocks.block_person(ann.id, old.id) == {:kept, old.id}
    again = user("br2-bob")
    assert Blocks.block_person(ann.id, old.id) == {:ok, again.id}
    assert Blocks.blocked?(ann.id, again.id)
  end

  # (round 17) a lost answer, settled: about the person — the account they
  # use now; gone and not back: said so
  test "GET /api/blocks?peer=<old id>: the account they use now; gone: gone" do
    ann = user("br3-ann")
    old = user("br3-bob")
    :ok = AccountDeletion.delete(old.id)
    body = json_response(get(signed_in(ann), "/api/blocks?peer=#{old.id}"), 200)
    assert body["blocking"] == false and body["gone"] == true

    again = user("br3-bob")
    :ok = Blocks.block(ann.id, again.id)
    body = json_response(get(signed_in(ann), "/api/blocks?peer=#{old.id}"), 200)
    assert body["blocking"] == true and body["peer"] == again.id
    refute body["gone"]
  end

  # (round 17) unblocked: their old accounts named — the app's old rows of
  # them say "You blocked" no more
  test "the unblocked person's old accounts: named with the answer" do
    ann = user("br4-ann")
    old = user("br4-bob")
    :ok = AccountDeletion.delete(old.id)
    again = user("br4-bob")
    :ok = Blocks.block(ann.id, again.id)
    assert Blocks.old_ids(again.id) == [old.id]
    body = json_response(get(signed_in(ann), "/api/blocks?peer=#{again.id}"), 200)
    assert body["was"] == [old.id]
    assert Blocks.old_ids(user("br4-cy").id) == []
  end

  # (round 18) only someone who blocks the person learns which accounts are
  # theirs — never anyone who asks (a deleted account's whole point)
  test "GET /api/blocks?peer=: no `peer` or `was` to someone who doesn't block them" do
    [ann, cy] = [user("br5-ann"), user("br5-cy")]
    old = user("br5-bob")
    :ok = AccountDeletion.delete(old.id)
    again = user("br5-bob")
    :ok = Blocks.block(ann.id, again.id)

    for id <- [old.id, again.id] do
      assert json_response(get(signed_in(cy), "/api/blocks?peer=#{id}"), 200) == %{
               "blocking" => false
             }
    end
  end

  # (owner, 2026-12-19: "block follows") blocked, then the account deleted
  # and made again with the same sign-in: the new account blocked too
  test "a block follows the person: deleted and made again — still blocked" do
    ann = user("br6-ann")
    old = user("br6-bob")
    :ok = Blocks.block(ann.id, old.id)
    :ok = AccountDeletion.delete(old.id)
    again = user("br6-bob")
    assert Blocks.blocked?(ann.id, again.id)
    assert Blocks.list(ann.id) == [again.id]
    # (the Blocked people list: their old accounts with them — she blocks them)
    [row] = json_response(get(signed_in(ann), "/api/blocks"), 200)["blocked"]
    assert row["was"] == [old.id]
  end

  test "a block follows only for the keep window — not after" do
    ann = user("br7-ann")
    old = user("br7-bob")
    :ok = Blocks.block(ann.id, old.id)
    :ok = AccountDeletion.delete(old.id)
    later = System.os_time(:second) + div(Hoodride.Limits.ended_chat_keep_ms(), 1000) + 10
    assert Blocks.prune_kept(later) == 1
    again = user("br7-bob")
    refute Blocks.blocked?(ann.id, again.id)
  end

  # (round 18) a block from the old row: the new account's chat ended (its
  # effects, not only the row), and the answer names the account blocked
  test "block from the old id: the new account's chat ends; the answer names it" do
    ann = user("br8-ann")
    old = user("br8-bob")
    :ok = AccountDeletion.delete(old.id)
    again = user("br8-bob")
    {:ok, _} = Hoodride.Chat.send_message(%{id: again.id, name: "b", photo: nil}, ann.id, "hi")
    assert Blocks.block_person(ann.id, old.id) == {:ok, again.id}
    Hoodride.BlockEffects.apply(ann.id, again.id)
    refute Hoodride.Chat.exists?(ann.id, again.id)
  end

  # (round 18) a busy database: 503 (the app asks again), never a crash
  test "GET /api/blocks?peer= with the database busy: 503" do
    ann = user("br9-ann")
    bob = user("br9-bob")
    conn = signed_in(ann)
    without_repo(fn -> assert json_response(get(conn, "/api/blocks?peer=#{bob.id}"), 503) end)
    without_repo(fn -> assert Blocks.old_ids(bob.id) == [] end)
  end
end
