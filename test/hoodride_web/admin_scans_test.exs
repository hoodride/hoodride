defmodule HoodrideWeb.AdminScansTest do
  # No admin page reads a whole table (owner, 2026-12-30): every page
  # opened, each query it made asked of SQLite itself (EXPLAIN QUERY PLAN).
  # A "SCAN" is refused unless it's named here, with why it's fine.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Admin, Approvals, Moderation, Repo, Reports}
  alias HoodrideWeb.AdminAuth

  @me "google:sc-ann"

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("settings")
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)

    [ann, bo, cy, di] =
      for {id, name} <- [{"sc-ann", "Ann"}, {"sc-bo", "Bo"}, {"sc-cy", "Cy"}, {"sc-di", "Di"}] do
        {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: id, name: name})
        u
      end

    :ok = Accounts.agree_to_terms(ann.id)
    Repo.insert_all("admins", [%{identity: @me, inserted_at: System.os_time(:second)}])
    # something in every list
    :ok = Reports.report(cy.id, bo.id, "other", "Rude")
    :ok = Moderation.ban(di.id, "Unsafe", @me)
    :ok = Moderation.appeal(di.id, "It wasn't me")
    :ok = Approvals.set_mode("everyone", @me)
    %{ann: ann}
  end

  @pages ~w(/admin /admin/stats /admin/waiting /admin/admins /admin/activity
            /admin/people /admin/people?q=bo /admin/approvals /admin/reports /admin/appeals
            /admin/people?view=approved /admin/people?view=rejected
            /admin/reports?view=resolved /admin/appeals?view=decided)

  test "every admin page: nothing reads a whole table", %{ann: ann} do
    for page <- @pages do
      {status, queries} = queries_of(ann, page)
      assert status == 200, page
      assert queries != [], page

      bad = for q <- queries, step <- scans(q), not fine?(step, q), do: {step, elem(q, 0)}
      assert bad == [], "#{page} reads a whole table: #{inspect(bad, pretty: true)}"
    end
  end

  test "the lists' next batches too: found, never walked to" do
    for {list, from} <- [
          {"users", fn -> Moderation.people_page("", {"Bo", 1}, 20) end},
          {"users_approved", fn -> Moderation.people_page("", {"Bo", 1}, 20, :approved) end},
          {"users_rejected", fn -> Moderation.people_page("", {"Bo", 1}, 20, :rejected) end},
          {"users", fn -> Approvals.waiting_page({1, 1}, 20) end},
          {"admin_actions", fn -> Admin.actions_page({9, 9}, 20) end},
          {"appeals", fn -> Moderation.decided_appeals_page({9, 9}, 20) end}
        ] do
      steps = steps_of(from)

      assert Enum.any?(steps, &(&1 =~ ~r/^SEARCH \w+ USING INDEX #{list}\w* \(.*[<>]/)),
             inspect(steps)

      refute Enum.any?(steps, &(&1 =~ "SCAN u0" or &1 =~ "SCAN a0")), inspect(steps)
    end
  end

  test "someone's deleted accounts: found by their code, not looked for among everyone's", %{
    ann: ann
  } do
    steps = steps_of(fn -> Hoodride.Blocks.old_ids(ann.id) end)

    assert Enum.any?(steps, &(&1 =~ ~r/^SEARCH d0 USING .*INDEX deleted_accounts_hash/)),
           inspect(steps)
  end

  # (SQLite looks for a deleted account's reports itself — "Child Key
  # Indices", sqlite.org/foreignkeys.html — and no plan shows it)
  test "an account's own reports: an index of their own" do
    {:ok, %{rows: rows}} =
      plan({"SELECT rowid FROM reports WHERE reporter_id = ?", [1]})

    assert Enum.any?(rows, &(List.last(&1) =~ "SEARCH reports USING")), inspect(rows)
  end

  defp steps_of(fun) do
    [_ | _] = queries = asked(fun)

    for q <- queries, {:ok, %{rows: rows}} = plan(q), [_, _, _, step] <- rows, do: step
  end

  # fine: few rows by nature, or the reading stops at the page's end
  defp fine?(step, {sql, _}) do
    cond do
      # a handful of admins
      sql =~ ~s(FROM "admins" AS a0) ->
        true

      # Home's count of the unapproved, from the index of only them (that
      # count alone: the waiting badge read from it reads nearly everyone)
      step == "SCAN u USING INDEX users_unapproved" ->
        sql =~ "WHERE u.approved_at IS NULL AND NOT"

      # only the approved, or only the turned down, A to Z (from everyone's
      # index: a few of them looked for among all)
      step =~ ~r/USING INDEX users_name_id_index/ and filtered?(sql) ->
        false

      step =~ ~r/USING INDEX users_(approved|rejected)$/ ->
        sql =~ "LIMIT"

      # in the index's order, stopping at the batch (the decided appeals:
      # newest first, so before any still waiting)
      step =~
          ~r/USING INDEX (users_name_id_index|admin_actions_at_index|appeals_decided_at_index)$/ ->
        sql =~ "LIMIT"

      # a search finds text anywhere in a name: no index can (few searches)
      sql =~ "LIKE" ->
        true

      true ->
        false
    end
  end

  defp filtered?(sql) do
    [_, where] = String.split(sql <> " WHERE ", " WHERE ", parts: 2)
    where =~ ~r/approved_at|rejected_at/
  end

  defp scans(q) do
    {:ok, %{rows: rows}} = plan(q)
    for [_, _, _, step] <- rows, step =~ ~r/^SCAN (?!\(|CONSTANT|json_each)/, do: step
  end

  defp plan({sql, params}), do: Repo.query("EXPLAIN QUERY PLAN " <> sql, params)

  defp queries_of(ann, page) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(ann.id)
      |> Map.put("admin_token", AdminAuth.new_session(@me, now, now))

    me = self()

    queries =
      asked(fn ->
        send(me, {:status, get(init_test_session(build_conn(), session), page).status})
      end)

    assert_received {:status, status}
    {status, queries}
  end

  # the SELECTs `fun` made (by this process: the page runs in it)
  defp asked(fun) do
    me = self()
    name = "scans-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      name,
      [:hoodride, :repo, :query],
      fn _, _, m, _ -> if self() == me, do: send(me, {:asked, m.query, m.params}) end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(name)
    end

    all_asked([])
  end

  defp all_asked(acc) do
    receive do
      {:asked, sql, params} -> all_asked([{sql, params} | acc])
    after
      0 ->
        for {sql, _} = q <- Enum.uniq_by(acc, &elem(&1, 0)), sql =~ ~r/^\s*(SELECT|WITH)/i, do: q
    end
  end
end
