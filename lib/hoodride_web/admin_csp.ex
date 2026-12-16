defmodule HoodrideWeb.AdminCsp do
  @moduledoc """
  The CSP for the admin-only pages (the router's :admin_only — the
  dashboard, the log, the currency save): the same policy as everywhere
  (HoodrideWeb.CSP), plus a one-time value for this page only, which
  LiveDashboard puts on the scripts and styles it writes into its page —
  its official `csp_nonce_assign_key` option (the router) — and `data:`
  fonts (its icon font is inline). A new value for each page; every other
  page has neither, so nothing else loosens.

  And `no-store` on every one of them: the dashboard's page carries the
  admin's session (review round 5). /admin itself sets its own
  (AdminController).
  """
  @behaviour Plug
  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    nonce = Base.encode64(:crypto.strong_rand_bytes(18))

    conn
    |> assign(:csp_nonce, nonce)
    |> put_resp_header("cache-control", "no-store")
    |> then(fn conn ->
      Enum.reduce(HoodrideWeb.CSP.headers(nonce), conn, fn {k, v}, c ->
        put_resp_header(c, k, v)
      end)
    end)
  end
end
