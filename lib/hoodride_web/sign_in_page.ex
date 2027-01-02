defmodule HoodrideWeb.SignInPage do
  @moduledoc """
  A sign-in that couldn't go on, for someone signed out: one small page in
  the reader's language, and a way back to the sign-in screen. The address
  was opened as a page (`/auth/*` are links), so its answer is one — it was
  a bare line of English, "go back and try again", in an installed app that
  has no Back, or the budget's JSON (owner, 2027-01-01). Auth0's custom
  error page and Google's OAuth error guide: the app says it itself.

  Never with a 502 or 504: Cloudflare shows its own English page in place
  of an origin's (its "Error 502 and 504" help page; passing ours through is
  an Enterprise setting) — a refused return is 403, anything else 503.

  Nothing from the request is in it. No script: it works when nothing else
  does.
  """
  import Plug.Conn
  import HoodrideWeb.AdminPage, only: [e: 1, warn: 1]
  alias Hoodride.{Brand, BrandFiles, I18n}

  @doc "The sign-in failed (a stale or made-up return, the provider, our database)."
  def failed(conn, status),
    do: send_it(conn, status, &I18n.t(&1, "Sign-in didn't work — try again."))

  @doc "Too many at once, here or at the provider: when to try again in `retry-after`."
  def busy(conn, status, wait_ms) do
    conn
    |> put_resp_header("retry-after", Integer.to_string(max(div(wait_ms + 999, 1000), 1)))
    |> send_it(status, &I18n.t(&1, "Sign-in is busy right now — try again in a moment."))
  end

  @doc "Was a page asked for (a link opened), not the app's own call?"
  def asked?(conn), do: Enum.any?(get_req_header(conn, "accept"), &(&1 =~ "text/html"))

  # sobelow_skip ["XSS.SendResp"]
  defp send_it(conn, status, words) do
    lang = HoodrideWeb.Lang.pick(conn)
    dir = if I18n.rtl?(lang), do: ~s( dir="rtl"), else: ""
    name = e(Brand.isolate(Brand.name(), lang))

    # (an admin's sign-in, on a computer: the app itself is phone-only)
    back =
      if fetch_query_params(conn).query_params["admin"] == "1" or
           conn.assigns[:admin_sign_in] == true, do: "/admin", else: "/"

    html =
      HoodrideWeb.StaticVersions.stamp("""
      <!doctype html>
      <html lang="#{lang}"#{dir}>
      <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="robots" content="noindex, nofollow">
        <title>#{name}</title>
        <link rel="icon" href="#{e(BrandFiles.favicon() || "/favicon.ico")}">
        <link rel="stylesheet" href="/brand.css?c=#{String.trim_leading(Brand.accent(), "#")}">
        <link rel="stylesheet" href="/admin.css">
      </head>
      <body>
      <main class="admin">
      <h1>#{name}</h1>
      #{warn(words.(lang))}
      <p><a class="admin-button" href="#{back}">#{e(I18n.t(lang, "Try again"))}</a></p>
      </main>
      </body>
      </html>
      """)

    conn
    |> HoodrideWeb.Lang.vary()
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/html")
    |> send_resp(status, html)
  end
end
