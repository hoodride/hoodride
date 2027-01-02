defmodule Hoodride.Moderation do
  @moduledoc """
  Bans and appeals (admin batch 2 — owner, 2026-12-11; the admin's People
  and Appeals pages, HoodrideWeb.AdminPeopleController; the banned screen in the
  app).

  **A ban** always has a reason, shown to the banned person — the EU's
  Digital Services Act, art. 17, asks every hosting service for "a
  statement of reasons" when it suspends an account. It is kept the way
  Mastodon and Discourse keep theirs: ON THE ACCOUNT (`banned_at`,
  `ban_reason`, `banned_by`), read with the account where the app reads it
  anyway — at sign-in, and by `/api/state` while a session is marked
  banned. No list in memory: the moment of the ban signs them out
  everywhere (Hoodride.SessionTokens.sign_out_with/2, in the ban's own
  transaction: their sign-ins gone from the database and memory; then
  AccountDeletion.shut_down_signed_out/1: connections closed, a ride ended — the one
  thing that cuts a ride — off the map, their request canceled) and ends
  their chats; nothing they had is left to check.

  **The sign-in's hash** (`bans`: a KEYED hash of "provider:id" —
  HMAC-SHA256 under a key from the server's secret_key_base — beside the
  ban's time and reason; no name, no id in the row: without the server's
  key, nobody can match the row to a person — owner, 2026-12-12, ENISA's
  pseudonymization guidance. Not the only trace: the admins' activity log
  names the account, readable, for its year — Admin.record!): an account
  deleted and made again with
  the same Google or Facebook account is banned again (Accounts.create).
  Unbanning deletes it.

  **An appeal:** one per ban (the database's unique index — two sent at
  once, one stays), up to Limits.appeal_chars. An admin lifts the ban or
  keeps it; the banned person sees which. Decided appeals are deleted
  Limits.appeal_keep_ms later (Hoodride.TokenPrune's daily pass).
  The EU's appeals article (DSA art. 20) excludes micro and small
  enterprises (art. 19): ours are a choice, run in its spirit — free,
  decided by a person, a lifted ban taking effect at once.

  Every ban, unban and decision is recorded (Hoodride.Admin.record!/4 —
  OWASP: administrative actions are logged). Admins can't be banned:
  removed as admin first.
  """
  import Ecto.Query
  alias Hoodride.{Accounts, Admin, Chat, Limits, Repo, SessionTokens}
  alias Hoodride.Accounts.User

  @doc "Is this account (a User, or a map with `banned_at`) banned?"
  def banned?(%{banned_at: at}) when is_integer(at), do: true
  def banned?(_), do: false

  @doc """
  A sign-in banned before (its hash) → `{at, reason}`, or nil
  (Accounts.create: a new account for it starts banned).
  """
  def ban_marker(provider, id) when is_binary(provider) and is_binary(id) do
    hash = hash(provider, id)
    Repo.one(from(b in "bans", where: b.hash == ^hash, select: {b.at, b.reason}))
  end

  def ban_marker(_, _), do: nil

  @doc "A sign-in's one-way code (as a ban keeps it) — a deleted account's too (Hoodride.Reports)."
  def sign_in_hash(provider, id) when is_binary(provider) and is_binary(id),
    do: hash(provider, id)

  # (owner, 2026-12-17) a deleted account with open reports (Hoodride.Reports
  # keeps its sign-in's code): its sign-in banned — a new account with it
  # starts banned, as a banned account deleted and made again — its reports
  # decided, recorded. → :ok, or {:error, :not_found} (no such account, and
  # no open report about one deleted)
  defp ban_deleted(user_id, reason, by) do
    # (who it is now — owner, 2026-12-18: back with a new account made
    # with the same sign-in, that account banned, as any; gone, its code)
    case Hoodride.Reports.now_of(user_id) do
      {:live, now} when now != user_id ->
        ban(now, reason, by)

      {:gone, hash} ->
        ban_code(user_id, hash, reason, by)

      _ ->
        {:error, :not_found}
    end
  end

  # (an admin's sign-in: never banned — as a live admin; banned already:
  # the first ban as it was — round 15; nothing open about it — dismissed
  # meanwhile: an old page's Ban decides nothing newer, as Unban's ban_at —
  # round 65). Asked first here, and again under the write lock (round 18:
  # two Bans, or a Dismiss, between the two — logged twice, or banned)
  defp ban_code(user_id, hash, reason, by) do
    case code_refusal(hash) do
      nil ->
        Hoodride.RaceHooks.run(:ban_checked)
        ban_by_code(user_id, hash, reason, by)

      refusal ->
        {:error, refusal}
    end
  end

  defp code_refusal(hash) do
    cond do
      admin_code?(hash) ->
        :admin

      Repo.exists?(from(b in "bans", where: b.hash == ^hash)) ->
        :banned

      not Repo.exists?(
        from(r in "reports",
          where: is_nil(r.target_id) and r.target_hash == ^hash and is_nil(r.decided_at)
        )
      ) ->
        :not_found

      true ->
        nil
    end
  end

  defp admin_code?(hash) do
    Repo.all(from(a in "admins", select: a.identity))
    |> Enum.any?(fn identity ->
      case String.split(identity, ":", parts: 2) do
        [p, id] -> hash(p, id) == hash
        _ -> false
      end
    end)
  end

  # (round 17 — a race forced in test/hoodride/ban_signup_race_test.exs:
  # the person signing up again between the check for a live account and
  # this write was left unbanned. The write lock taken FIRST (`:immediate`:
  # a sign-up waits for it), then asked again: back — that account banned,
  # as any; a sign-up after it finds the ban — Accounts' create asks again
  # once its account is made)
  defp ban_by_code(user_id, hash, reason, by) do
    now = System.os_time(:second)

    result =
      Repo.transaction(
        fn ->
          case {Hoodride.Reports.now_of(user_id), code_refusal(hash)} do
            {{:live, live}, _} when live != user_id ->
              Repo.rollback({:live, live})

            {_, refusal} when refusal != nil ->
              Repo.rollback({:refused, refusal})

            _ ->
              Repo.insert_all(
                "bans",
                [%{hash: hash, at: now, reason: reason, appeal_kept_at: nil}],
                on_conflict: :nothing
              )

              Admin.record!(by, "ban", "deleted:#{user_id}", reason)
              Hoodride.Reports.decide(user_id, "banned", by)
              :ok
          end
        end,
        mode: :immediate
      )

    case result do
      {:ok, :ok} -> :ok
      {:error, {:live, live}} -> ban(live, reason, by)
      {:error, {:refused, refusal}} -> {:error, refusal}
    end
  end

  # HMAC-SHA256 of "provider:id" under the server's ban key — a keyed hash
  # (owner, 2026-12-12; ENISA's pseudonymization guidance): with a plain
  # SHA-256, anyone with a copy of the database and someone's Google id could
  # match this row to them for as long as it's kept (no end date). The
  # activity log still names the account for its year — this protects the
  # long-lasting row. The key: from secret_key_base with its own salt, as the
  # sign-in renewal key (SessionTokens) — lose or change SECRET_KEY_BASE and
  # old bans stop matching (SELF_HOSTING: keep it, back it up)
  defp hash(provider, id), do: :crypto.mac(:hmac, :sha256, ban_key(), provider <> ":" <> id)

  defp ban_key do
    case :persistent_term.get({__MODULE__, :ban_key}, nil) do
      nil ->
        secret = Application.fetch_env!(:hoodride, HoodrideWeb.Endpoint)[:secret_key_base]
        key = Plug.Crypto.KeyGenerator.generate(secret, "hoodride ban marker", length: 32)
        :persistent_term.put({__MODULE__, :ban_key}, key)
        key

      key ->
        key
    end
  end

  @doc """
  Bans account `user_id` for `reason`, `by` an admin → :ok, or
  `{:error, :reason | :long | :text | :admin | :not_found | :banned | :failed}`
  (`:reason`: none; `:long`: over Limits.ban_reason_chars; `:text`: a control
  character in it; `:failed`: the
  database refused — nothing changed). The ban and the deletion of the
  account's sign-ins are one database step, both or neither: a session's
  banned mark comes only at sign-in, so a ban whose sign-out failed left
  its sessions working (review round 1).

  `dismiss_sent: upto` (owner, 2026-12-18): the open reports they SENT, up
  to the newest the admin's page showed, dismissed in the same step
  (Hoodride.Reports.dismiss_sent/3); left out, theirs stay open.
  """
  def ban(user_id, reason, by, opts \\ []) when is_binary(reason) and is_binary(by) do
    reason = tidy(reason)

    # (too long: its own error — "write the reason" for one written: round 47)
    with :ok <-
           if(String.length(reason) > Limits.ban_reason_chars(), do: {:error, :long}, else: :ok),
         :ok <- check_text(reason, Limits.ban_reason_chars(), :reason, :text),
         %User{} = user <- Accounts.get_user(user_id) || ban_deleted(user_id, reason, by),
         # (banned already — a Ban form from Reports: nothing replaced, the
         # reason and a waiting appeal kept: round 6)
         nil <- user.banned_at && {:error, :banned},
         :ok <- not_admin(user) do
      now = System.os_time(:second)

      # (with the deletion of its sign-ins: one transaction, under the
      # account's lock — Hoodride.SessionTokens.sign_out_with/2)
      {:ok, _} =
        SessionTokens.sign_out_with(user.id, fn ->
          from(u in User, where: u.id == ^user.id)
          |> Repo.update_all(set: [banned_at: now, ban_reason: reason, banned_by: by])

          Repo.insert_all(
            "bans",
            [
              %{
                hash: hash(user.provider, user.provider_id),
                at: now,
                reason: reason,
                appeal_kept_at: nil
              }
            ],
            on_conflict: {:replace, [:at, :reason, :appeal_kept_at]},
            conflict_target: :hash
          )

          # an appeal still waiting on an earlier ban (banned again over
          # it): closed — never shown again, deleted in time (review round 1)
          close_appeals(user.id, now, "kept", by)
          Admin.record!(by, "ban", identity(user), reason)
          # (their open reports: dealt with — Hoodride.Reports)
          Hoodride.Reports.decide(user.id, "banned", by)
          Hoodride.Reports.dismiss_sent(user.id, by, opts[:dismiss_sent])
        end)

      out(user.id)
    end
  rescue
    e -> if Repo.down?(e), do: {:error, :failed}, else: reraise(e, __STACKTRACE__)
  end

  # (its sign-ins already gone from the database, in the ban's step) out of
  # memory, connections closed, off the map, a ride ended; their chats
  # closed as a block closes them — no reason given (:neutral; owner: "chats
  # end like a block"): as the sweeper's, the other person read "they've
  # been away a while" — untrue (round 61). Memory only: nothing here can
  # fail after the ban
  defp out(user_id) do
    :ok = Hoodride.AccountDeletion.shut_down_signed_out(user_id)

    for %{peer_id: peer} <- Chat.conversations_for(user_id),
        do: Chat.delete_conversation(Chat.pair_key(user_id, peer), :neutral)

    :ok
  end

  defp not_admin(user) do
    if Admin.admin?(identity(user)), do: {:error, :admin}, else: :ok
  end

  defp identity(%User{provider: p, provider_id: id}), do: "#{p}:#{id}"

  @doc "Is this account in a ride right now (the admin is warned: a ban ends it)?"
  def in_ride?(user_id), do: Hoodride.Rides.ride_id_of_user(user_id) != nil

  @doc """
  Lifts the ban on `user_id` → :ok | :none (not banned). Recorded. With
  `ban_at` (the ban an admin's page showed): that ban only — never a newer
  one made since (review round 2).
  """
  def unban(user_id, by, ban_at \\ nil) when is_binary(by) do
    case Accounts.get_user(user_id) do
      %User{banned_at: at} = user when is_integer(at) and (ban_at == nil or ban_at == at) ->
        lift(user, by, "unban")

      # (gone — a page drawn before they deleted: the account they made
      # again, banned at sign-up by the same ban — round 17; its ban_at
      # still the page's guard)
      nil ->
        case Hoodride.Reports.now_of(user_id) do
          {:live, now} when now != user_id -> unban(now, by, ban_at)
          _ -> :none
        end

      _ ->
        :none
    end
  end

  defp lift(user, by, action) do
    {:ok, _} =
      Repo.transaction(fn ->
        from(u in User, where: u.id == ^user.id)
        |> Repo.update_all(set: [banned_at: nil, ban_reason: nil, banned_by: nil])

        # lifted from People with an appeal waiting: the appeal decided with
        # it — never left waiting, never kept past Limits.appeal_keep_ms
        # (review round 1)
        close_appeals(user.id, System.os_time(:second), "lifted", by)

        hash = hash(user.provider, user.provider_id)
        Repo.delete_all(from(b in "bans", where: b.hash == ^hash))
        Admin.record!(by, action, identity(user))
      end)

    :ok
  end

  # ===== Appeals =====

  # An appeal kept: noted on the ban's hash row too, so the decision
  # outlives an account deleted and made again with the same sign-in — one
  # appeal per ban (review round 1). Lifted or banned anew: the note goes
  # with the row, or is cleared.
  defp keep_on_ban(%User{provider: p, provider_id: pid, banned_at: at}, now) do
    hash = hash(p, pid)

    from(b in "bans", where: b.hash == ^hash and b.at == ^at)
    |> Repo.update_all(set: [appeal_kept_at: now])
  end

  defp kept_on_ban?(%{provider: p, provider_id: pid, banned_at: at})
       when is_binary(p) and is_binary(pid) and is_integer(at) do
    hash = hash(p, pid)

    Repo.exists?(
      from(b in "bans", where: b.hash == ^hash and b.at == ^at and not is_nil(b.appeal_kept_at))
    )
  end

  defp kept_on_ban?(_), do: false

  defp close_appeals(user_id, now, word, by) do
    from(a in "appeals", where: a.user_id == ^user_id and is_nil(a.decided_at))
    |> Repo.update_all(set: [decided_at: now, decision: word, decided_by: by])
  end

  @doc """
  The banned person's appeal → :ok, or `{:error, :not_banned | :message |
  :exists}` — one per ban.
  """
  def appeal(user_id, message) when is_binary(message) do
    message = tidy(message)

    with :ok <- check_text(message, Limits.appeal_chars(), :message),
         %User{banned_at: ban_at} = user when is_integer(ban_at) <- Accounts.get_user(user_id),
         false <- kept_on_ban?(user) do
      {n, _} =
        Repo.insert_all(
          "appeals",
          [%{user_id: user_id, ban_at: ban_at, message: message, at: System.os_time(:second)}],
          on_conflict: :nothing,
          conflict_target: [:user_id, :ban_at]
        )

      if n == 1, do: :ok, else: {:error, :exists}
    else
      {:error, _} = e -> e
      # its appeal kept already (an account made again — keep_on_ban/2)
      true -> {:error, :exists}
      _ -> {:error, :not_banned}
    end
  end

  def appeal(_user_id, _message), do: {:error, :message}

  @doc """
  The appeal for this account's current ban, for its banned screen:
  `%{status: "waiting" | "kept", message}` or nil (none sent).
  """
  def appeal_of(%{id: id, banned_at: ban_at} = user) when is_integer(ban_at) do
    Repo.one(
      from(a in "appeals",
        where: a.user_id == ^id and a.ban_at == ^ban_at,
        select: %{decision: a.decision, message: a.message}
      )
    )
    |> case do
      nil -> if kept_on_ban?(user), do: %{status: "kept", message: nil}
      %{decision: nil, message: m} -> %{status: "waiting", message: m}
      %{message: m} -> %{status: "kept", message: m}
    end
  end

  def appeal_of(_), do: nil

  @doc """
  Appeals waiting for a decision, oldest first, with who and the ban:
  `%{id, user_id, name, photo, reason, banned_at, message, at}`.
  """
  def waiting_appeals, do: Repo.all(appeals_query())

  @doc """
  The Appeals page's batch (owner, 2026-12-19): `n` waiting appeals,
  oldest first, after `last` (`{at, id}` — the batch before's last; nil:
  the start) → `{appeals, next}`, `next` nil when none are left.
  """
  def waiting_appeals_page(last, n) when is_integer(n) and n > 0 do
    q = appeals_query() |> limit(^(n + 1))

    q =
      case last do
        {at, id} when is_integer(at) and is_integer(id) ->
          where(q, [a], a.at > ^at or (a.at == ^at and a.id > ^id))

        _ ->
          q
      end

    rows = Repo.all(q)
    page = Enum.take(rows, n)
    {page, if(length(rows) > n, do: page |> List.last() |> then(&{&1.at, &1.id}))}
  end

  @doc """
  The Decided view (next batch, owner OK 2026-12-20 — Mastodon's and
  Discourse's status filters): appeals decided — kept
  Limits.appeal_keep_ms, then pruned — newest decision first, `n` after
  `last` (`{decided_at, id}`) → `{appeals, next}`. Each `%{id, user_id,
  name, photo, message, at, decision, decided_by, decided_at}`. Read-only.
  """
  def decided_appeals_page(last, n) when is_integer(n) and n > 0 do
    q =
      from(a in "appeals",
        join: u in User,
        on: u.id == a.user_id,
        where: not is_nil(a.decided_at),
        order_by: [desc: a.decided_at, desc: a.id],
        limit: ^(n + 1),
        select: %{
          id: a.id,
          user_id: u.id,
          name: u.name,
          photo: u.photo,
          message: a.message,
          at: a.at,
          decision: a.decision,
          decided_by: a.decided_by,
          decided_at: a.decided_at
        }
      )

    q =
      case last do
        {at, id} when is_integer(at) and is_integer(id) ->
          # (as a pair: people_page/4)
          where(q, [a], fragment("(?, ?) < (?, ?)", a.decided_at, a.id, ^at, ^id))

        _ ->
          q
      end

    rows = Repo.all(q)
    page = Enum.take(rows, n)
    {page, if(length(rows) > n, do: page |> List.last() |> then(&{&1.decided_at, &1.id}))}
  end

  defp appeals_query do
    from(a in "appeals",
      join: u in User,
      on: u.id == a.user_id,
      where: is_nil(a.decided_at) and u.banned_at == a.ban_at,
      order_by: [asc: a.at, asc: a.id],
      select: %{
        id: a.id,
        user_id: u.id,
        name: u.name,
        photo: u.photo,
        reason: u.ban_reason,
        banned_at: u.banned_at,
        message: a.message,
        at: a.at
      }
    )
  end

  @doc "The waiting appeals' ids, in order (HoodrideWeb.AdminLists' marker)."
  def waiting_appeal_ids, do: Enum.map(waiting_appeals(), & &1.id)

  @doc "How many appeals wait (the admin menu's badge)."
  def waiting_count do
    Repo.one(
      from(a in "appeals",
        join: u in User,
        on: u.id == a.user_id,
        where: is_nil(a.decided_at) and u.banned_at == a.ban_at,
        select: count()
      )
    )
  end

  @doc """
  Decides appeal `id`: `:lift` (the ban gone) or `:keep` → :ok | :none
  (no such waiting appeal — decided once, or about a ban no longer the
  account's: an old page's button never lifts a newer ban — review round 1).
  Recorded.
  """
  def decide(id, decision, by) when decision in [:lift, :keep] and is_binary(by) do
    now = System.os_time(:second)
    word = if decision == :lift, do: "lifted", else: "kept"

    {:ok, result} =
      Repo.transaction(fn ->
        with [%{user_id: user_id, ban_at: ban_at}] <-
               Repo.all(
                 from(a in "appeals",
                   where: a.id == ^id and is_nil(a.decided_at),
                   select: %{user_id: a.user_id, ban_at: a.ban_at}
                 )
               ),
             %User{banned_at: ^ban_at} = user <- Accounts.get_user(user_id),
             {1, _} <-
               from(a in "appeals", where: a.id == ^id and is_nil(a.decided_at))
               |> Repo.update_all(set: [decided_at: now, decision: word, decided_by: by]) do
          if decision == :lift do
            lift(user, by, "appeal_lifted")
          else
            keep_on_ban(user, now)
            Admin.record!(by, "appeal_kept", identity(user))
          end

          :ok
        else
          _ -> :none
        end
      end)

    result
  end

  @doc """
  Deletes appeals decided more than Limits.appeal_keep_ms before `now`
  (seconds) → how many. Waiting ones: never (TokenPrune's daily pass).
  """
  def prune_appeals(now \\ System.os_time(:second)) do
    before = now - div(Limits.appeal_keep_ms(), 1000)
    {n, _} = Repo.delete_all(from(a in "appeals", where: a.decided_at < ^before))
    n
  end

  # ===== Finding people (the admin's People page) =====

  @doc """
  Accounts whose name contains `text` (any case), at most
  Limits.people_search_results, by name: `%{id, name, photo, joined,
  banned, reason}`. LIKE's own `%` and `_` are only characters here.
  """
  def search(text) when is_binary(text) do
    if String.trim(text) == "",
      do: [],
      else: text |> people_page(nil, Limits.people_search_results()) |> elem(0)
  end

  @doc """
  The admin's People list (owner, 2026-12-19): everyone A→Z — or those
  whose name contains `text` — `n` at a time after `last` (`{name, id}`:
  the last one shown — keyset, never an offset: a sign-up meanwhile never
  shifts a row twice or skips one) → `{rows, {name, id} of the last | nil
  when no more}`. Rows as search/1's. `stand_in`: the word the admin reads
  for a name we don't have ("Neighbor", kept in English) — found by it.
  """
  def people_page(text, last, n, filter \\ nil, stand_in \\ nil)
      when is_binary(text) and is_integer(n) and n > 0 do
    text = String.trim(text)

    q =
      from(u in User,
        order_by: [asc: u.name, asc: u.id],
        limit: ^(n + 1),
        select: %{
          id: u.id,
          name: u.name,
          photo: u.photo,
          joined: u.inserted_at,
          banned: not is_nil(u.banned_at),
          banned_at: u.banned_at,
          reports_off: not is_nil(u.reports_off_at),
          reason: u.ban_reason,
          # (approvals: approved — or an admin, checked by the page)
          approved: not is_nil(u.approved_at),
          # (turned down — and why: People's Rejected view, next batch)
          rejected: not is_nil(u.rejected_at),
          # (the decision count its Approve was seen with: cleanup batch)
          decision_version: u.decision_version,
          reject_reason: u.reject_reason,
          provider: u.provider,
          provider_id: u.provider_id
        }
      )

    q =
      if text == "" do
        q
      else
        # (any case in any alphabet: SQLite's LIKE matches a-z only across
        # case — the text as typed, lower, upper and capitalized: "анна"
        # finds Анна — round 17)
        matches =
          [text, String.downcase(text), String.upcase(text), String.capitalize(text)]
          |> Enum.uniq()
          |> Enum.map(&("%" <> String.replace(&1, ~r/[\\%_]/, fn c -> "\\" <> c end) <> "%"))
          |> Enum.reduce(dynamic(false), fn p, acc ->
            dynamic([u], ^acc or fragment("? LIKE ? ESCAPE '\\'", u.name, ^p))
          end)

        matches =
          if is_binary(stand_in) and
               String.contains?(String.downcase(stand_in), String.downcase(text)),
             do: dynamic([u], ^matches or u.name == "Neighbor"),
             else: matches

        where(q, ^matches)
      end

    # (next batch, owner OK 2026-12-20: approvals history as People filters
    # — the decision lives on the account; approving clears a turn-down)
    q =
      case filter do
        # (said as their index says it, or SQLite doesn't use it)
        :approved -> where(q, [u], fragment("? IS NOT NULL", u.approved_at))
        :rejected -> where(q, [u], fragment("? IS NOT NULL", u.rejected_at))
        _ -> q
      end

    q =
      case last do
        {name, id} when is_binary(name) and is_integer(id) ->
          # (compared as a pair — SQLite's scrolling window: found in the
          # index, never walked to: AdminScansTest)
          where(q, [u], fragment("(?, ?) > (?, ?)", u.name, u.id, ^name, ^id))

        _ ->
          q
      end

    rows = Repo.all(q)
    shown = Enum.take(rows, n)
    last = List.last(shown)
    {shown, if(length(rows) > n, do: {last.name, last.id}, else: nil)}
  end

  # ===== Text =====

  # trimmed, inner runs of spaces squeezed
  # (a form's textarea sends line breaks as \r\n: one \n — they were
  # refused as invisible characters: round 5)
  defp tidy(text),
    do:
      text
      |> String.replace(~r/\r\n?/, "\n")
      # (format characters — Persian's joiners, emoji's, direction marks:
      # dropped, as a name's are; refused, "try again" never worked —
      # round 19)
      |> String.replace(~r/\p{Cf}/u, "")
      |> String.trim()
      # (a tab too — pasted, it was refused as invisible: round 6)
      |> String.replace(~r/[ \t]+/, " ")

  # present, not too long, no control characters but line breaks (format
  # characters dropped before — round 19; newer emoji and private use are
  # ordinary text: refused, "try again" never worked — round 20)
  # (`bad`: the error for a control character — the ban reason's own
  # `:text`, never "write the reason" for one written: round 41)
  defp check_text(text, max, error, bad \\ nil) do
    cond do
      text == "" -> {:error, error}
      String.length(text) > max -> {:error, error}
      Regex.match?(~r/[^\P{Cc}\n]/u, text) -> {:error, bad || error}
      true -> :ok
    end
  end
end
