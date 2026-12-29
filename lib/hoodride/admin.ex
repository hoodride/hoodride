defmodule Hoodride.Admin do
  @moduledoc """
  Who runs this install, and what they've set (the admin panel — owner,
  2026-12-10; HoodrideWeb.AdminController).

  **Who is the admin.** A sign-in's PERMANENT account id —
  `"google:<sub>"` — never an email: Google's rule ("Use the sub claim as
  the unique and permanent user identifier… don't use email address as an
  identifier"). The app never asks Google for anyone's email.

  **How someone becomes the admin.** Only with a one-time ADMIN LINK, which
  only the server's owner can make (`Hoodride.Release.admin_link/0`,
  `deploy/admin_link.sh`) — never "the first visitor": the setup-token
  pattern self-hosted apps use (OneUptime, Infisical; Mastodon's and
  Discourse's server commands). The code follows Phoenix's own sign-in
  links (phx.gen.auth): 32 random bytes, only its SHA-256 kept, good for
  15 minutes, used once — and claimed in ONE delete, so two people can't
  both use it. A new link replaces any older one not yet used.

  **Settings.** Key/value, kept in memory after the first read; a missing
  one is the app's own default (the currency: `config :hoodride, :currency`,
  USD).
  """

  import Ecto.Query
  alias Hoodride.Repo

  @settings_key {__MODULE__, :settings}

  @doc "How long an admin link works, in minutes (Phoenix's sign-in links)."
  def claim_minutes, do: div(Hoodride.Limits.admin_link_ms(), 60_000)

  @doc """
  The admin identity for a signed-in account: `"google:<sub>"` — or nil
  for a sign-in that can't be an admin (Facebook; this machine's dev login
  outside dev, tests and the load-test build).
  """
  def identity("google", sub) when is_binary(sub) and sub != "", do: "google:" <> sub

  def identity("dev", name) when is_binary(name) and name != "" do
    if Application.get_env(:hoodride, :dev_login, false), do: "dev:" <> name
  end

  def identity(_provider, _id), do: nil

  @doc "Is this identity an admin?"
  def admin?(identity) when is_binary(identity) do
    Repo.exists?(from(a in "admins", where: a.identity == ^identity))
  end

  def admin?(_), do: false

  @doc "Every admin's identity — read once for a page of many rows (round 29)."
  def identities, do: Repo.all(from(a in "admins", select: a.identity))

  @doc """
  A new one-time admin code (URL-safe text); only its hash is stored, and
  any older code not yet used stops working.
  """
  def new_claim_code do
    code = :crypto.strong_rand_bytes(Hoodride.Limits.admin_link_bytes())

    {:ok, _} =
      Repo.transaction(fn ->
        Repo.delete_all("admin_claims")

        Repo.insert_all("admin_claims", [
          %{hash: :crypto.hash(:sha256, code), inserted_at: System.os_time(:second)}
        ])
      end)

    Base.url_encode64(code, padding: false)
  end

  @doc """
  Uses an admin code for `identity`: :ok (now an admin) or :invalid (made
  up, used, older than the link's time — Hoodride.Limits — replaced). The code is
  deleted in the same statement that checks it — only one claim can win.
  """
  def claim(code, identity) when is_binary(code) and is_binary(identity) do
    with {:ok, raw} <- Base.url_decode64(code, padding: false),
         true <- byte_size(raw) == Hoodride.Limits.admin_link_bytes() do
      hash = :crypto.hash(:sha256, raw)
      since = System.os_time(:second) - div(Hoodride.Limits.admin_link_ms(), 1000)

      {:ok, result} =
        Repo.transaction(fn ->
          {n, _} =
            Repo.delete_all(
              from(c in "admin_claims", where: c.hash == ^hash and c.inserted_at > ^since)
            )

          if n == 1 do
            {added, _} =
              Repo.insert_all(
                "admins",
                [%{identity: identity, inserted_at: System.os_time(:second)}],
                on_conflict: :nothing
              )

            # (recorded, in the same step: the removals were in Activity, an
            # addition never — OWASP's logging cheat sheet, "changes to
            # privileges": round 47. By "server": the one-time link is the
            # owner's grant — as the server's own removal — never the new
            # admin making themselves one: round 48. One already an admin:
            # nothing added, nothing recorded)
            if added == 1, do: record!("server", "add_admin", identity)
            :ok
          else
            :invalid
          end
        end)

      result
    else
      _ -> :invalid
    end
  end

  def claim(_code, _identity), do: :invalid

  @doc "Is this a code that's waiting (made, not used, not too old, not replaced)?"
  def claim_pending?(code) when is_binary(code) do
    with {:ok, raw} <- Base.url_decode64(code, padding: false),
         true <- byte_size(raw) == Hoodride.Limits.admin_link_bytes() do
      hash = :crypto.hash(:sha256, raw)
      since = System.os_time(:second) - div(Hoodride.Limits.admin_link_ms(), 1000)
      Repo.exists?(from(c in "admin_claims", where: c.hash == ^hash and c.inserted_at > ^since))
    else
      _ -> false
    end
  end

  def claim_pending?(_), do: false

  # ===== The admins (admin batch 2 — owner, 2026-12-11) =====

  @doc """
  Every admin, oldest first: `%{identity, since, name, photo}` — the
  account's name and photo, or nil when the account is gone (still listed,
  so it can still be removed).
  """
  def admins do
    rows =
      Repo.all(
        from(a in "admins",
          order_by: [asc: a.inserted_at, asc: a.identity],
          select: {a.identity, a.inserted_at}
        )
      )

    accounts =
      rows
      |> Enum.map(fn {identity, _} -> split(identity) end)
      |> Enum.reject(&is_nil/1)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.flat_map(fn {provider, ids} ->
        Repo.all(
          from(u in "users",
            where: u.provider == ^provider and u.provider_id in ^ids,
            select: {u.provider, u.provider_id, u.name, u.photo}
          )
        )
      end)
      |> Map.new(fn {p, id, name, photo} -> {p <> ":" <> id, {name, photo}} end)

    for {identity, since} <- rows do
      {name, photo} = Map.get(accounts, identity, {nil, nil})
      %{identity: identity, since: since, name: name, photo: photo}
    end
  end

  # "google:<sub>" → {"google", "<sub>"}
  defp split(identity) do
    case String.split(identity, ":", parts: 2) do
      [p, id] when p != "" and id != "" -> {p, id}
      _ -> nil
    end
  end

  @doc """
  Removes the admin `identity`, `by` an admin (or "server") → :ok, :last
  (never the last admin from the panel — nobody locks the site out by
  accident), :self (never yourself — another admin removes you: owner,
  2026-12-29) or :none (not an admin). One statement checks and deletes: two
  admins removing each other at once leave one (SQLite runs one write at a
  time). Recorded (`actions/0`).
  """
  def remove_admin(identity, identity) when is_binary(identity), do: :self

  def remove_admin(identity, by) when is_binary(identity) and is_binary(by) do
    # (past the panel's own check that `by` is an admin: tests)
    Hoodride.RaceHooks.run(:removing_admin)

    {:ok, result} =
      Repo.transaction(fn ->
        %{num_rows: n} =
          Repo.query!(
            "DELETE FROM admins WHERE identity = ?1 AND (SELECT count(*) FROM admins) > 1",
            [identity]
          )

        cond do
          n == 1 ->
            record!(by, "remove_admin", identity)
            :ok

          admin?(identity) ->
            :last

          true ->
            :none
        end
      end)

    result
  end

  @doc """
  The server's emergency removal (deploy/admin_remove.sh): any admin, the
  last one too — the case it's for is a hacked or lost admin account; then
  a new admin link. → :ok | :none.
  """
  def remove_admin_from_server(identity) when is_binary(identity) do
    {:ok, result} =
      Repo.transaction(fn ->
        case Repo.delete_all(from(a in "admins", where: a.identity == ^identity)) do
          {1, _} ->
            record!("server", "remove_admin", identity)
            :ok

          _ ->
            :none
        end
      end)

    result
  end

  @doc """
  A setting saved (`value`) or put back to its default (nil) AND recorded —
  both or neither: the setting saved, its record refused, the admin was told
  "couldn't save" (round 10). The database refusing raises; memory then
  follows the database again.
  """
  def save_setting(key, value, by, note) do
    {:ok, _} =
      Repo.transaction(fn ->
        if value, do: :ok = put_setting(key, value), else: delete_setting(key)
        record!(by, "setting", nil, note)
      end)

    :ok
  rescue
    e ->
      reload_settings()
      reraise e, __STACKTRACE__
  end

  @doc """
  Records what an admin did (OWASP's Logging Cheat Sheet: administrative
  actions are logged) — when, by whom, what, to whom, a note.
  """
  def record!(by, action, target, note \\ nil) do
    Repo.insert_all("admin_actions", [
      %{at: System.os_time(:second), by: by, action: action, target: target, note: note}
    ])

    :ok
  end

  @doc """
  Deletes log entries older than Limits.admin_log_keep_ms (they name
  accounts: kept a set time — the daily pass, Hoodride.TokenPrune) → how many.
  """
  def prune_actions(now \\ System.os_time(:second)) do
    before = now - div(Hoodride.Limits.admin_log_keep_ms(), 1000)
    {n, _} = Repo.delete_all(from(a in "admin_actions", where: a.at < ^before))
    n
  end

  @doc """
  Deletes the admin sessions that can't open again (HoodrideWeb.AdminAuth —
  owner, 2026-12-29: kept in the database): past their 8 hours, or idle
  past their limit → how many. As a session opens, and daily (the privacy
  page: ended ones deleted within a day — Hoodride.TokenPrune).
  """
  def prune_sessions(now \\ System.os_time(:second)) do
    max = div(Hoodride.Limits.admin_max_ms(), 1000)
    idle = div(Hoodride.Limits.admin_idle_ms(), 1000)

    {n, _} =
      Repo.delete_all(
        from(s in "admin_sessions",
          where: s.opened_at < ^(now - max) or s.seen_at < ^(now - idle)
        )
      )

    n
  end

  @doc "The newest admin action's id (nil: none) — Activity's marker (HoodrideWeb.AdminLists)."
  def newest_action_id, do: Repo.one(from(a in "admin_actions", select: max(a.id)))

  @doc "The most recent admin actions (at most `limit`), newest first."
  def actions(limit \\ Hoodride.Limits.admin_list_page()) do
    {page, _} = actions_page(nil, limit)
    Enum.map(page, &Map.delete(&1, :id))
  end

  @doc """
  The Activity tab's batch (owner, 2026-12-19): `n` admin actions, newest
  first, after `last` (`{at, id}` — the batch before's last; nil: the
  newest) → `{actions, next}`, `next` the place to go on from — nil when
  none are left. Keyset: an entry written meanwhile is above, never
  shifting a batch.
  """
  def actions_page(last, n) when is_integer(n) and n > 0 do
    q =
      from(a in "admin_actions",
        order_by: [desc: a.at, desc: a.id],
        limit: ^(n + 1),
        select: %{id: a.id, at: a.at, by: a.by, action: a.action, target: a.target, note: a.note}
      )

    q =
      case last do
        {at, id} when is_integer(at) and is_integer(id) ->
          where(q, [a], a.at < ^at or (a.at == ^at and a.id < ^id))

        _ ->
          q
      end

    rows = Repo.all(q)
    page = Enum.take(rows, n)
    {page, if(length(rows) > n, do: page |> List.last() |> then(&{&1.at, &1.id}))}
  end

  # ===== Settings =====

  @doc "A setting's value, or `default` when it isn't set."
  def setting(key, default \\ nil) when is_binary(key) do
    Map.get(settings(), key, default)
  end

  @doc """
  Sets a setting: saved, then the copy in memory read again from the
  database — never patched from what memory held (a second key's save
  lost the first: review round 1). Two saves at the very same moment can
  still leave memory one save behind until the next (review round 2:
  reported, not reproduced).
  """
  def put_setting(key, value) when is_binary(key) and is_binary(value) do
    Repo.insert_all(
      "settings",
      [%{key: key, value: value, updated_at: System.os_time(:second)}],
      on_conflict: {:replace, [:value, :updated_at]},
      conflict_target: :key
    )

    load_settings()
    :ok
  end

  @doc "Removes a setting (back to the app's own default), then reads them again."
  def delete_setting(key) when is_binary(key) do
    Repo.delete_all(from(s in "settings", where: s.key == ^key))
    load_settings()
    :ok
  end

  @doc """
  The settings read into memory at start (Application.start): every page
  that shows one (the app's own page: the currency) never waits on the
  database. The database not answering then: read at first use instead.
  """
  def warm_settings do
    load_settings()
    :ok
  rescue
    _ -> :ok
  end

  @doc "Reads the settings from the database again (tests)."
  def reload_settings, do: load_settings()

  @doc "As installed — nothing set (tests; the journeys' clean start)."
  def forget_settings, do: :persistent_term.put(@settings_key, %{})

  defp settings do
    case :persistent_term.get(@settings_key, nil) do
      nil -> load_settings()
      map -> map
    end
  end

  # the database not answering: the defaults this once, read again next time
  defp load_settings do
    map = Map.new(Repo.all(from(s in "settings", select: {s.key, s.value})))
    :persistent_term.put(@settings_key, map)
    map
  rescue
    e -> if Repo.down?(e), do: %{}, else: reraise(e, __STACKTRACE__)
  end

  # ===== The currency =====

  @doc """
  The install's currency: an ISO 4217 code — the admin's choice, else
  `config :hoodride, :currency`, else USD.
  """
  def currency do
    setting("currency") || Application.get_env(:hoodride, :currency, "USD")
  end

  @doc """
  The time zone the admin's counts go by (owner, 2026-12-19 — one for the
  whole app, as Stripe's and Google Analytics' reporting time zone): an
  IANA name ("America/Los_Angeles"); UTC until an admin picks one.
  """
  def stats_zone, do: setting("stats_zone") || "UTC"

  @doc "Is this a time zone the rules know (an IANA name, at most 64 characters)?"
  # (a place's zone — "Region/City" — or UTC: never Etc/GMT+5 (IANA's
  # signs read backwards: five hours BEHIND) nor EST and the like (no
  # daylight saving) — round B2)
  def zone?(zone) when is_binary(zone) and byte_size(zone) <= 64 do
    (zone in ["UTC", "Etc/UTC"] or
       (Regex.match?(~r{\A[A-Za-z][A-Za-z0-9_+\-]*(/[A-Za-z0-9_+\-]+)+\z}, zone) and
          not String.starts_with?(zone, "Etc/"))) and
      match?({:ok, _}, DateTime.now(zone))
  end

  def zone?(_), do: false

  @doc "Is this a well-formed currency code (three capital letters)?"
  def currency_code?(code) when is_binary(code), do: Regex.match?(~r/\A[A-Z]{3}\z/, code)
  def currency_code?(_), do: false
end
