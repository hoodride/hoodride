defmodule Hoodride.Reports do
  @moduledoc """
  Reports (admin batch 2 — owner, 2026-12-11): someone tells the admins
  about someone else — from that person's card or their chat. A reason
  from a short list (`reasons/0`), details optional (Limits.
  report_details_chars). How Mastodon, Discord and Instagram do it; under
  the EU's DSA it is the "notice" mechanism (art. 16) a hosting service
  offers.

    * one OPEN report per reporter per person (the database's partial
      unique index — a second waits until an admin has dealt with the
      first, so one angry person can't stack up reports; nothing of a
      second sent meanwhile is kept, its chat neither);
    * Limits.reports_per_day a day per reporter (Hoodride.Throttle — a
      refused report costs nothing);
    * the admins see each reported person once, with how many DIFFERENT
      people reported them and each report (who sent it, why, when, and
      the chat with them the reporter's phone sent — below) — never
      positions; they ban (Hoodride.Moderation — the
      person's open reports decided with the ban) or dismiss;
    * the reported person is never told (the ban's own reason, if one
      comes, is the admin's — "don't name who reported them");
    * decided reports are deleted Limits.report_keep_ms after
      (Hoodride.TokenPrune's daily pass); both accounts' deletion takes
      theirs with it.

  The chat (owner, 2026-12-16/17): the reporter's phone sends the newest
  Limits.chat_history messages it has of their chat — both sides — and
  of one ended chat with them its own newest Limits.chat_history, marked
  `"e"` (Limits.report_chat_messages in all), each with the server's mark
  (Hoodride.ChatTag). Only the ones whose mark is
  the server's, between exactly these two, are kept (with the report, as
  JSON; deleted with it): a made-up or changed message, or one from
  another chat, is left out. As Messenger's reports (message franking);
  WhatsApp's carry the last messages too.

  "Also block them" is the app's: Hoodride.Blocks, as its own Block.
  """
  import Ecto.Query
  alias Hoodride.{Admin, Limits, Repo, Throttle}
  alias Hoodride.Accounts.User

  @reasons ~w(harassment unsafe_driving payment scam fake_profile offensive other)

  @doc "The reasons one can pick."
  def reasons, do: @reasons

  @doc """
  `reporter` reports `target` → :ok, or `{:error, :self | :reason |
  :details | :chat | :none | :exists | :rate_limited | :reports_off}` —
  nothing kept. `:reports_off`: an admin turned the reporter's reporting
  off (stop_reports/2). `chat`: the messages the phone sent (see the
  moduledoc) — `:chat` when it isn't a list of at most
  Limits.report_chat_messages.
  """
  def report(reporter, target, reason, details, chat \\ [])

  def report(reporter, target, reason, details, chat)
      when is_integer(reporter) and is_integer(target) do
    # (a pasted tab: a space; a form's \r\n: one \n — round 6)
    details =
      if is_binary(details),
        do:
          details
          |> String.replace(~r/\r\n?/, "\n")
          |> String.replace("\t", " ")
          # (format characters — Persian's joiners, emoji's, direction
          # marks: dropped, as a name's are; refused, "try again" never
          # worked — round 19)
          |> String.replace(~r/\p{Cf}/u, "")
          |> String.trim(),
        else: ""

    cond do
      reporter == target -> {:error, :self}
      reports_off?(reporter) -> {:error, :reports_off}
      reason not in @reasons -> {:error, :reason}
      String.length(details) > Limits.report_details_chars() -> {:error, :details}
      Regex.match?(~r/[^\P{Cc}\n]/u, details) -> {:error, :details}
      not is_list(chat) or length(chat) > Limits.report_chat_messages() -> {:error, :chat}
      true -> keep_for(target_of(target), reporter, target, reason, details, chat)
    end
  end

  def report(_reporter, _target, _reason, _details, _chat), do: {:error, :none}

  @doc """
  The messages of `chat` (as the phone sends them: `id`, `ts`, `mine`,
  `text`, `tag`) that are real — the server's mark, between exactly
  `reporter` and `target` — oldest first, each once: `[%{"id", "from",
  "ts", "text"}]`. The rest left out. Its size checked before any mark is
  made (a message past Limits.message_chars can't be one the server sent);
  no date check (owner, 2026-12-17). With them, what `target` sent that
  still waits for `reporter` on the server (round 10) — the newest
  Limits.chat_history of each chat: an earlier one with them (ended, kept
  to report — the phone marks its messages `"e"`; a first unbroken run
  only) and the current one, each its own (owner, 2026-12-17: never one
  flushing the other); the earlier ones marked `"e" => true`.
  """
  def checked_chat(chat, reporter, target) when is_list(chat) do
    # (owner, 2026-12-17) no date check: the mark proves each message real,
    # between exactly these two — the reporter has it; how old it is changes
    # nothing she could show. Only the count is the server's.

    # (round 10) and what `target` sent that still waits for the reporter —
    # her phone may never have loaded it (a chat past her first page): the
    # server has it, its own — of the chat there now
    waiting =
      for m <- Hoodride.Chat.waiting_for(reporter, target),
          do: %{"id" => m.id, "from" => m.from, "ts" => m.ts, "text" => m.text, "hint" => nil}

    all =
      (checked_chat(chat, reporter, target, nil) ++ waiting)
      |> Enum.uniq_by(& &1["id"])
      |> Enum.sort_by(& &1["id"])

    # (an earlier chat with them, ended — its own row on the phone — sent
    # with the current one: owner, 2026-12-17, B) where the current chat
    # began, said to the admin: the phone's word, `"e"`, on messages each
    # proven real — the marked ones at the START only (oldest first), so
    # the break is one place (round 13); it can only move the line among
    # its own real messages
    # (owner, 2026-12-18: every ended chat kept, each its number — oldest
    # first — kept apart; the run that never goes back only)
    {earlier, current} = ended_run(all)

    recent = &Enum.take(&1, -Limits.chat_history())

    ended =
      earlier
      |> Enum.chunk_by(& &1["hint"])
      |> Enum.flat_map(recent)
      |> Enum.take(-Limits.ended_messages_per_person())

    Enum.map(ended, &(&1 |> Map.delete("hint") |> Map.put("e", &1["hint"]))) ++
      Enum.map(recent.(current), &Map.delete(&1, "hint"))
  end

  # the phone's numbers for its ended chats ("e": 1, 2, … — a phone from
  # before: true, one chat): an integer from 1, or nil
  defp part(true), do: 1
  defp part(n) when is_integer(n) and n >= 1, do: n
  defp part(_), do: nil

  # the marked messages at the start whose numbers never go back — the ended
  # chats; the rest the current one
  defp ended_run(all) do
    {run, _} =
      Enum.reduce_while(all, {[], 0}, fn m, {acc, last} ->
        case m["hint"] do
          n when is_integer(n) and n >= last -> {:cont, {[m | acc], n}}
          _ -> {:halt, {acc, last}}
        end
      end)

    Enum.split(all, length(run))
  end

  defp checked_chat(chat, reporter, target, _) do
    chat
    |> Enum.flat_map(fn
      %{"id" => id, "ts" => ts, "mine" => mine, "text" => text, "tag" => tag} = m
      when is_integer(id) and is_integer(ts) and is_boolean(mine) and is_binary(text) and
             is_binary(tag) ->
        {from, to} = if mine, do: {reporter, target}, else: {target, reporter}

        if String.length(text) <= Limits.message_chars() and
             Hoodride.ChatTag.valid?(tag, id, from, to, ts, text),
           do: [
             %{"id" => id, "from" => from, "ts" => ts, "text" => text, "hint" => part(m["e"])}
           ],
           else: []

      _ ->
        []
    end)
  end

  # (owner, 2026-12-17) who's reported: an account, or one deleted in the
  # last Limits.ended_chat_keep_ms (its sign-in's code and first name kept —
  # the people it chatted with can still report it), or none
  defp target_of(target) do
    if Repo.exists?(from(u in User, where: u.id == ^target)) do
      :account
    else
      since = System.os_time(:second) - div(Limits.ended_chat_keep_ms(), 1000)

      case Repo.one(
             from(d in "deleted_accounts",
               where: d.user_id == ^target and d.at >= ^since,
               select: {d.hash, d.name}
             )
           ) do
        # (back with a new account made with the same sign-in — their code:
        # the report is about them, that account — owner, 2026-12-18)
        {hash, name} ->
          case live_with_code(hash) do
            nil -> {:deleted, hash, name}
            now -> {:moved, now, hash, name}
          end

        nil ->
          :none
      end
    end
  end

  defp keep_for(:none, _, _, _, _, _), do: {:error, :none}

  defp keep_for(kind, reporter, target, reason, details, chat) do
    cond do
      # (their own old account, made again: themselves — round 16)
      live_id(kind, target) == reporter ->
        {:error, :self}

      # (one open already about this account — the one reported: his old
      # account, deleted and made again, reported once too — owner,
      # 2026-12-18: the admin sees both chats, her phone never told they're
      # one person)
      open_on?(reporter, kind, target) ->
        {:error, :exists}

      true ->
        keep(kind, reporter, target, reason, if(details == "", do: nil, else: details), chat)
    end
  end

  defp keep(kind, reporter, target, reason, details, chat) do
    checked = checked_chat(chat, reporter, target)

    chat = if checked == [], do: nil, else: Jason.encode!(checked)

    case Throttle.take_report(reporter) do
      :ok ->
        {n, _} =
          insert_or_give_back(reporter, fn ->
            Repo.insert_all(
              "reports",
              [
                Map.merge(about(kind, target), %{
                  reporter_id: reporter,
                  reason: reason,
                  details: details,
                  chat: chat,
                  at: System.os_time(:second),
                  # (whether each side was riding or driving, as sent:
                  # owner, 2026-12-12)
                  reporter_role: role(reporter),
                  # (a deleted account: none — it's in no ride, on no map)
                  target_role:
                    unless(match?({:deleted, _, _}, kind), do: role(live_id(kind, target)))
                })
              ],
              on_conflict: :nothing
            )
          end)

        if n == 1 do
          :ok
        else
          # (reported already, the first still waiting: nothing of this one
          # kept — its reason, its chat. One report = one reason, its date,
          # its own messages; blocking stops more, and once an admin has
          # decided a new report can be sent — owner, 2026-12-16, "B")
          Throttle.give_back_report(reporter)
          {:error, :exists}
        end

      # (one already open on them — a resend whose answer was lost, say:
      # "already reported", which is true; the day's limit said instead
      # skipped the block asked for with it — round 15)
      {:deny, _} ->
        if open_on?(reporter, kind, target),
          do: {:error, :exists},
          else: {:error, :rate_limited}
    end
  end

  # (a deleted account: its id as it was, its code and first name — kept
  # while the report is open)
  defp about(:account, target), do: %{target_id: target}

  defp about({:moved, now, hash, name}, target),
    do: %{target_id: now, deleted_target_id: target, target_hash: hash, target_name: name}

  defp about({:deleted, hash, name}, target),
    do: %{target_id: nil, deleted_target_id: target, target_hash: hash, target_name: name}

  # the account a report about `target` is about now
  defp live_id({:moved, now, _, _}, _target), do: now
  defp live_id(_kind, target), do: target

  # (as the unique index reports_one_open: the account reported — its id
  # as sent)
  defp open_on?(reporter, _kind, target),
    do:
      Repo.exists?(
        from(r in "reports",
          where:
            r.reporter_id == ^reporter and is_nil(r.decided_at) and
              fragment("coalesce(?, ?)", r.deleted_target_id, r.target_id) == ^target
        )
      )

  # the live account with this sign-in code — nil: none
  defp live_with_code(hash) when is_binary(hash),
    do: Repo.one(from(u in User, where: u.sign_in_hash == ^hash, select: u.id, limit: 1))

  defp live_with_code(_), do: nil

  # the reports about `target` — the person, by their code too (owner,
  # 2026-12-18): a live account's own and those about an account of theirs
  # that's gone; an account gone (its id as it was): those held by its code
  defp about_target(target) do
    # (a live account without its code yet — made before the codes: its
    # own reports, never taken for one that's gone — round 17)
    case Repo.one(from(u in User, where: u.id == ^target, select: {u.id, u.sign_in_hash})) do
      nil ->
        case gone_code(target) do
          nil -> from(r in "reports", where: false)
          hash -> from(r in "reports", where: is_nil(r.target_id) and r.target_hash == ^hash)
        end

      {_, hash} when is_binary(hash) ->
        from(r in "reports",
          where: r.target_id == ^target or (is_nil(r.target_id) and r.target_hash == ^hash)
        )

      _ ->
        from(r in "reports", where: r.target_id == ^target)
    end
  end

  # an account that's gone: its sign-in code — kept for it, or on an open
  # report about it; nil: none
  defp gone_code(old) do
    Repo.one(from(d in "deleted_accounts", where: d.user_id == ^old, select: d.hash)) ||
      Repo.one(
        from(r in "reports",
          where:
            r.deleted_target_id == ^old and is_nil(r.decided_at) and not is_nil(r.target_hash),
          select: r.target_hash,
          limit: 1
        )
      )
  end

  @doc """
  Who an id is now (owner, 2026-12-18): `{:live, id}` — an account, or the
  one made again with a gone account's sign-in; `{:gone, code}` — gone, its
  sign-in's code; `:none`.
  """
  def now_of(id) when is_integer(id) do
    # (tests: the database refusing this very look — round 19)
    Hoodride.RaceHooks.run(:now_of)

    if Repo.exists?(from(u in User, where: u.id == ^id)) do
      {:live, id}
    else
      case gone_code(id) do
        nil ->
          :none

        hash ->
          case live_with_code(hash) do
            nil -> {:gone, hash}
            now -> {:live, now}
          end
      end
    end
  end

  def now_of(_), do: :none

  # the database refusing: the day's count given back, then raised as
  # before (review round 2: it was spent with nothing kept)
  defp insert_or_give_back(reporter, insert) do
    insert.()
  rescue
    e ->
      Throttle.give_back_report(reporter)
      reraise e, __STACKTRACE__
  end

  @doc """
  The open reports, by reported person — the most people first:
  `%{target_id, name, photo, banned, reporters, reports: [%{reporter,
  reason, details, at}]}`. Every one, reports about the admin reading
  included (owner, 2026-12-12: "admins should be able to do anything" —
  the privacy page says admins see every report).
  """
  def open, do: grouped(true)

  @doc """
  The open reports as open/0, `n` people at a time after `last` (owner,
  2026-12-19 — the admin's Reports list loads the next as the admin nears
  the bottom): `last`, the last shown's `{reporters, first report's at,
  its id}` → `{people, that key of the last | nil when no more}`. Only the
  page's chats are read (a backlog's never all at once). The order as
  open/0's — a count that changes meanwhile may move someone across a page
  edge: the list's "This list has changed." bar says so.
  """
  def open_page(last, n) when is_integer(n) and n > 0 do
    people = grouped(false)

    rest =
      case last do
        {r, at, id} when is_integer(r) and is_integer(at) and is_integer(id) ->
          Enum.drop_while(people, &(page_key(&1) <= {-r, at, id}))

        _ ->
          people
      end

    page = Enum.take(rest, n)
    chats = chats_of(page |> Enum.flat_map(& &1.reports) |> Enum.map(& &1.id))

    page =
      Enum.map(page, fn t ->
        %{t | reports: Enum.map(t.reports, &Map.put(&1, :chat, Map.get(chats, &1.id, [])))}
      end)

    next =
      if length(rest) > n,
        do: page |> List.last() |> then(&{&1.reporters, hd(&1.reports).at, hd(&1.reports).id}),
        else: nil

    {page, next}
  end

  @doc """
  The Resolved view (next batch, owner OK 2026-12-20 — Mastodon's
  resolved filter, Discourse's review status filter): decided reports —
  kept Limits.report_keep_ms, then pruned — newest decision first, a group
  per person and decision, `n` at a time after `last` (`{decided_at, the
  group's first report id}`): `{groups, that key of the last | nil}`. Each
  `%{key, target_id, name, photo, deleted, decision, decided_by, decided_at,
  reporters, reports: [%{reason, details, at, reporter_name}]}`. Read-only;
  no chats (what was decided, not the evidence again).
  """
  def resolved_page(last, n) when is_integer(n) and n > 0 do
    # (where to go on from — none: the start; every value a parameter, the
    # query fixed: OWASP's parameterised queries — Sobelow, round N7)
    {at, gid} =
      case last do
        {at, gid} when is_integer(at) and is_integer(gid) -> {at, gid}
        _ -> {nil, nil}
      end

    # (a report about a deleted account with no id kept: its own group —
    # never two people's merged)
    %{rows: groups} =
      Repo.query!(
        """
        SELECT coalesce(r.target_id, r.deleted_target_id, -r.id) AS who, r.decided_at,
               r.decision, r.decided_by, min(r.id) AS gid,
               count(DISTINCT r.reporter_id) AS reporters
        FROM reports r
        WHERE r.decided_at IS NOT NULL
        GROUP BY who, r.decided_at, r.decision, r.decided_by
        HAVING ?1 IS NULL OR r.decided_at < ?1 OR (r.decided_at = ?1 AND min(r.id) < ?2)
        ORDER BY r.decided_at DESC, gid DESC
        LIMIT ?3
        """,
        [at, gid, n + 1]
      )

    page = Enum.take(groups, n)

    next =
      if length(groups) > n,
        do: page |> List.last() |> then(fn [_, at, _, _, g, _] -> {at, g} end)

    keys = MapSet.new(page, fn [who, at, d, by | _] -> {who, at, d, by} end)
    ats = page |> Enum.map(&Enum.at(&1, 1)) |> Enum.uniq()

    rows =
      if ats == [],
        do: [],
        else:
          Repo.all(
            from(r in "reports",
              left_join: t in User,
              on: t.id == r.target_id,
              left_join: by in User,
              on: by.id == r.reporter_id,
              where: r.decided_at in ^ats,
              order_by: [asc: r.at, asc: r.id],
              select: %{
                who:
                  fragment(
                    "coalesce(?, ?, -?)",
                    r.target_id,
                    r.deleted_target_id,
                    r.id
                  ),
                decided_at: r.decided_at,
                decision: r.decision,
                decided_by: r.decided_by,
                target_id: r.target_id,
                name: t.name,
                photo: t.photo,
                reason: r.reason,
                details: r.details,
                at: r.at,
                reporter_name: by.name
              }
            )
          )

    by_key =
      rows
      |> Enum.filter(&MapSet.member?(keys, {&1.who, &1.decided_at, &1.decision, &1.decided_by}))
      |> Enum.group_by(&{&1.who, &1.decided_at, &1.decision, &1.decided_by})

    list =
      Enum.map(page, fn [who, at, d, by, gid, reporters] ->
        reports = Map.get(by_key, {who, at, d, by}, [])
        first = List.first(reports) || %{}

        %{
          key: {at, gid},
          target_id: first[:target_id],
          name: first[:name],
          photo: first[:photo],
          deleted: is_nil(first[:target_id]),
          decision: d,
          decided_by: by,
          decided_at: at,
          reporters: reporters,
          reports: Enum.map(reports, &Map.take(&1, [:reason, :details, :at, :reporter_name]))
        }
      end)

    {list, next}
  end

  # the list's order: the most people first, then the longest waiting (its
  # first report), then that report's id — each person's own key
  defp page_key(t), do: {-t.reporters, hd(t.reports).at, hd(t.reports).id}

  defp chats_of([]), do: %{}

  defp chats_of(ids) do
    Repo.all(
      from(r in "reports",
        where: r.id in ^ids,
        select: %{id: r.id, chat: r.chat, reporter_id: r.reporter_id}
      )
    )
    |> Map.new(&{&1.id, chat_of(&1)})
  end

  defp grouped(chats?) do
    Repo.all(
      from(r in "reports",
        left_join: t in User,
        on: t.id == r.target_id,
        # (held by a gone account's code: the live account made again with
        # it, if there is one — the same person: owner, 2026-12-18)
        left_join: h in User,
        on: is_nil(r.target_id) and h.sign_in_hash == r.target_hash,
        join: by in User,
        on: by.id == r.reporter_id,
        where: is_nil(r.decided_at),
        order_by: [asc: r.at, asc: r.id],
        select: %{
          # (a deleted account: its id as it was, its first name, no photo —
          # owner, 2026-12-17)
          live: coalesce(t.id, h.id),
          old: r.deleted_target_id,
          deleted: is_nil(t.id) and is_nil(h.id),
          hash: r.target_hash,
          name: coalesce(coalesce(t.name, h.name), r.target_name),
          photo: coalesce(t.photo, h.photo),
          banned: not is_nil(t.banned_at) or not is_nil(h.banned_at),
          # (about an account they deleted — sent before or after: the
          # report's own fact, never a guess at when)
          before_deletion:
            not is_nil(r.deleted_target_id) and not (is_nil(t.id) and is_nil(h.id)),
          reporter: by.name,
          reporter_photo: by.photo,
          reporter_id: by.id,
          # (the sender banned, or their reporting off — as now, never a
          # saved note: owner, 2026-12-18)
          reporter_banned: not is_nil(by.banned_at),
          reporter_off: not is_nil(by.reports_off_at),
          id: r.id,
          reason: r.reason,
          reporter_role: r.reporter_role,
          target_role: r.target_role,
          details: r.details,
          at: r.at
        }
      )
      # (a page's own read later — open_page/2: never every chat at once)
      |> then(&if(chats?, do: select_merge(&1, [r], %{chat: r.chat}), else: &1))
    )
    |> Enum.group_by(&(&1.live || {:code, &1.hash}))
    |> Enum.map(fn {_key, [first | _] = rs} ->
      %{
        # (the forms' id: the live account's, or a gone one's as it was)
        target_id: first.live || rs |> Enum.map(& &1.old) |> Enum.max(),
        name: first.name,
        photo: first.photo,
        deleted: first.deleted,
        # (a deleted account: banned when its sign-in is — Moderation's code)
        banned: first.banned or (first.deleted and banned_code?(first.hash)),
        reporters: rs |> Enum.map(& &1.reporter_id) |> Enum.uniq() |> length(),
        # (the newest report shown — Dismiss decides up to it: round 65)
        upto: rs |> Enum.map(& &1.id) |> Enum.max(),
        reports:
          Enum.map(
            rs,
            &(&1
              |> Map.take([
                :id,
                :reporter,
                :reporter_photo,
                :reporter_banned,
                :reporter_off,
                :reason,
                :details,
                :at,
                :reporter_role,
                :target_role,
                :before_deletion
              ])
              |> Map.put(:chat, if(chats?, do: chat_of(&1), else: [])))
          )
      }
    end)
    |> Enum.sort_by(&page_key/1)
  end

  # a report's chat, as kept: `[%{mine: (the reporter's), text, ts}]` —
  # none, or not readable: []
  defp chat_of(%{chat: json, reporter_id: by}) when is_binary(json) do
    case Jason.decode(json) do
      # (each of the kinds the page writes — a time that's a date, a text:
      # one of another kind, a hand edit, took the admins' whole page down —
      # round 10; any one unreadable: the chat as unreadable)
      # (any entry not a message — not a map, a key missing: the same —
      # round 11)
      {:ok, list} when is_list(list) ->
        msgs =
          Enum.map(list, fn
            %{"from" => from, "ts" => ts, "text" => text} = m ->
              # (its ended chat's number, nil: the current one — a report
              # from before: true, one chat)
              %{
                mine: from == by,
                ts: ts,
                text: text,
                part: part(m["e"]),
                earlier: part(m["e"]) != nil
              }

            _ ->
              :bad
          end)

        if Enum.all?(msgs, &readable?/1), do: msgs, else: []

      _ ->
        []
    end
  end

  defp chat_of(_), do: []

  defp readable?(%{ts: ts, text: text}),
    do: is_integer(ts) and is_binary(text) and match?({:ok, _}, DateTime.from_unix(ts))

  defp readable?(_), do: false

  @doc """
  Whether `user_id` was riding or driving now ("rider" | "driver"): in a
  ride, its role there; else a car on the map is driving, anyone else
  riding (owner, 2026-12-12 — shown on the admins' Reports).
  """
  def role(user_id) do
    case Hoodride.Rides.ride_id_of_user(user_id) do
      id when is_binary(id) ->
        # (in a ride its process can't answer — busy, or just ending:
        # unknown, never guessed from the map, where a driver in a ride
        # isn't — they were stored "rider": round 63)
        case Hoodride.Rides.get(id) do
          {:ok, %{driver: ^user_id}} -> "driver"
          {:ok, %{rider: ^user_id}} -> "rider"
          _ -> nil
        end

      _ ->
        if Hoodride.Geo.driver_on_map?(user_id), do: "driver", else: "rider"
    end
  end

  @doc "Has an admin turned `user_id`'s reporting off? (the database: refusing a report)"
  def reports_off?(user_id),
    do: Repo.exists?(from(u in User, where: u.id == ^user_id and not is_nil(u.reports_off_at)))

  # The accounts with reporting off, in memory too — for /api/state, read on
  # every load of the app, whose budget is ONE query for everyone it names
  # (HoodrideWeb.HotPathsTest): read once from the database (the first
  # look after start-up), then kept in step by stop_reports/allow_reports.
  # The database stays the word: a report itself is checked there.
  @off :reports_off

  @doc false
  def init_table,
    do: Hoodride.ETS.new(@off, [:named_table, :public, :set, read_concurrency: true])

  @doc "As reports_off?/1, from memory — the app's state (round 63)."
  def reports_off_now?(user_id) do
    unless :ets.member(@off, :loaded), do: load_off()
    :ets.member(@off, user_id)
  rescue
    # (the database busy at the first look after a start: "not off" for now
    # — never a crash page for /api/state; a report itself is still checked
    # in the database, and the next look reads again: round 63)
    e -> if Repo.down?(e), do: false, else: reraise(e, __STACKTRACE__)
  end

  # (the fill and the switch's memory step take turns — one lock: a switch
  # committed while a fill read the database landed BEFORE the fill wrote
  # its older list, and memory said "off" until a restart. Cache-aside's
  # stale fill — Facebook's memcache, NSDI 2013 §3.2.1: round 63)
  defp load_off do
    off_lock(fn ->
      unless :ets.member(@off, :loaded) do
        ids = Repo.all(from(u in User, where: not is_nil(u.reports_off_at), select: u.id))
        if hook = Application.get_env(:hoodride, :reports_off_fill_hook), do: hook.()
        :ets.insert(@off, Enum.map(ids, &{&1}))
        :ets.insert(@off, {:loaded})
      end
    end)
  end

  defp off_lock(fun), do: :global.trans({{__MODULE__, :off}, self()}, fun, [node()])

  @doc false
  # a switch's memory step: what the database says NOW, under the lock — two
  # admins at once committed in one order and stepped memory in the other
  # (memory "off", the database "on": round 63). The database busy: memory
  # forgotten, read again at the next look
  def sync_off(user_id, committed \\ nil) do
    off_lock(fn ->
      try do
        if hook = Application.get_env(:hoodride, :reports_off_sync_hook), do: hook.()
        off = reports_off?(user_id)
        if off, do: :ets.insert(@off, {user_id}), else: :ets.delete(@off, user_id)
        # (the app open meanwhile told at once — "off" said on tap after it
        # was turned back on, until a reload: round 63)
        HoodrideWeb.Endpoint.broadcast("user:#{user_id}", "reports_off", %{off: off})
      rescue
        # (busy: memory forgotten, read again at the next look — and the
        # app told all the same, as the switch committed: it kept "off"
        # after "Allow reports again", untrue, until a reload — round 64.
        # Inside the lock: a fill under way wrote its list after this
        # forgot it, memory marked loaded but empty — round 65)
        e ->
          if Repo.down?(e) do
            forget_off()

            if is_boolean(committed),
              do:
                HoodrideWeb.Endpoint.broadcast("user:#{user_id}", "reports_off", %{off: committed})
          else
            reraise(e, __STACKTRACE__)
          end
      end
    end)
  end

  @doc false
  # tests: forgotten — the next look reads the database again
  def forget_off, do: :ets.delete_all_objects(@off)

  @doc """
  An admin (`by`) turns `user_id`'s reporting off → :ok (recorded), or
  :none (no such account, or off already). Their reports already sent
  stay for an admin to decide (owner, 2026-12-12: "this person can't
  report anymore… can report again when allowed"; the EU DSA's article 23:
  suspend the notices of someone who often sends unfounded ones).
  """
  # (`dismiss_sent`: the newest of their own open reports the admin's page
  # showed — those up to it dismissed with it, in the same step: owner,
  # 2026-12-18; nil: theirs stay)
  def stop_reports(user_id, by, dismiss_sent \\ nil) when is_integer(user_id) and is_binary(by),
    do: set_reports_off(user_id, by, System.os_time(:second), "reports_off", dismiss_sent)

  @doc "…and on again → :ok (recorded), or :none (no such account, or on already)."
  def allow_reports(user_id, by) when is_integer(user_id) and is_binary(by),
    do: set_reports_off(user_id, by, nil, "reports_on", nil)

  # (the change and its record: one transaction — never one without the other)
  defp set_reports_off(user_id, by, at, action, dismiss_sent) do
    {:ok, result} =
      Repo.transaction(fn ->
        q = from(u in User, where: u.id == ^user_id)

        q =
          if at,
            do: where(q, [u], is_nil(u.reports_off_at)),
            else: where(q, [u], not is_nil(u.reports_off_at))

        case Repo.update_all(q, set: [reports_off_at: at]) do
          {1, _} ->
            Admin.record!(by, action, identity(user_id))
            dismiss_sent(user_id, by, dismiss_sent)
            :ok

          _ ->
            :none
        end
      end)

    # (memory in step once committed — never ahead of the database)
    if result == :ok, do: sync_off(user_id, at != nil)

    result
  end

  @doc "The open reports' ids, in order (HoodrideWeb.AdminLists' marker)."
  def open_ids,
    do: Repo.all(from(r in "reports", where: is_nil(r.decided_at), order_by: r.id, select: r.id))

  @doc "How many people have open reports (the admin menu's badge)."
  def waiting_count do
    Repo.one(
      from(r in "reports",
        left_join: h in User,
        on: is_nil(r.target_id) and h.sign_in_hash == r.target_hash,
        where: is_nil(r.decided_at),
        select:
          fragment("count(DISTINCT coalesce(?, ?, hex(?)))", r.target_id, h.id, r.target_hash)
      )
    )
  end

  @doc """
  Dismisses `target`'s open reports, `by` an admin → `:ok` (recorded), or
  `:none` when nothing was open (dismissed meanwhile, or never reported).
  """
  # (dismissed and recorded in one transaction: never one without the
  # other — review round 2)
  # (`upto`: the newest report the admin's page showed — a report sent after
  # it stays open; a safety report was dismissed unseen with the rest. As
  # Unban's ban_at: an old page never decides something newer — round 65.
  # nil: a page from before this, every open one)
  def dismiss(target, by, upto \\ nil) when is_integer(target) and is_binary(by) do
    {:ok, result} =
      Repo.transaction(fn ->
        if decide(target, "dismissed", by, upto) > 0 do
          Admin.record!(by, "dismiss_reports", identity(target))
          :ok
        else
          :none
        end
      end)

    result
  end

  @doc """
  The open reports each person SENT: `%{reporter_id => {how many, the
  newest id}}` — the admin's Ban and Stop forms offer to dismiss them
  (owner, 2026-12-18).
  """
  def sent_open do
    Repo.all(
      from(r in "reports",
        where: is_nil(r.decided_at),
        group_by: r.reporter_id,
        select: {r.reporter_id, {count(r.id), max(r.id)}}
      )
    )
    |> Map.new()
  end

  @doc false
  # (inside the Ban's, or the Stop's, own transaction — Hoodride.
  # Moderation.ban/4, stop_reports/3): `reporter`'s open reports up to
  # `upto` (the newest their page showed — one sent since stays, as
  # Dismiss's upto) dismissed, one log entry naming them; nil: none
  def dismiss_sent(_reporter, _by, nil), do: 0

  def dismiss_sent(reporter, by, upto) when is_integer(upto) do
    {n, _} =
      from(r in "reports",
        where: r.reporter_id == ^reporter and is_nil(r.decided_at) and r.id <= ^upto
      )
      |> Repo.update_all(
        set: [
          decided_at: System.os_time(:second),
          decision: "dismissed",
          decided_by: by,
          # (as decide/4: a deleted account's code and name kept only while
          # a report about it is open)
          target_hash: nil,
          target_name: nil
        ]
      )

    if n > 0, do: Admin.record!(by, "dismiss_reports_sent", identity(reporter))
    # (tests: the rest of the Ban's or Stop's step failing after this —
    # these undone with it: round 19)
    Hoodride.RaceHooks.run(:dismissed_sent)
    n
  end

  @doc false
  # (Hoodride.Moderation.ban/3: banned — the person's open reports decided)
  def decide(target, decision, by, upto \\ nil) do
    q = about_target(target) |> where([r], is_nil(r.decided_at))
    q = if is_integer(upto), do: where(q, [r], r.id <= ^upto), else: q

    # (review round N1) about a live account — a report held by the code of
    # an account of theirs that's gone included: decided on THIS account,
    # its id recorded on each (the code goes below), so Resolved shows the
    # one person the admin decided on, never a stranger beside them
    live? = Repo.exists?(from(u in User, where: u.id == ^target))

    q =
      if live?,
        do: update(q, [r], set: [target_id: fragment("coalesce(?, ?)", r.target_id, ^target)]),
        else: q

    {n, _} =
      q
      |> Repo.update_all(
        set: [
          decided_at: System.os_time(:second),
          decision: decision,
          decided_by: by,
          # (a deleted account's code and first name: kept only while a
          # report about it is open — the privacy page; round 15)
          target_hash: nil,
          target_name: nil
        ]
      )

    n
  end

  defp identity(user_id) do
    case Repo.get(User, user_id) do
      %User{provider: p, provider_id: id} -> "#{p}:#{id}"
      # (deleted: its sign-in id is gone — the account's id as it was)
      _ -> "deleted:#{user_id}"
    end
  end

  defp banned_code?(hash) when is_binary(hash),
    do: Repo.exists?(from(b in "bans", where: b.hash == ^hash))

  defp banned_code?(_), do: false

  @doc """
  An account being deleted (Hoodride.AccountDeletion, inside its
  transaction, before the row goes — owner, 2026-12-17): its sign-in's
  code and first name kept Limits.ended_chat_keep_ms (`deleted_accounts`:
  the people it chatted with can still report it); its open reports kept,
  with the code and first name (the row's deletion empties `target_id`);
  decided ones go with it, as before.
  """
  def keep_about_deleted(%User{id: id, provider: p, provider_id: pid, name: name}) do
    # (made now, never one kept: a key changed since — round 17)
    hash = Hoodride.Moderation.sign_in_hash(p, pid)

    Repo.insert_all(
      "deleted_accounts",
      [%{user_id: id, hash: hash, name: name, at: System.os_time(:second)}],
      on_conflict: {:replace, [:hash, :name, :at]},
      conflict_target: :user_id
    )

    Repo.delete_all(from(r in "reports", where: r.target_id == ^id and not is_nil(r.decided_at)))

    # (a report about an account of theirs from before — reported from its
    # old chat: keeps that account, its own key in reports_one_open — round
    # 18: two open under one key, the deletion refused for ever)
    from(r in "reports", where: r.target_id == ^id)
    |> Repo.update_all(set: [target_hash: hash, target_name: name])

    from(r in "reports", where: r.target_id == ^id and is_nil(r.deleted_target_id))
    |> Repo.update_all(set: [deleted_target_id: id])

    :ok
  end

  @doc "Deleted accounts' codes and first names past Limits.ended_chat_keep_ms → how many gone (the daily pass)."
  def prune_deleted(now \\ System.os_time(:second)) do
    before = now - div(Limits.ended_chat_keep_ms(), 1000)
    {n, _} = Repo.delete_all(from(d in "deleted_accounts", where: d.at < ^before))
    n
  end

  @doc """
  Deletes reports decided more than Limits.report_keep_ms before `now`
  (seconds) → how many. Open ones: never.
  """
  def prune(now \\ System.os_time(:second)) do
    before = now - div(Limits.report_keep_ms(), 1000)
    {n, _} = Repo.delete_all(from(r in "reports", where: r.decided_at < ^before))
    n
  end
end
