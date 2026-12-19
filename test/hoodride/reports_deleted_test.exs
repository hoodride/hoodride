defmodule Hoodride.ReportsDeletedTest do
  @moduledoc """
  Reports about a deleted account (owner, 2026-12-17): someone who deletes
  their account can still be reported for Limits.ended_chat_keep_ms by the
  people they were chatting with (their phones keep the chat that long to
  report it); reports about them — open ones at the deletion, and new ones —
  stay until an admin has dealt with them, kept by a one-way code of their
  sign-in (as a ban's) and their first name. The admin sees them as a
  deleted account, Dismiss or Ban (the sign-in banned: a new account with
  it starts banned). Each account keeps its own code (`users.sign_in_hash`
  — owner, 2026-12-18): a new account made with the same sign-in is the
  same person — their reports under it, a Ban by the old id theirs.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{AccountDeletion, Accounts, Chat, Moderation, Reports, Repo}
  import Ecto.Query

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    on_exit(&Hoodride.Reports.forget_off/0)
    Repo.delete_all("admin_actions")
    :ok
  end

  defp user(sub, name) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: name})
    u
  end

  # a real message, as `reporter`'s phone keeps it
  defp said(from, to, text, reporter) do
    {:ok, r} = Chat.send_message(from, to.id, text)
    Chat.delivered(to.id, from.id, [r.id])

    %{
      "id" => r.id,
      "ts" => r.ts,
      "mine" => from.id == reporter.id,
      "text" => text,
      "tag" => r.tag
    }
  end

  defp group(id), do: Enum.find(Reports.open(), &(&1.target_id == id))

  setup do
    %{ann: user("g-ann", "Ann"), bo: user("g-bo", "Bo"), cy: user("g-cy", "Cy")}
  end

  test "deleted: an open report about them stays — under their first name, a deleted account", %{
    ann: ann,
    bo: bo
  } do
    :ok = Reports.report(ann.id, bo.id, "harassment", "rude", [said(bo, ann, "get lost", ann)])
    :ok = AccountDeletion.delete(bo.id)

    assert %{name: "Bo", deleted: true, photo: nil, reports: [r]} = group(bo.id)
    assert r.reason == "harassment" and r.details == "rude"
    assert Enum.map(r.chat, & &1.text) == ["get lost"]
    assert Reports.waiting_count() == 1
  end

  test "deleted: a decided report about them goes with the account, as before", %{
    ann: ann,
    bo: bo,
    cy: cy
  } do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = Reports.dismiss(bo.id, "admin")
    :ok = Reports.report(cy.id, bo.id, "scam", nil)
    :ok = AccountDeletion.delete(bo.id)
    assert Repo.all(from(r in "reports", select: r.reason)) == ["scam"]
  end

  test "deleted: still reported for ended_chat_keep_ms — with the chat she kept; then not", %{
    ann: ann,
    bo: bo
  } do
    m = said(bo, ann, "pay me double", ann)
    :ok = AccountDeletion.delete(bo.id)

    assert Reports.report(ann.id, bo.id, "scam", nil, [m]) == :ok
    assert %{name: "Bo", deleted: true, reports: [r]} = group(bo.id)
    assert Enum.map(r.chat, &{&1.mine, &1.text}) == [{false, "pay me double"}]
    # (one open report per reporter per person — a deleted one too)
    assert Reports.report(ann.id, bo.id, "other", nil) == {:error, :exists}

    # past the window: a deleted account nobody can report any more
    keep_s = div(Hoodride.Limits.ended_chat_keep_ms(), 1000)

    from(d in "deleted_accounts", where: d.user_id == ^bo.id)
    |> Repo.update_all(set: [at: System.os_time(:second) - keep_s - 1])

    cy = user("g-cy2", "Cy")
    assert Reports.report(cy.id, bo.id, "scam", nil) == {:error, :none}
  end

  test "a deleted account's code and first name: gone from deleted_accounts after the window (the daily pass)",
       %{
         bo: bo
       } do
    :ok = AccountDeletion.delete(bo.id)
    assert [%{name: "Bo"}] = Repo.all(from(d in "deleted_accounts", select: %{name: d.name}))
    keep_s = div(Hoodride.Limits.ended_chat_keep_ms(), 1000)
    now = System.os_time(:second)
    assert Reports.prune_deleted(now + keep_s - 1) == 0
    assert Reports.prune_deleted(now + keep_s + 1) == 1
    assert Repo.all("deleted_accounts" |> select([d], d.user_id)) == []
  end

  test "the daily pass deletes a deleted account's code and name past the window (Hoodride.TokenPrune)",
       %{bo: bo} do
    :ok = AccountDeletion.delete(bo.id)
    old = System.os_time(:second) - div(Hoodride.Limits.ended_chat_keep_ms(), 1000) - 60
    Repo.query!("UPDATE deleted_accounts SET at = ?1", [old])
    assert {:ok, _} = Hoodride.TokenPrune.daily()
    assert Repo.aggregate("deleted_accounts", :count) == 0
  end

  test "dismissed by their old id: decided, recorded", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    assert Reports.dismiss(bo.id, "admin@x") == :ok
    assert Reports.open() == []
    assert Repo.exists?(from(a in "admin_actions", where: a.action == "dismiss_reports"))
  end

  test "banned by their old id: the sign-in banned — a new account with it starts banned; reports decided",
       %{
         ann: ann,
         bo: bo
       } do
    :ok = Reports.report(ann.id, bo.id, "unsafe_driving", nil)
    :ok = AccountDeletion.delete(bo.id)
    assert Moderation.ban(bo.id, "dangerous", "admin@x") == :ok
    assert Reports.open() == []
    assert {_, "dangerous"} = Moderation.ban_marker("google", "g-bo")
    again = user("g-bo", "Bo")
    assert Moderation.banned?(again)

    assert Repo.exists?(
             from(a in "admin_actions",
               where: a.action == "ban" and a.target == ^"deleted:#{bo.id}"
             )
           )

    assert ["banned"] = Repo.all(from(r in "reports", select: r.decision))
  end

  test "signed up again with the same sign-in: an open report about the deleted account linked to the new one",
       %{
         ann: ann,
         bo: bo
       } do
    :ok = Reports.report(ann.id, bo.id, "harassment", "rude")
    :ok = AccountDeletion.delete(bo.id)
    again = user("g-bo", "Bo2")
    refute again.id == bo.id
    assert %{name: "Bo2", deleted: false, reports: [r]} = group(again.id)
    assert r.before_deletion
    assert group(bo.id) == nil
    # (another sign-in: nothing linked)
    other = user("g-bob", "Bob")
    assert group(other.id) == nil
  end

  test "the reporter's own account deleted: their reports go, as before — about a deleted account too",
       %{
         ann: ann,
         bo: bo
       } do
    :ok = AccountDeletion.delete(bo.id)
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(ann.id)
    assert Repo.aggregate("reports", :count) == 0
  end

  # (round 15) back with a new account BEFORE anyone reported the old one:
  # a report about the old one is about the person now — their new account
  test "back with a new account, then reported from the old chat: the report is the new account's",
       %{
         ann: ann,
         bo: bo
       } do
    m = said(bo, ann, "pay me double", ann)
    :ok = AccountDeletion.delete(bo.id)
    again = user("g-bo", "Bo")
    assert Reports.report(ann.id, bo.id, "scam", nil, [m]) == :ok
    assert %{deleted: false, reports: [r]} = group(again.id)
    assert r.before_deletion
    assert Enum.map(r.chat, & &1.text) == ["pay me double"]
    assert group(bo.id) == nil
    # (one open per account reported: the old one again — already reported;
    # his new one — its own, owner 2026-12-18)
    assert Reports.report(ann.id, bo.id, "other", nil) == {:error, :exists}
    assert Reports.report(ann.id, again.id, "other", nil) == :ok
  end

  # (round 15) a Ban from a page drawn before they came back: the person
  # banned — their live account, never only a code nobody checks again
  test "a Ban by the old id after they came back: their new account banned", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    again = user("g-bo", "Bo")
    assert Moderation.ban(bo.id, "dangerous", "admin@x") == :ok
    assert Moderation.banned?(Accounts.get_user(again.id))
    assert Reports.open() == []
  end

  # (round 15) admins can't be banned — a deleted admin's sign-in neither
  test "a deleted account that's an admin: never banned", %{ann: ann, bo: bo} do
    Repo.insert_all("admins", [%{identity: "google:g-bo", inserted_at: System.os_time(:second)}])
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    assert Moderation.ban(bo.id, "x", "admin@x") == {:error, :admin}
    assert Moderation.ban_marker("google", "g-bo") == nil
  end

  # (round 15) banned, then deleted, then a stale Ban form: the first ban as
  # it was — never a new reason over it
  test "banned, then deleted: a second Ban changes nothing", %{ann: ann, bo: bo} do
    :ok = Moderation.ban(bo.id, "first reason", "admin@x")
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    assert %{banned: true} = group(bo.id)
    assert Moderation.ban(bo.id, "second reason", "admin2@x") == {:error, :banned}
    assert {_, "first reason"} = Moderation.ban_marker("google", "g-bo")
  end

  # (round 15) decided: the deleted person's code and first name go from the
  # report — kept only while it's open (the privacy page)
  test "decided: the deleted account's code and first name cleared from the report", %{
    ann: ann,
    bo: bo
  } do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    :ok = Reports.dismiss(bo.id, "admin@x")

    assert [%{h: nil, n: nil}] =
             Repo.all(from(r in "reports", select: %{h: r.target_hash, n: r.target_name}))
  end

  # (owner, 2026-12-18) an account without its code yet (made before the
  # codes, or its write failed): known again at its next sign-in
  test "an account without its code yet: its reports found at its next sign-in", %{
    ann: ann,
    bo: bo
  } do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    # (made without its code)
    {:ok, again} =
      %Hoodride.Accounts.User{id: Hoodride.Accounts.random_id()}
      |> Hoodride.Accounts.User.oauth_changeset(%{
        provider: "google",
        provider_id: "g-bo",
        name: "Bo"
      })
      |> Repo.insert()

    assert group(again.id) == nil
    user("g-bo", "Bo")
    assert %{reports: [_]} = group(again.id)
  end

  # (owner, 2026-12-18) deleted twice with one sign-in, a report from the
  # same reporter about each: the same person — both under the account they
  # use now; one person waiting
  test "deleted twice, a report about each: both under the account they use now", %{
    ann: ann,
    bo: bo
  } do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    bo2 = user("g-bo", "Bo")
    # (his second account reported too — owner, 2026-12-18: each account once)
    assert Reports.report(ann.id, bo2.id, "scam", nil) == :ok
    :ok = AccountDeletion.delete(bo2.id)
    again = user("g-bo", "Bo")
    assert %{reports: [_, _]} = group(again.id)
    assert Reports.waiting_count() == 1
  end

  # (round 15) a report from before they deleted and a new one about the
  # account they use now: one person
  test "the waiting count: a report about the old account and one about the new — one person", %{
    ann: ann,
    bo: bo,
    cy: cy
  } do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    again = user("g-bo", "Bo")
    :ok = Reports.report(cy.id, again.id, "scam", nil)
    assert Reports.waiting_count() == 1
  end

  # (round 15) a stale Ban after the deleted account's reports were
  # dismissed: nothing to ban by — never the sign-in
  test "a Ban after its reports were dismissed: none", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    :ok = Reports.dismiss(bo.id, "admin@x")
    assert Moderation.ban(bo.id, "late", "admin@x") == {:error, :not_found}
    assert Moderation.ban_marker("google", "g-bo") == nil
  end

  # (round 16) deleted and made again TWICE (A → B → C): a report from the
  # first account's chat, and a Ban by its id — the person, account C
  test "A → B → C: reported and banned by the first account's id — C", %{ann: ann, bo: bo} do
    :ok = AccountDeletion.delete(bo.id)
    b = user("g-bo", "Bo")
    :ok = AccountDeletion.delete(b.id)
    c = user("g-bo", "Bo")
    assert Reports.report(ann.id, bo.id, "harassment", nil) == :ok
    assert %{deleted: false, reports: [_]} = group(c.id)
    assert Moderation.ban(bo.id, "dangerous", "admin@x") == :ok
    assert Moderation.banned?(Accounts.get_user(c.id))
  end

  # (round 16) a report held by the code while the person came back (a
  # race with their sign-up): theirs all the same — shown, and banned, as
  # the account they use now
  test "held by the code while they're back: under their account; a Ban by the old id bans it", %{
    ann: ann,
    bo: bo
  } do
    :ok = AccountDeletion.delete(bo.id)
    again = user("g-bo", "Bo")
    code = Accounts.get_user(again.id).sign_in_hash

    Repo.insert_all("reports", [
      %{
        reporter_id: ann.id,
        target_id: nil,
        deleted_target_id: bo.id,
        target_hash: code,
        target_name: "Bo",
        reason: "scam",
        at: System.os_time(:second)
      }
    ])

    assert %{deleted: false, reports: [_]} = group(again.id)
    assert Moderation.ban(bo.id, "x", "admin@x") == :ok
    assert Moderation.banned?(Accounts.get_user(again.id))
    assert Reports.open() == []
  end

  # (round 16) a sign-in whose code was banned meanwhile (its deleted
  # account's, by an admin — a race with the sign-up): banned at sign-in
  test "a banned sign-in: banned at the account's next sign-in", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    again = user("g-bo", "Bo")
    refute Moderation.banned?(again)

    Repo.insert_all("bans", [
      %{
        hash: Accounts.get_user(again.id).sign_in_hash,
        at: System.os_time(:second),
        reason: "late",
        appeal_kept_at: nil
      }
    ])

    signed = user("g-bo", "Bo")
    assert Moderation.banned?(signed) and signed.ban_reason == "late"
    assert signed.banned_by == "returned"
  end

  # (round 17) banned already: a sign-in never writes over the ban
  test "banned already: a sign-in keeps the ban as it was", %{bo: bo} do
    :ok = Moderation.ban(bo.id, "first", "admin@x")
    by = Accounts.get_user(bo.id).banned_by
    assert Accounts.get_user(user("g-bo", "Bo").id).banned_by == by
  end

  # (round 17) the code as the server makes it now — never one kept from
  # before (SECRET_KEY_BASE changed: a ban made since must still match)
  test "a code kept from before: made again at sign-in and at deletion", %{ann: ann, bo: bo} do
    from(u in Hoodride.Accounts.User, where: u.id in ^[ann.id, bo.id])
    |> Repo.update_all(set: [sign_in_hash: "old-key-code"])

    assert Accounts.get_user(user("g-ann", "Ann").id).sign_in_hash ==
             Moderation.sign_in_hash("google", "g-ann")

    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    code = Moderation.sign_in_hash("google", "g-bo")
    assert [^code] = Repo.all(from(d in "deleted_accounts", select: d.hash))
    assert [^code] = Repo.all(from(r in "reports", select: r.target_hash))
  end

  # (round 17) an Unban from a page drawn before they deleted: the person —
  # the account made again, banned at sign-up by the same ban
  test "an Unban by the old id: the account they use now unbanned", %{bo: bo} do
    :ok = Moderation.ban(bo.id, "x", "admin@x")
    at = Accounts.get_user(bo.id).banned_at
    :ok = AccountDeletion.delete(bo.id)
    again = user("g-bo", "Bo")
    assert Moderation.banned?(again)
    assert Moderation.unban(bo.id, "admin@x", at) == :ok
    refute Moderation.banned?(Accounts.get_user(again.id))
  end

  # (round 17) past the window (the code gone from deleted_accounts): an
  # open report still holds it — Dismiss and Ban by the old id still work
  test "past the window, a report still open: dismissed and banned by the old id", %{
    ann: ann,
    bo: bo,
    cy: cy
  } do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    later = System.os_time(:second) + div(Hoodride.Limits.ended_chat_keep_ms(), 1000) + 10
    assert Reports.prune_deleted(later) == 1
    assert Reports.dismiss(bo.id, "admin@x") == :ok

    {:ok, dee} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-dee", name: "Dee"})

    :ok = Reports.report(cy.id, dee.id, "harassment", nil)
    :ok = AccountDeletion.delete(dee.id)
    assert Reports.prune_deleted(later) == 1
    assert Moderation.ban(dee.id, "x", "admin@x") == :ok

    assert Repo.exists?(
             from(b in "bans", where: b.hash == ^Moderation.sign_in_hash("google", "g-dee"))
           )
  end

  # (round 17) an ordinary report: never "About an account they deleted"; a
  # deleted account's: no role guessed (it's in no ride, on no map)
  test "an ordinary report: not about a deleted account; a deleted one's: no role", %{
    ann: ann,
    bo: bo,
    cy: cy
  } do
    :ok = Reports.report(ann.id, cy.id, "harassment", nil)
    assert %{reports: [r]} = group(cy.id)
    refute r.before_deletion
    :ok = AccountDeletion.delete(bo.id)
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    assert %{deleted: true, reports: [r]} = group(bo.id)
    refute r.before_deletion

    assert Repo.all(from(r in "reports", where: is_nil(r.target_id), select: r.target_role)) == [
             nil
           ]
  end

  # (round 17) gone twice and not back, a report about each account: one
  # person — one group, one waiting
  test "two gone accounts of one sign-in, not back: one person", %{ann: ann, bo: bo, cy: cy} do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    bo2 = user("g-bo", "Bo")
    :ok = Reports.report(cy.id, bo2.id, "scam", nil)
    :ok = AccountDeletion.delete(bo2.id)
    assert [%{deleted: true, reports: [_, _]}] = Reports.open()
    assert Reports.waiting_count() == 1
  end

  # (round 17) back and banned: shown banned, with the new account's photo
  test "back with a photo, banned: the group shows both", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)
    again = user("g-bo", "Bo")

    from(u in Hoodride.Accounts.User, where: u.id == ^again.id)
    |> Repo.update_all(set: [photo: "/p/x.jpg", banned_at: System.os_time(:second)])

    assert %{photo: "/p/x.jpg", banned: true} = group(again.id)
  end

  # (round 17) an account without its code yet: its own reports still its
  # own — dismissed by its id
  test "an account without its code: dismissed by its id", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)

    from(u in Hoodride.Accounts.User, where: u.id == ^bo.id)
    |> Repo.update_all(set: [sign_in_hash: nil])

    assert Reports.dismiss(bo.id, "admin@x") == :ok
  end

  # (round 16) their own old account, from the one they made again: themselves
  test "reporting your own old account: refused as yourself", %{ann: ann, bo: bo} do
    _ = ann
    :ok = AccountDeletion.delete(bo.id)
    again = user("g-bo", "Bo")
    assert Reports.report(again.id, bo.id, "harassment", nil) == {:error, :self}
  end

  # (owner, 2026-12-18) accounts from before the codes: filled by the daily pass
  test "accounts from before the codes: each filled in", %{ann: ann} do
    from(u in Hoodride.Accounts.User, where: u.id == ^ann.id)
    |> Repo.update_all(set: [sign_in_hash: nil])

    assert Accounts.fill_sign_in_codes() == 1
    assert Accounts.get_user(ann.id).sign_in_hash == Moderation.sign_in_hash("google", "g-ann")

    # (the daily pass does it)
    from(u in Hoodride.Accounts.User, where: u.id == ^ann.id)
    |> Repo.update_all(set: [sign_in_hash: nil])

    Hoodride.TokenPrune.daily()
    assert Accounts.get_user(ann.id).sign_in_hash == Moderation.sign_in_hash("google", "g-ann")
  end

  # (owner, 2026-12-18) reported from his new chat, then from his OLD greyed
  # chat (the account he deleted): accepted — the admin sees both chats
  # under the one person; her phone is never told they're one (never
  # "already reported" for an account she didn't report). The same account
  # again: refused, as before
  test "his new account reported, then his old one: both kept, one person; each again refused", %{
    ann: ann,
    bo: bo
  } do
    old_line = said(bo, ann, "old rude", ann)
    :ok = AccountDeletion.delete(bo.id)
    again = user("g-bo", "Bo")
    new_line = said(again, ann, "new rude", ann)

    assert Reports.report(ann.id, again.id, "harassment", nil, [new_line]) == :ok
    assert Reports.report(ann.id, bo.id, "harassment", nil, [old_line]) == :ok
    assert %{reporters: 1, reports: [_, _] = rs} = group(again.id)

    assert rs |> Enum.flat_map(& &1.chat) |> Enum.map(& &1.text) |> Enum.sort() == [
             "new rude",
             "old rude"
           ]

    assert Reports.waiting_count() == 1

    assert Reports.report(ann.id, again.id, "scam", nil) == {:error, :exists}
    assert Reports.report(ann.id, bo.id, "scam", nil) == {:error, :exists}
  end

  # (round 18) both his accounts reported, then he deletes the new one:
  # deleted (each report keeps the account it was about — never two open
  # under one key); the old one again: still "exists"
  test "both his accounts reported, then the new one deleted: deleted; each report its own", %{
    ann: ann,
    bo: bo
  } do
    old_line = said(bo, ann, "old rude", ann)
    :ok = AccountDeletion.delete(bo.id)
    again = user("g-bo", "Bo")
    :ok = Reports.report(ann.id, again.id, "harassment", nil, [said(again, ann, "new rude", ann)])
    :ok = Reports.report(ann.id, bo.id, "harassment", nil, [old_line])
    assert AccountDeletion.delete(again.id) == :ok
    assert [%{deleted: true, reports: [_, _]}] = Reports.open()
    assert Reports.report(ann.id, bo.id, "scam", nil) == {:error, :exists}
    assert Reports.report(ann.id, again.id, "scam", nil) == {:error, :exists}
  end

  # (round 18) two admins' Bans of a gone entry at once: one ban, one entry
  # in the log — the second "banned already"; a Dismiss between: nothing banned
  test "a second Ban landing in the first's gap: one ban, logged once", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)

    Hoodride.RaceHooks.set(:ban_checked, fn ->
      Hoodride.RaceHooks.clear()
      :ok = Moderation.ban(bo.id, "first", "admin1@x")
    end)

    assert Moderation.ban(bo.id, "second", "admin2@x") == {:error, :banned}
    assert Repo.aggregate(from(a in "admin_actions", where: a.action == "ban"), :count) == 1
  after
    Hoodride.RaceHooks.clear()
  end

  test "a Dismiss landing in a Ban's gap: nothing banned", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)

    Hoodride.RaceHooks.set(:ban_checked, fn ->
      Hoodride.RaceHooks.clear()
      :ok = Reports.dismiss(bo.id, "admin1@x")
    end)

    assert Moderation.ban(bo.id, "late", "admin2@x") == {:error, :not_found}
    refute Repo.exists?(from(b in "bans"))
  after
    Hoodride.RaceHooks.clear()
  end

  # (round 18) at the day's limit: a deleted account reported already —
  # "already reported", which is true (never "the day's limit")
  test "at the day's limit, a gone account reported already: exists", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    :ok = AccountDeletion.delete(bo.id)

    for i <- 1..Hoodride.Limits.reports_per_day() do
      {:ok, u} =
        Accounts.upsert_oauth_user(%{provider: "google", provider_id: "lim-#{i}", name: "L"})

      Reports.report(ann.id, u.id, "other", nil)
    end

    assert Reports.report(ann.id, bo.id, "scam", nil) == {:error, :exists}
  end

  # (round 18) Unban by an old id: a page's ban_at that isn't this ban's —
  # nothing; gone and not back — nothing
  test "Unban by an old id: a stale page or nobody back — none", %{bo: bo, cy: cy} do
    :ok = Moderation.ban(bo.id, "x", "admin@x")
    at = Accounts.get_user(bo.id).banned_at
    :ok = AccountDeletion.delete(bo.id)
    _again = user("g-bo", "Bo")
    assert Moderation.unban(bo.id, "admin@x", at - 1) == :none
    :ok = AccountDeletion.delete(cy.id)
    assert Moderation.unban(cy.id, "admin@x") == :none
  end

  test "never an account that never existed — none", %{ann: ann} do
    assert Reports.report(ann.id, 123_456_789_012, "scam", nil) == {:error, :none}
  end
end
