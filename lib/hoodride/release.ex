defmodule Hoodride.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :hoodride

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  @doc """
  Every migration this release has, run — the release phase's check after
  its database changes (deploy/migrate.sh, round B9): a run stopped from
  outside (a reboot, a stop) ends "successfully" — the VM stops cleanly on
  SIGTERM — with some still to run; this says so, and the deploy rolls back
  rather than start a release on a half-changed database.
  """
  def migrated? do
    load_app()

    Enum.all?(repos(), fn repo ->
      {:ok, done?, _} =
        Ecto.Migrator.with_repo(repo, fn r ->
          Enum.all?(Ecto.Migrator.migrations(r), fn {status, _, _} -> status == :up end)
        end)

      done?
    end)
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  A one-time admin link (Hoodride.Admin): `bin/hoodride eval` in a VM of
  its own (deploy/admin_link.sh), as `migrate/0` runs — the database
  opened here, never a connection to the running app (whose `rpc` would
  put the app's release cookie on a command line). Open the link, sign in
  with Google, and that account is an admin; it works once, for
  #{div(Hoodride.Limits.admin_link_ms(), 60_000)} minutes, and a newer one replaces it.
  """
  def admin_link do
    load_app()
    [repo | _] = repos()
    {:ok, code, _} = Ecto.Migrator.with_repo(repo, fn _ -> Hoodride.Admin.new_claim_code() end)
    site() <> "/admin/claim?code=" <> code
  end

  @doc """
  A new server's address connected through Cloudflare (Hoodride.Tunnel), for
  the installer (deploy/install.sh): `bin/hoodride eval` in a VM of its own,
  as the app's user. What it needs comes on its INPUT, a line each — the
  address, the limited key, the tunnel's name and its secret: never on a
  command line, which others on the server can read. Its answer, one line:
  "connected ADDRESS ACCOUNT TUNNEL SITEKEY SECRET" (the bot check's keys; "- WHY"
  in their place when it couldn't be made), "key WHY" (the key's own trouble), or
  "no WHY".
  """
  def connect_tunnel(input \\ :stdio) do
    {:ok, _} = Application.ensure_all_started(:req)

    [typed, pasted, name, secret] =
      for _ <- 1..4 do
        case IO.read(input, :line) do
          line when is_binary(line) -> String.trim(line)
          _ -> ""
        end
      end

    with {:ok, address} <- Hoodride.Tunnel.address(typed),
         {:key, {:ok, key}} <- {:key, Hoodride.Tunnel.key(pasted)},
         {:ok, %{account: account, id: id, check: check}} <-
           Hoodride.Tunnel.connect(address, key, name, secret) do
      check =
        case check do
          {:ok, %{site: site, secret: secret}} -> "#{site} #{secret}"
          {:error, why} -> "- #{why}"
        end

      "connected #{address} #{account} #{id} #{check}"
    else
      :error ->
        "no That isn't a web address like rides.example.com."

      {:key, :global} ->
        "key That's your Global API Key: it opens your whole Cloudflare account, so it isn't used here. Make a limited key with the link above."

      {:key, :error} ->
        "key That doesn't look like a Cloudflare key. Copy it again, with the small button right beside it."

      # (the key's own trouble: asked for alone, the address kept)
      {:error, "Cloudflare refused this key" <> _ = why} ->
        "key " <> why

      {:error, why} ->
        "no " <> why
    end
  end

  @doc """
  The admins, each with their code, for the server's emergency command
  (deploy/admin_remove.sh with no code): "Ann — admin since … — code 1a2b3c4d".
  """
  def admin_list do
    with_admins(fn admins ->
      if admins == [] do
        "No admins. Make one: sudo /usr/local/sbin/hoodride-admin-link"
      else
        Enum.map_join(admins, "\n", fn a ->
          "#{a.name || "(no account)"} — admin since #{day(a.since)} — code #{admin_code(a.identity)}"
        end)
      end
    end)
  end

  @doc """
  An admin's code for the emergency command: 8 hex characters made from
  who they are (their sign-in identity) — the same admin, the same code,
  whatever the list's order: never a place in the list, which can change
  between reading it and removing (review round 1).
  """
  def admin_code(identity) when is_binary(identity),
    do:
      :crypto.hash(:sha256, "hoodride-admin:" <> identity)
      |> Base.encode16(case: :lower)
      |> binary_part(0, 8)

  @doc """
  Removes the admin with code `code` (as `admin_list/0` shows it) — the
  last one too: the emergency it's for is a hacked or lost admin account.
  `code` is text from the command line, checked here: 8 hex characters,
  naming exactly one admin.
  """
  def admin_remove(code) when is_binary(code) do
    with_admins(fn admins ->
      with true <- Regex.match?(~r/\A[0-9a-f]{8}\z/, code),
           [a] <- Enum.filter(admins, &(admin_code(&1.identity) == code)),
           :ok <- Hoodride.Admin.remove_admin_from_server(a.identity) do
        left = length(admins) - 1

        # (this command can't reach the running app: an open connection of
        # theirs goes on until it reconnects — their next request and
        # reconnect are checked again: round 4)
        "Removed: #{a.name || "(no account)"}. An app of theirs already open stays connected until it reconnects." <>
          if left == 0,
            do: " No admins left — make one: sudo /usr/local/sbin/hoodride-admin-link",
            else: ""
      else
        _ -> "No admin with code #{inspect(code)} — run without a code to see the list."
      end
    end)
  end

  defp with_admins(fun) do
    load_app()
    [repo | _] = repos()
    {:ok, out, _} = Ecto.Migrator.with_repo(repo, fn _ -> fun.(Hoodride.Admin.admins()) end)
    out
  end

  defp day(seconds),
    do: seconds |> DateTime.from_unix!() |> DateTime.to_date() |> Date.to_iso8601()

  # the site's address, from the endpoint's settings (runtime.exs: PHX_HOST)
  defp site do
    url = Application.get_env(@app, HoodrideWeb.Endpoint, [])[:url] || []
    scheme = url[:scheme] || "https"
    port = url[:port]
    shown = if port in [nil, 80, 443], do: "", else: ":#{port}"
    "#{scheme}://#{url[:host] || "localhost"}#{shown}"
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
