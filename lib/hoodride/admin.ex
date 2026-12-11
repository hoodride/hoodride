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
            Repo.insert_all(
              "admins",
              [%{identity: identity, inserted_at: System.os_time(:second)}],
              on_conflict: :nothing
            )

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

  @doc "Is this a well-formed currency code (three capital letters)?"
  def currency_code?(code) when is_binary(code), do: Regex.match?(~r/\A[A-Z]{3}\z/, code)
  def currency_code?(_), do: false
end
