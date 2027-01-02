defmodule HoodrideWeb.PrivacyTest do
  @moduledoc """
  Collect less, and say so plainly.

    * No email: nothing used it — the account is the provider's id. Google is
      asked for `openid profile` only (its User Data Policy: the narrowest
      scopes), and stored emails are gone.
    * Prod logs no request lines (warnings and errors only); journald keeps
      14 days, in daily files (deploy/journald-hoodride.conf).
    * /privacy: public, linked from the login screen (Google's home-page
      rule: same domain, linked from it and from the consent screen) and the
      drawer. Operator Hood Ride, contact@hoodride.app, USA, 18+; CalOPPA's Do
      Not Track and third-party-tracking statements; an effective date.
  """
  use HoodrideWeb.ConnCase, async: false

  describe "no email" do
    test "the users table has no email column" do
      {:ok, %{rows: rows}} = Hoodride.Repo.query("PRAGMA table_info(users)")
      refute "email" in Enum.map(rows, &Enum.at(&1, 1))
      refute :email in Hoodride.Accounts.User.__schema__(:fields)
    end

    test "Google is asked for openid and profile only", %{conn: conn} do
      Application.put_env(:hoodride, :google_client_id, "test-client")
      on_exit(fn -> Application.delete_env(:hoodride, :google_client_id) end)
      %URI{query: q} = conn |> get("/auth/google") |> redirected_to(302) |> URI.parse()
      assert URI.decode_query(q)["scope"] == "openid profile"
    end

    test "/api/me and /api/state don't carry an email", %{conn: conn} do
      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{provider: "dev", provider_id: "pv-me", name: "Pv"})

      conn =
        init_test_session(conn, Hoodride.TestHelpers.session_for(u.id))

      refute Map.has_key?(json_response(get(conn, "/api/me"), 200)["user"], "email")
      refute Map.has_key?(json_response(get(conn, "/api/state"), 200)["user"], "email")
    end
  end

  describe "logs" do
    test "prod logs no request lines; dev does" do
      assert Config.Reader.read!("config/prod.exs", env: :prod)[:hoodride][:request_log] == false

      assert Config.Reader.read!("config/dev.exs", env: :dev)[:hoodride][:request_log] in [
               nil,
               :info
             ]
    end

    test "journald keeps 14 days, in daily files, installed by setup.sh" do
      conf = File.read!("deploy/journald-hoodride.conf")
      assert conf =~ ~r/^\[Journal\]/m
      # (13: a whole daily file goes once its newest entry is that old — its
      # oldest at most 14 days; round 20)
      assert conf =~ ~r/^MaxRetentionSec=13day$/m
      assert conf =~ ~r/^MaxFileSec=1day$/m
      setup = File.read!("deploy/setup.sh")
      assert setup =~ "/etc/systemd/journald.conf.d/hoodride.conf"
    end
  end

  describe "the privacy policy" do
    test "is public (no sign-in), and says what the law and Google ask", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)

      for must <- [
            "Privacy Policy",
            "Hood Ride",
            "contact@hoodride.app",
            "18",
            "Do Not Track",
            "Effective",
            "Delete account",
            "Cloudflare",
            "OpenFreeMap",
            "Google"
          ],
          do: assert(html =~ must, "missing: #{must}")

      refute html =~ ~r/email address you sign in with/i
      # none kept since 2026-11-12 (the delete loop)
      refute html =~ ~r/sign-out records/i
      # the contact address is on the domain (owner, 2026-10-31): Cloudflare
      # Email Routing forwards contact@hoodride.app to the owner's Gmail (it
      # receives only once hoodride.app is bought and routed — ARCHITECTURE.md)
      refute html =~ ~r/[a-z0-9.]+@gmail\.com/i
    end

    # 5 rows since 2026-10-29: IP addresses and sign-out records split — one
    # "a few minutes up to 30 days" row read as "IPs kept 30 days". IPs live
    # only in memory (rate budgets, swept once full again; none in the logs);
    # sign-out records hold an account number and a time, for 30 days
    # (Hoodride.SignOuts, the session's 30 days). 6 since 2026-11-08: sign-in
    # records (Hoodride.SessionTokens; worded since 2026-12-06 "a few per
    # signed-in device", "up to 30 days", deleted within a day of expiring).
    # 5 again since 2026-11-12: no sign-out records are kept any more
    # (nothing read them; the delete loop piled them up)
    # (test-gap review, 2026-12-29) every translation keeps every kept-row —
    # the same count as English; the admin sign-in row's limits are the
    # panel's own (Limits): a limit changed, the page fails here
    test "how long we keep it: every language has every row; the admin row's limits are the real ones" do
      count = fn path ->
        html = File.read!(path)

        [body] =
          Regex.scan(~r/<tbody>(.*?)<\/tbody>/s, html, capture: :all_but_first)
          |> List.flatten()
          |> Enum.filter(&(length(Regex.scan(~r/<tr>/, &1)) > 10))

        length(Regex.scan(~r/<tr>/, body))
      end

      english = count.("priv/static/privacy.html")

      for path <- Path.wildcard("priv/static/privacy.*.html"),
          do: assert(count.(path) == english, path)

      # every language says the hour, none the old 15 minutes (2026-12-30)
      rows = &Regex.scan(~r/<tr><td>.*?<\/td><\/tr>/s, File.read!(&1))

      at =
        Enum.find_index(rows.("priv/static/privacy.html"), fn [row] ->
          row =~ "sign-in to the admin panel"
        end)

      for path <- Path.wildcard("priv/static/privacy*.html") do
        [row] = Enum.at(rows.(path), at)
        assert row =~ "8", path
        refute row =~ "15", path
      end

      assert div(Hoodride.Limits.admin_idle_ms(), 60_000) == 60
      assert div(Hoodride.Limits.admin_max_ms(), 3_600_000) == 8
    end

    test "how long we keep it: plain kinds, each with a limit (owner's pick, 2026-10-28)", %{
      conn: conn
    } do
      html = conn |> get("/privacy") |> html_response(200)
      [_, body] = Regex.run(~r/How long we keep it.*?<tbody>(.*?)<\/tbody>/s, html)

      rows =
        Regex.scan(~r/<tr><td>(.*?)<\/td><td>(.*?)<\/td><\/tr>/s, body, capture: :all_but_first)

      assert [
               ["Your account" <> _, "Until you delete your account"],
               ["Live info" <> _, live],
               ["IP addresses (to stop abuse)", "A few minutes, never saved"],
               # (2026-12-06: a device may hold a few — replaced ones until
               # they expire; "up to" 30 days — renewed weekly, so 23–30;
               # expired ones deleted within a day: Hoodride.TokenPrune)
               [
                 "Sign-in records (a few per signed-in device, to keep you signed in)",
                 "Until you sign out, or up to 30 days after you last use the app (at most a year); expired records are deleted within a day"
               ],
               # (owner, 2026-12-29: admin sessions kept in the database —
               # an update keeps the admins signed in; ended ones deleted
               # daily: Hoodride.Admin.prune_sessions, TokenPrune)
               [
                 "Admins only: their sign-in to the admin panel (which account, when it began and was last used)",
                 "Until they sign out of the panel, 1 hour after they last use it, or 8 hours at most; ended ones are deleted within a day"
               ],
               # (2026-11-15: blocks — a limit too, never "as long as necessary")
               [
                 "Who you've blocked",
                 "Until you unblock them, or either of you deletes your account (someone who deletes theirs: see below)"
               ],
               # (2026-12-03: your number and trips — on your device only)
               [
                 "Your phone number, your trips and your saved places",
                 "Only on your device, until you sign out." <> _
               ],
               # (2026-12-11, admin batch 2: reports, bans, appeals,
               # approvals and the admins' log — each with its limit:
               # Hoodride.Reports.prune, Moderation.prune_appeals,
               # Admin.prune_actions, daily — Hoodride.TokenPrune)
               # (owner, 2026-12-18: reports about you outlive your account
               # until decided; a deleted account's first name and code — its
               # own row: Hoodride.Reports.keep_about_deleted/1, prune_deleted)
               [
                 "Reports",
                 "Until an admin deals with them, then 90 days (with any chat sent with them). Reports about you stay even if you delete your account, until an admin deals with them."
               ],
               [
                 "A deleted account's first name and scrambled code",
                 "14 days after the account is deleted; while a report about it is open, until an admin deals with it"
               ],
               # (owner, 2026-12-19 — round 19: a block kept for a deleted
               # account — Blocks.keep_about_deleted/1, block_person/2 —
               # 14 days only, a report open or not: prune_kept/1)
               ["Who had blocked a deleted account", "14 days after the account is deleted"],
               # (owner, 2026-12-12: an admin can turn someone's reporting
               # off — kept on the account until it's turned back on)
               [
                 "Reporting turned off by an admin",
                 "Until an admin turns it back on, or the account is deleted"
               ],
               [
                 "A ban (its reason, when, and which admin)",
                 "Until it's lifted or the account is deleted." <> _
               ],
               ["Appeals", "Until an admin decides, then 30 days"],
               ["Your approval" <> _, "Until you delete your account"],
               # (kept its year whoever it names deletes their account:
               # review round 1 — the page says so)
               ["The admins' activity log", "1 year, even if the account is deleted"],
               ["Error logs", "14 days"]
             ] = rows

      assert live =~ "Minutes"
      # never the vague "as long as necessary"
      refute body =~ ~r/as long as/i
    end

    test "visit counting is named honestly: Cloudflare Web Analytics, no cookies", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      assert html =~ "Cloudflare Web Analytics"
      assert html =~ ~r/no cookies/i
      # the old promise is gone — it would now be untrue
      refute html =~ ~r/don't [^.]*use analytics/i
    end

    # The page promises: "If we change this policy, we'll update this page
    # and its effective date." So the date is pinned here — change the page,
    # change this date with it (2026-10-29: Google only, one area wording,
    # Refresh from Google; 2026-10-30: which messages you've read;
    # 2026-10-31: sign-out takes you off the map, "open Settings";
    # 2026-11-05: the language cookie, kept only if you choose;
    # 2026-11-14: Cloudflare Turnstile on the sign-in screen;
    # 2026-11-15: blocks — who you block, kept until you unblock;
    # 2026-11-30: store and forward — your chats' recent messages on your
    # device; 2026-12-02: drivers' payment methods, shown to riders, kept
    # with the account; Hood Ride doesn't handle payments; 2026-12-03: your
    # phone number to your ride partner, your trips on your device;
    # 2026-12-06: sign-in records — "up to 30 days" (renewed weekly: 23–30
    # in fact), "a few per signed-in device", expired ones deleted within a
    # day — Hoodride.TokenPrune)
    # (owner, 2026-12-06) the database copies each update makes (to put
    # things back if it fails — deploy/db_copy.sh) are the server's only
    # backups: named, with their limit, as the ICO asks of backups; the
    # number is the timer's (deploy/hoodride-copies-prune.service)
    test "names the update copies of the database and their 14 days", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)

      assert html =~
               "When we update Hood Ride, we keep a copy of its database for up to 14 days"

      assert File.read!("deploy/hoodride-copies-prune.service") =~ "prune-old 13"
    end

    test "the effective date is the date of the last change", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      # (deploy day of the ride-requests + sign-in release: owner, 2026-12-07;
      # 2026-12-11: reports, bans, appeals, approvals — admin batch 2,
      # deployed 2026-12-16 UTC, the evening of the 15th in the US;
      # 2026-12-29: the admins' panel sign-ins, kept in the database;
      # 2027-01-01: one word for each thing, in every language)
      assert html =~ "Effective January 1, 2027"
    end

    # your phone number and Trips (owner, 2026-12-03): optional, on your
    # device, passed on and never kept; your partner keeps it until they
    # sign out; consent, and what withdrawing it can't undo
    test "names your phone number and trips: where, who, how long, consent", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      assert html =~ "Hood Ride passes it on without keeping a copy."
      assert html =~ "<strong>Your trips</strong> are kept on your device too"
      assert html =~ "they keep it in their trips on their device, until they sign out."

      assert html =~
               "<tr><td>Your phone number, your trips and your saved places</td><td>Only on your device, until you sign out."

      # (saved places, owner 2026-12-08: on the device only; the driver gets the
      # address and pin, never the name)
      assert html =~
               "<p><strong>Your saved places</strong> (Home, Work and up to 10 in all), if you save any, are kept on your device only — never sent to Hood Ride. When you use one in a request, its address and pin go with the request as if you'd typed them, never its name. Signing out removes them.</p>"

      assert html =~
               "Hood Ride can't remove it from the device of someone you've already ridden with"

      assert html =~ "<strong>Your consent:</strong> your phone number"
      assert html =~ "this doesn't undo what was already sent."
    end

    # blocks (owner, 2026-11-15): what's kept, that the person isn't told,
    # and for how long
    test "names blocks: kept, private, until unblocked", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      assert html =~ "<strong>Who you block</strong>"
      assert html =~ "Only you see your list, and the person isn't told."

      assert html =~
               "<tr><td>Who you've blocked</td><td>Until you unblock them, or either of you deletes your account (someone who deletes theirs: see below)</td></tr>"

      assert html =~ "This includes who you've blocked."
    end

    # Cloudflare's "a person, not a program?" check on sign-in (owner,
    # 2026-11-14): named, what it looks at, and why (legitimate interests)
    test "names Cloudflare Turnstile: what it checks, and why", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      assert html =~ "<strong>Cloudflare Turnstile</strong>"
      assert html =~ "technical signals from your browser and connection, not who you are"

      assert html =~
               "checking that sign-ins come from people, not automated programs (Cloudflare Turnstile)"
    end

    # the language switch (owner, 2026-11-05): its cookie listed, and kept
    # only on a choice
    test "lists the language cookie: only if you choose", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      assert html =~ "If you choose a language, a cookie remembers your choice for a year"

      assert html =~
               "if you don't choose, the app follows your phone's language and stores nothing"

      assert File.read!("priv/static/langswitch.js") =~ "max-age=31536000"
    end

    # what sign-out does on the server (AuthController.logout, owner
    # 2026-10-31): off the map at once; refused in a ride or a waiting request
    test "signing out: all devices, off the map, not during a ride", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      [line] = Regex.run(~r{<li><strong>Sign out</strong>.*?</li>}s, html)

      assert line ==
               "<li><strong>Sign out</strong> signs you out on all your devices and takes you off the map. " <>
                 "(If you're in a ride or waiting for one, end or cancel it first.)</li>"
    end

    # how to delete says where the button is (the anchor is the "data
    # deletion instructions" link): "your profile picture", as Google's help
    # names its own (owner, 2026-11-03) — everyone has one there, a photo or
    # their initial (avatar.js); not "Settings": no screen shows the word
    test "deleting: says where the button is", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      [section] = Regex.run(~r{<h2 id="delete-account">.*?</p>}s, html)

      assert section =~
               "You can delete your account at any time: tap your profile picture at the top left, then <strong>Delete account</strong>."

      refute html =~ ~r/tap your photo/i
      refute html =~ "round button"
    end

    # the app keeps a "read up to" bookmark per chat on the device so new
    # messages show as unread (HoodReadStore) — the page lists what the
    # device keeps, and signing out removes it too
    test "what the device remembers includes which messages you've read", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      [device] = Regex.run(~r{<strong>On your device:</strong>.*?</p>}s, html)
      assert device =~ "which messages you've read"
      assert device =~ "Signing out removes them all."
    end

    # (store and forward, 4b — owner, 2026-11-30) the phone keeps each chat's
    # recent messages now: said, with how many and when they go
    test "what the device remembers includes the chats' recent messages, and when they go", %{
      conn: conn
    } do
      html = conn |> get("/privacy") |> html_response(200)
      [device] = Regex.run(~r{<strong>On your device:</strong>.*?</p>}s, html)
      assert device =~ "your chats' recent messages (the last 20 of each chat)"
      # (owner, 2026-12-16/17: ended not by you — kept to report, 14 days
      # from its last message; a new chat is a separate one — "B"; your own
      # end — at once, with every ended chat with them; your account gone or
      # banned — theirs kept the same 14 days)
      assert device =~
               "When a chat ends and you didn't end it — the other person ended it, either of you blocked the other, one of you left the app or had their account removed, or the app restarted — your copy stays, read-only, for up to #{div(Hoodride.Limits.ended_chat_keep_ms(), 86_400_000)} days after its last message so you can report it, then it's deleted."

      days = div(Hoodride.Limits.ended_chat_keep_ms(), 86_400_000)

      assert device =~
               "If you chat with that person again, the new chat is a separate one, and the ended chat stays as it was."

      assert device =~
               "Ending a chat yourself deletes it on that device at once, along with any ended chats with that account."

      assert device =~
               "If your account is deleted or banned, the people you were chatting with keep their read-only copy for up to #{days} days after its last message so they can report it."

      refute device =~ "continues below it"
      html_reports = html
      # (a report: everything kept with them — every ended chat, up to 60 —
      # and what still waits: owner, 2026-12-18)
      assert html_reports =~
               "the last #{Hoodride.Limits.chat_history()} of your chat, yours and theirs, plus what's still kept on your device of earlier chats with them that ended (up to #{Hoodride.Limits.ended_messages_per_person()} messages)."

      # (owner, 2026-12-18) reports about a deleted account: what's kept,
      # for how long — Hoodride.Reports.keep_about_deleted/1
      assert html =~
               "For #{days} days after you delete your account, the people you were chatting with can still report you. For that we keep your first name and a scrambled code made from your sign-in account (a one-way hash), and reports about you stay until an admin deals with them. If you sign up again with the same sign-in account while a report about you is open, it's linked to your new account. If someone blocks you, before you delete your account or from an old chat with you during those #{days} days, that block is kept with the same code until the #{days} days are up, so it still applies if you sign up again."

      assert html =~
               "You can still report someone for #{days} days after they delete their account; the admins see their first name."

      assert html =~
               "Reports about you stay even if you delete your account, until an admin deals with them."

      assert html =~
               "<tr><td>A deleted account's first name and scrambled code</td><td>#{days} days after the account is deleted; while a report about it is open, until an admin deals with it</td></tr>"

      assert html =~
               "<tr><td>Who had blocked a deleted account</td><td>#{days} days after the account is deleted</td></tr>"

      refute device =~ "A chat's messages are deleted from your device when the chat ends."
      refute device =~ "never the messages themselves"
    end

    # Facebook sign-in isn't offered (Meta needs a verified business —
    # owner, 2026-10-29): the page names only what's real. The anchor stays,
    # stable, for any provider's "data deletion instructions" link
    test "Google is the only sign-in named; the delete-account anchor stays", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      assert html =~ ~s(id="delete-account")
      # what a reader sees (not the page's own <meta> tags)
      text = html |> String.replace(~r/<[^>]*>/s, " ")
      refute text =~ ~r/facebook|\bmeta\b/i
    end

    test "your name and photo update when you sign in, or with Refresh from Google", %{
      conn: conn
    } do
      html = conn |> get("/privacy") |> html_response(200)
      assert html =~ "Refresh from Google"
    end

    # the map's area and the area sent with a message are the SAME grid cell
    # (H3 resolution 9: ~105,000 m², ~350 m across) — one description, not
    # "350 m" in one row and "about a block" in another (owner, 2026-10-29)
    test "both location rows describe the same ~350 m area", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      assert length(Regex.scan(~r/350 m \(about a quarter mile\) across/, html)) == 2
      refute html =~ "about a block"
    end

    # (18+ stays in the Terms and on this page; the sign-in line just links
    # them — owner, 2026-10-31)
    test "is linked from the login screen", %{conn: conn} do
      html = conn |> get("/") |> html_response(200)
      assert html =~ ~s(href="/privacy")

      assert html =~
               ~s(<p class="fineprint" data-t>By continuing, you agree to our <a href="/terms" data-t data-t-slot="terms">Terms</a> and <a href="/privacy" data-t data-t-slot="privacy">Privacy Policy</a>.</p>)
    end

    # open to people anywhere (owner, 2026-10-31): GDPR Article 13's items,
    # in plain words, for the EU, the UK and Switzerland
    test "a GDPR section with what Article 13 asks for", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)

      [section] =
        Regex.run(
          ~r{<h2 id="gdpr">If you're in the EU, the UK or Switzerland</h2>(.*?)<h2}s,
          html,
          capture: :all_but_first
        )

      # (how to delete, as the app shows it: no screen says "Settings")
      refute section =~ "Settings"

      for must <- [
            "contact@hoodride.app",
            # the legal bases
            "To provide the service you signed up for",
            "Our legitimate interests",
            # the rights, and how
            "ask for a copy of your information",
            "correct it",
            "delete it",
            "restrict it",
            "object to how we use it",
            "portable form",
            "within one month",
            "complain to your local data protection authority",
            # transfers
            "servers are in the United States",
            "EU-U.S. Data Privacy Framework",
            "Standard Contractual Clauses",
            # required or not; automated decisions; how long
            "needed for the app to work",
            "No automated decisions",
            "How long we keep it"
          ],
          do: assert(section =~ must, "missing: #{must}")
    end

    # no in-app notice exists for privacy changes: the page promises only
    # what happens (owner's pick, 2026-10-31)
    test "changes: the page and its date, no promise of an in-app notice", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      assert html =~ "If we change this policy, we'll update this page and its effective date."
      refute html =~ ~r/tell you in the app/i
    end

    # no screen in the app says "Settings" (your profile picture at the top
    # left opens it): the page names what people actually see (owner,
    # 2026-10-31; "profile picture", 2026-11-03)
    test "never sends people to 'Settings'", %{conn: conn} do
      html = conn |> get("/privacy") |> html_response(200)
      text = html |> String.replace(~r/<[^>]*>/s, " ")
      refute text =~ "Settings"
      assert html =~ "(tap your profile picture at the top left, then <em>Change</em>)"

      assert html =~
               "(your profile picture at the top left, then <strong>Delete account</strong>)"

      refute html =~ "round button"
      assert html =~ "as you set them in the app, so they can find you"
    end

    # the map-app box says where to change it, in the same words (owner,
    # 2026-11-03): no screen says "Settings"
    test "the app never sends people to 'Settings' either" do
      html = File.read!("priv/static/index.html")
      [sheet] = Regex.run(~r/<div id="nav-sheet".*?<\/div>/s, html)

      assert sheet =~
               ~s(Change it anytime: tap your profile picture at the top left, then <strong data-t data-t-slot="setting">Navigation app</strong>)

      # what a person sees: no comments, no tags
      text =
        html
        |> String.replace(~r/<!--.*?-->/s, " ")
        |> String.replace(~r/<[^>]*>/s, " ")

      refute text =~ "Settings"
      refute text =~ "round button"
    end

    # nor any message the app shows (every one is in the translators' list):
    # Google refresh's failure said "open Settings" until 2026-11-04. The
    # only "Settings" are the screen-reader names of the profile button and
    # the drawer's list ("Settings", "Settings ({name})"), and the
    # PHONE's or browser's Settings as a step in a menu path
    # ("Settings › Privacy & Security › …" — location help)
    test "no message the app shows sends people to the app's 'Settings'" do
      {:ok, pot} = Expo.PO.parse_file("priv/gettext/default.pot")
      ids = Enum.map(pot.messages, &IO.iodata_to_binary(&1.msgid))

      assert "Couldn't refresh automatically — tap your profile picture at the top left, then Change, then Refresh from Google" in ids

      ours =
        Enum.filter(ids, &(String.replace(&1, ~r/Settings ›/, "") =~ "Settings"))

      assert ours == ["Settings", "Settings ({name})"]
      # (the location help is in the list: the rule above really looks at it)
      assert Enum.any?(ids, &(&1 =~ "Settings › Privacy & Security"))
      refute Enum.any?(ids, &(&1 =~ "round button"))
    end

    test "is linked from the drawer" do
      html = File.read!("priv/static/index.html")
      [drawer] = Regex.run(~r/<aside id="settings-sheet".*?<\/aside>/s, html)
      assert drawer =~ ~s(href="/privacy")

      # delete account: a small link, never a big row — rare and permanent
      # (its confirm step stays). Since 2026-12-03 (owner) on the account
      # line, last, under the policy: Delete account · Sign out
      {legal_at, _} = :binary.match(drawer, ~s(<p class="drawer-legal))
      {delete, _} = :binary.match(drawer, ~s(id="btn-delete"))
      {logout, _} = :binary.match(drawer, ~s(id="btn-logout"))
      assert legal_at < delete and delete < logout
      [account] = Regex.run(~r/<p class="drawer-account[^"]*">.*?<\/p>/s, drawer)
      assert account =~ ~s(id="btn-delete") and account =~ ~s(id="btn-logout")
    end
  end

  # (owner, 2026-12-12) reports: whether each side was riding or driving is
  # noted; admins see every report, one about an admin included; an admin
  # can turn reporting off for an account and back on — said as it is
  test "reports, as they work: roles noted, admins see every report, reporting can be turned off" do
    body = File.read!("priv/static/privacy.html")
    [_, li] = Regex.run(~r{<li><strong>Reports\.</strong>(.*?)</li>}s, body)
    assert li =~ "whether each of you was riding or driving"
    assert li =~ "never told who reported them, unless they're an admin"
    assert li =~ "An admin can turn off reporting for an account"
    assert body =~ "They also see whether an admin turned off your reporting."
  end
end
