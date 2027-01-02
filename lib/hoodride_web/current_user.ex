defmodule HoodrideWeb.CurrentUser do
  @moduledoc "Puts the signed-in user (or nil) in `conn.assigns.current_user` — HoodrideWeb.Auth decides."
  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, opts) do
    case HoodrideWeb.Auth.session_user(Plug.Conn.get_session(conn)) do
      # (the admin panel's pages: its own busy page, in the admin's
      # language — the app's JSON was the page's text: round 42)
      :unavailable when opts == [page: :admin] ->
        HoodrideWeb.AdminAuth.busy(conn)

      :unavailable when opts == [page: :sign_in] ->
        # (a sign-in link, a silent refresh: opened as a page — its POST,
        # the app's own call, the JSON)
        if HoodrideWeb.SignInPage.asked?(conn),
          do: conn |> HoodrideWeb.SignInPage.busy(503, retry_ms()) |> Plug.Conn.halt(),
          else: unavailable(conn)

      # their sign-ins not in memory and the database couldn't answer: "try
      # again" (the app retries), NEVER a 401 — that's "signed out", and
      # the app would show the sign-in screen (owner, 2026-11-17)
      :unavailable ->
        unavailable(conn)

      user ->
        Plug.Conn.assign(conn, :current_user, user)
    end
  end

  defp unavailable(conn) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.put_resp_header("retry-after", retry_after())
    |> Plug.Conn.send_resp(503, ~s({"error":"unavailable"}))
    |> Plug.Conn.halt()
  end

  defp retry_ms, do: String.to_integer(retry_after()) * 1000

  @doc """
  The "try again" wait, in whole seconds (the header's unit): 2 or 3 — every
  phone opening the app in a database stall was told "2" and asked again on
  one beat (owner, 2026-11-20).
  """
  def retry_after, do: Integer.to_string(1 + :rand.uniform(2))
end
