defmodule Hoodride.ModerationTest do
  @moduledoc """
  Bans and appeals (admin batch 2, part 2 — owner, 2026-12-11;
  Hoodride.Moderation). A ban: a reason always (the EU's DSA art. 17:
  a statement of reasons), the account out at once (signed out
  everywhere, a ride ended, off the map, chats ended), kept on the account
  AND as a hash of the sign-in (a deleted account made again stays
  banned). One appeal per ban; the admin lifts or keeps it; decided
  appeals deleted after Limits.appeal_keep_ms.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{Accounts, Admin, Moderation, Repo, SessionTokens}

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("bans")
    Repo.delete_all("admins")
    Repo.delete_all("admin_actions")
    :ok
  end

  defp user(sub, name \\ "Bo") do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: name})
    u
  end

  defp signed_in(u) do
    {:ok, raw} = SessionTokens.create(u.id, nil)
    raw
  end

  describe "banning" do
    test "a reason is required — blank or too long refused, nothing changed" do
      u = user("g-bo")
      assert Moderation.ban(u.id, "   ", "google:a") == {:error, :reason}
      too_long = String.duplicate("x", Hoodride.Limits.ban_reason_chars() + 1)
      assert Moderation.ban(u.id, too_long, "google:a") == {:error, :long}
      refute Moderation.banned?(Accounts.get_user(u.id))
    end

    test "banned: on the account, as a hash of the sign-in, recorded — and signed out everywhere" do
      u = user("g-bo")
      raw = signed_in(u)
      assert {:ok, _} = SessionTokens.lookup_as(raw, u.id)

      assert Moderation.ban(u.id, " Harassing riders in chat ", "google:a") == :ok

      b = Accounts.get_user(u.id)
      assert Moderation.banned?(b)
      assert b.ban_reason == "Harassing riders in chat"
      assert b.banned_by == "google:a"
      # the sign-in's KEYED hash (owner, 2026-12-12; ENISA's pseudonymisation
      # guidance: HMAC under a secret): a plain SHA-256 of "google:<id>" let
      # anyone with a copy of the database and someone's Google id see they
      # were banned — never that hash, but HMAC-SHA256 under the server's
      # ban key (from secret_key_base)
      assert [%{hash: hash}] = Repo.all(from(x in "bans", select: %{hash: x.hash}))
      refute hash == :crypto.hash(:sha256, "google:g-bo")
      secret = Application.fetch_env!(:hoodride, HoodrideWeb.Endpoint)[:secret_key_base]
      key = Plug.Crypto.KeyGenerator.generate(secret, "hoodride ban marker", length: 32)
      assert hash == :crypto.mac(:hmac, :sha256, key, "google:g-bo")

      assert [%{action: "ban", by: "google:a", note: "Harassing riders in chat"}] =
               Admin.actions()

      # out at once: the token gone (database and memory)
      assert SessionTokens.lookup_as(raw, u.id) == :error
    end

    # the database refusing the sign-out: before, the ban stood but its
    # sign-ins kept working (the session's mark comes only at sign-in) and
    # the admin was told "Banned." — now the ban and the sign-out are one
    # step: both or neither (review round 1)
    test "the sign-out refused by the database: nothing changed, the admin told" do
      u = user("g-bo")
      raw = signed_in(u)

      Repo.query!(
        "CREATE TRIGGER refuse_out BEFORE DELETE ON user_tokens BEGIN SELECT RAISE(ABORT, 'busy'); END"
      )

      assert Moderation.ban(u.id, "Spam", "google:a") == {:error, :failed}
      refute Moderation.banned?(Accounts.get_user(u.id))
      assert Repo.all(from(x in "bans", select: x.hash)) == []
      assert Admin.actions() == []
      assert {:ok, _} = SessionTokens.lookup_as(raw, u.id)
    end

    # a renewal checked its old token, then the ban signed the account
    # out, then the renewal wrote its new token: it outlived the ban (the
    # ban's delete didn't take the account's lock — review round 2)
    test "a renewal under way when the ban lands: its new token doesn't outlive the ban" do
      u = user("g-bo")
      raw = signed_in(u)
      me = self()
      on_exit(fn -> Application.delete_env(:hoodride, :session_tokens_hook) end)

      Application.put_env(:hoodride, :session_tokens_hook, fn
        :rotate_checked ->
          send(me, {:paused, self()})

          receive do
            :go -> :ok
          after
            3_000 -> :ok
          end

        _ ->
          :ok
      end)

      renewal = Task.async(fn -> SessionTokens.rotate(raw) end)
      assert_receive {:paused, renewer}, 2_000
      ban = Task.async(fn -> Moderation.ban(u.id, "Spam", "google:a") end)
      # (the ban waits for the account's lock — or, unfixed, runs at once:
      # its answer kept either way, never taken twice — round 8)
      early = Task.yield(ban, 300)
      send(renewer, :go)
      {:ok, new_raw} = Task.await(renewal)
      assert {:ok, :ok} = early || Task.yield(ban, 5_000)
      assert SessionTokens.lookup_as(new_raw, u.id) == :error
      assert Repo.all(from(t in "user_tokens", where: t.user_id == ^u.id, select: t.id)) == []
    end

    # (round 5) a form's textarea sends line breaks as \r\n: two lines
    # kept, as \n — they were refused
    test "a reason on two lines (a form's CRLF): kept" do
      u = user("g-bo")
      assert Moderation.ban(u.id, "line one\r\nline two", "google:a") == :ok
      assert Accounts.get_user(u.id).ban_reason == "line one\nline two"
    end

    # (round 6) a pasted tab: a space — it was refused as invisible
    test "a reason with a tab: kept, the tab a space" do
      u = user("g-bo")
      assert Moderation.ban(u.id, "one\ttwo", "google:a") == :ok
      assert Accounts.get_user(u.id).ban_reason == "one two"
    end

    # (round 6) banned already (a Ban form from the Reports page): nothing
    # replaced — the reason, the waiting appeal
    test "banned already: refused, the ban and its appeal as they were" do
      u = user("g-bo")
      :ok = Moderation.ban(u.id, "First", "google:a")
      :ok = Moderation.appeal(u.id, "sorry")
      assert Moderation.ban(u.id, "Second", "google:a") == {:error, :banned}
      assert Accounts.get_user(u.id).ban_reason == "First"
      assert [_] = Moderation.waiting_appeals()
    end

    test "a ride in progress ends; their own request is canceled" do
      rider = user("g-rider", "Ri")
      driver = user("g-bo")
      {:ok, _} = Hoodride.Rides.start_ride(rider.id, driver.id)
      assert Hoodride.Rides.ride_id_of_user(rider.id)

      assert Moderation.ban(driver.id, "Unsafe driving", "google:a") == :ok
      assert Hoodride.Rides.ride_id_of_user(rider.id) == nil
      assert Hoodride.Rides.ride_id_of_user(driver.id) == nil
    end

    test "their chats end, for the other person too" do
      ann = user("g-ann", "Ann")
      bo = user("g-bo")
      {:ok, _} = Hoodride.Chat.send_message(%{id: ann.id, name: "Ann", photo: nil}, bo.id, "hi")
      assert Hoodride.Chat.conversations_for(ann.id) != []

      HoodrideWeb.Endpoint.subscribe("user:#{ann.id}")
      assert Moderation.ban(bo.id, "Spam", "google:a") == :ok
      assert Hoodride.Chat.conversations_for(ann.id) == []
      # (round 61) ended as a block ends it — no reason (owner: "chats end
      # like a block"): it went as the sweeper's, and Ann read "they've
      # been away a while" — untrue, a reason the server never gave
      assert_receive %Phoenix.Socket.Broadcast{event: "chat_closed", payload: payload}
      assert payload.reason == "ended"
      refute Map.has_key?(payload, :ended_by)
    end

    test "never an admin (remove them as admin first)" do
      u = user("g-bo")
      Repo.insert_all("admins", [%{identity: "google:g-bo", inserted_at: 1}])
      assert Moderation.ban(u.id, "x", "google:a") == {:error, :admin}
      refute Moderation.banned?(Accounts.get_user(u.id))
    end

    test "no such account" do
      assert Moderation.ban(123, "x", "google:a") == {:error, :not_found}
    end

    test "is this account in a ride now (the admin is warned before a ban ends it)" do
      rider = user("g-rider", "Ri")
      driver = user("g-bo")
      refute Moderation.in_ride?(driver.id)
      {:ok, _} = Hoodride.Rides.start_ride(rider.id, driver.id)
      assert Moderation.in_ride?(driver.id)
    end
  end

  describe "the ban stays with the sign-in" do
    test "the account deleted and made again with the same Google account: banned again, the reason with it" do
      u = user("g-bo")
      :ok = Moderation.ban(u.id, "Fake profile", "google:a")
      :ok = Hoodride.AccountDeletion.delete(u.id)
      assert Accounts.get_user(u.id) == nil

      again = user("g-bo")
      assert again.id != u.id
      assert Moderation.banned?(again)
      assert again.ban_reason == "Fake profile"
    end

    # one appeal per ban: deleting the account and signing up again with
    # the same Google account brought a fresh appeal each time (review
    # round 1). Kept stays kept; one that vanished undecided with its
    # account may be sent again (still one waiting at most).
    test "an appeal kept, the account deleted and made again: still kept, no new appeal" do
      u = user("g-bo")
      :ok = Moderation.ban(u.id, "Spam", "google:a")
      :ok = Moderation.appeal(u.id, "sorry")
      [a] = Moderation.waiting_appeals()
      :ok = Moderation.decide(a.id, :keep, "google:a")
      :ok = Hoodride.AccountDeletion.delete(u.id)

      again = user("g-bo")
      assert Moderation.banned?(again)
      assert %{status: "kept"} = Moderation.appeal_of(again)
      assert Moderation.appeal(again.id, "sorry again") == {:error, :exists}
      assert Moderation.waiting_appeals() == []

      # banned anew later (lifted, then banned again): a new appeal
      :ok = Moderation.unban(again.id, "google:a")
      Repo.query!("UPDATE appeals SET ban_at = ban_at - 10")
      :ok = Moderation.ban(again.id, "Spam again", "google:a")
      assert Moderation.appeal_of(Accounts.get_user(again.id)) == nil
      assert Moderation.appeal(again.id, "really") == :ok
    end

    test "an appeal still waiting, the account deleted and made again: may appeal again" do
      u = user("g-bo")
      :ok = Moderation.ban(u.id, "Spam", "google:a")
      :ok = Moderation.appeal(u.id, "sorry")
      :ok = Hoodride.AccountDeletion.delete(u.id)

      again = user("g-bo")
      assert Moderation.appeal_of(again) == nil
      assert Moderation.appeal(again.id, "sorry") == :ok
      assert [_] = Moderation.waiting_appeals()
    end

    test "another Google account: not banned" do
      u = user("g-bo")
      :ok = Moderation.ban(u.id, "x", "google:a")
      refute Moderation.banned?(user("g-other"))
    end
  end

  describe "unbanning" do
    test "the account free again, the hash gone, recorded" do
      u = user("g-bo")
      :ok = Moderation.ban(u.id, "x", "google:a")
      assert Moderation.unban(u.id, "google:a") == :ok
      refute Moderation.banned?(Accounts.get_user(u.id))
      assert Repo.aggregate("bans", :count) == 0
      assert [%{action: "unban"} | _] = Admin.actions()
    end

    # (review round 2) an old People page's "Lift ban": the ban it showed
    # only — never a newer one made since
    test "lifting the ban a page showed: a newer ban stays" do
      u = user("g-bo")
      :ok = Moderation.ban(u.id, "x", "google:a")
      [%{banned_at: shown}] = Moderation.search("Bo")
      Repo.query!("UPDATE users SET banned_at = banned_at + 10 WHERE id = ?", [u.id])
      assert Moderation.unban(u.id, "google:a", shown) == :none
      assert Moderation.banned?(Accounts.get_user(u.id))
      assert Moderation.unban(u.id, "google:a", shown + 10) == :ok
    end

    test "not banned: :none" do
      u = user("g-bo")
      assert Moderation.unban(u.id, "google:a") == :none
    end
  end

  describe "appeals" do
    setup do
      u = user("g-bo")
      :ok = Moderation.ban(u.id, "Spam", "google:a")
      %{u: u}
    end

    test "one per ban; the message trimmed; status waiting", %{u: u} do
      assert Moderation.appeal(u.id, "  I wasn't spamming  ") == :ok
      assert Moderation.appeal(u.id, "again") == {:error, :exists}

      assert %{status: "waiting", message: "I wasn't spamming"} =
               Moderation.appeal_of(Accounts.get_user(u.id))
    end

    test "two sent at the same moment: one kept", %{u: u} do
      results =
        for m <- ["one", "two"] do
          Task.async(fn -> Moderation.appeal(u.id, m) end)
        end
        |> Task.await_many()

      assert Enum.sort(results) == [:ok, {:error, :exists}]
      assert Repo.aggregate("appeals", :count) == 1
    end

    test "empty or too long refused", %{u: u} do
      assert Moderation.appeal(u.id, "  ") == {:error, :message}
      too_long = String.duplicate("x", Hoodride.Limits.appeal_chars() + 1)
      assert Moderation.appeal(u.id, too_long) == {:error, :message}
    end

    test "not banned: no appeal" do
      free = user("g-free")
      assert Moderation.appeal(free.id, "hi") == {:error, :not_banned}
    end

    test "lifted: the ban gone, the appeal decided", %{u: u} do
      :ok = Moderation.appeal(u.id, "sorry")
      [a] = Moderation.waiting_appeals()
      assert a.name == "Bo" and a.reason == "Spam" and a.message == "sorry"
      assert Moderation.decide(a.id, :lift, "google:a") == :ok
      refute Moderation.banned?(Accounts.get_user(u.id))
      assert Moderation.waiting_appeals() == []
    end

    test "kept: still banned; they're told the decision stands — and can't appeal again", %{u: u} do
      :ok = Moderation.appeal(u.id, "sorry")
      [a] = Moderation.waiting_appeals()
      assert Moderation.decide(a.id, :keep, "google:a") == :ok
      b = Accounts.get_user(u.id)
      assert Moderation.banned?(b)
      assert %{status: "kept"} = Moderation.appeal_of(b)
      assert Moderation.appeal(u.id, "please") == {:error, :exists}
      # decided once
      assert Moderation.decide(a.id, :lift, "google:a") == :none
    end

    # lifted from People (not the Appeals page) while an appeal waited: the
    # appeal is decided with it — left waiting, it dropped off the admins'
    # list (it answers a ban that's gone) and the daily pass never deleted
    # it (data review, admin batch 2)
    test "the ban lifted from People: a waiting appeal is decided with it, then deleted in time",
         %{u: u} do
      :ok = Moderation.appeal(u.id, "sorry")
      assert Moderation.unban(u.id, "google:a") == :ok

      assert [[decision, decided_at]] =
               Repo.query!("SELECT decision, decided_at FROM appeals").rows

      assert decision == "lifted" and is_integer(decided_at)
      assert Moderation.waiting_appeals() == []
      keep_s = div(Hoodride.Limits.appeal_keep_ms(), 1000)
      assert Moderation.prune_appeals(System.os_time(:second) + keep_s + 60) == 1
    end

    # an admin's Appeals page open while the ban was lifted and a new one
    # made: "Lift" on the old appeal must not lift the NEW ban (review
    # round 1)
    test "an old appeal never lifts a newer ban", %{u: u} do
      :ok = Moderation.appeal(u.id, "sorry")
      [a] = Moderation.waiting_appeals()
      # lifted elsewhere and banned again a little later (its own second)
      Repo.query!("UPDATE appeals SET decided_at = NULL, decision = NULL")
      Repo.query!("UPDATE users SET banned_at = banned_at + 10")
      assert Moderation.decide(a.id, :lift, "google:a") == :none
      assert Moderation.banned?(Accounts.get_user(u.id))
    end

    test "lifted, banned again later: a new appeal for the new ban", %{u: u} do
      :ok = Moderation.appeal(u.id, "sorry")
      [a] = Moderation.waiting_appeals()
      :ok = Moderation.decide(a.id, :lift, "google:a")
      # (a later second: a new ban's own time)
      Repo.query!("UPDATE appeals SET ban_at = ban_at - 10")
      :ok = Moderation.ban(u.id, "Spam again", "google:a")
      assert Moderation.appeal_of(Accounts.get_user(u.id)) == nil
      assert Moderation.appeal(u.id, "really") == :ok
    end

    test "decided appeals deleted after the keeping time; waiting ones never", %{u: u} do
      :ok = Moderation.appeal(u.id, "sorry")
      other = user("g-other", "Ot")
      :ok = Moderation.ban(other.id, "x", "google:a")
      :ok = Moderation.appeal(other.id, "me too")
      [a | _] = Moderation.waiting_appeals()
      :ok = Moderation.decide(a.id, :keep, "google:a")

      keep_s = div(Hoodride.Limits.appeal_keep_ms(), 1000)
      now = System.os_time(:second)
      assert Moderation.prune_appeals(now + keep_s - 60) == 0
      assert Moderation.prune_appeals(now + keep_s + 60) == 1
      # the waiting one stays, however old
      assert Moderation.prune_appeals(now + 10 * keep_s) == 0
      assert Repo.aggregate("appeals", :count) == 1
    end
  end

  describe "the daily pass (Hoodride.TokenPrune) deletes old decided appeals too" do
    test "an appeal decided longer ago than the keeping time: gone after the pass" do
      u = user("g-bo")
      :ok = Moderation.ban(u.id, "x", "google:a")
      :ok = Moderation.appeal(u.id, "sorry")
      [a] = Moderation.waiting_appeals()
      :ok = Moderation.decide(a.id, :keep, "google:a")
      old = System.os_time(:second) - div(Hoodride.Limits.appeal_keep_ms(), 1000) - 60
      Repo.query!("UPDATE appeals SET decided_at = ?1", [old])

      assert {:ok, _} = Hoodride.TokenPrune.daily()
      assert Repo.aggregate("appeals", :count) == 0
    end
  end

  describe "finding people (the admin's People search)" do
    test "by name, any case, part of it; banned ones marked" do
      _ = user("g-1", "Maria Lopez")
      b = user("g-2", "Mario")
      _ = user("g-3", "Ann")
      :ok = Moderation.ban(b.id, "x", "google:a")

      found = Moderation.search("mar")
      assert Enum.map(found, & &1.name) |> Enum.sort() == ["Maria Lopez", "Mario"]
      assert Enum.find(found, &(&1.name == "Mario")).banned
      refute Enum.find(found, &(&1.name == "Maria Lopez")).banned
    end

    # (round 17) any case in any alphabet — SQLite's LIKE matches a-z only
    # across case: "анна" didn't find Анна
    test "any case beyond a-z: Анна, Émile, Øystein" do
      _ = user("g-1", "Анна")
      _ = user("g-2", "Émile")
      _ = user("g-3", "Øystein")
      assert Enum.map(Moderation.search("анна"), & &1.name) == ["Анна"]
      assert Enum.map(Moderation.search("émile"), & &1.name) == ["Émile"]
      assert Enum.map(Moderation.search("øystein"), & &1.name) == ["Øystein"]
      assert Enum.map(Moderation.search("ЭМИЛЬ"), & &1.name) == []
      assert Enum.map(Moderation.search("ÉMILE"), & &1.name) == ["Émile"]
    end

    test "LIKE's own characters are only characters" do
      _ = user("g-1", "100% Real")
      _ = user("g-2", "Ann")
      assert Enum.map(Moderation.search("%"), & &1.name) == ["100% Real"]
      assert Moderation.search("_") == []
    end

    test "at most Limits.people_search_results" do
      n = Hoodride.Limits.people_search_results()
      for i <- 1..(n + 3), do: user("g-#{i}", "Same #{i}")
      assert length(Moderation.search("same")) == n
    end
  end

  # (next batch, owner OK 2026-12-20) the Decided view: decided appeals,
  # newest decision first, n at a time — never a waiting one
  describe "decided_appeals_page/2" do
    test "decided only, newest decision first, with what and who; paged without gaps" do
      {:ok, a} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "google",
          provider_id: "d-a",
          name: "Ada"
        })

      {:ok, b} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "google",
          provider_id: "d-b",
          name: "Ben"
        })

      {:ok, c} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "google",
          provider_id: "d-c",
          name: "Cal"
        })

      for u <- [a, b, c] do
        :ok = Moderation.ban(u.id, "spam", "google:g-admin")
        :ok = Moderation.appeal(u.id, "sorry " <> u.name)
      end

      [ida, idb, _] =
        Enum.map(
          [a, b, c],
          &Repo.one(from(x in "appeals", where: x.user_id == ^&1.id, select: x.id))
        )

      Repo.query!(
        "UPDATE appeals SET decided_at = 1000, decision = 'lifted', decided_by = 'google:g-admin' WHERE id = ?1",
        [ida]
      )

      Repo.query!(
        "UPDATE appeals SET decided_at = 2000, decision = 'kept', decided_by = 'google:g-admin' WHERE id = ?1",
        [idb]
      )

      # (Cal's waits: never in it)

      {page, nil} = Moderation.decided_appeals_page(nil, 50)
      assert Enum.map(page, &{&1.name, &1.decision}) == [{"Ben", "kept"}, {"Ada", "lifted"}]
      assert hd(page).message == "sorry Ben" and hd(page).decided_by == "google:g-admin"

      {[first], next} = Moderation.decided_appeals_page(nil, 1)
      {[second], nil} = Moderation.decided_appeals_page(next, 1)
      assert {first.name, second.name} == {"Ben", "Ada"}
    end

    # (review round N1 test gap) each decision made the real way —
    # Moderation.decide/3, as the Appeals page's Lift and Keep — then shown
    # as made: never a word the page doesn't know
    test "lifted and kept by the real decision: shown as each" do
      for {sub, how, word} <- [{"d-l", :lift, "lifted"}, {"d-k", :keep, "kept"}] do
        {:ok, u} =
          Hoodride.Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: sub})

        :ok = Moderation.ban(u.id, "spam", "google:g-admin")
        :ok = Moderation.appeal(u.id, "please")
        id = Repo.one(from(a in "appeals", where: a.user_id == ^u.id, select: a.id))
        assert Moderation.decide(id, how, "google:g-admin") == :ok
        {page, _} = Moderation.decided_appeals_page(nil, 50)
        assert Enum.find(page, &(&1.name == sub)).decision == word
      end
    end
  end
end
