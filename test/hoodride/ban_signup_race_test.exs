defmodule Hoodride.BanSignupRaceTest do
  @moduledoc """
  A Ban of a deleted account racing the same person's sign-up (round 17 —
  forced, never left to timing). Each side checks, then writes: the Ban
  asks "a live account with this sign-in?" and then bans the code; a
  sign-up asks "is this sign-in banned?" and then makes the account. The
  other side's write landing between the two left a new account unbanned
  while the admin was told "Banned". The test-only pause points
  (Hoodride.RaceHooks — compiled in only for tests) run the other side
  right in that gap.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{AccountDeletion, Accounts, Moderation, Reports}

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    on_exit(fn -> Hoodride.RaceHooks.clear() end)
    :ok
  end

  defp user(sub, name) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: name})
    u
  end

  test "the Ban checked for a live account, then he signed up, then the ban was saved: his new account banned" do
    ann = user("race-ann", "Ann")
    bo = user("race-bo", "Bo")
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)

    me = self()

    Hoodride.RaceHooks.set(:ban_checked, fn ->
      send(me, {:signed_up, user("race-bo", "Bo")})
    end)

    assert Moderation.ban(bo.id, "dangerous", "admin@x") == :ok
    assert_received {:signed_up, again}
    assert Moderation.banned?(Accounts.get_user(again.id))
    assert Reports.open() == []
  end

  test "the sign-up checked for a ban, then the admin banned, then the account was made: banned" do
    ann = user("race2-ann", "Ann")
    bo = user("race2-bo", "Bo")
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)

    Hoodride.RaceHooks.set(:signup_checked, fn ->
      Hoodride.RaceHooks.clear()
      :ok = Moderation.ban(bo.id, "dangerous", "admin@x")
    end)

    again = user("race2-bo", "Bo")
    assert Moderation.banned?(again) and again.banned_by == "returned"
    assert Moderation.banned?(Accounts.get_user(again.id))
  end
end
