defmodule Hoodride.ReportsTest do
  @moduledoc """
  Reports (admin batch 2, part 4 — owner, 2026-12-11; Hoodride.Reports):
  a reason from a short list, details optional; one open report per
  reporter per person; Limits.reports_per_day a day; "Also block them";
  the admins see each reported person with how many DIFFERENT people
  reported them, and ban or dismiss; decided reports deleted after
  Limits.report_keep_ms. The reported person is never told.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{Accounts, Admin, Reports, Repo}

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    # (the in-memory reporting-off set: never left to a later test file —
    # account ids repeat after a rollback: round 65)
    on_exit(&Hoodride.Reports.forget_off/0)
    Repo.delete_all("admin_actions")
    :ok
  end

  defp user(sub, name) do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: sub, name: name})
    u
  end

  setup do
    %{ann: user("g-ann", "Ann"), bo: user("g-bo", "Bo"), cy: user("g-cy", "Cy")}
  end

  test "the reasons: a short fixed list" do
    assert Reports.reasons() == ~w(harassment unsafe_driving scam fake_profile other)
  end

  test "sent: kept with its reason and details", %{ann: ann, bo: bo} do
    assert Reports.report(ann.id, bo.id, "harassment", "  Rude in chat  ") == :ok
    assert [%{target_id: tid, name: "Bo", reporters: 1, reports: [r]}] = Reports.open()
    assert tid == bo.id
    assert r.reason == "harassment" and r.details == "Rude in chat" and r.reporter == "Ann"
  end

  test "one open report per person: a second waits until an admin has dealt with the first", %{
    ann: ann,
    bo: bo
  } do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)
    assert Reports.report(ann.id, bo.id, "harassment", nil) == {:error, :exists}
    :ok = Reports.dismiss(bo.id, "google:a")
    assert Reports.report(ann.id, bo.id, "harassment", nil) == :ok
  end

  test "two at the same moment: one kept", %{ann: ann, bo: bo} do
    results =
      for r <- ["scam", "other"], do: Task.async(fn -> Reports.report(ann.id, bo.id, r, nil) end)

    assert results |> Task.await_many() |> Enum.sort() == [:ok, {:error, :exists}]
  end

  test "counted by DIFFERENT people", %{ann: ann, bo: bo, cy: cy} do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)
    :ok = Reports.report(cy.id, bo.id, "scam", nil)
    assert [%{reporters: 2}] = Reports.open()
    assert Reports.waiting_count() == 1
  end

  test "refused: yourself, a reason not on the list, details too long, someone gone", %{
    ann: ann,
    bo: bo
  } do
    assert Reports.report(ann.id, ann.id, "scam", nil) == {:error, :self}
    assert Reports.report(ann.id, bo.id, "because", nil) == {:error, :reason}
    long = String.duplicate("x", Hoodride.Limits.report_details_chars() + 1)
    assert Reports.report(ann.id, bo.id, "scam", long) == {:error, :details}
    assert Reports.report(ann.id, 123, "scam", nil) == {:error, :none}
    assert Reports.open() == []
  end

  test "at most Limits.reports_per_day a day; a refused one costs nothing", %{ann: ann} do
    n = Hoodride.Limits.reports_per_day()
    people = for i <- 1..(n + 1), do: user("g-t#{i}", "T#{i}")
    # (refused: not counted)
    assert Reports.report(ann.id, hd(people).id, "nope", nil) == {:error, :reason}

    for p <- Enum.take(people, n), do: assert(Reports.report(ann.id, p.id, "other", nil) == :ok)
    assert Reports.report(ann.id, List.last(people).id, "other", nil) == {:error, :rate_limited}
  end

  # (round 15) at the day's limit, someone already reported (a resend whose
  # first answer was lost): "already reported" — true — never "too many
  # today", which skipped the block asked for with it
  test "at the day's limit, someone already reported: :exists, not :rate_limited", %{ann: ann} do
    n = Hoodride.Limits.reports_per_day()
    people = for i <- 1..n, do: user("g-u#{i}", "U#{i}")
    for p <- people, do: assert(Reports.report(ann.id, p.id, "other", nil) == :ok)
    assert Reports.report(ann.id, List.last(people).id, "other", nil) == {:error, :exists}
  end

  # (review round 2) the database refusing a report: the day's count given
  # back — it was spent with nothing kept
  test "the database refusing a report costs nothing", %{ann: ann, bo: bo} do
    Repo.query!(
      "CREATE TRIGGER refuse_rep BEFORE INSERT ON reports BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    for _ <- 1..Hoodride.Limits.reports_per_day(),
        do: assert_raise(Exqlite.Error, fn -> Reports.report(ann.id, bo.id, "scam", nil) end)

    Repo.query!("DROP TRIGGER refuse_rep")
    assert Reports.report(ann.id, bo.id, "scam", nil) == :ok
  end

  # (round 6) a pasted tab in the details: kept as a space
  test "details with a tab: kept", %{ann: ann, bo: bo} do
    assert Reports.report(ann.id, bo.id, "other", "one\ttwo") == :ok
  end

  test "dismissed: out of the list, recorded", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)
    assert Reports.dismiss(bo.id, "google:a") == :ok
    assert Reports.open() == []
    assert [%{action: "dismiss_reports", by: "google:a"} | _] = Admin.actions()
  end

  # (review round 2) the record failing: nothing dismissed — every
  # decision is recorded, never one without the other
  test "dismissed and recorded together: the record refused, nothing dismissed", %{
    ann: ann,
    bo: bo
  } do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)

    Repo.query!(
      "CREATE TRIGGER refuse_log BEFORE INSERT ON admin_actions BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    assert_raise Exqlite.Error, fn -> Reports.dismiss(bo.id, "google:a") end
    assert [%{target_id: id}] = Reports.open()
    assert id == bo.id
    assert Reports.dismiss(bo.id + 999_999, "google:a") == :none
  end

  test "banned (Moderation.ban): the person's open reports decided with it", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)
    :ok = Hoodride.Moderation.ban(bo.id, "Scamming riders", "google:a")
    assert Reports.open() == []
  end

  test "decided reports deleted after the keeping time; open ones never", %{
    ann: ann,
    bo: bo,
    cy: cy
  } do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)
    :ok = Reports.dismiss(bo.id, "google:a")
    :ok = Reports.report(cy.id, ann.id, "other", nil)
    keep_s = div(Hoodride.Limits.report_keep_ms(), 1000)
    now = System.os_time(:second)
    assert Reports.prune(now + keep_s - 60) == 0
    assert Reports.prune(now + keep_s + 60) == 1
    assert Reports.prune(now + 10 * keep_s) == 0
    assert Repo.aggregate("reports", :count) == 1
  end

  test "the daily pass deletes them too (Hoodride.TokenPrune)", %{ann: ann, bo: bo} do
    :ok = Reports.report(ann.id, bo.id, "scam", nil)
    :ok = Reports.dismiss(bo.id, "google:a")
    old = System.os_time(:second) - div(Hoodride.Limits.report_keep_ms(), 1000) - 60
    Repo.query!("UPDATE reports SET decided_at = ?1", [old])
    assert {:ok, _} = Hoodride.TokenPrune.daily()
    assert Repo.aggregate("reports", :count) == 0
  end

  # (owner, 2026-12-12) each report notes whether each side was riding or
  # driving when it was sent: in a ride together, their ride's roles; else
  # a car on the map is driving, anyone else riding
  describe "roles" do
    test "in a ride: the ride's roles", %{ann: ann, bo: bo} do
      {:ok, _} = Hoodride.Rides.start_ride(ann.id, bo.id)
      :ok = Reports.report(ann.id, bo.id, "unsafe_driving", nil)
      assert [%{reports: [r]}] = Reports.open()
      assert {r.reporter_role, r.target_role} == {"rider", "driver"}
    end

    # (round 63) in a ride whose process can't answer (busy, or just
    # ending): unknown — never guessed from the map, where a driver in a
    # ride isn't (they were stored "rider")
    test "in a ride that can't say: unknown, never a guess", %{ann: ann} do
      :ets.insert(:rides_by_user, {ann.id, "no-such-ride"})
      on_exit(fn -> :ets.delete(:rides_by_user, ann.id) end)
      assert Reports.role(ann.id) == nil
    end

    test "not in a ride: a car on the map drives, anyone else rides", %{ann: ann, bo: bo} do
      Hoodride.Geo.user_connected(ann.id)
      Hoodride.Geo.driver_update(%{id: ann.id, name: "Ann", photo: nil}, "rpA", "rpA-s", [])

      _ =
        :sys.get_state(
          GenServer.whereis({:via, PartitionSupervisor, {Hoodride.GeoWriters, ann.id}})
        )

      :ok = Reports.report(ann.id, bo.id, "harassment", nil)
      assert [%{reports: [r]}] = Reports.open()
      assert {r.reporter_role, r.target_role} == {"driver", "rider"}
    end
  end

  # (owner, 2026-12-12: "this person can't report anymore, and can report
  # again when allowed" — the EU DSA's article 23: suspend the notices of
  # someone who often sends unfounded ones) — recorded; their reports
  # already sent stay for an admin to decide
  describe "reporting turned off for an account" do
    test "refused while off, recorded; on again: reports as before", %{ann: ann, bo: bo, cy: cy} do
      :ok = Reports.report(ann.id, cy.id, "other", nil)
      assert Reports.stop_reports(ann.id, "google:a") == :ok
      assert Reports.reports_off?(ann.id)
      assert Reports.report(ann.id, bo.id, "harassment", nil) == {:error, :reports_off}
      # (the one already sent stays)
      assert [%{target_id: tid}] = Reports.open()
      assert tid == cy.id
      assert Reports.stop_reports(ann.id, "google:a") == :none

      assert Reports.allow_reports(ann.id, "google:a") == :ok
      refute Reports.reports_off?(ann.id)
      assert Reports.report(ann.id, bo.id, "harassment", nil) == :ok
      assert Reports.allow_reports(ann.id, "google:a") == :none

      actions = Admin.actions(10) |> Enum.map(& &1.action)
      assert "reports_off" in actions and "reports_on" in actions
    end

    test "no such account", _ do
      assert Reports.stop_reports(123, "google:a") == :none
    end
  end

  # (round 65) Dismiss from a page shown before a newer report came: only
  # the ones it showed — a safety report sent meanwhile was dismissed with
  # them, unseen (as Unban's ban_at: an old page never decides newer)
  test "dismissed up to the newest the page showed: a newer one stays open", %{
    ann: ann,
    bo: bo,
    cy: cy
  } do
    :ok = Reports.report(ann.id, bo.id, "harassment", nil)
    [%{upto: upto}] = Reports.open()
    :ok = Reports.report(cy.id, bo.id, "unsafe_driving", "after the page")
    assert Reports.dismiss(bo.id, "google:a", upto) == :ok
    assert [%{reports: [r]}] = Reports.open()
    assert r.details == "after the page"
    # (nothing up to that left: nothing done)
    assert Reports.dismiss(bo.id, "google:a", upto) == :none
  end
end
