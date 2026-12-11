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
