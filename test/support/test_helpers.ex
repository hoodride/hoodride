defmodule Hoodride.TestHelpers do
  @moduledoc "Scrub all live (ETS + process) state between tests — the DB sandbox can't."

  @tables [
    # (the admin's pictures' bytes, kept after a first read — round 46:
    # never a test's picture served to the next)
    :brand_bytes,
    :ride_requests,
    :ride_requests_cancel_wanted,
    # an Accept's "at work" mark (tests plant them — full review, 2026-11-22)
    :ride_requests_accepting,
    :requests_by_driver,
    :rides_by_user,
    :chat_conversations,
    :chat_messages,
    :chat_by_user,
    :chat_spots,
    :chat_since,
    :chat_newest,
    :block_loaded,
    # sign-ins, read on demand (owner, 2026-11-17): a "loaded" mark left
    # from an earlier test (ids repeat once its database rolled back) would
    # skip the read
    :session_tokens,
    :session_token_links,
    :session_token_fresh,
    :session_token_by_user,
    :session_token_loaded,
    :chat_sent_ids,
    :request_spots,
    # a request's place among the messages
    :request_after,
    # …and its details (2026-12-04: missing here, one test's details leaked
    # into the next — found by the round B2 tests)
    :request_details,
    # each page's protocol (owner, 2026-12-05)
    :client_protocols,
    :geo_drivers,
    :geo_hands,
    :geo_presence,
    :geo_parents,
    :geo_agg,
    :geo_by_cell,
    :geo_members,
    :rate_budgets,
    :sign_in_failures,
    :sign_in_states,
    :socket_slots,
    :session_highest
  ]

  @doc """
  `bash` with `args` → `{output, exit code}` — its output written to a FILE
  and read back, not taken from the port's pipe: five times in a full run
  (Windows, Git Bash, under load) a script's exit code was right and its
  output came back empty (memory: errors-sh-mystery; 2026-12-08). Options:
  `env:` as System.cmd's; `stderr: false` drops stderr (else it's in the
  output, as `stderr_to_stdout: true`).
  """
  def bash_capture(args, opts \\ []) do
    out = Path.join(System.tmp_dir!(), "hr_bash_#{System.unique_integer([:positive])}.txt")

    redirect =
      if Keyword.get(opts, :stderr, true), do: ~s(> "$o" 2>&1), else: ~s(> "$o" 2>/dev/null)

    try do
      {_, code} =
        System.cmd("bash", ["-c", ~s(o="$1"; shift; "$@" ) <> redirect, "_", out, "bash" | args],
          env: Keyword.get(opts, :env, [])
        )

      {File.read!(out), code}
    after
      File.rm(out)
    end
  end

  @doc """
  The module of a migration file, for tests of its SQL. Loaded once per VM:
  a second `Code.require_file` returns nil (`mix test --repeat-until-failure`
  reruns the suite in the same VM).
  """
  def migration(path) do
    case Code.require_file(path) do
      [{mod, _}] ->
        :persistent_term.put({__MODULE__, path}, mod)
        mod

      nil ->
        :persistent_term.get({__MODULE__, path})
    end
  end

  @doc """
  An admin session's row, by the cookie's token: {identity, opened_at,
  seen_at} or nil (HoodrideWeb.AdminAuth — kept in the database only).
  """
  def admin_session(token) do
    h = Base.encode16(:crypto.hash(:sha256, token), case: :lower)

    Hoodride.Repo.query!(
      "SELECT identity, opened_at, seen_at FROM admin_sessions WHERE token_hash = ?1",
      [h]
    ).rows
    |> case do
      [[i, a, s]] -> {i, a, s}
      [] -> nil
    end
  end

  @doc """
  A signed-in session for `user_id`, as signing in makes it: a real sign-in
  token (Hoodride.SessionTokens) and the name, photo, provider and Terms
  version the session carries (HoodrideWeb.Auth reads no database).
  """
  def session_for(user_id) do
    user = Hoodride.Accounts.get_user(user_id) || raise "no account #{user_id}"
    {:ok, raw} = Hoodride.SessionTokens.create(user_id)

    %{
      "user_id" => user_id,
      "user_token" => raw,
      "name" => user.name,
      "photo" => user.photo,
      "provider" => user.provider,
      "terms_version" => user.terms_version
    }
    # (banned: the session marks it — HoodrideWeb.Auth.sign_in/2)
    |> then(fn s -> if user.banned_at, do: Map.put(s, "banned", true), else: s end)
  end

  @doc """
  As if `session`'s sign-in were made `ms` ago (and its real sign-in too, or
  `auth_ms` ago): in memory and the database alike.
  """
  def age_sign_in(%{"user_token" => raw} = session, ms, auth_ms \\ nil) do
    import Ecto.Query
    h = Hoodride.SessionTokens.hash(raw)
    # (its person not in memory — after a restart: read first, as a request would)
    _ = Hoodride.SessionTokens.lookup_hash(h)
    [{^h, uid, ins, auth}] = :ets.lookup(:session_tokens, h)
    {ins, auth} = {ins - ms, auth - (auth_ms || ms)}
    :ets.insert(:session_tokens, {h, uid, ins, auth})

    from(t in "user_tokens", where: t.token_hash == ^h)
    |> Hoodride.Repo.update_all(set: [inserted_at: ins, authenticated_at: auth])

    session
  end

  @doc """
  POST `body` as real JSON, as the app sends it (delete account and save car
  take JSON only — HoodrideWeb.JsonBody). ConnTest's own `post(conn, path,
  map)` sends a map as `multipart/mixed`.
  """
  def post_json(conn, path, body) do
    conn
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> Phoenix.ConnTest.dispatch(HoodrideWeb.Endpoint, :post, path, Jason.encode!(body))
  end

  @doc """
  What going online needs on file for `user_id`: a car (step 5) and a way
  riders can pay ("Payment I accept", owner 2026-12-02).
  """
  def give_car(user_id) do
    {:ok, _} =
      Hoodride.Accounts.set_car(user_id, %{
        "color" => "Blue",
        "make" => "Toyota",
        "model" => "Camry"
      })

    {:ok, _} = Hoodride.Accounts.set_payments(user_id, ["Cash"])
    :ok
  end

  @doc "A connection pass (socket token) for `user_id`, from a fresh sign-in."
  def socket_token_for(user_id) do
    session_for(user_id) |> HoodrideWeb.Auth.session_user() |> HoodrideWeb.Auth.socket_token()
  end

  @doc """
  Put app settings back as they were (`[{key, value}]`, saved before a test
  changed them). Restore, never just delete a setting the test config sets.
  For the rate budgets: not set = Hoodride.Limits' shipped number (ON);
  `nil` = off (config/test.exs: sign_in_budget, sign_in_failures) — a test
  that changed one of those puts `nil` back.
  """
  def restore_env(saved) do
    for {k, v} <- saved do
      case v do
        # saved by save_env/1: exactly as it was — set (even to nil), or not
        {:ok, value} -> Application.put_env(:hoodride, k, value)
        :error -> Application.delete_env(:hoodride, k)
        nil -> Application.delete_env(:hoodride, k)
        value -> Application.put_env(:hoodride, k, value)
      end
    end

    :ok
  end

  @doc """
  The app settings `keys` exactly as they are — set (even to nil: a budget
  switched off) or not set at all (a budget's shipped number) — for
  restore_env/1. (2026-11-12: saving with get_env read "not set" as nil, and
  restoring that switched every budget OFF for the tests after.)
  """
  def save_env(keys), do: for(k <- keys, do: {k, Application.fetch_env(:hoodride, k)})

  def scrub_live_state do
    # the hex counts' notes a previous test left still waiting in an
    # announcer: sent now, before the tables are emptied — not as a stray
    # extra count in this test (Hoodride.AggAnnouncer, 2026-11-23)
    Hoodride.Geo.flush_announcements()

    # kill ride processes leaked by a previous test (their timers and
    # registry entries would otherwise bleed into this one)
    for {_, pid, _, _} <- DynamicSupervisor.which_children(Hoodride.Rides.Supervisor) do
      DynamicSupervisor.terminate_child(Hoodride.Rides.Supervisor, pid)
    end

    for table <- @tables, do: :ets.delete_all_objects(table)
    # (reporting off, in memory: as loaded from this test's empty database —
    # never a query a hot-path test would count)
    Hoodride.Reports.forget_off()
    :ets.insert(:reports_off, {:loaded})
    # (the waiting messages' bytes with them)
    Hoodride.Chat.recount_waiting()
    # Hammer's shared rate counters (table named after the module): user ids
    # repeat across tests, so a leftover counter would leak between them
    :ets.delete_all_objects(Hoodride.RateLimit)
    :ok
  end

  @doc """
  The eight marketplace invariants — the single source of world-law, asserted
  by the sequential fuzzer after every op and by the concurrency storm.
  `scope: :geo` checks only the geo invariants (5–8), which the GeoWriter
  makes atomic — they must hold the moment the storm quiesces, sweep or not.
  Scope :all adds the request/ride invariants (1–4), whose cross-system races
  are healed by the sweep. `users` is the closed set of actors in play.
  """
  def assert_world_invariants(users, scope \\ :all) do
    import ExUnit.Assertions

    alias Hoodride.{Geo, Requests, Rides}

    if scope == :all do
      slots = :ets.tab2list(:rides_by_user)

      # 1. ride seats always come in consistent pairs pointing at a live ride
      for {user_id, ride_id} <- slots, is_binary(ride_id) do
        case Rides.get(ride_id) do
          {:ok, st} ->
            assert user_id in [st.rider, st.driver],
                   "seat #{user_id} points at ride #{ride_id} that doesn't include them"

            assert Rides.ride_id_of_user(st.rider) == ride_id
            assert Rides.ride_id_of_user(st.driver) == ride_id

          {:error, :gone} ->
            flunk("seat #{user_id} points at dead ride #{ride_id}")
        end
      end

      # 2. nobody is simultaneously riding and openly requesting
      for u <- users do
        in_ride = is_binary(Rides.ride_id_of_user(u.id))

        if in_ride do
          assert Requests.open_request_of(u.id) == nil,
                 "user #{u.id} is in a ride AND has an open request"
        end
      end

      # 3. no request targets a rider == driver (self-rides impossible)
      for {rider_id, driver_id, _ts} <- :ets.tab2list(:ride_requests) do
        assert rider_id != driver_id
      end

      # 4. nobody waits on an unavailable driver
      for {rider_id, driver_id, _ts} <- :ets.tab2list(:ride_requests) do
        assert Geo.driver_on_map?(driver_id),
               "request from #{rider_id} targets off-map driver #{driver_id}"

        assert not is_binary(Rides.ride_id_of_user(driver_id)),
               "request from #{rider_id} targets mid-ride driver #{driver_id}"
      end

      # 11. every open request is findable from its driver's side (the
      # per-driver index): a missing row would hide it from the driver's
      # reload and from decline-all. Scope :all — its one same-second gap
      # is closed by the sweep.
      for {rider_id, driver_id, _ts} <- :ets.tab2list(:ride_requests) do
        assert :ets.member(:requests_by_driver, {driver_id, rider_id}),
               "request #{rider_id}→#{driver_id} is missing from the driver index"
      end

      # 14. every live ride has its pair's conversation (opened at ride
      # start): the first mid-ride message is never a cold contact, and a
      # silent ride stays reachable after it ends
      for {user_id, ride_id} <- slots,
          is_binary(ride_id),
          {:ok, st} <- [Rides.get(ride_id)],
          user_id == st.rider do
        assert Hoodride.Chat.exists?(st.rider, st.driver),
               "ride #{ride_id} has no conversation between its two seats"
      end
    end

    # 5. supply and demand never overlap
    for {uid, _cell, _spot} <- :ets.tab2list(:geo_hands) do
      refute Geo.driver_on_map?(uid),
             "user #{uid} is simultaneously a driver and a raised hand"
    end

    # 6. mid-ride users are invisible: no car, no hand, no hex footprint
    for u <- users, is_binary(Rides.ride_id_of_user(u.id)) do
      refute Geo.driver_on_map?(u.id), "mid-ride user #{u.id} has a driver row"
      assert :ets.lookup(:geo_hands, u.id) == [], "mid-ride user #{u.id} has a hand up"
      assert :ets.lookup(:geo_parents, u.id) == [], "mid-ride user #{u.id} counts in a hex"
    end

    # 7. the instant aggregate layer always equals the truth
    expected =
      :ets.tab2list(:geo_parents)
      |> Enum.reduce(%{}, fn {_uid, role, cells}, acc ->
        Enum.reduce(cells, acc, fn cell, a ->
          Map.update(a, cell, tally_one(role), fn {d, h} -> tally_add(role, d, h) end)
        end)
      end)

    actual = :ets.tab2list(:geo_agg) |> Map.new(fn {c, d, h} -> {c, {d, h}} end)

    assert actual == expected,
           "aggregate drift: counters say #{inspect(actual)}, truth says #{inspect(expected)}"

    # 8. the tiers agree on who exists
    parents = :ets.tab2list(:geo_parents) |> Map.new(fn {uid, role, _} -> {uid, role} end)

    for {uid, _cell, _spot, _ts} <- :ets.tab2list(:geo_drivers) do
      assert parents[uid] == :driver,
             "driver #{uid} is on the street map but not counted at altitude"
    end

    for {uid, _cell, _spot} <- :ets.tab2list(:geo_hands) do
      assert parents[uid] == :hand,
             "hand #{uid} is on the street map but not counted at altitude"
    end

    for {uid, role} <- parents do
      fine =
        case role do
          :driver -> :ets.member(:geo_drivers, uid)
          :hand -> :ets.member(:geo_hands, uid)
        end

      assert fine, "user #{uid} counts at altitude as #{role} but has no street-map row"
    end

    # 10. the cell index equals the main tables EXACTLY: every driver/hand has
    # one index row with its cell and role, and every index row is backed by
    # a live driver/hand in that cell (no ghosts, no omissions)
    idx_expected =
      MapSet.new(
        for({id, cell, _, _} <- :ets.tab2list(:geo_drivers), do: {{cell, id}, :driver}) ++
          for({id, cell, _} <- :ets.tab2list(:geo_hands), do: {{cell, id}, :hand})
      )

    idx_actual = MapSet.new(:ets.tab2list(:geo_by_cell))

    assert idx_expected == idx_actual,
           "cell index drift — missing: #{inspect(MapSet.difference(idx_expected, idx_actual))}, " <>
             "stale: #{inspect(MapSet.difference(idx_actual, idx_expected))}"

    # 13. parent-cell membership equals the parents table EXACTLY: one row
    # {{cell, user}, role} per parent cell of every parents row — the
    # recount counts from membership, so a miss or stray here is a wrong count
    members_expected =
      MapSet.new(
        for {uid, role, cells} <- :ets.tab2list(:geo_parents),
            cell <- cells,
            do: {{cell, uid}, role}
      )

    members_actual = MapSet.new(:ets.tab2list(:geo_members))

    assert members_expected == members_actual,
           "membership drift — missing: #{inspect(MapSet.difference(members_expected, members_actual))}, " <>
             "stray: #{inspect(MapSet.difference(members_actual, members_expected))}"

    # 9. chat history is bounded and whole: at most 50 messages per
    # conversation, all ids distinct (no loss-by-duplication, no runaway)
    for {key, _last} <- Hoodride.Chat.all_conversations() do
      msgs = :ets.lookup(:chat_messages, key)
      ids = Enum.map(msgs, fn {_k, id, _s, _t, _ts} -> id end)
      assert length(ids) <= 50, "conversation #{inspect(key)} holds #{length(ids)} messages"
      assert length(Enum.uniq(ids)) == length(ids), "duplicate message ids in #{inspect(key)}"

      # 12. every conversation is findable from BOTH sides (the per-user
      # index) — write order makes a miss impossible, sweep or not
      {a, b} = key

      assert :ets.member(:chat_by_user, {a, key}) and :ets.member(:chat_by_user, {b, key}),
             "conversation #{inspect(key)} is missing from the per-user index"
    end

    :ok
  end

  defp tally_one(:driver), do: {1, 0}
  defp tally_one(:hand), do: {0, 1}
  defp tally_add(:driver, d, h), do: {d + 1, h}
  defp tally_add(:hand, d, h), do: {d, h + 1}
end
