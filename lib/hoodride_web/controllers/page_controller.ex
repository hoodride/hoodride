defmodule HoodrideWeb.PageController do
  use HoodrideWeb, :controller

  # where the page's currency goes (with_currency/1)
  @currency_mark "__HOODRIDE_CURRENCY__"

  alias Hoodride.I18n
  alias HoodrideWeb.{Build, Lang, StaticVersions}

  # The page, stamped with the build it belongs to (HoodrideWeb.Build): the
  # app compares it with the server's build after every reconnect. Served
  # here (not by Plug.Static) for "/" AND "/index.html", so no unstamped
  # copy exists for the offline cache to keep.
  #
  # Every language has its own address (owner, 2026-11-05 — Google: "different
  # URLs for each language version", in subdirectories): English at /, Japanese
  # at /ja, … Only the home page sends a visitor to their language (the
  # language cookie, then the phone's): Google names an auto-redirecting home
  # page as the x-default, and advises against redirecting any other page —
  # /privacy is the English policy for everyone, /ja/privacy the Japanese one.
  # The query is kept (?refresh= after a sign-in, ?demo=1).
  def index(conn, _params) do
    case Lang.pick(conn) do
      "en" ->
        conn |> Lang.vary() |> Lang.renew() |> home("en")

      lang ->
        conn |> Lang.vary() |> Lang.renew() |> redirect(to: address(lang, "") <> query(conn))
    end
  end

  @doc "The English page whatever the visitor's language: /index.html, the offline copy's own."
  def english_index(conn, _params), do: home(conn, "en")

  @doc "/ja, /pt-BR…: the app in that language. Any other first segment: not found."
  def lang_index(conn, %{"lang" => tag} = params) do
    with_language(conn, params, tag, "", &home(&1, &2))
  end

  # sobelow_skip ["XSS.SendResp"]
  defp home(conn, lang) do
    html =
      page()
      |> with_currency()
      |> with_links()
      |> with_link_preview(address(lang, ""))
      |> with_languages()
      |> with_alternates("", lang, I18n.addressed())
      |> localize_links(lang)
      |> in_language(lang)
      |> with_load_fail(lang)
      |> with_app_icons()
      |> with_brand(lang)
      |> resuming(signed_in?(conn))

    conn
    # (the page now depends on the sign-in cookie too: Vary says so)
    |> Lang.vary()
    |> Lang.renew()
    |> put_resp_content_type("text/html")
    |> send_resp(200, html)
  end

  # Signed in (a session cookie that still holds a sign-in — no database
  # read): the page starts NEUTRAL, the car on dark, not on the sign-in
  # screen that /api/state would replace a moment later (owner, 2026-11-05:
  # changing language flashed the sign-in screen). The app (app.js) then
  # shows the map, the Terms, or — the sign-in really over — the sign-in
  # screen. "Don't guess on the server: render a pending state" (the
  # standard fix for a flash of signed-out content; Remix: the session read
  # before the page is sent). A hint only: the app decides.
  defp signed_in?(conn) do
    conn |> fetch_session() |> get_session() |> HoodrideWeb.Auth.session_user() != nil
  end

  @doc "The page starting neutral (`resuming`) for someone signed in."
  def resuming(html, false), do: html

  def resuming(html, true),
    do: String.replace(html, "<html lang=", ~s(<html class="resuming" lang=), global: false)

  # a language address, checked: one switched on → `serve`; the same in other
  # capitals (/JA, /pt-br) → its own spelling; /en… → the English address;
  # a trailing slash → without; anything else → not found
  defp with_language(conn, params, tag, rest, serve) do
    langs = Enum.reject(I18n.on(), &(&1 == "en"))
    own = Enum.find(langs, &(String.downcase(&1) == String.downcase(tag)))

    cond do
      String.downcase(tag) == "en" ->
        conn |> put_status(301) |> redirect(to: address("en", rest) <> query(conn))

      own == nil ->
        not_found(conn, params)

      own != tag or String.ends_with?(conn.request_path, "/") ->
        conn |> put_status(301) |> redirect(to: address(own, rest) <> query(conn))

      true ->
        serve.(conn, own)
    end
  end

  @doc """
  /sitemap.xml (owner, 2026-11-05): every page in every language switched
  on — the home page, the privacy policy and the terms — so search engines
  find them all (Google: a sitemap helps a new site with few links to it).
  Made from the language list, so it never drifts from it. Full addresses,
  each page's own canonical one (never /en: it forwards to /). No dates,
  priority or change frequency: Google ignores the last two and trusts
  dates only when always accurate. The pages name their languages already
  (alternates): one way is enough, Google says.
  """
  # (only our own addresses: the language list and the site's address, from
  # config — nothing a visitor sends — each escaped)
  # sobelow_skip ["XSS.SendResp"]
  def sitemap(conn, _params) do
    conn
    |> put_resp_content_type("application/xml")
    |> send_resp(200, sitemap_xml(HoodrideWeb.Endpoint.url(), ["en" | I18n.addressed()]))
  end

  @doc """
  /robots.txt: the rules as written (priv/static/robots.txt), then the
  sitemap by its full address — Google's rule — made from the site's own
  address, never written into the file (owner, 2026-11-05: nothing
  hard-coded; a copy of the project names its own sitemap).
  """
  def robots(conn, _params) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(200, robots_txt(static("robots.txt"), HoodrideWeb.Endpoint.url()))
  end

  @doc "The rules, then a blank line and the sitemap line for the site at `base`."
  def robots_txt(rules, base),
    do: String.trim_trailing(rules) <> "\n\nSitemap: #{base}/sitemap.xml\n"

  @doc """
  The sitemap's addresses: each language's home page, privacy policy and
  terms — but not a legal page the operator keeps elsewhere (Legal's own
  pages: ours then only redirects there, and a sitemap lists canonical
  pages only — Google, "Build and submit a sitemap": round 40).
  """
  def sitemap_paths(langs) do
    pages = for p <- ["privacy", "terms"], Hoodride.Legal.own_page(p) == nil, do: "/" <> p
    for lang <- langs, rest <- ["" | pages], do: address(lang, rest)
  end

  @doc """
  Is the desktop's QR code shown at `host`? Only at hoodride.app: the
  picture (qr-hoodride.svg, ARCHITECTURE.md) was made once, for that
  address — elsewhere it would send a phone to a different service.
  """
  def qr_shown?(host), do: host == Hoodride.Brand.qr_host()

  @doc "The sign-in screen marked `has-lang` when its language button shows (more than one language on)."
  def lang_room(html) do
    if length(Hoodride.I18n.on()) > 1,
      do:
        String.replace(
          html,
          ~s(<section id="screen-login" class="screen active">),
          ~s(<section id="screen-login" class="screen active has-lang">),
          global: false
        ),
      else: html
  end

  @doc "The page with its QR code (and its \"scan this\" line) as shown at `host`."
  def qr(html, host) do
    if qr_shown?(host),
      do: html,
      else:
        Enum.reduce(
          [
            {~s(<div class="desktop-scan">), ~s(<div class="desktop-scan" hidden>)},
            {~s(desktop-or" data-t>), ~s(desktop-or" hidden data-t>)},
            {~s(desktop-go" hidden data-t>), ~s(desktop-go" data-t>)}
          ],
          html,
          fn {from, to}, html -> String.replace(html, from, to, global: false) end
        )
  end

  @doc "The sitemap itself (sitemaps.org 0.9) for the site at `base`."
  def sitemap_xml(base, langs) do
    urls =
      Enum.map_join(sitemap_paths(langs), fn path ->
        "  <url><loc>#{Plug.HTML.html_escape(base <> path)}</loc></url>\n"
      end)

    ~s(<?xml version="1.0" encoding="UTF-8"?>\n) <>
      ~s(<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n) <>
      urls <> "</urlset>\n"
  end

  @doc "The address of a page (`rest`: empty, `/privacy` or `/terms`) in a language."
  def address("en", ""), do: "/"
  def address("en", rest), do: rest
  def address(lang, rest), do: "/" <> lang <> rest

  defp query(%Plug.Conn{query_string: ""}), do: ""
  defp query(%Plug.Conn{query_string: q}), do: "?" <> safe_query(q)

  # the query as sent, with what Phoenix refuses in a local redirect escaped
  # (Phoenix.URL: a backslash, a tab, a newline, "/%09") — the same once
  # read. Copied as sent, "?x=/%09" raised: a 500 and a full error in the
  # log, for anyone (crash review 2026-11-14; HoodrideWeb.LangTest)
  defp safe_query(q) do
    q
    |> String.replace("\\", "%5C")
    |> String.replace("\t", "%09")
    |> String.replace("\n", "%0A")
    |> String.replace("\r", "%0D")
    |> String.replace("/%09", "%2F%09")
  end

  @doc """
  The page's alternates for search engines (Google's hreflang rules): the
  same full list on every version — English, each language with its own
  address, and x-default (English: the page a visitor without a language of
  ours gets) — and the page's own address as canonical (never another
  language's).
  """
  def with_alternates(html, rest, lang, langs) do
    base = HoodrideWeb.Endpoint.url()

    links =
      [{"en", address("en", rest)} | Enum.map(langs, &{&1, address(&1, rest)})]
      |> Enum.map_join(fn {tag, path} ->
        ~s(  <link rel="alternate" hreflang="#{tag}" href="#{base}#{path}">\n)
      end)

    head =
      ~s(  <link rel="canonical" href="#{base}#{address(lang, rest)}">\n) <>
        links <>
        ~s(  <link rel="alternate" hreflang="x-default" href="#{base}#{address("en", rest)}">\n)

    String.replace(html, "</head>", head <> "</head>", global: false)
  end

  @doc """
  A page's own links in its language: home, the terms and the privacy
  policy (the files link to "/", "/terms", "/privacy" — one file per page
  for every language). Only those exact addresses: the note's link to the
  English original ("/privacy?lang=en") stays English.
  """
  def localize_links(html, "en"), do: html

  def localize_links(html, lang) do
    Regex.replace(~r{href="(/|/terms|/privacy)"}, html, fn _, path ->
      ~s(href="#{address(lang, if(path == "/", do: "", else: path))}")
    end)
  end

  @doc """
  A page in `lang` (HoodrideWeb.Lang, Hoodride.I18n): its `<html lang>`,
  and that language's catalog script right after i18n.js — loaded before
  the app runs, it translates the page's marked words (HoodI18n). English:
  the page as it is.
  """
  def in_language(html, "en"), do: html

  def in_language(html, lang) do
    html
    |> String.replace(
      ~s(<html lang="en">),
      # (right-to-left languages: the whole page mirrors — styles.css uses
      # start/end, never left/right)
      if(I18n.rtl?(lang),
        do: ~s(<html lang="#{lang}" dir="rtl">),
        else: ~s(<html lang="#{lang}">)
      ),
      global: false
    )
    |> then(
      &Regex.replace(~r{<script src="(/?)i18n\.js(\?vsn=[^"]*)?"></script>}, &1, fn tag,
                                                                                    root,
                                                                                    _ ->
        tag <>
          "\n  " <> StaticVersions.stamp(~s(<script src="#{root}#{I18n.script(lang)}"></script>))
      end)
    )
  end

  @doc """
  The "couldn't load" message (#load-fail — HoodLoadCheck, loadcheck.js),
  and its "browser too old" form, in `lang`, written into the page here: it
  shows when one of the app's files didn't arrive (or this browser can't
  read it), and the files that translate the page (i18n.js, its language's
  catalog) may be the missing ones. English: as written.
  """
  def with_load_fail(html, "en"), do: html

  def with_load_fail(html, lang) do
    # (the name in <bdi> where directions may clash — round 65)
    name =
      Hoodride.Brand.name()
      |> Plug.HTML.html_escape()
      |> IO.iodata_to_binary()
      |> Hoodride.Brand.bdi(lang)

    text =
      I18n.t(lang, "Couldn't load {brand} — check your connection")
      |> Plug.HTML.html_escape()
      |> IO.iodata_to_binary()
      |> String.replace("{brand}", name)

    again = Plug.HTML.html_escape(I18n.t(lang, "Try again"))

    old =
      I18n.t(lang, "Your browser is too old for {brand} — update it to continue")
      |> Plug.HTML.html_escape()
      |> IO.iodata_to_binary()
      |> String.replace("{brand}", name)

    # (a function, not "\\1…": the words are never read as a pattern)
    html
    |> then(
      &Regex.replace(
        ~r{(<p class="load-fail-text">)[^<]*(</p>)},
        &1,
        fn _, a, b -> a <> text <> b end,
        global: false
      )
    )
    |> then(
      &Regex.replace(
        ~r{(<a id="load-fail-retry"[^>]*>)[^<]*(</a>)},
        &1,
        fn _, a, b -> a <> again <> b end,
        global: false
      )
    )
    |> then(
      &Regex.replace(
        ~r{(<p class="load-fail-old"[^>]*>)[^<]*(</p>)},
        &1,
        fn _, a, b -> a <> old <> b end,
        global: false
      )
    )
  end

  # added per request, not in prepare/1: in prod the page is prepared at
  # start-up BEFORE the Endpoint starts, and Endpoint.url() raises then
  # (checked 2026-11-02) — the release would not have booted
  defp with_link_preview(html, path),
    do: String.replace(html, "</head>", link_preview(path) <> "</head>", global: false)

  # the languages switched on, for the page's language switch (HoodLang;
  # one alone: no switch) — per request, as LANGUAGES is read at start-up
  defp with_languages(html) do
    meta = ~s(  <meta name="hoodride-languages" content="#{Enum.join(I18n.on(), ",")}">
)
    String.replace(html, "</head>", meta <> "</head>", global: false)
  end

  # An address that doesn't exist: a real 404 — Google ignores a 4xx page
  # and never indexes it, and scanners stop reporting "/.env found"
  # (owner, 2026-10-30) — with a page that SAYS so and leads home
  # (notfound.html, owner 2026-11-02; it used to be the app, silently on the
  # map). The address stays as typed.
  # sobelow_skip ["XSS.SendResp"]
  def not_found(conn, _params) do
    lang = Lang.pick(conn)

    conn
    |> Lang.vary()
    |> Lang.renew()
    |> put_resp_content_type("text/html")
    |> send_resp(404, not_found_page() |> in_language(lang) |> rooted_brand() |> with_brand(lang))
  end

  # the logo and tab icon from the site's root on a page at any address
  # (/no/such/page): the app's own files are named "car.png?vsn=…" — found
  # beside the page, so in /no/such/ (owner OK 2026-12-11; as privacy.css,
  # 2026-11-04)
  defp rooted_brand(html) do
    html
    |> String.replace("__HOODRIDE_LOGO__", rooted(logo()))
    |> String.replace("__HOODRIDE_FAVICON__", rooted(favicon()))
  end

  defp rooted("/" <> _ = path), do: path
  defp rooted(path), do: "/" <> path

  defp favicon, do: Hoodride.BrandFiles.favicon() || versioned("favicon.ico")

  # prepared at start-up in prod (prepare/1): no budget guards this page —
  # any address that doesn't exist reaches it, as fast as anyone sends them
  # — so no disk read or stamping per request (bug list, 2026-11-22)
  defp not_found_page,
    do: prepared(:notfound) || StaticVersions.stamp(static("notfound.html"))

  defp page, do: prepared(:index) || stamp_page(static("index.html"))

  # The app's color (Hoodride.Brand — the admin's, admin batch 2): the
  # page's --accent and the text on it, as a stylesheet — no inline style
  # (the CSP), the page's own link naming the color (`?c=`), so a new
  # color is a new address and this one can be kept a year — this one only:
  # an old color's address (a page saved before a change) is asked for
  # fresh each time, never kept a year with the new color under it (review
  # round 1)
  def brand_css(conn, params) do
    accent = Hoodride.Brand.accent()

    cache =
      if params["c"] == String.trim_leading(accent, "#"),
        do: "public, max-age=31536000, immutable",
        else: "no-cache"

    conn
    |> put_resp_content_type("text/css")
    |> put_resp_header("cache-control", cache)
    |> send_resp(200, ":root{--accent:#{accent};--accent-text:#{Hoodride.Brand.on_accent(accent)}}
")
  end

  # The service worker, its cache named after the build: a new build is a
  # changed worker, which the browser installs and which wipes the old
  # caches — no hand-bumped "hoodride-vNN". "no-cache" so the browser always
  # asks for it fresh (that's how it finds updates).
  def service_worker(conn, _params) do
    js = prepared(:sw) || stamp_worker(static("sw.js"))

    conn
    |> put_resp_content_type("application/javascript")
    |> put_resp_header("cache-control", "no-cache")
    |> send_resp(200, js)
  end

  # The privacy policy: public (no sign-in), on the app's own domain and
  # linked from the login screen and the drawer — Google's rules for the
  # policy its consent screen links to. Plain HTML, no app code; its look is
  # privacy.css, by versioned address (no inline <style> — HoodrideWeb.CSP).
  def privacy(conn, _params), do: legal(conn, "privacy", "en")

  # The Terms of Use (Hoodride.Terms): public, like the privacy policy, and
  # styled by the same privacy.css
  def terms(conn, _params), do: legal(conn, "terms", "en")

  @doc "/ja/privacy, /ja/terms: the translated policy and terms."
  def lang_privacy(conn, %{"lang" => tag} = params),
    do: with_language(conn, params, tag, "/privacy", &legal(&1, "privacy", &2))

  def lang_terms(conn, %{"lang" => tag} = params),
    do: with_language(conn, params, tag, "/terms", &legal(&1, "terms", &2))

  # the legal pages are whole documents, translated as one: `privacy.ja.html`
  # beside `privacy.html` (English if a language had none). /privacy and
  # /terms are English for everyone — no redirect (Google: don't redirect
  # between language versions); a translated page notes that the English
  # applies and links to it ("/privacy?lang=en": the English page, the
  # parameter now changes nothing). Every version links to the others (the
  # language row) and names them for search engines (alternates).
  # (Our own files, by names fixed here and a language from the list.)
  # sobelow_skip ["XSS.SendResp"]
  defp legal(conn, name, lang) do
    # the operator's own page instead (Hoodride.Legal — the admin's, admin
    # batch 2: Discourse's privacy_policy_url / tos_url)
    case Hoodride.Legal.own_page(name) do
      url when is_binary(url) -> redirect(conn, external: url)
      nil -> legal_page(conn, name, lang)
    end
  end

  # sobelow_skip ["XSS.SendResp"]
  defp legal_page(conn, name, lang) do
    html =
      static(legal_file(name, lang))
      # who runs it, the app's name, the email: the admin's (Hoodride.Legal)
      |> Hoodride.Legal.fill(lang)
      # the files ask for "privacy.css" (beside them): from /ja/privacy that
      # would be /ja/privacy.css — from the root instead, whatever the address
      |> String.replace(~s(href="privacy.css"), ~s(href="/privacy.css"))
      |> StaticVersions.stamp()
      |> with_alternates("/" <> name, lang, I18n.addressed())
      |> localize_links(lang)
      |> with_language_row("/" <> name, lang, I18n.addressed())
      # the tab icon: the admin's logo, else the app's (owner OK 2026-12-11 —
      # browsers asked /favicon.ico, the car, on a renamed app); the links
      # in the install's color (privacy.css --link: round 58)
      |> String.replace(
        "</head>",
        ~s(  <link rel="icon" href="#{rooted(favicon())}" />
  <link rel="stylesheet" href="/brand.css?c=#{String.trim_leading(Hoodride.Brand.accent(), "#")}">
</head>),
        global: false
      )

    conn
    |> Lang.renew()
    |> put_resp_content_type("text/html")
    |> send_resp(200, html)
  end

  @doc """
  The legal pages' language list (Google: "let the user switch the page
  language"), under the back link: one line, "Language", that opens (a
  plain <details> — these pages run no code) to every version by its own
  name, the one shown marked as current. Search engines see the links
  either way.
  """
  def with_language_row(html, rest, lang, langs) do
    links =
      ["en" | langs]
      |> Enum.map_join(" · ", fn tag ->
        current = if tag == lang, do: ~s( aria-current="page"), else: ""
        dir = if I18n.rtl?(tag), do: ~s( dir="rtl"), else: ""

        ~s(<a href="#{address(tag, rest)}" lang="#{tag}" hreflang="#{tag}"#{dir}#{current}>) <>
          Plug.HTML.html_escape(I18n.name(tag)) <> "</a>"
      end)

    label = Plug.HTML.html_escape(I18n.t(lang, "Language"))

    row =
      ~s(\n  <details class="lang-row"><summary>#{label}: #{Plug.HTML.html_escape(I18n.name(lang))}</summary><p>) <>
        links <> "</p></details>"

    # (markup inside it — the name in <bdi> where directions may clash: round 65)
    Regex.replace(~r{(<a class="back" href="[^"]*">.*?</a>)}, html, "\\1" <> row, global: false)
  end

  @doc "The legal page's file for `lang`: its own if there is one, else English."
  def legal_file(name, lang, exists? \\ &File.regular?/1) do
    own = "#{name}.#{lang}.html"

    if lang != "en" and exists?.(Application.app_dir(:hoodride, Path.join("priv/static", own))),
      do: own,
      else: "#{name}.html"
  end

  @doc """
  PROD (`config :hoodride, :prepare_pages_at_boot`, called from Application):
  stamp the page, sw.js and the not-found page, and decode the manifest's
  base, ONCE, at start-up, and keep them — the running
  server then serves exactly the version it started with, even if files on
  disk change under it (a deploy copying files before the restart would
  otherwise send NEW code under the OLD build tag). Dev doesn't: there,
  edits to index.html and sw.js show on a reload. `read` is for tests.
  """
  def prepare(read \\ &static/1) do
    # first: the stamps below carry these fingerprints
    StaticVersions.prepare()
    :persistent_term.put({__MODULE__, :index}, stamp_page(read.("index.html")))
    :persistent_term.put({__MODULE__, :sw}, stamp_worker(read.("sw.js")))
    :persistent_term.put({__MODULE__, :notfound}, StaticVersions.stamp(read.("notfound.html")))
    # (the manifest's base: decoded once — an open, unbudgeted address: round 46)
    :persistent_term.put({__MODULE__, :manifest}, Jason.decode!(read.("manifest.json")))
    :ok
  end

  @doc false
  def forget do
    StaticVersions.forget()
    :persistent_term.erase({__MODULE__, :index})
    :persistent_term.erase({__MODULE__, :sw})
    :persistent_term.erase({__MODULE__, :notfound})
    :persistent_term.erase({__MODULE__, :manifest})
    :ok
  end

  defp prepared(which), do: :persistent_term.get({__MODULE__, which}, nil)

  # every app file by its versioned address (StaticVersions), the build, and
  # the sign-ins on offer (AuthController.providers/0: a button shows only
  # for a provider that works — no dead button)
  defp stamp_page(html) do
    providers = Enum.join(HoodrideWeb.AuthController.providers(), ",")

    # Turnstile's PUBLIC site key, when it's on (HoodrideWeb.Turnstile)
    turnstile =
      case HoodrideWeb.Turnstile.on?() && HoodrideWeb.Turnstile.site_key() do
        # (and the connection to Cloudflare opened early: the sign-in tap
        # doesn't wait for it — owner, 2026-11-14)
        key when is_binary(key) ->
          ~s(  <meta name="hoodride-turnstile" content="#{Plug.HTML.html_escape(key)}">\n) <>
            ~s(  <link rel="preconnect" href="https://challenges.cloudflare.com">\n)

        _ ->
          ""
      end

    # any device (development, the tests' browsers — desktops): the app
    # opens on a computer too (HoodDevice); never in production
    any_device =
      if Application.get_env(:hoodride, :any_device, false),
        do: ~s(  <meta name="hoodride-any-device" content="1">\n),
        else: ""

    String.replace(
      StaticVersions.stamp(html),
      "</head>",
      # the money amounts are in (owner, 2026-12-04): one per install, an
      # ISO 4217 code — the admin's choice (Hoodride.Admin.currency/0, the
      # admin panel — 2026-12-10), else config :hoodride, :currency, else USD
      ~s(  <meta name="hoodride-build" content="#{Build.current()}">\n) <>
        ~s(  <meta name="hoodride-providers" content="#{providers}">\n) <>
        ~s(  <meta name="hoodride-currency" content="#{@currency_mark}">\n) <>
        turnstile <> any_device <> "</head>",
      global: false
    )
  end

  # The currency goes in at EACH request, not into the page made at
  # start-up (prod prepares it before the database is up, and an admin's
  # change must show without a restart: review round 2, 2026-12-10) — read
  # from memory (Hoodride.Admin's settings), no database per request
  defp with_currency(html), do: String.replace(html, @currency_mark, currency(), global: false)

  # The community's links (Hoodride.Links — the admin's, admin batch 2), at
  # each request as the currency: from memory, every value escaped there
  defp with_links(html) do
    Regex.replace(~r/<!--hoodride-links:(\d+)-->/, html, fn _, size ->
      Hoodride.Links.html(String.to_integer(size), &versioned/1)
    end)
  end

  # the logo's picture: the admin's 192 px icon, else the app's car
  defp logo do
    if Hoodride.Admin.setting("logo"),
      do: Hoodride.BrandFiles.icon(192),
      else: versioned("car.png")
  end

  # the logo and its own size (web.dev: its box kept before it loads): the
  # admin's square one, else the app's car — from ONE read of the setting
  defp logo_tag do
    case Hoodride.Admin.setting("logo") do
      nil -> {versioned("car.png"), ~s(width="384" height="213")}
      v -> {Hoodride.BrandFiles.icon_at(v, 192), ~s(width="192" height="192")}
    end
  end

  # an icon: the admin's (versioned already) or the app's own, versioned
  defp icon(size) do
    case Hoodride.BrandFiles.icon(size) do
      "/" <> _ = path -> path
      file -> versioned(file)
    end
  end

  # GET /manifest.json — the home screen's name and icons (the admin's:
  # Hoodride.Brand, Hoodride.BrandFiles; else the app's own)
  def manifest(conn, _params) do
    base = prepared(:manifest) || Jason.decode!(static("manifest.json"))
    name = Hoodride.Brand.name()

    body =
      Map.merge(base, %{
        "name" => name,
        "short_name" => name,
        "description" => Hoodride.Brand.preview_line(),
        "icons" =>
          for s <- [192, 512] do
            %{"src" => icon(s), "sizes" => "#{s}x#{s}", "type" => "image/png", "purpose" => "any"}
          end
      })

    conn
    |> put_resp_content_type("application/manifest+json")
    |> put_resp_header("cache-control", "no-cache")
    |> send_resp(200, Jason.encode!(body))
  end

  # The link preview's picture (its path), as preview/0 picks it — what a
  # shared link shows, and the admin's Look card shows
  def preview_image, do: elem(preview(), 0)

  # {path, width, height, X's card} of the shared link's picture: the
  # admin's own; else Hood Ride's banner (og.png — the car and "Hood Ride"
  # in big letters) only while the install is Hood Ride's own; renamed, or
  # a logo of its own: the app's icon — its logo, else the plain car —
  # square, X's square card (owner, 2026-12-12: "their logo" — round 58)
  defp preview do
    w = Hoodride.Limits.preview_width()
    h = Hoodride.Limits.preview_height()
    logo = Hoodride.BrandFiles.icon(512)

    cond do
      own = Hoodride.BrandFiles.preview() ->
        {own, w, h, "summary_large_image"}

      Hoodride.Brand.own_name?() and not String.starts_with?(logo, "/") ->
        {"/og.png?vsn=" <> (StaticVersions.of("og.png") || ""), w, h, "summary_large_image"}

      true ->
        {rooted(if String.starts_with?(logo, "/"), do: logo, else: versioned(logo)), 512, 512,
         "summary"}
    end
  end

  # The logo's path at 192 px: the admin's, else the app's own icon — the
  # admin's Look card shows it beside its picker
  def logo_image do
    case Hoodride.BrandFiles.icon(192) do
      "/" <> _ = admins -> admins
      own -> "/" <> versioned(own)
    end
  end

  # The car's or raised hand's picture (kind: "car" | "hand"): the admin's,
  # else the app's own — the admin's Look card shows it as the app does
  def app_icon_image(kind) do
    Hoodride.BrandFiles.app_icon(kind) ||
      "/" <> versioned(if kind == "car", do: "car.png", else: "hand.svg")
  end

  # an icon's address with its version (as the page's own: StaticVersions)
  defp versioned(file) do
    case StaticVersions.of(file) do
      nil -> file
      v -> file <> "?vsn=" <> v
    end
  end

  # The admin's own car and raised hand (Hoodride.BrandFiles.app_icon/1 —
  # next batch, owner OK 2026-12-20), at each request as the currency:
  # wherever the page shows the app's car or ✋ (its own pictures, stamped
  # with their versions), and in a meta each for app.js (the pictures it
  # draws). Before with_brand: the logo's mark is still a mark — the logo
  # stays the app's own car (a logo may hold words; never the car).
  # (cleanup batch — web.dev: an image's own width and height on its tag,
  # so its box is kept before it loads — the words beside it never move:
  # the app's car's own, 384 × 213, in index.html; the admin's, read from
  # its picture, here — and in the meta, for the cars app.js draws)
  defp with_app_icons(html) do
    Enum.reduce([{"car", "car.png"}, {"hand", "hand.svg"}], html, fn {kind, own}, html ->
      case Hoodride.BrandFiles.app_icon(kind) do
        nil ->
          html

        src ->
          {dims, size} =
            case kind == "car" && Hoodride.BrandFiles.app_icon_size("car") do
              {w, h} ->
                {~s( data-width="#{w}" data-height="#{h}"), ~s( width="#{w}" height="#{h}")}

              _ ->
                {"", ""}
            end

          html
          |> String.replace(
            ~s(src="#{versioned(own)}" width="384" height="213"),
            ~s(src="#{src}") <> if(size == "", do: ~s( width="384" height="213"), else: size)
          )
          |> String.replace(~s(src="#{versioned(own)}"), ~s(src="#{src}"))
          |> String.replace(
            "</head>",
            ~s(  <meta name="hoodride-icon-#{kind}" content="#{src}"#{dims}>\n</head>),
            global: false
          )
      end
    end)
  end

  # The app's name (Hoodride.Brand — the admin's, admin batch 2) and this
  # site's address, at each request: in the page's marks
  # (__HOODRIDE_BRAND__, __HOODRIDE_SITE__ — the title, headings, the top
  # bar, the slots of its sentences) and its meta (i18n.js fills every
  # text's {brand} from it). In English the page's own words aren't
  # translated in the browser, so their {brand} and {site} are filled here
  # too; in another language they stay for the browser — they're how its
  # words are found in the catalog. Escaped.
  defp with_brand(html, lang) do
    name = Hoodride.Brand.name()
    safe = Plug.HTML.html_escape(name) |> IO.iodata_to_binary()
    site = HoodrideWeb.Endpoint.host() |> Plug.HTML.html_escape() |> IO.iodata_to_binary()

    # (a right-to-left page: the name isolated — W3C's inline bidi, inserted
    # text between U+2068 and U+2069: "Go!" read "!Go" there; the meta the
    # app reads stays plain: round 64)
    html =
      html
      |> String.replace(
        "<title>__HOODRIDE_BRAND__</title>",
        "<title>" <> Hoodride.Brand.isolate(safe, lang) <> "</title>"
      )
      |> String.replace("__HOODRIDE_BRAND__", Hoodride.Brand.bdi(safe, lang))
      |> String.replace("__HOODRIDE_SITE__", site)
      # (the desktop's QR code: hoodride.app's own picture — hidden on any
      # other address, where it would send a phone elsewhere: round 40)
      |> qr(HoodrideWeb.Endpoint.host())
      # (the sign-in screen's room for its language button, marked here:
      # added by app.js once it ran, the screen moved as it opened — round 47)
      |> lang_room()
      # the logo (Hoodride.BrandFiles — the admin's, else the app's car),
      # the tab and home-screen icons
      # (round D1 — web.dev: an image's own width and height, its box kept
      # before it loads: the app's car 384 × 213, the admin's square logo)
      |> then(fn html ->
        # (round D2: the setting read once — the picture and its size never
        # from two different logos)
        {src, size} = logo_tag()

        html
        # (every place it's drawn is an img's src — round D8: no other)
        |> String.replace(~s(src="__HOODRIDE_LOGO__"), ~s(src="#{src}" #{size}))
      end)
      |> String.replace(
        "__HOODRIDE_FAVICON__",
        Hoodride.BrandFiles.favicon() || versioned("favicon.ico")
      )
      |> String.replace("__HOODRIDE_ICON180__", icon(Hoodride.BrandFiles.opaque_size()))
      |> String.replace(
        "</head>",
        ~s(  <link rel="stylesheet" href="/brand.css?c=#{String.trim_leading(Hoodride.Brand.accent(), "#")}">
) <>
          ~s(  <meta name="hoodride-brand" content="#{safe}">
</head>),
        global: false
      )

    # (the page's own English sentences: the name as the page's slots have
    # it — in <bdi> where directions may clash, a right-to-left name here:
    # round 65)
    # (round 66: in <head> — the 404's <title> — tags would show as text,
    # WHATWG "escapable raw text": the isolate characters there instead)
    if lang == "en",
      do:
        html
        |> fill_brand(safe, lang)
        |> String.replace("{site}", site),
      else: html
  end

  defp fill_brand(html, safe, lang) do
    case String.split(html, "</head>", parts: 2) do
      [head, body] ->
        String.replace(head, "{brand}", Hoodride.Brand.isolate(safe, lang)) <>
          "</head>" <> String.replace(body, "{brand}", Hoodride.Brand.bdi(safe, lang))

      [only] ->
        String.replace(only, "{brand}", Hoodride.Brand.bdi(safe, lang))
    end
  end

  # (3 capital letters, or USD: nothing odd ever reaches the page)
  defp currency do
    c = Hoodride.Admin.currency()
    if Hoodride.Admin.currency_code?(c), do: c, else: "USD"
  end

  # The link preview (owner, 2026-11-02): what Facebook, iMessage, WhatsApp,
  # X… show for a shared address — Open Graph (ogp.me) and X's card (large
  # for a wide picture, "summary" for the square icon: preview/0).
  # Addresses in full (Facebook needs them), from the server's own (PHX_HOST),
  # the picture by versioned address so a saved preview refreshes when it
  # changes. The picture: preview/0; the line: the admin's (the Look card),
  # else Brand's default line.
  defp link_preview(path) do
    base = HoodrideWeb.Endpoint.url()
    # (the admin's picture and line — Hoodride.BrandFiles, Hoodride.Brand —
    # else the app's own)
    {picture, width, height, card} = preview()
    image = base <> picture

    line = Hoodride.Brand.preview_line()

    [
      {"name", "description", line},
      {"property", "og:type", "website"},
      {"property", "og:site_name", Hoodride.Brand.name()},
      {"property", "og:title", Hoodride.Brand.name()},
      {"property", "og:description", line},
      {"property", "og:url", base <> path},
      {"property", "og:image", image},
      {"property", "og:image:width", Integer.to_string(width)},
      {"property", "og:image:height", Integer.to_string(height)},
      {"property", "og:image:alt", Hoodride.Brand.name() <> ": " <> line},
      {"name", "twitter:card", card}
    ]
    |> Enum.map_join(fn {attr, key, value} ->
      ~s(  <meta #{attr}="#{key}" content="#{Plug.HTML.html_escape(value)}">\n)
    end)
  end

  # the offline cache stores the same versioned addresses the page asks for
  # (offline, a request finds only an exact match)
  defp stamp_worker(js) do
    Regex.replace(~r/^const CACHE = "[^"]*";/m, StaticVersions.stamp(js), fn _ ->
      ~s(const CACHE = "hoodride-#{Build.current()}";)
    end)
  end

  # file names are compile-time constants above; no user input reaches here
  # sobelow_skip ["Traversal.FileModule"]
  defp static(name),
    do: File.read!(Application.app_dir(:hoodride, Path.join("priv/static", name)))
end
