defmodule HoodrideWeb.AdminPage do
  @moduledoc """
  The admin panel's pages, shared by its controllers (AdminController,
  AdminPeopleController, …): the frame, the menu, the tabs, and the small
  pieces every page uses. Pages are made on the server as plain HTML (no
  LiveView: forms and links, Phoenix's forgery token on every form), every
  text through Hoodride.I18n — all 50 languages — and every value escaped.

  **The frame** (owner, 2026-12-11: one narrow column left a desktop's
  width unused): a top bar — the title, Sign out of admin on the right —
  then the content; a page's sections are cards in one grid: Google's
  "feed" canonical layout (a grid "from a single, scrolling column to a
  multi-column scrolling feed", developer.android.com/develop/ui/compose/
  layouts/adaptive/canonical-layouts) in web.dev's CSS (repeat(auto-fit,
  minmax(…, 1fr)) — "RAM"); cards per PatternFly's dashboard guidelines.
  Plain CSS (admin.css), no framework.

  **The menu** — Google's adaptive navigation: a bar at the bottom on a
  phone, a rail at the side on a wider window
  (developer.android.com/develop/ui/compose/layouts/adaptive/
  build-adaptive-navigation). Four places — Google's navigation bar holds
  three to five — each with its tabs: Home · People (People, Approvals) ·
  Reports (Reports, Appeals) · Admins (Admins, Activity). A small badge
  counts what waits for an admin.
  """
  import Plug.Conn
  alias Hoodride.I18n
  alias HoodrideWeb.StaticVersions

  # {place, label, its tabs: [{path, label}]}
  @places [
    {"/admin", "Home", []},
    {"/admin/people", "People", [{"/admin/people", "People"}, {"/admin/approvals", "Approvals"}]},
    {"/admin/reports", "Reports", [{"/admin/reports", "Reports"}, {"/admin/appeals", "Appeals"}]},
    {"/admin/admins", "Admins",
     [{"/admin/admins", "Admins"}, {"/admin/activity", "Activity"}, {"/admin/update", "Updates"}]}
  ]

  @doc """
  Sends a whole admin page: `body` under the bar; `actions` on its right.
  `menu?`: the page has the menu (send_admin) — room kept for it (only
  then: a sign-in page kept an empty strip where the rail would be, round 39).
  Sent with the status already set (AdminAuth's busy 503), else 200.
  """
  # sobelow_skip ["XSS.SendResp"]
  def send_page(conn, lang, body, actions \\ "", menu? \\ false) do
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
        <title>#{title} · #{e(Hoodride.Brand.isolate(Hoodride.Brand.name(), lang))}</title>
        <link rel="icon" href="#{e(Hoodride.BrandFiles.favicon() || "/favicon.ico")}">
        <link rel="stylesheet" href="/brand.css?c=#{String.trim_leading(Hoodride.Brand.accent(), "#")}">
        <link rel="stylesheet" href="/admin.css">
      </head>
      <body#{signed_in(conn)}>
      <main class="admin#{if menu?, do: " admin-menu", else: ""}">
      <header class="admin-bar"><h1>#{title}</h1>#{if conn.assigns[:picking_language], do: "", else: languages(lang)}#{actions}</header>
      #{body}
      </main>
      <script src="/turnstile.js"></script>
      <script src="/langswitch.js"></script>
      <script src="/others.js"></script>
      <script src="/idiomorph.min.js"></script>
      <script src="/admin.js"></script>
      </body>
      </html>
      """)

    conn
    |> HoodrideWeb.Lang.vary()
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/html")
    |> send_resp(conn.status || 200, html)
  end

  @doc """
  The database couldn't answer: a page that says `words.(lang)` (the
  caller's own message, written out — the extractor reads it there), 503
  with when to try again — 2 or 3 s at random, as every "busy"
  (CurrentUser.retry_after/0) — never a crash page, never "signed out"
  (AdminAuth.busy/1; a panel page the database can't build:
  `unavailable/1` — rounds 41-43).
  """
  def busy_page(conn, words) when is_function(words, 1) do
    lang = HoodrideWeb.Lang.pick(conn)
    # (2 or 3 s, as every "busy" — never everyone on one beat: round 43)
    wait = HoodrideWeb.CurrentUser.retry_after()

    conn
    |> Plug.Conn.put_resp_header("retry-after", wait)
    |> Plug.Conn.put_status(503)
    |> send_page(lang, warn(words.(lang)))
    |> Plug.Conn.halt()
  end

  @doc "A panel page the database couldn't build just now (GET): said so, try again."
  def unavailable(conn),
    do:
      busy_page(conn, fn lang ->
        I18n.t(lang, "Couldn't load this page right now — try again in a moment.")
      end)

  @doc """
  An open admin's page at `path` ("/admin/people"…): the menu (its place
  marked), its place's tabs (this one marked), then `body`; Sign out of
  admin in the bar.
  """
  def send_admin(conn, lang, path, body) do
    waiting = waiting()

    send_page(
      conn,
      lang,
      menu(lang, path, waiting.badges) <> tabs(lang, path, waiting.tabs) <> body,
      sign_out_button(lang),
      true
    )
  end

  # the app's account here, for others.js (what another left goes)
  defp signed_in(%{assigns: %{current_user: %{id: id}}}), do: ~s( data-user="#{id}")
  defp signed_in(_conn), do: ""

  # the place a page belongs to: its own, or the one whose tabs hold it
  defp place_of(path) do
    Enum.find_value(@places, "/admin", fn {place, _label, tabs} ->
      if place == path or Enum.any?(tabs, &(elem(&1, 0) == path)), do: place
    end)
  end

  # the language of the page, picked (owner, 2026-12-09 and 12-30): each in
  # its own words, no flags (W3C, the US design system) — kept in the app's
  # own cookie (HoodrideWeb.Lang), so the app follows. The app's own sheet
  # (owner, 2026-12-31): a search, then the list; admin.js sorts and finds.
  # The browser's own <dialog> (web.dev: Esc, focus and the rest come with it)
  defp languages(lang) do
    case languages_on(lang) do
      [_, _ | _] = on ->
        rows =
          for tag <- on do
            now = if tag == lang, do: ~s( aria-current="true"), else: ""

            ~s(<button type="button" data-tag="#{tag}" lang="#{tag}"#{now}><span dir="auto">#{e(I18n.name(tag))}</span></button>)
          end

        """
        <div class="admin-lang"><span id="admin-lang-label">#{e(I18n.t(lang, "Language"))}</span><button type="button" id="admin-lang" class="admin-input" lang="#{lang}" aria-haspopup="dialog">#{e(I18n.name(lang))}</button></div>
        <dialog id="lang-sheet" class="lang-sheet" aria-labelledby="lang-title">
        <h2 id="lang-title" tabindex="-1" autofocus>#{e(I18n.t(lang, "Language"))}</h2>
        #{language_search(lang)}
        <div id="lang-list" class="lang-list">#{Enum.join(rows)}</div>
        #{no_language(lang)}
        <button type="button" id="lang-cancel" class="admin-link">#{e(I18n.t(lang, "Cancel"))}</button>
        </dialog>
        """

      _ ->
        ""
    end
  end

  @doc "The languages to pick from on a page in `lang`: those switched on (the made-up one only when it's in use)."
  def languages_on(lang), do: Enum.reject(I18n.on(), &(&1 == I18n.pseudo() and &1 != lang))

  @doc "The search over a list of languages (admin.js shows it: it does nothing without)."
  def language_search(lang) do
    words = e(I18n.t(lang, "Search languages"))

    ~s(<input type="search" id="lang-search" class="admin-input" hidden placeholder="#{words}" aria-label="#{words}" enterkeyhint="search" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false">)
  end

  @doc "Said when a search finds none."
  def no_language(lang),
    do:
      ~s(<p id="lang-none" class="admin-muted" role="status" hidden>#{e(I18n.t(lang, "No languages found"))}</p>)

  @doc false
  def menu(lang, path, waiting) do
    here = place_of(path)

    links =
      for {place, label, _tabs} <- @places do
        current = if place == here, do: ~s( aria-current="page"), else: ""
        badge = badge(Map.get(waiting, place, 0))
        ~s(<a href="#{place}"#{current}>#{e(word(lang, label))}#{badge}</a>)
      end

    # (the menu asks again now and then — its badges, a list's bar:
    # HoodrideWeb.AdminLists; as the Today card: Limits)
    poll =
      ~s( data-refresh-ms="#{Hoodride.Limits.admin_stats_refresh_ms()}" data-wait-ms="#{Hoodride.Limits.admin_stats_wait_ms()}" data-spread="#{Hoodride.Limits.admin_stats_spread()}")

    # (a save sent in place — admin.js: its limit, how long "Saved." shows,
    # and what's said when it couldn't be sent or saved: owner, 2026-12-15)
    save =
      ~s( data-save-ms="#{Hoodride.Limits.admin_save_ms()}" data-toast-ms="#{Hoodride.Limits.admin_toast_ms()}" data-settle-ms="#{Hoodride.Limits.admin_settle_ms()}") <>
        ~s( data-reach="#{e(Hoodride.Brand.fill(I18n.t(lang, "Couldn't reach {brand} — try again"), lang))}") <>
        ~s( data-failed="#{e(I18n.t(lang, "Couldn't save that — try again"))}")

    ~s(<nav class="admin-nav" aria-label="#{e(I18n.t(lang, "Admin"))}"#{poll}#{save} data-version="#{e(version())}">#{Enum.join(links)}</nav>\n) <>
      ~s(<button type="button" id="admin-new" class="admin-new" hidden>#{e(I18n.t(lang, "Update available — tap to reload"))}</button>\n)
  end

  defp tabs(lang, path, waiting) do
    case Enum.find(@places, fn {place, _, _} -> place == place_of(path) end) do
      {_, _, [_ | _] = tabs} ->
        links =
          for {tab, label} <- tabs do
            current = if tab == path, do: ~s( aria-current="page"), else: ""
            badge = badge(Map.get(waiting, tab, 0))
            ~s(<a href="#{tab}"#{current}>#{e(word(lang, label))}#{badge}</a>)
          end

        ~s(<nav class="admin-tabs" aria-label="#{e(I18n.t(lang, "Admin"))}">#{Enum.join(links)}</nav>\n)

      _ ->
        ""
    end
  end

  # the menu's and tabs' words — each written out, so the catalog finds it
  # (Hoodride.I18n.Extract reads only plain "text")
  defp word(lang, "Home"), do: I18n.t(lang, "Home")
  defp word(lang, "People"), do: I18n.t(lang, "People")
  defp word(lang, "Approvals"), do: I18n.t(lang, "Approvals")
  defp word(lang, "Reports"), do: I18n.t(lang, "Reports")
  defp word(lang, "Appeals"), do: I18n.t(lang, "Appeals")
  defp word(lang, "Admins"), do: I18n.t(lang, "Admins")
  defp word(lang, "Activity"), do: I18n.t(lang, "Activity")
  defp word(lang, "Updates"), do: I18n.t(lang, "Updates")

  # what waits for an admin, by menu place (the badges): appeals and reports
  # under Reports; approvals under People. Counted for each page — the
  # database refusing: no badges this once; any other error is a bug and
  # still raises (as Accounts.profile — round 41)
  @doc """
  The panel's own pages — every place and tab of the menu (round P4: the
  only pages remembered for after signing in, HoodrideWeb.AdminAuth — never
  a download such as the error log, which leaves the browser where it was).
  """
  def menu_pages do
    Enum.flat_map(@places, fn {place, _label, tabs} -> [place | Enum.map(tabs, &elem(&1, 0))] end)
    |> Enum.uniq()
  end

  @doc """
  What waits for an admin (HoodrideWeb.AdminLists): `badges`, by menu place;
  `tabs`, by tab — the menu's number says something waits, the tab's which
  one (owner, 2026-12-31).
  """
  def waiting do
    reports = Hoodride.Reports.waiting_count()
    appeals = Hoodride.Moderation.waiting_count()
    # (approvals off: nothing waits on an admin — round 17)
    approvals =
      if Hoodride.Approvals.mode() == "off", do: 0, else: Hoodride.Approvals.waiting_count()

    %{
      badges: %{"/admin/reports" => reports + appeals, "/admin/people" => approvals},
      tabs: %{
        "/admin/reports" => reports,
        "/admin/appeals" => appeals,
        "/admin/approvals" => approvals
      }
    }
  rescue
    e ->
      if Hoodride.Repo.down?(e),
        do: %{badges: %{}, tabs: %{}},
        else: reraise(e, __STACKTRACE__)
  end

  defp badge(0), do: ""
  defp badge(n), do: ~s( <span class="admin-badge">#{n}</span>)

  @doc "Sign out of admin (the bar's action on an open admin's pages)."
  def sign_out_button(lang) do
    """
    <form method="post" action="/admin/sign-out">
      #{csrf()}
      <button type="submit" class="admin-link">#{e(I18n.t(lang, "Sign out of admin"))}</button>
    </form>
    """
  end

  @doc "The form's forgery token (Phoenix's protect_from_forgery)."
  def csrf,
    do:
      ~s(<input type="hidden" name="_csrf_token" value="#{e(Plug.CSRFProtection.get_csrf_token())}">)

  @doc "A warning line."
  def warn(text), do: ~s(<p class="admin-note" role="alert">#{e(text)}</p>)

  @doc """
  What came of the admin's last action when it didn't happen ("Couldn't
  save…"): a warning marked as that action's result — admin.js says it in
  its corner too, the page keeping it (errors aren't toast-only: Polaris,
  Elastic — owner, 2026-12-15).
  """
  def failed(text), do: ~s(<p class="admin-note" role="alert" data-result>#{e(text)}</p>)

  @doc """
  A refusal that says what became of the row it was sent from ("Not
  approved — they were rejected meanwhile."): admin.js keeps that row,
  greyed, saying it, when it has left the list (round C2 — every other
  refusal, "Couldn't save right now", is no fact about that row: the row
  goes as before, the words said in the page and its corner).
  """
  def failed_row(text),
    do: ~s(<p class="admin-note" role="alert" data-result data-row-said>#{e(text)}</p>)

  @doc """
  A confirm fold's way out, after its button (owner, 2026-12-29 —
  Material's confirmation: the action named, Cancel beside it): closes the
  fold (admin.js), sends nothing — never a submit. Shown only once the
  script that makes it work has marked the page (`admin-js`, admin.css —
  GOV.UK: progressive enhancement); without it, the opener shuts the fold.
  """
  def fold_cancel(lang),
    do:
      ~s(<button type="button" class="admin-link admin-cancel" data-fold-cancel>#{e(I18n.t(lang, "Cancel"))}</button>)

  @doc """
  The version an admin page is drawn with (the running build's —
  HoodrideWeb.Build): in the page, and in the poll's answer
  (HoodrideWeb.AdminLists) — different, the app was updated while the page
  stayed open, and admin.js says so (owner, 2026-12-31).
  """
  def version, do: Application.get_env(:hoodride, :admin_build) || HoodrideWeb.Build.current()

  @doc "A done line (\"Saved.\")."
  def ok(text), do: ~s(<p class="admin-ok" role="status">#{e(text)}</p>)

  @doc """
  A photo (the app's own /avatars/…, shown to signed-in people), or the
  name's first letter.
  """
  def avatar("/avatars/" <> _ = photo, _name),
    do: ~s(<img class="admin-avatar" src="#{e(photo)}" alt="" width="40" height="40">)

  def avatar(_photo, name) do
    ~s(<span class="admin-avatar" aria-hidden="true">#{e(letter(name))}</span>)
  end

  @doc """
  The same, small — beside a name in a line of text (a report's, its
  chat's: owner, 2026-12-18).
  """
  def avatar_mini("/avatars/" <> _ = photo, _name),
    do:
      ~s(<img class="admin-avatar admin-avatar-mini" src="#{e(photo)}" alt="" width="20" height="20">)

  def avatar_mini(_photo, name),
    do:
      ~s(<span class="admin-avatar admin-avatar-mini" aria-hidden="true">#{e(letter(name))}</span>)

  defp letter(name),
    do: (name || "") |> String.trim() |> String.first() |> Kernel.||("?") |> String.upcase()

  @doc """
  A date as `<time>` (seconds, or a NaiveDateTime — UTC): the exact moment
  in its datetime, written out by admin.js as the day where the reader is,
  in their language (Intl.DateTimeFormat; MDN <time>). Without script, the
  UTC day, labeled so. (It was the UTC day, unlabeled: an evening ban in
  California read as the next day — owner, 2026-12-12.)
  """
  def date(%NaiveDateTime{} = t), do: date_tag(DateTime.from_naive!(t, "Etc/UTC"))

  def date(seconds) when is_integer(seconds), do: date_tag(DateTime.from_unix!(seconds))

  defp date_tag(%DateTime{} = t) do
    t = DateTime.truncate(t, :second)

    ~s(<time datetime="#{DateTime.to_iso8601(t)}">#{Date.to_iso8601(DateTime.to_date(t))} UTC</time>)
  end

  @doc "A text with `{name}` slots: the text escaped, each slot's HTML put in as given."
  def fill(text, slots) do
    Enum.reduce(slots, e(text), fn {k, html}, acc -> String.replace(acc, "{#{k}}", html) end)
  end

  @doc """
  A person's (or the app's) name in a page: escaped, in <bdi> — its own
  direction, never mixed with the page's (W3C inline bidi: a right-to-left
  admin page showed "Bob!" as "!Bob"; round 65). Harmless left to right.
  """
  def name_html(name), do: "<bdi>" <> e(name) <> "</bdi>"

  @doc "A PERSON's: the stand-in for no name in the admin's language."
  def name_html(lang, name), do: lang |> person_name(name) |> name_html()

  @doc """
  A person's name as shown: "Neighbor", kept for a sign-in with no name
  (Accounts.first_name/2), is said in the reader's language — as the app
  does (app.js nameOf; owner, 2027-01-01). Any other name as it is.
  """
  def person_name(lang, "Neighbor"), do: I18n.t(lang, "Neighbor")
  def person_name(_lang, name), do: name

  @doc "HTML-escaped text."
  def e(nil), do: ""
  def e(text), do: text |> to_string() |> Plug.HTML.html_escape() |> IO.iodata_to_binary()

  @doc "A whole number from a form field, or nil (anything else: crafted)."
  # (never past 64 bits — SQLite's integers: the driver refused a bigger one
  # with an error read as "busy", "Couldn't save right now" for a crafted
  # id; as AuthController.blocks does — round 48)
  def int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, ""} when n > 0 and n < 9_223_372_036_854_775_807 -> n
      _ -> nil
    end
  end

  def int(_), do: nil
end
