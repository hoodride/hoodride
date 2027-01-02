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

  # a save the database refuses: "try again" on Home — never a crash page
  # (round 9); a page it can't build: said so, 503 (round 42 — the Today
  # card's numbers were a crash page). Any other error is a bug: raised
  def action(conn, _opts) do
    apply(__MODULE__, action_name(conn), [conn, conn.params])
  rescue
    e ->
      cond do
        not Hoodride.Repo.down?(e) -> reraise(e, __STACKTRACE__)
        conn.method == "POST" -> redirect(conn, to: "/admin?error=failed")
        true -> HoodrideWeb.AdminPage.unavailable(conn)
      end
  end

  alias Hoodride.{Admin, I18n}
  alias HoodrideWeb.AdminAuth

  import HoodrideWeb.AdminLists,
    only: [batch_ask: 2, start_of: 3, batch: 1, uncursor: 2, more_link: 4]

  import HoodrideWeb.AdminPage,
    only: [
      name_html: 1,
      name_html: 2,
      person_name: 2,
      send_page: 3,
      send_admin: 4,
      warn: 1,
      fold_cancel: 1,
      failed: 1,
      ok: 1,
      avatar: 2,
      date: 1,
      fill: 2,
      csrf: 0,
      e: 1
    ]

  # GET /admin — what to do next, or the panel
  def index(conn, params) do
    lang = HoodrideWeb.Lang.pick(conn)
    user = conn.assigns[:current_user]
    status = AdminAuth.status(get_session(conn), user)
    setting_up = Hoodride.Setup.open?()

    cond do
      # a new server, its setup not done: that page (a sign-in that failed
      # comes back to it, where the keys can be typed again); or, the link
      # too old or not this browser's: said, no sign-in that can't work yet
      setting_up and Admin.claim_pending?(get_session(conn, :admin_claim)) ->
        why = if note(lang, params["signin"]) != "", do: "?signin=" <> params["signin"], else: ""
        redirect(conn, to: "/admin/setup" <> why)

      setting_up ->
        again = I18n.t(lang, "Go back to your terminal and run the install line again.")
        send_page(conn, lang, solo(note(lang, "link") <> "<p>#{e(again)}</p>"))

      # (a computer, say — the app itself is phone-only: the sign-in
      # starts here, the bot check included; owner, 2026-12-11)
      is_nil(user) ->
        send_page(conn, lang, solo(sign_in(conn, lang, params["signin"], true)))

      # (back from a Google confirmation that didn't work — Remove, after
      # 10 minutes — the panel still open: told so, as the sign-in page
      # would; it landed here saying nothing: round 39)
      status == :open ->
        AdminAuth.touch(conn)
        send_admin(conn, lang, "/admin", note(lang, params["signin"]) <> panel(lang, params))

      # (the database busy for the check: said so — the admin time kept,
      # never signed out for it: round 41)
      status == :busy ->
        AdminAuth.busy(conn)

      true ->
        conn
        |> AdminAuth.let_go()
        |> send_page(lang, solo(sign_in(conn, lang, params["signin"], false)))
    end
  end

  # GET /admin/claim?code=… — a one-time admin link: the code goes into the
  # session (and off the address bar; the browser's history and the
  # proxy's log still saw the address — it works once, 15 minutes), then
  # the sign-in uses it. Only a code that's waiting: another site sending
  # junk here can't replace a real one (review round 1)
  def claim(conn, %{"code" => code}) when is_binary(code) and byte_size(code) <= 64 do
    if Admin.claim_pending?(code),
      do:
        conn
        |> put_session(:admin_claim, code)
        |> redirect(to: if(Hoodride.Setup.open?(), do: "/admin/setup", else: "/admin")),
      else: redirect(conn, to: "/admin?signin=link")
  end

  def claim(conn, _params), do: redirect(conn, to: "/admin?signin=link")

  # GET /admin/admins (admins only — the router): who the admins are, each
  # with Remove (admin batch 2 — owner, 2026-12-11)
  def admins(conn, params) do
    lang = HoodrideWeb.Lang.pick(conn)

    send_admin(
      conn,
      lang,
      "/admin/admins",
      admins_page(lang, params, AdminAuth.admin_identity(conn))
    )
  end

  # POST /admin/admins/remove (admins only) — Phoenix's "sudo mode": a
  # Google confirmation within 10 minutes, else this page asking for one
  # (a link to Google, back here after: `:admin_return`), nothing removed
  # yet; never the last admin. Not a redirect straight on to Google: the
  # pages' CSP `form-action 'self'` covers a form's redirects too, and
  # Chrome and Safari refuse the submit (MDN form-action; round 38)
  def remove_admin(conn, %{"identity" => identity}) when is_binary(identity) do
    cond do
      # (yourself — the page never offers it: refused first, never sent to
      # confirm with Google for what can only be refused)
      identity == AdminAuth.admin_identity(conn) ->
        redirect(conn, to: "/admin/admins")

      not AdminAuth.sudo?(conn) ->
        conn
        |> put_session(:admin_return, "/admin/admins?confirmed=1")
        |> put_session(:admin_return_at, System.os_time(:second))
        |> redirect(to: "/admin/admins?confirm=1")

      true ->
        case Admin.remove_admin(identity, AdminAuth.admin_identity(conn)) do
          :ok ->
            # (approvals on: they counted as approved as an admin — stopped
            # now if they aren't otherwise: round 3)
            Hoodride.Approvals.after_admin_removed(identity)
            redirect(conn, to: "/admin/admins?removed=1")

          :last ->
            redirect(conn, to: "/admin/admins?error=last")

          # (yourself — the page never offers it: refused, as one gone)
          why when why in [:none, :self] ->
            redirect(conn, to: "/admin/admins")
        end
    end
  end

  def remove_admin(conn, _params), do: redirect(conn, to: "/admin/admins")

  # POST /admin/approval — mode ("off" | "drivers" | "everyone"; admins
  # only): Hoodride.Approvals
  def approval(conn, %{"mode" => mode}) when is_binary(mode) do
    case Hoodride.Approvals.set_mode(mode, AdminAuth.admin_identity(conn)) do
      :ok -> redirect(conn, to: "/admin?saved=approval")
      _ -> redirect(conn, to: "/admin")
    end
  end

  def approval(conn, _params), do: redirect(conn, to: "/admin")

  # POST /admin/links — the community's links (Hoodride.Links): one per
  # network, empty for none; one refused: nothing saved, told which
  def links(conn, params) do
    fields = Map.new(Hoodride.Links.networks(), &{&1.key, params[&1.key]})

    case Hoodride.Links.save(fields, AdminAuth.admin_identity(conn)) do
      :ok ->
        redirect(conn, to: "/admin?saved=links")

      {:error, key} ->
        redirect(conn, to: "/admin?" <> URI.encode_query(%{"error" => "links", "which" => key}))
    end
  end

  # POST /admin/currency (admins only — the router)
  # (text only: a crafted `currency[x]=1` came as a map and crashed — review
  # round 9; anything else falls to the refusal below)
  def currency(conn, %{"currency" => code}) when is_binary(code) do
    code = code |> String.trim() |> String.upcase()

    if Admin.currency_code?(code) do
      # (recorded, as every setting — round 9; both or neither — round 10)
      :ok = Admin.save_setting("currency", code, AdminAuth.admin_identity(conn), "currency")
      redirect(conn, to: "/admin?saved=currency")
    else
      redirect(conn, to: "/admin?error=currency")
    end
  end

  def currency(conn, _params), do: redirect(conn, to: "/admin?error=currency")

  # POST /admin/zone — the time zone the counts go by (owner, 2026-12-19):
  # an IANA name the rules know (Admin.zone?/1), else refused, nothing saved
  def zone(conn, %{"zone" => zone}) when is_binary(zone) do
    zone = String.trim(zone)

    if Admin.zone?(zone) do
      :ok = Admin.save_setting("stats_zone", zone, AdminAuth.admin_identity(conn), "stats_zone")
      redirect(conn, to: "/admin?saved=zone")
    else
      redirect(conn, to: "/admin?error=zone")
    end
  end

  def zone(conn, _params), do: redirect(conn, to: "/admin?error=zone")

  # GET /admin/stats — the Today card's numbers, for its own refresh
  # (admin.js; owner, 2026-12-12: every Limits.admin_stats_refresh_ms while
  # the tab is seen) — counts only, nobody named
  def stats(conn, _params), do: json(conn, Hoodride.Stats.summary())

  # GET /admin/waiting — the menu's badges and the lists' markers, asked
  # now and then by every admin page (HoodrideWeb.AdminLists)
  def waiting(conn, _params), do: json(conn, HoodrideWeb.AdminLists.state())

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

  # POST /admin/sign-out — ends the admin time; the app sign-in stays.
  # (the database refusing: busy, try again — never a sign-out a restart
  # would undo: owner, 2026-12-29, admin sessions in the database)
  def sign_out(conn, _params) do
    conn |> AdminAuth.sign_out() |> redirect(to: "/admin")
  rescue
    e -> if Hoodride.Repo.down?(e), do: AdminAuth.busy(conn), else: reraise(e, __STACKTRACE__)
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

    """
    #{note(lang, why)}
    <p>#{e(lead)}</p>
    #{google_button(lang, signed_out)}
    #{if signed_out, do: "", else: switch_accounts(lang)}
    """
  end

  # (owner, 2026-12-31) signed in to the app as someone else: the button
  # only ever confirmed that account. As Google's "You need permission" page
  defp switch_accounts(lang),
    do:
      ~s(<p><a class="admin-link" href="/auth/google?admin=1&amp;switch=1">#{e(I18n.t(lang, "Switch accounts"))}</a></p>)

  @doc """
  Its button, and what the bot check says when it doesn't pass — the setup
  page's too (SetupController): there it was a plain link, and with the check
  on the first admin's sign-in was refused (2026-12-31).
  """
  def google_button(lang, signed_out) do
    check =
      case signed_out && HoodrideWeb.Turnstile.on?() && HoodrideWeb.Turnstile.site_key() do
        key when is_binary(key) ->
          ~s( data-turnstile="#{e(key)}" data-wait-ms="#{Hoodride.Limits.admin_start_wait_ms()}")

        _ ->
          ""
      end

    """
    <p><a id="admin-google" class="admin-button" href="/auth/google?admin=1" data-lang="#{lang}"#{check}>#{e(I18n.t(lang, "Sign in with Google"))}</a></p>
    <div id="turnstile-box" class="admin-turnstile"></div>
    <p id="admin-blocked" class="admin-note" role="alert" hidden>#{e(I18n.t(lang, "Couldn't check your browser — allow challenges.cloudflare.com, or try another browser"))}</p>
    <p id="admin-failed" class="admin-note" role="alert" hidden>#{e(I18n.t(lang, "Sign-in didn't work — try again."))}</p>
    <p id="admin-unavailable" class="admin-note" role="alert" hidden>#{e(I18n.t(lang, "Couldn't check right now — try again in a moment"))}</p>
    """
  end

  @doc "The sign-in's outcome (`?signin=`), in words; \"\" for anything else."
  def note(lang, "link"),
    do:
      warn(
        String.replace(
          I18n.t(
            lang,
            "This admin link didn't work — it was already used, replaced by a newer one, or more than {n} minutes old. Ask for a new one."
          ),
          "{n}",
          Integer.to_string(div(Hoodride.Setup.link_ms(), 60_000))
        )
      )

  def note(lang, "not_admin"), do: warn(I18n.t(lang, "This account isn't the admin."))

  def note(lang, "other"),
    do:
      warn(
        I18n.t(
          lang,
          "Google came back with a different account — pick the account you're signed in with."
        )
      )

  # (Switch accounts, in a ride or with a request out — as signing out)
  def note(lang, "ride"), do: warn(I18n.t(lang, "End your ride first."))
  def note(lang, "request"), do: warn(I18n.t(lang, "Cancel your ride request first."))

  def note(lang, "limit"),
    do: warn(I18n.t(lang, "Too many tries — wait a few minutes, then try again."))

  # (the admin step refused by the database — AdminAuth.after_sign_in:
  # round 43)
  def note(lang, "busy"),
    do: warn(I18n.t(lang, "Sign-in is busy right now — try again in a moment."))

  def note(lang, why) when why in ["failed", "blocked"],
    do: warn(I18n.t(lang, "Sign-in didn't work — try again."))

  def note(_lang, _), do: ""

  defp panel(lang, params) do
    code = Admin.currency()

    saved = if params["saved"] == "currency", do: ok(I18n.short(I18n.t(lang, "Saved."))), else: ""

    error =
      case params["error"] do
        "currency" -> failed(I18n.t(lang, "Not a currency code — pick one from the list."))
        _ -> ""
      end

    # (the database refusing a save — from any card: at the top, as a flash,
    # not in the Currency card far from the one used: rounds 9, 39)
    failed =
      if params["error"] == "failed",
        do: failed(I18n.t(lang, "Couldn't save right now — try again in a moment.")),
        else: ""

    """
    #{failed}#{legal_unset(lang)}<div class="admin-grid">
    #{today_card(lang, params)}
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
        #{csrf()}
        <input type="search" id="currency-search" class="admin-input" hidden placeholder="#{e(I18n.t(lang, "Search"))}" aria-label="#{e(I18n.t(lang, "Search"))}" autocomplete="off">
        <input id="currency-code" name="currency" class="admin-input" value="#{e(code)}" maxlength="3" pattern="[A-Za-z]{3}" required aria-label="#{e(I18n.t(lang, "Currency"))}" data-lang="#{lang}">
        <button type="submit" class="admin-button">#{e(I18n.t(lang, "Save"))}</button>
      </form>
    </section>
    #{approval_card(lang, params)}
    #{look_card(lang, params)}
    #{links_card(lang, params)}
    #{legal_card(lang, params)}
    <section class="admin-card">
      <h2>#{e(I18n.t(lang, "Error log"))}</h2>
      <p>#{e(I18n.t(lang, "Warnings and errors from the last few days, as a text file — to send to whoever fixes the app."))}</p>
      <p><a class="admin-button" href="/admin/log">#{e(I18n.t(lang, "Download"))}</a></p>
    </section>
    </div>
    """
  end

  # The app's look (Hoodride.Brand, Hoodride.BrandFiles — admin batch 2):
  # its name, its color, its logo, the link preview's picture and line —
  # each with "back to the app's own". The pictures are drawn at each size
  # in this browser (admin.js) and sent by script; without one, a note.
  defp look_card(lang, params) do
    note =
      case params do
        %{"saved" => "look"} ->
          ok(I18n.short(I18n.t(lang, "Saved.")))

        %{"error" => "name"} ->
          # (failed escapes it: the number filled plainly, never escaped twice)
          failed(
            String.replace(
              I18n.t(
                lang,
                "Not a name we can use — at most {n} characters, without < > & ` { }, quote marks or backslashes."
              ),
              "{n}",
              Integer.to_string(Hoodride.Limits.brand_chars())
            )
          )

        %{"error" => "dark"} ->
          failed(I18n.t(lang, "Too dark to read on the app — pick a lighter color."))

        %{"error" => "color"} ->
          failed(I18n.t(lang, "Not a color — pick one."))

        %{"error" => "line"} ->
          failed(I18n.t(lang, "That line is too long."))

        %{"error" => "text"} ->
          failed(I18n.t(lang, "Couldn't use that text — check it and save again."))

        _ ->
          ""
      end

    preview = HoodrideWeb.PageController.preview_image()

    reset = fn what ->
      """
      <form method="post" action="/admin/look/reset" class="admin-inline">
        #{csrf()}<input type="hidden" name="what" value="#{what}">
        <button type="submit" class="admin-link">#{e(I18n.t(lang, "Back to the default"))}</button>
      </form>
      """
    end

    # (no maxlength on the name below: the browser counts UTF-16 units, the
    # server what's seen — an emoji 2, a flag 4 — and at 30 that halves a
    # name the server takes; its own message says the limit. The longer
    # boxes keep theirs: stricter, never wrong, and far from it in use —
    # rounds 42-44; a comment here, never one sent in the page)
    """
    <section class="admin-card">
      <h2>#{e(I18n.t(lang, "Look"))}</h2>
      <p>#{e(I18n.t(lang, "Your app's name, color and logo, and what a shared link shows."))}</p>
      #{note}
      <form method="post" action="/admin/look/name" class="admin-form">
        #{csrf()}
        <label>#{e(I18n.t(lang, "Name"))}<input name="name" class="admin-input" value="#{e(Hoodride.Brand.name())}" required></label>
        <button type="submit" class="admin-button">#{e(I18n.t(lang, "Save"))}</button>
      </form>
      #{reset.("name")}
      <form method="post" action="/admin/look/accent" class="admin-form">
        #{csrf()}
        <label>#{e(I18n.t(lang, "Color"))}<input type="color" name="accent" class="admin-color" value="#{e(Hoodride.Brand.accent())}"></label>
        <button type="submit" class="admin-button">#{e(I18n.t(lang, "Save"))}</button>
      </form>
      #{reset.("accent")}
      <div class="admin-form" id="logo-box" data-csrf="#{e(Plug.CSRFProtection.get_csrf_token())}" data-upload-ms="#{Hoodride.Limits.admin_upload_ms()}" data-sizes="#{Enum.join(Hoodride.BrandFiles.sizes(), " ")}" data-opaque="#{Hoodride.BrandFiles.opaque_size()}">
        <img id="logo-current" src="#{e(HoodrideWeb.PageController.logo_image())}" alt="" class="admin-logo-current" width="64" height="64">
        <label>#{e(I18n.t(lang, "Logo (a square picture works best)"))}<input type="file" id="logo-file" accept="image/png,image/jpeg,image/webp"></label>
        <p class="admin-note" id="logo-error" role="alert" hidden data-picture="#{e(I18n.t(lang, "Couldn't use that picture — try another."))}" data-save="#{e(I18n.t(lang, "Couldn't save that — try again"))}" data-reach="#{e(Hoodride.Brand.fill(I18n.t(lang, "Couldn't reach {brand} — try again"), lang))}">#{e(I18n.t(lang, "Couldn't use that picture — try another."))}</p>
      </div>
      #{reset.("logo")}
      <div class="admin-form" id="preview-box" data-w="#{Hoodride.Limits.preview_width()}" data-h="#{Hoodride.Limits.preview_height()}" data-quality="#{Hoodride.Limits.preview_jpeg_quality()}" data-target="#{Hoodride.Limits.preview_target_bytes()}" data-min-quality="#{Hoodride.Limits.preview_min_quality()}" data-step="#{Hoodride.Limits.preview_quality_step()}">
        <img id="preview-current" src="#{e(preview)}" alt="" class="admin-preview-current" width="#{Hoodride.Limits.preview_width()}" height="#{Hoodride.Limits.preview_height()}">
        #{preview_size(lang)}
        <label>#{fill(I18n.t(lang, "Link preview picture (cut to {w} × {h})"), w: Integer.to_string(Hoodride.Limits.preview_width()), h: Integer.to_string(Hoodride.Limits.preview_height()))}<input type="file" id="preview-file" accept="image/png,image/jpeg,image/webp"></label>
        <p class="admin-note" id="preview-error" role="alert" hidden data-picture="#{e(I18n.t(lang, "Couldn't use that picture — try another."))}" data-save="#{e(I18n.t(lang, "Couldn't save that — try again"))}" data-reach="#{e(Hoodride.Brand.fill(I18n.t(lang, "Couldn't reach {brand} — try again"), lang))}">#{e(I18n.t(lang, "Couldn't use that picture — try another."))}</p>
      </div>
      #{reset.("preview")}
      #{app_icon_box(lang, "car", I18n.t(lang, "Car picture"), I18n.t(lang, "Drive"), reset)}
      #{app_icon_box(lang, "hand", I18n.t(lang, "Raised-hand picture"), I18n.t(lang, "Need a ride"), reset)}
      <form method="post" action="/admin/look/preview-line" class="admin-form">
        #{csrf()}
        <label>#{e(I18n.t(lang, "Link preview line"))}<input name="line" class="admin-input" value="#{e(Hoodride.Brand.preview_line())}" maxlength="#{Hoodride.Limits.preview_chars()}"></label>
        <button type="submit" class="admin-button">#{e(I18n.t(lang, "Save"))}</button>
      </form>
      <h3>#{e(I18n.t(lang, "Roughly how a shared link looks"))}</h3>
      <div class="admin-share">
        <img id="share-image" src="#{e(preview)}" alt="" width="#{Hoodride.Limits.preview_width()}" height="#{Hoodride.Limits.preview_height()}">
        <div class="admin-share-text">
          <span class="admin-share-host">#{e(HoodrideWeb.Endpoint.host())}</span>
          <strong id="share-title" data-saved="#{e(Hoodride.Brand.name())}">#{name_html(Hoodride.Brand.name())}</strong>
          <span id="share-line" data-default="#{e(Hoodride.Brand.default_preview_line())}">#{e(Hoodride.Brand.preview_line())}</span>
        </div>
      </div>
      <p class="admin-muted">#{e(I18n.t(lang, "Apps keep old previews for a while: Facebook for days, X up to a week. Links shared before a change keep the old one."))} <a href="https://developers.facebook.com/tools/debug/" target="_blank" rel="noopener noreferrer">#{e(I18n.t(lang, "Ask Facebook to look again"))}</a></p>
    </section>
    """
  end

  # Legal pages (Hoodride.Legal): who runs this install, for its Privacy
  # Policy and Terms — the template's filled-in parts (Discourse's model) —
  # or links to pages of their own. The countries named in the admin's
  # language (CLDR — priv/countries.json), in its own alphabetical order.
  defp legal_card(lang, params) do
    alias Hoodride.Legal

    note =
      case params do
        %{"saved" => "legal"} ->
          ok(I18n.short(I18n.t(lang, "Saved.")))

        %{"error" => "legal"} ->
          failed(I18n.t(lang, "One of these isn't right — check it and save again."))

        _ ->
          ""
      end

    options = fn chosen ->
      lang
      |> Legal.codes_in_order()
      |> Enum.map(&{&1, Legal.country_name(&1, lang)})
      |> Enum.map_join(fn {c, name} ->
        sel = if c == chosen, do: " selected", else: ""
        ~s(<option value="#{c}"#{sel}>#{e(name)}</option>)
      end)
    end

    url_value = fn v -> e(v || "") end
    # (who runs it, the email — unset: empty, the default as a placeholder;
    # saved as shown it stays the default and follows a rename: review
    # round 2)

    """
    <section class="admin-card" id="legal-card">
      <h2>#{e(I18n.t(lang, "Legal pages"))}</h2>
      <p class="admin-note">#{e(I18n.t(lang, "These pages are a template. You're responsible for them — check them with a lawyer where you are."))}</p>
      #{note}
      <form method="post" action="/admin/legal" class="admin-form">
        #{csrf()}
        <label>#{e(I18n.t(lang, "Who runs it (a person or a company)"))}<input name="operator" class="admin-input" value="#{e(Hoodride.Admin.setting("operator") || "")}" placeholder="#{e(Legal.operator())}" maxlength="#{Hoodride.Limits.operator_chars()}"></label>
        <label>#{e(I18n.t(lang, "Contact email"))}<input type="email" name="email" class="admin-input" value="#{e(Hoodride.Admin.setting("operator_email") || "")}" placeholder="#{e(Legal.email())}" maxlength="#{Hoodride.Limits.email_chars()}"></label>
        <label>#{e(I18n.t(lang, "Country of who runs it"))}<select name="country" class="admin-input">#{options.(Legal.country())}</select></label>
        <label>#{e(I18n.t(lang, "Where the servers are"))}<select name="server_country" class="admin-input">#{options.(Legal.server_country())}</select></label>
        <label>#{e(I18n.t(lang, "Your own Privacy Policy page (optional)"))}<input type="url" name="privacy_url" class="admin-input" value="#{url_value.(Legal.own_page("privacy"))}" maxlength="#{Hoodride.Limits.legal_url_chars()}" placeholder="https://"></label>
        <label>#{e(I18n.t(lang, "Your own Terms of Use page (optional)"))}<input type="url" name="terms_url" class="admin-input" value="#{url_value.(Legal.own_page("terms"))}" maxlength="#{Hoodride.Limits.legal_url_chars()}" placeholder="https://"></label>
        <button type="submit" class="admin-button">#{e(I18n.t(lang, "Save"))}</button>
      </form>
    </section>
    """
  end

  # Not done yet: said on top until it is, with the one way to do it — a
  # banner that stays while action is needed (Shopify's Polaris: warning,
  # a clear next step; closable only where nothing must be done)
  defp legal_unset(lang) do
    if Hoodride.Legal.unset?(HoodrideWeb.Endpoint.host()),
      do: """
      <div class="admin-note" id="legal-unset"><p>#{e(I18n.t(lang, "Your legal pages don't have your details yet. Add your name or your company's name, and a contact email."))}</p><p><a class="admin-button" href="#legal-card">#{e(I18n.t(lang, "Legal pages"))}</a></p></div>
      """,
      else: ""
  end

  # The community's links (Hoodride.Links): a box per network, https only,
  # each optional — shown under the app's sign-in buttons and in its menu
  defp links_card(lang, params) do
    now = Map.new(Hoodride.Links.current())

    note =
      case params do
        %{"saved" => "links"} ->
          ok(I18n.short(I18n.t(lang, "Saved.")))

        %{"error" => "links", "which" => key} ->
          name = Enum.find_value(Hoodride.Links.networks(), "", &(&1.key == key && &1.name))
          # (in the admin's language, as its box's label: round 40)
          name = if key == "website", do: I18n.t(lang, "Website"), else: name

          failed(
            String.replace(
              I18n.t(lang, "{network}: not a link to that site (https only)."),
              "{network}",
              name
            )
          )

        _ ->
          ""
      end

    boxes =
      for net <- Hoodride.Links.networks() do
        label = if net.key == "website", do: I18n.t(lang, "Website"), else: net.name

        ~s(<label>#{e(label)}<input type="url" name="#{net.key}" class="admin-input" value="#{e(Map.get(now, net.key, ""))}" maxlength="#{Hoodride.Limits.link_chars()}" placeholder="https://" autocomplete="off"></label>)
      end

    """
    <section class="admin-card">
      <h2>#{e(I18n.t(lang, "Community links"))}</h2>
      <p>#{e(I18n.t(lang, "Your community's pages, shown under the sign-in buttons and in the app's menu. Leave a box empty to hide it."))}</p>
      #{note}
      <form method="post" action="/admin/links" class="admin-form">
        #{csrf()}
        #{Enum.join(boxes)}
        <button type="submit" class="admin-button">#{e(I18n.t(lang, "Save"))}</button>
      </form>
    </section>
    """
  end

  # "Today" (Hoodride.Stats): counts only, nobody named — first, the most
  # looked at (PatternFly: the most important card first)
  defp today_card(lang, params) do
    s = Hoodride.Stats.summary()
    zone = Admin.stats_zone()

    note =
      case params do
        %{"saved" => "zone"} -> ok(I18n.short(I18n.t(lang, "Saved.")))
        %{"error" => "zone"} -> failed(I18n.t(lang, "Not a time zone — pick one from the list."))
        _ -> ""
      end

    stats =
      for {key, n, label} <- [
            {"accounts", s.accounts, I18n.t(lang, "Accounts")},
            {"drivers_online", s.drivers_online, I18n.t(lang, "Drivers online now")},
            {"rides_today", s.rides_today, I18n.t(lang, "Rides today")},
            {"rides_week", s.rides_week, I18n.t(lang, "Rides in the last 7 days")},
            {"requests_waiting", s.requests_waiting, I18n.t(lang, "Ride requests waiting")}
          ] do
        ~s(<div class="admin-stat"><span class="admin-stat-n" data-stat="#{key}">#{n}</span>
<span class="admin-muted">#{e(label)}</span></div>)
      end

    """
    <section class="admin-card" id="today-card" data-title="#{e(I18n.t(lang, "Today ({zone})"))}" data-refresh-ms="#{Hoodride.Limits.admin_stats_refresh_ms()}" data-wait-ms="#{Hoodride.Limits.admin_stats_wait_ms()}" data-spread="#{Hoodride.Limits.admin_stats_spread()}">
      <h2>#{e(String.replace(I18n.t(lang, "Today ({zone})"), "{zone}", "\u2068" <> s.zone <> "\u2069"))}</h2>
      <div class="admin-stats">#{Enum.join(stats)}</div>
      <p class="admin-stats-foot">
        <span class="admin-muted" id="stats-updated" data-template="#{e(I18n.t(lang, "Updated {time}"))}"></span>
        <button type="button" class="admin-link" id="stats-refresh" hidden>#{e(I18n.t(lang, "Refresh"))}</button>
      </p>
      #{note}
      <details class="admin-confirm"#{if note == "", do: "", else: " open"}>
        <summary class="admin-link">#{e(I18n.t(lang, "Time zone for counts"))}</summary>
        <p class="admin-muted">#{e(I18n.t(lang, "Rides are counted by the day in this time zone."))}</p>
        <form method="post" action="/admin/zone" class="admin-zone">
          #{csrf()}
          <input type="search" id="zone-search" class="admin-input" hidden placeholder="#{e(I18n.t(lang, "Search"))}" aria-label="#{e(I18n.t(lang, "Search"))}" autocomplete="off">
          <input id="zone-name" name="zone" class="admin-input" value="#{e(zone)}" maxlength="64" required aria-label="#{e(I18n.t(lang, "Time zone for counts"))}" data-lang="#{lang}"#{if Admin.setting("stats_zone"), do: "", else: " data-unset"}>
          <button type="submit" class="admin-button">#{e(I18n.t(lang, "Save"))}</button>
        </form>
      </details>
    </section>
    """
  end

  # GET /admin/activity — what admins did (Hoodride.Admin.actions/1),
  # newest first (OWASP: administrative actions are logged)
  def activity(conn, params) do
    lang = HoodrideWeb.Lang.pick(conn)
    send_admin(conn, lang, "/admin/activity", activity_page(lang, batch_ask(conn, params)))
  catch
    {:restart, to} -> redirect(conn, to: to)
  end

  # The admin's preview picture's size (next batch, owner OK 2026-12-20):
  # in KB (1024 bytes, rounded up); past Limits.preview_target_bytes, said
  # (WhatsApp reportedly shows no picture past ~300 KB)
  defp preview_size(lang) do
    case Hoodride.BrandFiles.preview_bytes() do
      nil ->
        ""

      bytes ->
        kb = fn n -> Integer.to_string(div(n + 1023, 1024)) end
        target = Hoodride.Limits.preview_target_bytes()

        ~s(<p class="admin-muted" id="preview-size">#{fill(I18n.t(lang, "{n} KB"), n: kb.(bytes))}</p>) <>
          if bytes > target,
            do:
              ~s(<p class="admin-note" id="preview-big">#{fill(I18n.t(lang, "Over {n} KB: WhatsApp may show no picture."), n: kb.(target))}</p>),
            else: ""
    end
  end

  # The admin's own car or raised hand (Hoodride.BrandFiles.app_icon/1 —
  # next batch, owner OK 2026-12-20): what it looks like in the app — a
  # button and a map marker — then its picker (admin.js draws it at the
  # server's size, data-px, its shape kept)
  defp app_icon_box(lang, kind, label, button, reset) do
    src = e(HoodrideWeb.PageController.app_icon_image(kind))
    error = I18n.t(lang, "Couldn't use that picture — try another.")

    """
    <div class="admin-form admin-icon-box" id="#{kind}-box" data-kind="#{kind}" data-px="#{Hoodride.Limits.brand_icon_px()}">
      <p class="admin-icon-samples"><span class="admin-icon-sample admin-icon-button">
        <img src="#{src}" alt="">#{e(button)}</span><span class="admin-icon-sample admin-icon-marker">
        <img src="#{src}" alt=""></span></p>
      <label>#{e(label)}<input type="file" id="#{kind}-file" accept="image/png,image/jpeg,image/webp"></label>
      <p class="admin-muted">#{e(I18n.t(lang, "Shown wherever the app shows its car or raised hand — on buttons and the map."))}</p>
      <p class="admin-note" id="#{kind}-error" role="alert" hidden data-picture="#{e(error)}" data-save="#{e(I18n.t(lang, "Couldn't save that — try again"))}" data-reach="#{e(Hoodride.Brand.fill(I18n.t(lang, "Couldn't reach {brand} — try again"), lang))}">#{e(error)}</p>
    </div>
    #{reset.(kind)}
    """
  end

  # (owner, 2026-12-19: a batch at a time, newest first — the next as the
  # admin nears the bottom, or Show more; every entry of the year reachable)
  defp activity_page(lang, params) do
    # (the marker before the list — round 66; AdminLists.marker/1)
    bar = HoodrideWeb.AdminLists.bar(lang, "activity")
    last = uncursor(params["after"], :at)
    {actions, next} = Admin.actions_page(last, batch(params))
    names = HoodrideWeb.AdminLists.names_of(Enum.flat_map(actions, &[&1.by, &1.target]))

    rows =
      case actions do
        [] when last != nil ->
          if params["_batch"],
            do: ~s(<ul class="admin-activity" data-paged></ul>),
            else: throw({:restart, start_of("/admin/activity", %{}, params)})

        [] ->
          ~s(<p class="admin-muted">#{e(I18n.short(I18n.t(lang, "Nothing yet.")))}</p>)

        _ ->
          items =
            Enum.map_join(actions, fn a ->
              who =
                if a.by == "server",
                  do: I18n.t(lang, "Server"),
                  else: Map.get(names, a.by) || I18n.t(lang, "No account")

              whom =
                if a.target, do: Map.get(names, a.target) || I18n.t(lang, "No account"), else: nil

              """
              <li>#{date(a.at)} · <strong>#{name_html(lang, who)}</strong> · #{e(action_label(lang, a.action))}#{if whom, do: " · " <> name_html(lang, whom), else: ""}#{if a.note, do: ~s( · <q><bdi>#{e(note_label(lang, a.action, a.note))}</bdi></q>), else: ""}</li>
              """
            end)

          ~s(<ul class="admin-activity" data-paged>#{items}</ul>) <>
            more_link(lang, "/admin/activity", %{}, next)
      end

    """
    <section class="admin-card admin-wide">
      <h2>#{e(I18n.t(lang, "Activity"))}</h2>
      #{bar}
      #{rows}
    </section>
    """
  end

  # a setting's key or an approvals mode: said in the admin's language,
  # never the code's English word (round 8); an admin's own words (a ban's
  # reason) as written
  defp note_label(lang, "setting", "brand"), do: I18n.t(lang, "Name")
  defp note_label(lang, "setting", "accent"), do: I18n.t(lang, "Color")

  defp note_label(lang, "setting", note)
       when note in ["logo", "preview_image", "preview_line", "car_icon", "hand_icon"],
       do: I18n.t(lang, "Look")

  defp note_label(lang, "setting", "legal"), do: I18n.t(lang, "Legal pages")
  defp note_label(lang, "setting", "currency"), do: I18n.t(lang, "Currency")
  defp note_label(lang, "setting", "stats_zone"), do: I18n.t(lang, "Time zone for counts")
  defp note_label(lang, "setting", "links"), do: I18n.t(lang, "Community links")
  defp note_label(lang, "approval_mode", "off"), do: I18n.t(lang, "Off — no approval needed")
  defp note_label(lang, "approval_mode", "drivers"), do: I18n.t(lang, "Drivers only")
  defp note_label(lang, "approval_mode", "everyone"), do: I18n.t(lang, "Everyone")
  defp note_label(_lang, _action, note), do: note

  defp action_label(lang, "add_admin"), do: I18n.t(lang, "Made admin")
  defp action_label(lang, "remove_admin"), do: I18n.t(lang, "Removed as admin")
  defp action_label(lang, "ban"), do: I18n.t(lang, "Banned")
  defp action_label(lang, "unban"), do: I18n.t(lang, "Ban lifted")
  defp action_label(lang, "appeal_lifted"), do: I18n.t(lang, "Appeal: ban lifted")
  defp action_label(lang, "appeal_kept"), do: I18n.t(lang, "Appeal: ban kept")
  defp action_label(lang, "approve"), do: I18n.t(lang, "Approved")
  defp action_label(lang, "take_back"), do: I18n.t(lang, "Approval taken back")
  defp action_label(lang, "reject"), do: I18n.t(lang, "Rejected")
  defp action_label(lang, "approval_mode"), do: I18n.t(lang, "Approvals set")
  defp action_label(lang, "dismiss_reports"), do: I18n.t(lang, "Reports dismissed")
  # (owner, 2026-12-18: the reports this person SENT, with a Ban or a Stop)
  defp action_label(lang, "dismiss_reports_sent"), do: I18n.t(lang, "Reports they sent dismissed")
  defp action_label(lang, "reports_off"), do: I18n.t(lang, "Reporting turned off")
  defp action_label(lang, "reports_on"), do: I18n.t(lang, "Reporting turned back on")
  defp action_label(lang, "setting"), do: I18n.t(lang, "Setting changed")
  # (wizard part 2: the Update button — its note, the newest version then)
  # (round P3 — facts: recorded when asked, before the server is asked)
  defp action_label(lang, "update"), do: I18n.t(lang, "Update asked for")
  # (round P2: the request couldn't be made — the attempt's outcome)
  defp action_label(lang, "update_not_started"), do: I18n.t(lang, "Update couldn't be started")
  defp action_label(_lang, other), do: other

  # Approvals (Hoodride.Approvals): Off / Drivers only / Everyone, the one
  # in force checked. (How many accounts it would stop isn't said: a number
  # nobody acts on, the same for either choice — owner, 2026-12-31)
  defp approval_card(lang, params) do
    mode = Hoodride.Approvals.mode()

    choices =
      for {v, label} <- [
            {"off", I18n.t(lang, "Off — no approval needed")},
            {"drivers", I18n.t(lang, "Drivers only")},
            {"everyone", I18n.t(lang, "Everyone")}
          ] do
        checked = if v == mode, do: " checked", else: ""

        ~s(<label class="admin-choice"><input type="radio" name="mode" value="#{v}"#{checked}> #{e(label)}</label>)
      end

    saved = if params["saved"] == "approval", do: ok(I18n.short(I18n.t(lang, "Saved."))), else: ""

    """
    <section class="admin-card">
      <h2>#{e(I18n.t(lang, "Approvals"))}</h2>
      <p>#{e(I18n.t(lang, "Who needs an admin's OK first. Turned on, accounts made before need it too; admins never do."))}</p>
      #{saved}
      <form method="post" action="/admin/approval" class="admin-form">
        #{csrf()}
        #{Enum.join(choices)}
        <button type="submit" class="admin-button">#{e(I18n.t(lang, "Save"))}</button>
      </form>
    </section>
    """
  end

  # The Admins page: each admin (photo, name, since when) with Remove — two
  # steps (Remove, then "Remove as admin" — no script needed: <details>)
  defp admins_page(lang, params, me) do
    admins = Admin.admins()
    # (review of 2026.12.6) "tap Remove again" only with a Remove to tap
    others? = Enum.any?(admins, &(&1.identity != me))

    note =
      case params do
        %{"removed" => "1"} -> ok(I18n.short(I18n.t(lang, "Removed.")))
        %{"error" => "last"} -> failed(I18n.t(lang, "The last admin can't be removed."))
        %{"confirmed" => "1"} when others? -> ok(I18n.t(lang, "Confirmed — tap Remove again."))
        %{"confirm" => "1"} when others? -> confirm_first(lang)
        _ -> ""
      end

    rows =
      for a <- admins do
        name = a.name || I18n.t(lang, "No account")

        # (owner, 2026-12-29) never on your own row — another admin removes
        # you (Admin.remove_admin/2: :self); so never for the only admin.
        # Its button red, naming whom — as Ban, Reject, Take back approval
        remove =
          if a.identity == me,
            do: "",
            else: """
            <details class="admin-confirm">
              <summary class="admin-link">#{e(I18n.t(lang, "Remove"))}</summary>
              <form method="post" action="/admin/admins/remove">
                #{csrf()}
                <input type="hidden" name="identity" value="#{e(a.identity)}">
                <button type="submit" class="admin-button admin-danger">#{fill(I18n.t(lang, "Remove as admin: {name}"), name: name_html(lang, name))}</button>
                #{fold_cancel(lang)}
              </form>
            </details>
            """

        """
        <li class="admin-person">
          #{avatar(a.photo, person_name(lang, name))}
          <div class="admin-person-text"><strong>#{name_html(lang, name)}</strong><span>#{fill(I18n.t(lang, "Admin since {date}"), date: date(a.since))}</span></div>
          #{remove}
        </li>
        """
      end

    """
    <section class="admin-card admin-wide">
      <h2>#{e(I18n.t(lang, "Admins"))}</h2>
      #{note}
      <ul class="admin-people">#{Enum.join(rows)}</ul>
      <p class="admin-muted">#{e(I18n.t(lang, "To add an admin, run hoodride-admin-link on the server."))}</p>
    </section>
    """
  end

  # Remove without a recent Google confirmation: asked for one — Google a
  # plain link (a link isn't a form: `form-action` doesn't apply; remove_admin)
  defp confirm_first(lang) do
    """
    #{failed(I18n.t(lang, "Confirm it's you with Google, then tap Remove again."))}
    <p data-asks><a class="admin-button" href="/auth/google?admin=1">#{e(I18n.t(lang, "Continue with Google"))}</a></p>
    """
  end

  # a page of one thing (signing in, a link's answer): one readable column
  defp solo(body), do: ~s(<div class="admin-solo">#{body}</div>)
end
