defmodule HoodrideWeb.AdminLiveSocket do
  @moduledoc """
  The `/live` socket — the admin's server dashboard (LiveDashboard) and
  nothing else. LiveView's own socket accepts any connect (`on_mount` only
  runs once a page joins), so anyone could hold idle connections there,
  past the limits that guard the app's `/socket` (review round 3,
  2026-12-10). Here the connect itself asks for an open admin session
  (HoodrideWeb.AdminAuth) — no admin, no connection.

  The documented way: `use Phoenix.LiveView.Socket` and a `connect/3` of
  our own ("declare your … optional `connect/3`" — its moduledoc). The
  session comes from the cookie, which LiveView reads only with the
  page's CSRF token.
  """
  use Phoenix.LiveView.Socket

  # (no @impl: LiveView's `use` defines id/1 as well — marking only this one
  # warned)
  def connect(_params, socket, connect_info) do
    session = connect_info[:session]
    user = if is_map(session), do: HoodrideWeb.Auth.session_user(session)

    if is_map(user) and HoodrideWeb.AdminAuth.fresh?(session, user),
      do: {:ok, socket},
      else: :error
  end
end
