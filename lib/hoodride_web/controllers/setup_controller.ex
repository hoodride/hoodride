defmodule HoodrideWeb.SetupController do
  @moduledoc """
  /admin/setup — a new server's first page (wizard part 3): the language
  (owner, 2026-12-31: asked first — the picker in the corner went unseen;
  WordPress's and elementary OS's installers ask first too), the Google
  sign-in keys, then "Sign in with Google", which makes that account the
  admin and ends setup (Hoodride.Setup). Only for the browser that opened the
  installer's one-time link (`:admin_claim`, HoodrideWeb.AdminController),
  still good; anyone else is sent to /admin.

  The keys are never shown again once sent: the boxes come back empty.
  """
  use HoodrideWeb, :controller

  import HoodrideWeb.AdminPage, only: [send_page: 3, failed: 1, ok: 1, csrf: 0, e: 1]
  alias Hoodride.{Admin, I18n, Setup}

  # (real ones, with numbers on what to press: in the guide, in English — the
  # drawings here are for every language)
  @screenshots "https://github.com/hoodride/hoodride/blob/main/GOOGLE_SETUP.md#1-create-the-keys"

  # every door here: only while setting up, only with the link; the database
  # busy: said so (as AdminController's — here it was raw JSON: hunt 2)
  def action(conn, _) do
    if Setup.open?() and Admin.claim_pending?(get_session(conn, :admin_claim)),
      do: apply(__MODULE__, action_name(conn), [conn, conn.params]),
      else: redirect(conn, to: "/admin")
  rescue
    e ->
      cond do
        not Hoodride.Repo.down?(e) -> reraise(e, __STACKTRACE__)
        conn.method == "GET" -> HoodrideWeb.AdminPage.unavailable(conn)
        action_name(conn) == :keys -> redirect(conn, to: "/admin/setup?change=1&wrong=save")
        true -> redirect(conn, to: "/admin/setup")
      end
  end

  def page(conn, params) do
    lang = HoodrideWeb.Lang.pick(conn)
    state = Setup.state()
    # (only as the page is first opened: never in the middle of a step)
    ask? =
      params == %{} and state == nil and not HoodrideWeb.Lang.picked?(conn) and
        length(HoodrideWeb.AdminPage.languages_on(lang)) > 1

    conn = assign(conn, :picking_language, ask?)

    body =
      cond do
        ask? -> language_form(lang)
        # (asked, and no answer yet: the helper took it a moment ago)
        state == "working" or (state == nil and params["saving"] == "1") -> waiting(lang)
        # (the keys just typed, before an earlier try's answer)
        params["wrong"] in ["id", "secret", "save"] -> form(lang, wrong(lang, params["wrong"]))
        state in ["refused", "failed"] -> form(lang, failed(said(lang, state)))
        Setup.google?() and params["change"] != "1" -> sign_in(conn, lang, params["signin"])
        true -> form(lang, "")
      end

    send_page(conn, lang, ~s(<section class="admin-card setup">) <> body <> "</section>")
  end

  def language(conn, params) do
    lang = params["lang"]

    conn =
      if is_binary(lang) and lang in Hoodride.I18n.on(),
        do: HoodrideWeb.Lang.keep(conn, lang),
        else: conn

    redirect(conn, to: "/admin/setup")
  end

  # the browser's own language ticked: most people only press Continue
  defp language_form(lang) do
    rows =
      for tag <- HoodrideWeb.AdminPage.languages_on(lang) do
        now = if tag == lang, do: " checked", else: ""

        ~s(<label data-tag="#{tag}" lang="#{tag}"><input type="radio" name="lang" value="#{tag}"#{now}><span dir="auto">#{e(I18n.name(tag))}</span></label>)
      end

    """
    <h2>#{e(I18n.t(lang, "Choose your language"))}</h2>
    <form class="admin-form setup-lang" method="post" action="/admin/setup/language" autocomplete="off">#{csrf()}
    #{HoodrideWeb.AdminPage.language_search(lang)}
    <div id="lang-room"><div id="lang-list" class="lang-list">#{Enum.join(rows)}</div>
    #{HoodrideWeb.AdminPage.no_language(lang)}</div>
    <button class="admin-button">#{e(I18n.t(lang, "Continue"))}</button>
    </form>
    """
  end

  def keys(conn, params) do
    with {:ok, id, secret} <- Setup.keys(params["id"], params["secret"]),
         :ok <- Setup.ask(id, secret) do
      redirect(conn, to: "/admin/setup?saving=1")
    else
      {:error, which} when which in ["id", "secret"] ->
        redirect(conn, to: "/admin/setup?change=1&wrong=" <> which)

      _ ->
        redirect(conn, to: "/admin/setup?change=1&wrong=save")
    end
  end

  defp form(lang, note) do
    steps =
      for {text, picture} <- steps(lang, HoodrideWeb.Endpoint.url() <> "/auth/google/callback"),
          do: "<li>#{text}#{picture}</li>\n"

    """
    <h2>#{e(I18n.t(lang, "Google sign-in"))}</h2>
    #{note}
    <p>#{e(I18n.t(lang, "People sign in with Google. Your site needs its own two keys from Google: free, about 10 minutes, done once."))}</p>
    <p>#{e(I18n.t(lang, "Keep this page open. Google opens in another tab: do a step there, then come back for the next."))}</p>
    <p><a href="#{@screenshots}" target="_blank" rel="noopener noreferrer">#{e(I18n.t(lang, "See screenshots of these steps"))}</a></p>
    <ol class="setup-steps">
    #{steps}</ol>
    <form class="admin-form" method="post" action="/admin/setup/keys" autocomplete="off">#{csrf()}
    <label><b dir="ltr">Client ID</b><input class="admin-input" name="id" dir="ltr" required maxlength="250" autocomplete="off" autocapitalize="none" spellcheck="false" placeholder="….apps.googleusercontent.com"></label>
    <label><b dir="ltr">Client secret</b><input class="admin-input" name="secret" type="password" dir="ltr" required maxlength="200" autocomplete="off"></label>
    <button class="admin-button">#{e(I18n.t(lang, "Save"))}</button>
    </form>
    <p>#{say(I18n.t(lang, "Lost the secret? On Google's page, open {clients}, choose yours, and press {add_secret} for a new one."), clients: link("https://console.cloud.google.com/auth/clients", "Clients"), add_secret: b("Add secret"))}</p>
    """
  end

  # Google's screens as they are (walked through for real, 2026-12-30): one
  # small action a step. Google's own words stay as Google writes them (bold,
  # never translated): they're what to look for there
  defp steps(lang, callback) do
    [
      {say(
         I18n.t(lang, "Open {link} and turn it on, if it's off. Google asks for it first."),
         link: link("https://myaccount.google.com/signinoptions/twosv", "2-Step Verification")
       ), ""},
      {say(
         I18n.t(lang, "Open {link}. Type any name for the project, then press {create}."),
         link: link("https://console.cloud.google.com/projectcreate", "New Project"),
         create: b("Create")
       ), pic([field("Project name", "My Rides"), btn("Create", :hot)])},
      {say(
         I18n.t(
           lang,
           "Wait for the message that it's made, and press {select}. Your project's name must now be at the top of the page."
         ),
         select: b("Select Project")
       ), pic(["Create Project: My Rides", btn("Select Project", :hot)])},
      {say(I18n.t(lang, "Open {link} and press {start}."),
         link: link("https://console.cloud.google.com/auth/overview", "Google Auth Platform"),
         start: b("Get started")
       ), pic([btn("Get started", :hot)])},
      {say(
         I18n.t(
           lang,
           "Type your app's name, choose your email address from the list, then press {next}."
         ),
         next: b("Next")
       ),
       pic([
         field("App name", "My Rides"),
         field("User support email", "you@gmail.com ▾"),
         btn("Next", :hot)
       ])},
      {say(I18n.t(lang, "Choose {external}, then press {next}."),
         external: b("External"),
         next: b("Next")
       ), pic(["○ Internal", mark("◉ External"), btn("Next", :hot)])},
      {say(
         I18n.t(lang, "Type your email address and press Enter, then press {next}."),
         next: b("Next")
       ), pic([field("Email addresses", "you@gmail.com ⓧ"), btn("Next", :hot)])},
      {say(
         I18n.t(
           lang,
           "Tick the box to agree to Google's policy. Press {continue}, then {create}."
         ),
         continue: b("Continue"),
         create: b("Create")
       ),
       pic([
         "☑ I agree to the Google API Services: User Data Policy",
         btn("Continue", :hot),
         btn("Create", :hot)
       ])},
      # (the link: for who closed Google's page part way — tried 2026-12-30)
      {say(I18n.t(lang, "Press {client}. Can't find it? Open {link}."),
         client: b("Create OAuth client"),
         link:
           link("https://console.cloud.google.com/auth/clients/create", "Create OAuth client ID")
       ), pic([btn("Create OAuth client", :hot)])},
      {say(I18n.t(lang, "Under {type}, choose {web}."),
         type: b("Application type"),
         web: b("Web application")
       ), pic([field("Application type", "Web application ▾")])},
      {say(
         I18n.t(
           lang,
           "Scroll down to {redirect} and press {add} there. There are two of these buttons: not the first one."
         ),
         redirect: b("Authorized redirect URIs"),
         add: b("Add URI")
       ),
       pic([
         "Authorized JavaScript origins",
         btn("+ Add URI", :no),
         mark("Authorized redirect URIs"),
         btn("+ Add URI", :hot)
       ])},
      {say(I18n.t(lang, "Paste this address, then press {create}. Leave the rest as it is."),
         create: b("Create")
       ) <>
         ~s(<p><code id="setup-address" dir="ltr">#{e(callback)}</code> <button type="button" id="setup-copy" class="admin-button" data-copied="#{e(I18n.t(lang, "Copied ✓"))}">#{e(I18n.t(lang, "Copy the address"))}</button></p>),
       pic([field("URIs 1", callback), btn("Create", :hot)])},
      {e(
         I18n.t(
           lang,
           "Google shows two keys. Copy each one into its box below BEFORE you close Google's window: it never shows the secret again."
         )
       ),
       pic([
         field("Client ID", "123….apps.googleusercontent.com ⧉"),
         field("Client secret", "GOCSPX-… ⧉")
       ])}
    ]
  end

  # a sentence with Google's words and links put in their places
  defp say(text, parts) do
    Enum.reduce(parts, e(text), fn {name, html}, said ->
      String.replace(said, "{#{name}}", html)
    end)
  end

  defp b(word), do: ~s(<b dir="ltr">#{e(word)}</b>)

  defp link(to, word),
    do:
      ~s(<a class="setup-open" href="#{to}" target="_blank" rel="noopener noreferrer" dir="ltr">#{e(word)}<span aria-hidden="true"> ↗</span></a>)

  # a drawing: what the step says already, so a screen reader skips it
  defp pic(rows) do
    rows = for row <- rows, do: ~s(<div class="row">#{drawn(row)}</div>)
    # (email_off: Cloudflare leaves the made-up addresses as they are —
    # else "[email protected]" shows until its own script has run)
    ~s(<div class="setup-pic" dir="ltr" aria-hidden="true"><!--email_off-->#{rows}<!--/email_off--></div>)
  end

  defp drawn({:html, html}), do: html
  defp drawn(text), do: e(text)
  defp btn(word, kind), do: {:html, ~s(<span class="btn #{kind}">#{e(word)}</span>)}
  defp mark(word), do: {:html, "<b>#{e(word)}</b>"}

  defp field(name, value),
    do: {:html, ~s(<span>#{e(name)}</span><span class="box">#{e(value)}</span>)}

  defp waiting(lang) do
    """
    <h2>#{e(I18n.t(lang, "Google sign-in"))}</h2>
    <p id="setup-wait" role="status">#{e(I18n.t(lang, "Saving the keys and restarting the app…"))}</p>
    <p id="setup-slow" class="admin-note" role="alert" hidden>#{e(I18n.t(lang, "It's taking longer than it should."))} #{e(I18n.t(lang, "Go back to your terminal and run the install line again."))}</p>
    """
  end

  defp sign_in(conn, lang, why) do
    signed_out = conn.assigns[:current_user] == nil

    """
    <h2>#{e(I18n.t(lang, "Google sign-in"))}</h2>
    #{HoodrideWeb.AdminController.note(lang, why) |> or_saved(lang)}
    <p>#{e(I18n.t(lang, "Sign in with Google to become this install's admin."))}</p>
    #{HoodrideWeb.AdminController.google_button(lang, signed_out)}
    <p>#{e(I18n.t(lang, "Google can take from 5 minutes to a few hours to accept new keys. If it shows an error, wait a little and try again."))}</p>
    <p><a href="/admin/setup?change=1">#{e(I18n.t(lang, "Still an error? Enter the keys again"))}</a></p>
    """
  end

  # (a sign-in that didn't work: that, not "saved" again)
  defp or_saved("", lang), do: ok(I18n.short(I18n.t(lang, "The keys are saved.")))
  defp or_saved(note, _), do: note

  defp said(lang, "refused"), do: I18n.t(lang, "Those keys weren't accepted. Copy them again.")

  defp said(lang, "failed"),
    do: I18n.t(lang, "Couldn't save right now — try again in a moment.")

  defp wrong(lang, "id"),
    do: failed(I18n.t(lang, "That isn't a Client ID. It ends with .apps.googleusercontent.com."))

  defp wrong(lang, "secret"),
    do: failed(I18n.t(lang, "That isn't a Client secret. Copy it again."))

  defp wrong(lang, "save"), do: failed(said(lang, "failed"))
end
