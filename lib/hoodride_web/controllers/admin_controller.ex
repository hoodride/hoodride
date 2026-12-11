defmodule HoodrideWeb.AdminController do
  @moduledoc """
  The admin panel's pages (owner, 2026-12-10): /admin — sign in, the
  currency, the error log, a link to the server dashboard (LiveDashboard,
  the router) and signing out of admin. Who may: HoodrideWeb.AdminAuth.

  Plain pages made here, like the privacy pages: in the visitor's language
  (`I18n.t`), our own stylesheet and script only (the strict CSP), never
  kept by a browser or proxy, never indexed. Forms carry Phoenix's
  forgery token (`protect_from_forgery`, the router's :admin_page pipeline).
  """
  use HoodrideWeb, :controller

  alias Hoodride.{Admin, I18n}
  alias HoodrideWeb.{AdminAuth, StaticVersions}

  # GET /admin — what to do next, or the panel
  def index(conn, params) do
    lang = HoodrideWeb.Lang.pick(conn)
    user = conn.assigns[:current_user]

    # (the bar's actions: Sign out of admin, once the panel's open)
    {conn, body, actions} =
      cond do
        # (a computer, say — the app itself is phone-only: the sign-in
        # starts here, the bot check included; owner, 2026-12-11)
        is_nil(user) ->
          {conn, solo(sign_in(conn, lang, params["signin"], true)), ""}

        AdminAuth.fresh?(get_session(conn), user) ->
          AdminAuth.touch(conn)
          {conn, panel(lang, params), sign_out_button(lang)}

        true ->
          {AdminAuth.sign_out(conn), solo(sign_in(conn, lang, params["signin"], false)), ""}
      end

    page(conn, lang, body, actions)
  end

  # GET /admin/claim?code=… — a one-time admin link: the code goes into the
  # session (and off the address bar; the browser's history and the
  # proxy's log still saw the address — it works once, 15 minutes), then
  # the sign-in uses it. Only a code that's waiting: another site sending
  # junk here can't replace a real one (review round 1)
  def claim(conn, %{"code" => code}) when is_binary(code) and byte_size(code) <= 64 do
    if Admin.claim_pending?(code),
      do: conn |> put_session(:admin_claim, code) |> redirect(to: "/admin"),
      else: redirect(conn, to: "/admin?signin=link")
  end

  def claim(conn, _params), do: redirect(conn, to: "/admin?signin=link")

  # POST /admin/currency (admins only — the router)
  # (text only: a crafted `currency[x]=1` came as a map and crashed — review
  # round 9; anything else falls to the refusal below)
  def currency(conn, %{"currency" => code}) when is_binary(code) do
    code = code |> String.trim() |> String.upcase()

    if Admin.currency_code?(code) do
      :ok = Admin.put_setting("currency", code)
      redirect(conn, to: "/admin?saved=currency")
    else
      redirect(conn, to: "/admin?error=currency")
    end
  end

  def currency(conn, _params), do: redirect(conn, to: "/admin?error=currency")

  # GET /admin/log (admins only) — the warnings and errors file, straight
  # (owner, 2026-12-05: no filter; our log lines carry no personal data)
  def log(conn, _params) do
    conn
    |> put_resp_content_type("text/plain")
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header(
      "content-disposition",
      ~s(attachment; filename="hoodride-errors-#{Date.utc_today()}.txt")
    )
    |> send_resp(200, Hoodride.ErrorLog.read())
  end

  # POST /admin/sign-out — ends the admin time; the app sign-in stays
  def sign_out(conn, _params) do
    conn |> AdminAuth.sign_out() |> redirect(to: "/admin")
  end

  # ===== The page =====

  # The layout (owner, 2026-12-11: one narrow column left a desktop's width
  # unused): a top bar — the title, and Sign out of admin on the right
  # (wrapping under it when narrow) — then the content. The panel's
  # sections are cards in one grid: Google's "feed" canonical layout ("the
  # grid can adapt from a single, scrolling column to a multi-column
  # scrolling feed", developer.android.com/develop/ui/compose/layouts/
  # adaptive/canonical-layouts) in web.dev's CSS (repeat(auto-fit,
  # minmax(…, 1fr)) — "RAM"), cards as PatternFly's dashboard guidelines
  # (one topic each, a title, actions at the bottom; 16 px gaps; most
  # important first — the order a phone shows them in). Plain CSS
  # (admin.css), no framework.
  defp page(conn, lang, body, actions) do
    dir = if I18n.rtl?(lang), do: ~s( dir="rtl"), else: ""
    title = e(I18n.t(lang, "Admin"))

    html =
      StaticVersions.stamp("""
      <!doctype html>
      <html lang="#{lang}"#{dir}>
      <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="robots" content="noindex, nofollow">
        <title>#{title} · Hood Ride</title>
        <link rel="stylesheet" href="/admin.css">
      </head>
      <body>
      <main class="admin">
      <header class="admin-bar"><h1>#{title}</h1>#{actions}</header>
      #{body}
      </main>
      <script src="/turnstile.js"></script>
      <script src="/admin.js"></script>
      </body>
      </html>
      """)

    conn
    |> HoodrideWeb.Lang.vary()
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/html")
    |> send_resp(200, html)
  end

  # Sign in with Google. Signed out: a whole sign-in from here — with
  # Cloudflare's check first when it's on, as the app's own sign-in
  # (turnstile.js → POST /auth/start → /auth/google?admin=1; admin.js).
  # Signed in: Google confirms it's the same account (no check needed — the
  # server knows who's signed in)
  defp sign_in(conn, lang, why, signed_out) do
    claiming = is_binary(get_session(conn, :admin_claim))

    lead =
      if claiming,
        do: I18n.t(lang, "Sign in with Google to become this install's admin."),
        else: I18n.t(lang, "Confirm it's you with Google to open the admin panel.")

    check =
      case signed_out && HoodrideWeb.Turnstile.on?() && HoodrideWeb.Turnstile.site_key() do
        key when is_binary(key) -> ~s( data-turnstile="#{e(key)}")
        _ -> ""
      end

    """
    #{note(lang, why)}
    <p>#{e(lead)}</p>
    <p><a id="admin-google" class="admin-button" href="/auth/google?admin=1" data-lang="#{lang}"#{check}>#{e(I18n.t(lang, "Sign in with Google"))}</a></p>
    <div id="turnstile-box" class="admin-turnstile"></div>
    <p id="admin-blocked" class="admin-note" role="alert" hidden>#{e(I18n.t(lang, "Couldn't check your browser — allow challenges.cloudflare.com, or try another browser"))}</p>
    <p id="admin-failed" class="admin-note" role="alert" hidden>#{e(I18n.t(lang, "Sign-in didn't work — try again."))}</p>
    """
  end

  # the sign-in's outcome (`?signin=`), in words
  defp note(lang, "link"),
    do:
      warn(
        String.replace(
          I18n.t(
            lang,
            "This admin link didn't work — it was already used, replaced by a newer one, or more than {n} minutes old. Ask for a new one."
          ),
          "{n}",
          Integer.to_string(Admin.claim_minutes())
        )
      )

  defp note(lang, "not_admin"), do: warn(I18n.t(lang, "This account isn't the admin."))

  defp note(lang, "other"),
    do:
      warn(
        I18n.t(
          lang,
          "Google came back with a different account — pick the account you're signed in with."
        )
      )

  defp note(lang, "limit"),
    do: warn(I18n.t(lang, "Too many tries — wait a few minutes, then try again."))

  defp note(lang, why) when why in ["failed", "blocked"],
    do: warn(I18n.t(lang, "Sign-in didn't work — try again."))

  defp note(_lang, _), do: ""

  defp warn(text), do: ~s(<p class="admin-note" role="alert">#{e(text)}</p>)

  defp panel(lang, params) do
    token = Plug.CSRFProtection.get_csrf_token()
    code = Admin.currency()

    saved =
      if params["saved"] == "currency",
        do: ~s(<p class="admin-ok" role="status">#{e(I18n.t(lang, "Saved."))}</p>),
        else: ""

    error =
      if params["error"] == "currency",
        do: warn(I18n.t(lang, "Not a currency code — pick one from the list.")),
        else: ""

    """
    <div class="admin-grid">
    <section class="admin-card">
      <h2>#{e(I18n.t(lang, "Server dashboard"))}</h2>
      <p>#{e(I18n.t(lang, "Memory, connections and what the server is doing, live."))}</p>
      <p><a class="admin-button" href="/admin/dashboard">#{e(I18n.t(lang, "Open the dashboard"))}</a></p>
    </section>
    <section class="admin-card">
      <h2>#{e(I18n.t(lang, "Currency"))}</h2>
      <p>#{e(I18n.t(lang, "Amounts in ride requests and Trips are shown in it."))}</p>
      #{saved}#{error}
      <form method="post" action="/admin/currency" class="admin-currency">
        <input type="hidden" name="_csrf_token" value="#{e(token)}">
        <input type="search" id="currency-search" class="admin-input" hidden placeholder="#{e(I18n.t(lang, "Search"))}" aria-label="#{e(I18n.t(lang, "Search"))}" autocomplete="off">
        <input id="currency-code" name="currency" class="admin-input" value="#{e(code)}" maxlength="3" pattern="[A-Za-z]{3}" required aria-label="#{e(I18n.t(lang, "Currency"))}" data-lang="#{lang}">
        <button type="submit" class="admin-button">#{e(I18n.t(lang, "Save"))}</button>
      </form>
    </section>
    <section class="admin-card">
      <h2>#{e(I18n.t(lang, "Error log"))}</h2>
      <p>#{e(I18n.t(lang, "Warnings and errors from the last few days, as a text file — to send to whoever fixes the app."))}</p>
      <p><a class="admin-button" href="/admin/log">#{e(I18n.t(lang, "Download"))}</a></p>
    </section>
    </div>
    """
  end

  defp sign_out_button(lang) do
    """
    <form method="post" action="/admin/sign-out">
      <input type="hidden" name="_csrf_token" value="#{e(Plug.CSRFProtection.get_csrf_token())}">
      <button type="submit" class="admin-link">#{e(I18n.t(lang, "Sign out of admin"))}</button>
    </form>
    """
  end

  # a page of one thing (signing in, a link's answer): one readable column
  defp solo(body), do: ~s(<div class="admin-solo">#{body}</div>)

  defp e(text), do: text |> Plug.HTML.html_escape() |> IO.iodata_to_binary()
end
