defmodule Hoodride.IndexAdminListsMigrationTest do
  # The admin lists' indexes (owner, 2026-12-30), added to a server that
  # already has accounts: every earlier migration run for real on a database
  # file of its own, accounts put in, then this one — forward and back.
  # Nothing changes but the indexes.
  use ExUnit.Case, async: false

  @moduletag :capture_log
  @moduletag :tmp_dir

  alias Hoodride.{Approvals, Moderation, Repo}

  @version 20_261_230_095_344
  @before 20_261_229_110_140

  test "accounts kept, the lists the same, forward and back", %{tmp_dir: dir} do
    {:ok, pid} =
      Repo.start_link(
        name: nil,
        database: Path.join(dir, "old.db"),
        pool: DBConnection.ConnectionPool,
        pool_size: 1
      )

    mine = Repo.put_dynamic_repo(pid)

    try do
      run(pid, :up, @before)

      for {id, name, applied, approved, rejected, banned} <- [
            {1, "Zoe", nil, nil, nil, nil},
            {2, "Ann", 200, nil, nil, nil},
            {3, "Ann", 100, nil, nil, nil},
            {4, "Bo", 50, 60, nil, nil},
            {5, "Cy", 50, nil, 70, nil},
            {6, "Di", 50, nil, nil, 80},
            {7, "Boss", 10, nil, nil, nil}
          ] do
        Repo.query!(
          "INSERT INTO users (id, provider, provider_id, name, inserted_at, updated_at, applied_at, approved_at, rejected_at, banned_at) VALUES (?, 'google', ?, ?, '2026-12-01T00:00:00', '2026-12-01T00:00:00', ?, ?, ?, ?)",
          [id, "g-#{id}", name, applied, approved, rejected, banned]
        )
      end

      Repo.insert_all("admins", [%{identity: "google:g-7", inserted_at: 1}])

      accounts = Repo.query!("SELECT * FROM users ORDER BY id").rows
      old = indexes()
      assert "users_applied_at_index" in old
      seen = lists()
      # (Ann 3 asked first; the approved, turned down, banned and the admin left out)
      assert %{waiting: [3, 2], badge: 2, unapproved: 5, people: [2, 3, 4, 7, 5, 6, 1]} = seen

      run(pid, :up, @version)

      assert Enum.sort(indexes() -- old) ==
               ~w(users_approved users_name_id_index users_rejected users_unapproved users_waiting)

      assert old -- indexes() == ["users_applied_at_index"]
      assert Repo.query!("SELECT * FROM users ORDER BY id").rows == accounts
      assert lists() == seen

      # approved: off both indexes at once
      Repo.query!("UPDATE users SET approved_at = 90 WHERE id = 3")
      assert %{waiting: [2], badge: 1, unapproved: 4} = lists()
      Repo.query!("UPDATE users SET approved_at = NULL WHERE id = 3")
      assert lists() == seen
      assert Repo.query!("PRAGMA integrity_check").rows == [["ok"]]

      run(pid, :down, @version)
      assert indexes() == old
      assert Repo.query!("SELECT * FROM users ORDER BY id").rows == accounts
      assert lists() == seen
    after
      Repo.put_dynamic_repo(mine)
      Supervisor.stop(pid)
    end
  end

  defp run(pid, way, to),
    do:
      Ecto.Migrator.run(Repo, "priv/repo/migrations", way, to: to, dynamic_repo: pid, log: false)

  defp indexes do
    Repo.query!(
      "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'users' ORDER BY name"
    ).rows
    |> List.flatten()
  end

  defp lists do
    {people, nil} = Moderation.people_page("", nil, 50)

    %{
      waiting: Approvals.waiting_ids(),
      badge: Approvals.waiting_count(),
      unapproved: Approvals.needing_count(),
      people: Enum.map(people, & &1.id)
    }
  end
end
