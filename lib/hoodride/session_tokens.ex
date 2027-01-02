defmodule Hoodride.SessionTokens do
  @moduledoc """
  Who is signed in, on which device — Phoenix's own design (phx.gen.auth
  session tokens), adapted (owner, 2026-11-08):

    * signing in makes a RANDOM token (32 bytes); the session cookie holds
      it, the `user_tokens` table only its SHA-256 (a copy of the table
      can't sign anyone in). A row per sign-in: a device's replaced ones
      stay until they expire or the cap needs room (they go before any
      device's current one — over_cap/3), so a device may hold several;
    * a token is valid 30 days from its making; while the app is in use it
      is REPLACED by a new one once it is a week old (`rotate/1`, as the
      standard's reissue) — so you're signed out 23 to 30 days after you
      last opened the app (from the last replacement). The old token
      simply expires, and never renews again (after the short lost-reply
      rescue — rotate/1): a stolen copy of an old cookie stops working
      within 30 days even while you keep using the app;
    * at most a YEAR after you really signed in (`authenticated_at`, carried
      over to each replacement): then once more "Sign in with Google";
    * signing out deletes EVERY token of the account (Hood Ride's sign-out is
      "on all your devices"); deleting the account deletes them with it.

  Read from MEMORY (`:session_tokens`) — the sign-ins of people IN USE
  (owner, 2026-11-17; as Hoodride.Blocks, one rule: Hoodride.Presence): a
  person's are read from the database, in one query, the first time a
  request or connect needs them, and dropped by the Sweeper once they're
  not around (read again when next needed). So no database read per
  request — the capacity test's thousands of connects at once ran the pool
  dry — but memory grows with who's in use, not with every sign-in ever
  made (they were all loaded at start-up: ~128 bytes each, 1M ≈ 128 MB). A
  token not in memory is looked up by its hash (an index); unknown: not
  signed in — no memory of "not found" (the cookie is signed and encrypted,
  a connection pass signed and a day old at most: a made-up value never
  gets this far). The database unable to answer: `:unavailable` — the
  request is "try again" (503), NEVER "signed out". Every change writes the
  DATABASE FIRST, then memory, and takes the account's lock (`:global.trans`
  on this one node), so two changes of one account never interleave: a
  replacement can't slip in between a sign-out's database step and its
  memory step and bring a signed-out session back. The changes run in the
  caller (no extra process to crash or fall behind).

  Before this, a sign-in was a signed cookie with its sign-in time, checked
  against a list of sign-out times; a connection pass made DURING a sign-out
  carried a later time and stayed valid for a day (server review,
  2026-11-08). A pass now names its token, which the sign-out deletes.
  """
  import Ecto.Query
  require Logger

  alias Hoodride.Repo

  @table :session_tokens
  # a replaced token → its replacement: {old_hash, new_hash, user_id}
  # (the database's `replaced_by`)
  @links :session_token_links
  # replacements not used yet by any request: {hash, user_id} (the
  # database's `unused`, so a restart doesn't forget a lost reply)
  @fresh :session_token_fresh
  # {user_id, load number}: this person's sign-ins are in memory (all of
  # them: the cap and the renewal rules need the whole account; the number:
  # each load's own — read_loaded)
  @loaded :session_token_loaded
  # {{user_id, hash}}: which sign-ins are whose — sorted, so one person's are
  # a quick range, not a scan of everyone's (the second review, 2026-11-18:
  # dropping 4,000 people after a restart scanned every table 4,000 times —
  # 40 s for one pass). Only ever a list of CANDIDATES: a hash here whose
  # row is gone (expired, replaced) is harmless, removed with its person
  @by_user :session_token_by_user
  @valid_ms Hoodride.Limits.sign_in_valid_ms()
  @rotate_after_ms Hoodride.Limits.sign_in_renew_after_ms()
  @cap_ms Hoodride.Limits.sign_in_max_age_ms()
  # the key fix (owner, 2026-11-12): at most this many sign-ins per account
  # (Limits.sign_ins_per_account: 4 = two devices, each holding two for a
  # moment while its renewal is unused; a third may be signed out — owner,
  # 2026-11-17). Over it, expired ones go first, then replaced ones nobody
  # needs (over_cap/3)
  @max_per_account Hoodride.Limits.sign_ins_per_account()
  # a replaced token is handed its replacement AGAIN while that is unused and
  # at most this old — its reply was lost, or requests went out together
  # (rotate/1). Later, never (sign-in review, 2026-12-05: the rescue had no
  # end, so a copy of the old cookie could renew days later, take the
  # phone's sign-in away and keep renewing)
  @lost_reply_window_ms Hoodride.Limits.lost_reply_window_ms()

  def init_table do
    # (one call per table: Hoodride.EtsTablesTest counts them)
    Hoodride.ETS.new(@table, [:named_table, :public, :set, read_concurrency: true])
    Hoodride.ETS.new(@links, [:named_table, :public, :set, read_concurrency: true])
    Hoodride.ETS.new(@fresh, [:named_table, :public, :set, read_concurrency: true])
    Hoodride.ETS.new(@loaded, [:named_table, :public, :set, read_concurrency: true])
    Hoodride.ETS.new(@by_user, [:named_table, :public, :ordered_set])
    :ok
  end

  @doc false
  def max_per_account, do: @max_per_account

  @doc """
  A request came with this token: a replacement is now in use (its reply
  arrived) — the token it replaced is never handed it again (rotate/1).
  """
  def used(hash) when is_binary(hash) do
    # (only the first use of a replacement does anything: a lookup)
    case :ets.lookup(@fresh, hash) do
      [{^hash, user_id}] ->
        # under the account's lock: never in the middle of a renewal
        # deciding whether to hand it out again (rotate/1); the database
        # first — if it can't, it stays unused here too, and the next
        # request tries again
        locked(user_id, fn ->
          if :ets.member(@fresh, hash) do
            from(t in "user_tokens", where: t.token_hash == ^hash)
            |> Repo.update_all(set: [unused: 0])

            :ets.delete(@fresh, hash)
          end
        end)

      [] ->
        :ok
    end

    :ok
  rescue
    e -> if Hoodride.Repo.down?(e), do: :ok, else: reraise(e, __STACKTRACE__)
  end

  @doc "The token's stored form (SHA-256)."
  def hash(raw) when is_binary(raw), do: :crypto.hash(:sha256, raw)

  # the replacement of the token `raw`: HMAC-SHA256 under the server's
  # renewal key of a random value drawn at the swap and `raw` (32 bytes, as
  # a random token) — worked out again on a retry without the replacement
  # being kept anywhere (rotate/1). The random value is kept only in the
  # database (user_tokens.renewal_salt): the key plus an old cookie can't
  # work out a later sign-in (derived from `raw` alone, the tokens made a
  # fixed chain — round 2, 2026-12-06), and a copy of the table has no token.
  # The key: from secret_key_base with its own salt — no other key the app
  # uses
  defp successor(raw, salt), do: :crypto.mac(:hmac, :sha256, renewal_key(), salt <> raw)

  defp renewal_key do
    case :persistent_term.get({__MODULE__, :renewal_key}, nil) do
      nil ->
        secret = Application.fetch_env!(:hoodride, HoodrideWeb.Endpoint)[:secret_key_base]
        key = Plug.Crypto.KeyGenerator.generate(secret, "hoodride sign-in renewal", length: 32)
        :persistent_term.put({__MODULE__, :renewal_key}, key)
        key

      key ->
        key
    end
  end

  # ---------- reads (memory; a person not in it read first) ----------

  @doc """
  The token behind a session cookie: `{:ok, info}` while valid (30 days from
  its making, a year from the real sign-in), `:error` when not, or
  `:unavailable` — not in memory and the database couldn't answer ("try
  again", never "signed out"). `info` =
  `%{user_id, hash, inserted_at, authenticated_at}`.
  """
  def lookup(raw, now \\ now()),
    do: if(is_binary(raw), do: lookup_hash(hash(raw), now), else: :error)

  @doc """
  Any sign-in of `user_id` left? A sign-out or a deletion removes every one
  (revoke_all, forget) before it looks for a ride (A1: a ride's start asks
  this of its rider — Requests.accept). Not in memory: read first; the
  database unable to answer: false (no ride starts on a guess). Only a
  VALID one counts: an expired one the Sweeper hasn't cleared yet is no
  sign-in (bug list; 2026-11-22).
  """
  def any?(user_id) do
    now = now()
    any = fn -> Enum.any?(mine(user_id), fn {_, ins, auth} -> valid?(ins, auth, now) end) end

    case read_loaded(user_id, any) do
      {:ok, any} -> any
      :unavailable -> false
    end
  end

  @doc """
  The token behind a session cookie, KNOWING WHOSE it should be — the
  cookie's own account (signed and encrypted: the server wrote it). The
  person's sign-ins are read if they aren't in memory (one query); once
  they are, memory has ALL of them: a token missing there is signed out —
  no database read, so a sign-out bites at once (hot paths: revocation
  with no read). `{:ok, info}`, `:error` or `:unavailable`.
  """
  def lookup_as(raw, user_id, now \\ now())

  def lookup_as(raw, user_id, now) when is_binary(raw),
    do: lookup_hash_as(hash(raw), user_id, now)

  def lookup_as(_raw, _user_id, _now), do: :error

  @doc "The same, by the stored form (a connection pass: its account and its token's hash)."
  def lookup_hash_as(hash, user_id, now \\ now())

  def lookup_hash_as(hash, user_id, now) when is_binary(hash) and is_integer(user_id) do
    case read_loaded(user_id, fn -> in_memory(hash, now) end) do
      {:ok, {:ok, %{user_id: ^user_id}} = ok} -> ok
      {:ok, _} -> :error
      :unavailable -> :unavailable
    end
  end

  def lookup_hash_as(_hash, _user_id, _now), do: :error

  @doc "By the stored form alone (whose not known: read by the hash first if not in memory)."
  def lookup_hash(hash, now \\ now())

  def lookup_hash(hash, now) when is_binary(hash) do
    case in_memory(hash, now) do
      :miss ->
        # not in memory: whose is it? (an index) — then all of theirs
        case load_by_hash(hash) do
          {:ok, user_id} ->
            case read_loaded(user_id, fn -> in_memory(hash, now) end) do
              {:ok, :miss} -> :error
              {:ok, found} -> found
              :unavailable -> :unavailable
            end

          other ->
            other
        end

      found ->
        found
    end
  end

  def lookup_hash(_, _now), do: :error

  defp in_memory(hash, now) do
    case :ets.lookup(@table, hash) do
      [{^hash, user_id, inserted_at, authenticated_at}] ->
        if valid?(inserted_at, authenticated_at, now),
          do:
            {:ok,
             %{
               user_id: user_id,
               hash: hash,
               inserted_at: inserted_at,
               authenticated_at: authenticated_at
             }},
          else: :error

      [] ->
        :miss
    end
  end

  # → {:ok, its owner} (theirs now in memory), :error (no such token),
  # :unavailable
  defp load_by_hash(hash) do
    hook(:owner)

    from(t in "user_tokens", where: t.token_hash == ^hash, select: t.user_id)
    |> Repo.one()
    |> case do
      nil ->
        :error

      user_id ->
        with :ok <- ensure(user_id), do: {:ok, user_id}
    end
  rescue
    e -> if Hoodride.Repo.down?(e), do: unavailable(), else: reraise(e, __STACKTRACE__)
  end

  @doc false
  def loaded?(user_id), do: :ets.member(@loaded, user_id)

  # each load's own number (the mark is {user_id, number}): nil — not loaded
  defp load_number(user_id) do
    case :ets.lookup(@loaded, user_id) do
      [{_, n}] -> n
      _ -> nil
    end
  end

  defp new_mark(user_id), do: {user_id, :erlang.unique_integer([:monotonic, :positive])}

  # Read memory for someone, KNOWING it's complete (owner, 2026-11-17 —
  # the capacity run: 1 join in ~3,000 refused "signed_out"): the load's
  # number, the read, then "the SAME load still?" — the Sweeper may have
  # dropped them in between (it takes the mark first, then the rows: a read
  # that could have missed rows always finds the mark gone or changed
  # after). A plain "still loaded?" couldn't tell a drop followed by a new
  # load (another request of theirs) from no drop: the read made while they
  # were gone was taken for the answer — signed out (fourth review,
  # 2026-11-19). Changed: read again. `{:ok, result}`, or `:unavailable` —
  # the database couldn't answer, or (never seen) dropped three times
  # running: "try again", never a guess
  defp read_loaded(user_id, fun, tries \\ 3)
  defp read_loaded(_user_id, _fun, 0), do: unavailable()

  defp read_loaded(user_id, fun, tries) do
    case ensure(user_id) do
      :ok ->
        n = load_number(user_id)
        # (tests: a pause between "loaded" and the read)
        hook(:checked)
        result = fun.()
        # (tests: a pause between the read and "the same load still?")
        hook(:read_done)

        if n != nil and load_number(user_id) == n,
          do: {:ok, result},
          else: read_loaded(user_id, fun, tries - 1)

      :unavailable ->
        :unavailable
    end
  end

  # this person's sign-ins in memory: `:ok` or `:unavailable`
  defp ensure(user_id) do
    if loaded?(user_id), do: :ok, else: locked(user_id, fn -> load_now(user_id) end)
  rescue
    e -> if Hoodride.Repo.down?(e), do: unavailable(), else: reraise(e, __STACKTRACE__)
  end

  defp unavailable do
    Logger.warning("sign-in: couldn't read from the database — 'try again'")
    :unavailable
  end

  # (under the account's lock — a change can't land between the read and
  # the write: a load and a change at the same moment, SessionTokensTest)
  # all of the account's rows, in ONE query: the tokens, which were
  # replaced and by what, which replacements no request has used yet (a
  # reply lost before the person was dropped still renews after)
  defp load_now(user_id) do
    if loaded?(user_id) do
      :ok
    else
      hook(:read)

      rows =
        from(t in "user_tokens",
          where: t.user_id == ^user_id,
          select: {t.token_hash, t.inserted_at, t.authenticated_at, t.replaced_by, t.unused}
        )
        |> Repo.all()

      hook(:loaded)

      for {h, ins, auth, replaced_by, unused} <- rows do
        :ets.insert(@table, {h, user_id, ins, auth})
        :ets.insert(@by_user, {{user_id, h}})
        if replaced_by, do: :ets.insert(@links, {h, replaced_by, user_id})
        if unused == 1, do: :ets.insert(@fresh, {h, user_id})
      end

      :ets.insert(@loaded, new_mark(user_id))
      :ok
    end
  end

  @doc false
  # The warm start (Hoodride.WarmStart): many people's sign-ins in ONE
  # query, as load_now/1 for each — all their rows, then the mark. Start-up
  # only, before the Sweeper and the web server: nothing else reads or
  # changes sign-ins yet, so no locks. Anyone already in memory is left as
  # is. Raises if the database can't answer (the warm start stops there).
  def preload_many(ids) do
    case Enum.reject(ids, &loaded?/1) do
      [] ->
        :ok

      ids ->
        hook(:read)

        rows =
          from(t in "user_tokens",
            where: t.user_id in ^ids,
            select:
              {t.user_id, t.token_hash, t.inserted_at, t.authenticated_at, t.replaced_by,
               t.unused}
          )
          |> Repo.all()

        for {user_id, h, ins, auth, replaced_by, unused} <- rows do
          :ets.insert(@table, {h, user_id, ins, auth})
          :ets.insert(@by_user, {{user_id, h}})
          if replaced_by, do: :ets.insert(@links, {h, replaced_by, user_id})
          if unused == 1, do: :ets.insert(@fresh, {h, user_id})
        end

        :ets.insert(@loaded, for(id <- ids, do: new_mark(id)))
        :ok
    end
  end

  # (tests: a pause at a step; nil in production)
  defp hook(step) do
    if hook = Application.get_env(:hoodride, :session_tokens_hook), do: hook.(step)
  end

  @doc "Is this token a week old (time to replace it — `rotate/1`)?"
  def due?(%{inserted_at: at}, now \\ now()), do: now - at >= @rotate_after_ms

  defp valid?(inserted_at, authenticated_at, now),
    do: now - inserted_at <= @valid_ms and now - authenticated_at <= @cap_ms

  # ---------- changes (the account's lock; database first, then memory) ----------

  @doc """
  Sign in: a new token for `user_id` — `{:ok, raw}` or `{:error, :unavailable}`.
  `previous` (the browser's last token, if any) is deleted when it is the
  same account's: signing in again (Refresh from Google, or the silent one
  after "Change on Google") never piles up rows. So is its replacement no
  request has used yet (most likely a lost reply). The token it
  replaced, if any, stays as it was — replaced: it never renews again
  (renewable/2), and the cap drops it before any device's current one
  (devices/2).
  """
  def create(user_id, previous \\ nil) do
    now = now()

    locked(user_id, fn ->
      # the account's others first: the cap counts them (not in memory
      # would read as none — a third device never dropping the oldest)
      :ok = load_now(user_id)
      raw = :crypto.strong_rand_bytes(32)
      h = hash(raw)
      old = previous_of(user_id, previous)
      gone = Enum.reject([old, unused_replacement(old)], &is_nil/1)
      # at most @max_per_account: signing in again and again without the
      # old cookie (a script) piled up a token each time (abuse review,
      # 2026-11-12)
      dropped = over_cap(user_id, 1 - length(gone), gone)

      Repo.transaction(fn ->
        delete_rows!(gone ++ dropped)
        insert!(user_id, h, now, now)
        # (the one it was renewed from: now this one's — still one sign-in,
        # ended together: revoke/2)
        if old do
          from(t in "user_tokens", where: t.user_id == ^user_id and t.replaced_by == ^old)
          |> Repo.update_all(set: [replaced_by: h])
        end

        prune_rows(now, user_id)
      end)

      # the new one in FIRST, then the old one out: never a moment with
      # none — a ride's start asks "any sign-in left?" of its rider (any?/1,
      # A1), and a rider signing in again (a Google refresh) would
      # read as signed out in between (third review, 2026-11-11)
      :ets.insert(@table, {h, user_id, now, now})
      :ets.insert(@by_user, {{user_id, h}})
      # (a test can look at the moment between the two; nil in production)
      if hook = Application.get_env(:hoodride, :session_tokens_hook), do: hook.(:replace)

      # (among the person's own, by key — never a read of everyone's links)
      for was <- if(old, do: :ets.select(@by_user, [{{{user_id, :"$1"}}, [], [:"$1"]}]), else: []),
          [{^was, ^old, _}] <- [:ets.lookup(@links, was)],
          do: :ets.insert(@links, {was, h, user_id})

      forget_hashes(gone ++ dropped)
      {:ok, raw}
    end)
  rescue
    _ in Ecto.ConstraintError -> {:error, :unavailable}
    e -> if Hoodride.Repo.down?(e), do: {:error, :unavailable}, else: reraise(e, __STACKTRACE__)
  end

  # the random value `old`'s replacement was made with (successor/2)
  defp renewal_salt(old) do
    from(t in "user_tokens", where: t.token_hash == ^old, select: t.renewal_salt)
    |> Repo.one()
  end

  # the replacement of `h` that no request has used yet (its reply was
  # lost), or nil
  defp unused_replacement(nil), do: nil

  defp unused_replacement(h) do
    case :ets.lookup(@links, h) do
      [{^h, succ, _}] -> if :ets.member(@fresh, succ), do: succ
      [] -> nil
    end
  end

  defp previous_of(user_id, previous) do
    with true <- is_binary(previous),
         h = hash(previous),
         [{^h, ^user_id, _, _}] <- :ets.lookup(@table, h),
         do: h,
         else: (_ -> nil)
  end

  @doc """
  Replace a week-old token (the standard's reissue): `{:ok, new_raw}`, or
  `:error` — the old token is gone (signed out meanwhile: nothing is made),
  already replaced (below), or the database couldn't (the old one simply
  stays in use). The real sign-in time carries over; the old token stays
  valid (requests already on their way carry it) and expires on its own.

  A token is replaced ONCE (the key fix, owner 2026-11-12): a replayed old
  cookie made a new token on every request — thousands a day, kept 30 days,
  reloaded at start-up.

  The replacement is not stored: it is DERIVED from the old token, a random
  value drawn at the swap (kept in the database only) and a server key
  (`successor/2`, HMAC-SHA256). So while it is unused and at most
  @lost_reply_window_ms old, the old token is handed the SAME replacement
  again — a phone whose reply was lost gets it on its very next try, and
  requests sent together all end with the same one (as Supabase: when the
  parent of the active token is used, the active token is returned; the
  provider windows: Okta 30 s by default, Cognito ≤ 60 s, Ory ≤ 5 min). The replacement itself is stored nowhere (the table
  has only hashes and the swap's random value), and it holds across a
  restart. Once used, or later: `:error`,
  never again. (It used to wait a minute, then take the unused replacement
  back and make another: the phone's own retry seconds after a lost reply
  was refused — sign-in review round 1, 2026-12-06.)
  """
  def rotate(raw) when is_binary(raw) do
    now = now()
    old = hash(raw)
    # the person not in memory (a restart, or dropped while away): read
    # first — else a phone whose reply was lost never renewed after a
    # restart (SessionTokensTest "a lost reply survives a restart")
    if :ets.lookup(@table, old) == [], do: load_by_hash(old)

    case :ets.lookup(@table, old) do
      [{^old, user_id, _, _}] ->
        locked(user_id, fn ->
          # re-checked INSIDE the lock: a sign-out may have just run
          with [{^old, ^user_id, ins, auth}] <- :ets.lookup(@table, old),
               true <- valid?(ins, auth, now),
               {:ok, nil} <- renewable(old, now) do
            salt = :crypto.strong_rand_bytes(16)
            new_raw = successor(raw, salt)
            h = hash(new_raw)
            dropped = over_cap(user_id, 1, [old])
            # (tests: a pause here, checked but not written — the moment a
            # ban's sign-out must not slip into: review round 2)
            if hook = Application.get_env(:hoodride, :session_tokens_hook),
              do: hook.(:rotate_checked)

            Repo.transaction(fn ->
              delete_rows!(dropped)
              insert!(user_id, h, now, auth, 1)
              # (its person's expired rows, as a sign-in does: someone who
              # only ever renews kept every one until a deploy)
              prune_rows(now, user_id)

              from(t in "user_tokens", where: t.token_hash == ^old)
              |> Repo.update_all(set: [replaced_by: h, renewal_salt: salt])
            end)

            # (tests: a pause here, between the database and memory — the
            # moment a sign-out must not slip into; nil in production)
            if hook = Application.get_env(:hoodride, :session_tokens_hook), do: hook.(:rotate)
            :ets.insert(@table, {h, user_id, now, auth})
            :ets.insert(@by_user, {{user_id, h}})
            :ets.insert(@fresh, {h, user_id})
            :ets.insert(@links, {old, h, user_id})
            forget_hashes(dropped)
            {:ok, new_raw}
          else
            # its replacement, unused and young: the same one again (a
            # lost reply, requests sent together) — worked out again from
            # the swap's random value, read from the database (only here:
            # rare). (One made before that value existed: none — no)
            {:again, succ} ->
              case renewal_salt(old) do
                salt when is_binary(salt) ->
                  again = successor(raw, salt)
                  if hash(again) == succ, do: {:ok, again}, else: :error

                _ ->
                  :error
              end

            _ ->
              :error
          end
        end)

      [] ->
        :error
    end
  rescue
    _ in Ecto.ConstraintError -> :error
    e -> if Hoodride.Repo.down?(e), do: :error, else: reraise(e, __STACKTRACE__)
  end

  def rotate(_), do: :error

  @doc """
  Ends ONE sign-in — the browser's, its account `user_id`, with every token
  it was renewed from or to (OWASP: one sign-in's IDs end together; a cookie
  from before a renewal was good up to 30 days) — its other devices kept (Switch accounts, AuthController). → :ok, also when it's gone
  already; the database refusing: `{:error, :failed}`, nothing changed.
  """
  def revoke(user_id, raw) when is_binary(raw) do
    locked(user_id, fn ->
      :ok = load_now(user_id)

      with h when h != nil <- previous_of(user_id, raw) do
        gone = renewals(user_id, h)
        delete_rows!(gone)
        forget_hashes(gone)
      end

      :ok
    end)
  rescue
    e -> if Hoodride.Repo.down?(e), do: {:error, :failed}, else: reraise(e, __STACKTRACE__)
  end

  # `h` and all it was renewed from and to (`replaced_by`, either way)
  defp renewals(user_id, h) do
    links =
      Repo.all(
        from(t in "user_tokens",
          where: t.user_id == ^user_id and not is_nil(t.replaced_by),
          select: {t.token_hash, t.replaced_by}
        )
      )

    grow(MapSet.new([h]), links)
  end

  defp grow(set, links) do
    more =
      for {a, b} <- links, a in set or b in set, reduce: set do
        s -> s |> MapSet.put(a) |> MapSet.put(b)
      end

    if MapSet.size(more) == MapSet.size(set), do: MapSet.to_list(set), else: grow(more, links)
  end

  @doc """
  Sign out everywhere: every token of the account deleted, the time `at`
  taken inside the lock. `{:ok, at}`, or `{:error, :failed}` when the
  database couldn't: then NOTHING changed (never half signed out).
  """
  def revoke_all(user_id) do
    locked(user_id, fn ->
      at = now()
      from(t in "user_tokens", where: t.user_id == ^user_id) |> Repo.delete_all()

      forget_now(user_id)
      # (known now: none — nothing to read)
      :ets.insert(@loaded, new_mark(user_id))
      {:ok, at}
    end)
  rescue
    e -> if Hoodride.Repo.down?(e), do: {:error, :failed}, else: reraise(e, __STACKTRACE__)
  end

  @doc """
  `fun` (a database step — a ban's, Hoodride.Moderation) and the deletion
  of every sign-in of `user_id`, in ONE transaction under the account's
  lock — a renewal or sign-in under way can't write a token in between
  (review round 2) — then memory. → `{:ok, fun's result}`; the database
  refusing raises (nothing changed).
  """
  def sign_out_with(user_id, fun) do
    locked(user_id, fn ->
      {:ok, result} =
        Repo.transaction(fn ->
          result = fun.()
          from(t in "user_tokens", where: t.user_id == ^user_id) |> Repo.delete_all()
          result
        end)

      forget_now(user_id)
      :ets.insert(@loaded, new_mark(user_id))
      {:ok, result}
    end)
  end

  @doc """
  After the account's row was deleted (its tokens went with it, the
  database's cascade): drop them from memory too — under the account's lock,
  so a replacement made just before can't outlive it.
  """
  def forget(user_id),
    do:
      locked(user_id, fn ->
        # the mark FIRST, then the rows (read_loaded)
        :ets.delete(@loaded, user_id)
        forget_now(user_id)
      end)

  # this person's rows, found by their own range of @by_user — never a scan
  # of everyone's. Each candidate checked: only rows that ARE theirs go
  defp forget_now(user_id) do
    for h <- :ets.select(@by_user, [{{{user_id, :"$1"}}, [], [:"$1"]}]) do
      :ets.match_delete(@table, {h, user_id, :_, :_})
      :ets.match_delete(@links, {h, :_, user_id})
      :ets.match_delete(@fresh, {h, user_id})
    end

    :ets.select_delete(@by_user, [{{{user_id, :_}}, [], [true]}])
    :ok
  end

  # ---------- the key fix: replace once; at most @max_per_account ----------

  # may `old` be renewed? `{:ok, nil}`: never replaced; `{:again, succ}`:
  # replaced, its replacement unused and made at most @lost_reply_window_ms
  # ago — handed the same one again (rotate/1); else `:replaced` — a device
  # uses it, the window has closed, or the replacement is gone (that browser
  # signed in again — create/2: read as "never replaced", it renewed again
  # for up to a year, sign-in review 2026-12-05)
  defp renewable(old, now) do
    case :ets.lookup(@links, old) do
      [{^old, succ, _}] ->
        case :ets.lookup(@table, succ) do
          [{^succ, _, made, _}] ->
            if :ets.member(@fresh, succ) and now - made <= @lost_reply_window_ms,
              do: {:again, succ},
              else: :replaced

          [] ->
            :replaced
        end

      [] ->
        {:ok, nil}
    end
  end

  # the account's tokens to drop so that, with `added` more, it holds at
  # most @max_per_account — never one of a device in `keep`. A DEVICE is a
  # token, or a token and its replacement no request has used yet: the
  # phone may hold either (the reply arrived and the app was closed, or
  # the reply was lost), so the two go together or not at all — the cap
  # used to drop the unused replacement first, signing that phone out the
  # next time it opened the app (parked 2026-11-14, fixed). In order:
  # expired ones (not swept yet); replaced ones whose replacement is in use
  # or gone (their device moved on, or signed in again — moved_on?/2); then
  # whole devices, the least recently
  # renewed first.
  defp over_cap(user_id, added, keep) do
    now = now()
    mine = mine(user_id)
    excess = length(mine) + added - @max_per_account

    if excess <= 0 do
      []
    else
      mine
      |> devices(now)
      |> Enum.reject(fn {_, _, hashes} -> Enum.any?(hashes, &(&1 in keep)) end)
      |> Enum.sort_by(fn {order, at, _} -> {order, at} end)
      |> Enum.reduce_while([], fn {_, _, hashes}, dropped ->
        dropped = hashes ++ dropped
        if length(dropped) >= excess, do: {:halt, dropped}, else: {:cont, dropped}
      end)
    end
  end

  # this person's sign-ins, {hash, made, signed in}: found by their own
  # range of @by_user — never by reading everyone's (their cost grew with
  # everyone signed in; 2026-11-19). The list, then each one: one listed
  # but gone by its lookup was replaced or removed in between — a sign-in
  # again puts the new one in BOTH tables before the old one leaves, so a
  # list made after sees the new one: list again (eighth review: the
  # Google refresh between the two read as "signed out", refusing a
  # driver's Accept). Still short after 3 (an index row the Sweeper hasn't
  # cleared yet: expired, gone from the table): what's there
  defp mine(user_id, tries \\ 3) do
    hashes = :ets.select(@by_user, [{{{user_id, :"$1"}}, [], [:"$1"]}])
    # (tests: a pause between the list and the lookups)
    hook(:listed)

    rows =
      for h <- hashes,
          [{^h, ^user_id, made, auth}] <- [:ets.lookup(@table, h)],
          do: {h, made, auth}

    if length(rows) < length(hashes) and tries > 1, do: mine(user_id, tries - 1), else: rows
  end

  # {drop order, when last made, its tokens}
  defp devices(mine, now) do
    made = Map.new(mine, fn {h, ins, _} -> {h, ins} end)

    # a valid token → its replacement, present and not used yet
    pending =
      for {h, ins, auth} <- mine,
          valid?(ins, auth, now),
          [{^h, succ, _}] <- [:ets.lookup(@links, h)],
          Map.has_key?(made, succ),
          :ets.member(@fresh, succ),
          into: %{},
          do: {h, succ}

    paired = MapSet.new(Map.values(pending))

    for {h, ins, auth} <- mine, not MapSet.member?(paired, h) do
      cond do
        not valid?(ins, auth, now) -> {0, ins, [h]}
        succ = pending[h] -> {2, max(ins, made[succ]), [h, succ]}
        moved_on?(h, made) -> {1, ins, [h]}
        true -> {2, ins, [h]}
      end
    end
  end

  # replaced, and its replacement in use (the device has it) or gone (that
  # browser signed in again since — create/2): nobody needs it any more.
  # (A replacement gone used to read as a device of its own: leftovers of
  # signing in again pushed a second real device out — sign-in review,
  # 2026-12-05)
  defp moved_on?(h, made) do
    case :ets.lookup(@links, h) do
      [{^h, succ, _}] -> not Map.has_key?(made, succ) or not :ets.member(@fresh, succ)
      [] -> false
    end
  end

  defp delete_rows!([]), do: :ok

  defp delete_rows!(hashes),
    do: from(t in "user_tokens", where: t.token_hash in ^hashes) |> Repo.delete_all()

  defp forget_hashes(hashes) do
    for h <- hashes do
      # its "whose" row too (else it grew for someone who never leaves)
      for {_, uid, _, _} <- :ets.lookup(@table, h), do: :ets.delete(@by_user, {uid, h})
      for t <- [@table, @links, @fresh], do: :ets.delete(t, h)
    end

    :ok
  end

  @doc """
  The Sweeper, every tick: the sign-ins of people no longer around
  (Hoodride.Presence) out of memory — read again when next needed — and
  expired tokens.
  """
  # `now`: the wall clock's ms (the tokens' own times, stored); `secs`: who's
  # around, by the presence clock (the steady one — Hoodride.Geo)
  def sweep(now \\ now(), secs \\ System.monotonic_time(:second)) do
    # a page at a time (Hoodride.ETS.each_match) — never a copy of everyone
    # loaded (SweeperMemoryTest, 2026-11-18)
    Hoodride.ETS.each_match(@loaded, [{{:"$1", :_}, [], [:"$1"]}], fn user_id ->
      if not Hoodride.Presence.around?(user_id, secs), do: drop_loaded(user_id)
    end)

    :ets.select_delete(@table, [
      {{:_, :_, :"$1", :"$2"},
       [{:orelse, {:<, :"$1", now - @valid_ms}, {:<, :"$2", now - @cap_ms}}], [true]}
    ])

    # a token gone: what was kept about it goes too (a page at a time)
    for t <- [@links, @fresh] do
      Hoodride.ETS.each_match(t, [{:"$1", [], [{:element, 1, :"$1"}]}], fn h ->
        if not :ets.member(@table, h), do: :ets.delete(t, h)
      end)
    end

    # …and its "whose" row (expired above: else it grew for someone who
    # never leaves — the third review)
    Hoodride.ETS.each_match(@by_user, [{{{:"$1", :"$2"}}, [], [{{:"$1", :"$2"}}]}], fn {uid, h} ->
      if not :ets.member(@table, h), do: :ets.delete(@by_user, {uid, h})
    end)

    :ok
  end

  # (the Sweeper's: a person whose lock is busy — a read on a slow database
  # holds it — is skipped, caught next pass. Waiting for it stalled the
  # whole pass and every step after it: independent review, 2026-11-18)
  defp drop_loaded(user_id) do
    try_locked(user_id, fn ->
      # the mark FIRST, then the rows: a check reading meanwhile finds
      # the mark gone after its read, and reads again (read_loaded)
      :ets.delete(@loaded, user_id)
      # (tests: a pause between the two)
      hook(:dropping)
      forget_now(user_id)
    end)
  end

  @doc """
  Start-up: expired rows deleted — nothing loaded (each person's sign-ins
  are read when first needed). A delete the database refuses (a full disk,
  a lock) is logged and skipped: the app starts anyway (it used to stop the
  start: crash review 2026-11-13; Hoodride.BootResilienceTest). Each
  sign-in and renewal still deletes its own person's expired rows; everyone
  else's go at the daily pass (Hoodride.TokenPrune — prune_expired/1).
  """
  def start_up(now \\ now()) do
    try do
      Application.get_env(:hoodride, :token_prune, &prune_rows/1).(now)
    rescue
      e in [Exqlite.Error, DBConnection.ConnectionError] ->
        Logger.warning(
          "sign-in: start-up couldn't delete expired sign-ins (#{Exception.message(e)}) — skipped"
        )
    end

    :ok
  end

  @doc """
  Everyone's expired rows deleted — Hoodride.TokenPrune, once a day: the
  privacy policy promises an expired sign-in record goes within a day (it
  stayed until the next deploy for someone who never came back). Memory
  needs nothing: the Sweeper drops expired sign-ins from it every minute.
  `{:ok, deleted}`, or `{:error, why}` when the database refused.
  """
  def prune_expired(now \\ now()) do
    {n, _} = prune_rows(now)
    {:ok, n}
  rescue
    e in [Exqlite.Error, DBConnection.ConnectionError] -> {:error, Exception.message(e)}
  end

  @doc false
  # (tests: memory as after a restart — empty)
  def reset_memory do
    for t <- [@table, @links, @fresh, @loaded, @by_user], do: :ets.delete_all_objects(t)
    :ok
  end

  # The TABLE is trimmed outside the Sweeper (which stays memory-only and
  # never waits on the database): everyone's expired rows at start-up and
  # once a day (Hoodride.TokenPrune, its own process); each person's own at their sign-in and renewal (the
  # user_id index — a sign-in used to trim everyone's, reading every row on
  # each sign-in while holding the database's one write lock: full-scan
  # audit, 2026-11-19). Everyone's are found through an index on each date
  # (owner, 2026-12-06 — SQLite's MULTI-INDEX OR; TokenPruneTest asks the
  # plan of this very query): before, that delete read every row
  defp prune_rows(now), do: now |> prune_query() |> Repo.delete_all()

  @doc false
  # everyone's expired rows (prune_rows/1; TokenPruneTest checks its plan)
  def prune_query(now) do
    from(t in "user_tokens",
      where: t.inserted_at < ^(now - @valid_ms) or t.authenticated_at < ^(now - @cap_ms)
    )
  end

  defp prune_rows(now, user_id) do
    from(t in "user_tokens",
      where:
        t.user_id == ^user_id and
          (t.inserted_at < ^(now - @valid_ms) or t.authenticated_at < ^(now - @cap_ms))
    )
    |> Repo.delete_all()
  end

  defp insert!(user_id, h, inserted_at, authenticated_at, unused \\ 0) do
    Repo.insert_all("user_tokens", [
      %{
        user_id: user_id,
        token_hash: h,
        context: "session",
        inserted_at: inserted_at,
        authenticated_at: authenticated_at,
        unused: unused
      }
    ])
  end

  # one change of an account at a time (this node only: one server).
  # NEVER call it (or anything that takes it: ensure/1, used/1, create/2,
  # rotate/1, revoke_all/1, forget/1) from inside `fun`: :global counts no
  # nesting — the inner call's release frees the lock, and the rest of the
  # outer change runs unlocked, with no error (OTP global.erl; sign-in
  # review, 2026-12-05). Nothing does today
  defp locked(user_id, fun), do: :global.trans({{__MODULE__, user_id}, self()}, fun, [node()])

  # the lock now or not at all (:aborted): never waits
  defp try_locked(user_id, fun),
    do: :global.trans({{__MODULE__, user_id}, self()}, fun, [node()], 0)

  defp now, do: System.system_time(:millisecond)

  # the start-up step: tidy, then step aside
  @doc false
  def child_spec(_),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, []}, restart: :transient}

  @doc false
  def start_link do
    :ok = start_up()
    :ignore
  end
end
