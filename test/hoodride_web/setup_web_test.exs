defmodule HoodrideWeb.SetupWebTest do
  # a new server's setup page (wizard part 3): the one-time link, the Google
  # keys asked to be saved (deploy/setup_keys.sh's part is a stand-in: files
  # in a folder of the test's own), the first admin ending it
  use HoodrideWeb.ConnCase, async: false

  alias Hoodride.{Accounts, Admin, Repo, Setup}

  @id "123456789-abc123def.apps.googleusercontent.com"
  @secret "GOCSPX-abcdef_ghijklmnop"

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Admin.forget_settings()
    dir = Path.join(System.tmp_dir!(), "setup-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    paths = [open: dir <> "/open", request: dir <> "/request", answer: dir <> "/keys"]
    File.write!(paths[:open], "")
    Application.put_env(:hoodride, :setup, paths)

    had =
      for k <- [:google_client_id, :google_client_secret],
          do: {k, Application.get_env(:hoodride, k)}

    keys(nil, nil)

    on_exit(fn ->
      Application.delete_env(:hoodride, :setup)
      for {k, v} <- had, do: Application.put_env(:hoodride, k, v)
      Admin.forget_settings()
      File.rm_rf!(dir)
    end)

    %{paths: paths}
  end

  defp keys(id, secret) do
    Application.put_env(:hoodride, :google_client_id, id)
    Application.put_env(:hoodride, :google_client_secret, secret)
  end

  # (its language picked already: the first question, tested by itself)
  defp linked, do: "hoodride_lang" |> then(&put_req_cookie(build_conn(), &1, "en")) |> opened()

  defp opened(conn), do: get(conn, "/admin/claim?code=" <> Admin.new_claim_code())

  # (owner, 2026-12-31) the picker in the corner went unseen: asked first
  test "the first question: the language, the browser's own ticked; picked, kept and never asked again" do
    conn = build_conn() |> put_req_header("accept-language", "es-MX,en;q=0.5") |> opened()
    asked = get(conn, "/admin/setup")
    page = html_response(asked, 200)
    assert page =~ "<h2>Elige tu idioma</h2>"
    assert page =~ ">Continuar</button>"
    assert page =~ ~s(<input type="radio" name="lang" value="es" checked>)
    assert length(String.split(page, " checked")) == 2

    assert length(String.split(page, ~s(type="radio"))) - 1 ==
             length(Hoodride.I18n.on()) - 1

    # one list on the page, no steps yet, nothing kept until it's picked
    refute page =~ "admin-lang"
    refute page =~ "setup-steps"
    assert asked.resp_cookies["hoodride_lang"] == nil
    [_, token] = Regex.run(~r/name="_csrf_token" value="([^"]+)"/, page)

    pick = fn lang ->
      asked
      |> recycle()
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post(
        "/admin/setup/language",
        URI.encode_query(%{"_csrf_token" => token, "lang" => lang})
      )
    end

    # (made up: kept nowhere, asked again)
    for bad <- ["xx", "", "../en"] do
      made_up = pick.(bad)
      assert redirected_to(made_up) == "/admin/setup"
      assert made_up.resp_cookies["hoodride_lang"] == nil
    end

    picked = pick.("ja")
    assert redirected_to(picked) == "/admin/setup"
    assert %{value: "ja", max_age: age, same_site: "Lax"} = picked.resp_cookies["hoodride_lang"]
    assert age > 360 * 86_400
    steps = picked |> get("/admin/setup") |> html_response(200)
    assert steps =~ ~s(<html lang="ja")
    assert steps =~ "setup-steps"
    assert steps =~ ~s(id="admin-lang")
  end

  test "the language picked: kept as the app keeps it — https only on an https site; one switched off since is asked again" do
    for {site, secure} <- [{"https://rides.example.com", true}, {"http://localhost:4000", false}] do
      %{resp_cookies: %{"hoodride_lang" => cookie}} =
        HoodrideWeb.Lang.keep(build_conn(), "ja", site)

      assert cookie == %{
               value: "ja",
               max_age: 365 * 86_400,
               path: "/",
               same_site: "Lax",
               secure: secure,
               http_only: false
             }
    end

    conn = build_conn() |> put_req_cookie("hoodride_lang", "ja") |> opened()
    assert conn |> get("/admin/setup") |> html_response(200) =~ "setup-steps"
    Application.put_env(:hoodride, :languages, ["en", "es"])
    on_exit(fn -> Application.put_env(:hoodride, :languages, :all) end)
    page = conn |> get("/admin/setup") |> html_response(200)
    assert page =~ "Choose your language"
    assert length(String.split(page, ~s(type="radio"))) - 1 == 2
  end

  # (hunt 2, 2026-12-31: raw JSON for the one setting a server up)
  test "the database busy: said so on a page, and nothing lost" do
    conn = linked()
    Repo.query!("ALTER TABLE admin_claims RENAME TO admin_claims_away")

    page = get(conn, "/admin/setup")
    assert html_response(page, 503) =~ "load this page right now"
    assert [_] = get_resp_header(page, "retry-after")

    for {path, back} <- [
          {"/admin/setup/keys", "/admin/setup?change=1&wrong=save"},
          {"/admin/setup/language", "/admin/setup"}
        ],
        do: assert(conn |> post(path, %{"id" => @id, "lang" => "es"}) |> redirected_to() == back)

    Repo.query!("ALTER TABLE admin_claims_away RENAME TO admin_claims")
    assert conn |> get("/admin/setup") |> html_response(200) =~ "setup-steps"
  end

  test "the language's form needs the page's own token" do
    conn = opened(build_conn())

    assert_error_sent 403, fn ->
      conn
      |> recycle()
      |> put_private(:plug_skip_csrf_protection, false)
      |> post("/admin/setup/language", %{"lang" => "es"})
    end
  end

  test "the language isn't asked in the middle of a step, nor when there's one, nor of a stranger" do
    # (a browser that keeps no pick: its answer still shown)
    conn = opened(build_conn())
    assert conn |> get("/admin/setup?change=1") |> html_response(200) =~ "setup-steps"
    assert conn |> get("/admin/setup?change=1&wrong=id") |> html_response(200) =~ "setup-steps"

    assert build_conn()
           |> post("/admin/setup/language", %{"lang" => "es"})
           |> redirected_to() == "/admin"

    Application.put_env(:hoodride, :languages, ["en"])
    on_exit(fn -> Application.put_env(:hoodride, :languages, :all) end)
    assert conn |> get("/admin/setup") |> html_response(200) =~ "setup-steps"
  end

  defp save(conn, id, secret) do
    page = get(conn, "/admin/setup?change=1")
    [_, token] = Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html_response(page, 200))

    page
    |> recycle()
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post(
      "/admin/setup/keys",
      URI.encode_query(%{"_csrf_token" => token, "id" => id, "secret" => secret})
    )
  end

  # (2026-12-31) the installer turns the bot check on from the start: the
  # first admin's own sign-in, right after the keys, passes it too
  test "the bot check on: the sign-in after the keys carries it" do
    Application.put_env(:hoodride, :turnstile_site_key, "0x4AAsite")
    Application.put_env(:hoodride, :turnstile_secret, "0x4AAsecret")

    keys(@id, @secret)

    on_exit(fn ->
      for k <- [:turnstile_site_key, :turnstile_secret], do: Application.delete_env(:hoodride, k)
    end)

    # (a plain link there: the start refused, nobody could finish an install)
    body = linked() |> get("/admin/setup") |> html_response(200)
    assert body =~ ~r/id="admin-google"[^>]* data-turnstile="0x4AAsite"/
    # …where the check draws itself, and what it says when it doesn't pass
    for id <- ~w(turnstile-box admin-blocked admin-failed admin-unavailable),
        do: assert(body =~ ~s(id="#{id}"), id)

    # off: the plain link
    Application.delete_env(:hoodride, :turnstile_site_key)
    refute linked() |> get("/admin/setup") |> html_response(200) =~ "data-turnstile"
  end

  test "the link opens the keys' page, its code gone from the address" do
    conn = linked()
    assert redirected_to(conn) == "/admin/setup"
    page = get(conn, "/admin/setup")
    body = html_response(page, 200)
    assert body =~ HoodrideWeb.Endpoint.url() <> "/auth/google/callback"
    assert body =~ ~s(name="secret" type="password")
    assert get_resp_header(page, "cache-control") == ["no-store"]
  end

  test "Google's steps: every place filled in, the address to paste, a drawing by each" do
    body = linked() |> get("/admin/setup") |> html_response(200)
    [steps] = Regex.run(~r{<ol class="setup-steps">.*?</ol>}s, body)
    assert length(String.split(steps, "<li>")) - 1 == 13
    assert length(String.split(steps, ~s(class="setup-pic"))) - 1 == 12

    # (2026-12-31, the spare-server test) Cloudflare rewrites every address
    # in a page to "[email protected]" until its own script has run: the
    # made-up ones in the drawings are marked to be left alone
    assert length(String.split(steps, "you@gmail.com")) - 1 == 2
    refute String.replace(steps, ~r{<!--email_off-->.*?<!--/email_off-->}s, "") =~ "@gmail"
    refute steps =~ ~r/\{\w+\}/

    address = HoodrideWeb.Endpoint.url() <> "/auth/google/callback"
    assert steps =~ ~s(<code id="setup-address" dir="ltr">#{address}</code>)

    # in every language: no place left unfilled, Google's words as Google has them
    for lang <- Hoodride.I18n.on() do
      body =
        linked()
        |> recycle()
        |> put_req_cookie("hoodride_lang", lang)
        |> get("/admin/setup")
        |> html_response(200)

      assert body =~ ~s(<html lang="#{lang}")
      refute body =~ ~r/\{\w+\}/, lang

      for word <- ["Authorized redirect URIs", "Create OAuth client", "Select Project"],
          do: assert(body =~ ~s(<b dir="ltr">#{word}</b>), lang)
    end
  end

  # (owner, 2026-12-30: a link to tap to each page, beside its picture)
  test "Google's pages: each opened by a button of its own, in a new tab" do
    page = html_response(get(linked(), "/admin/setup"), 200)

    links =
      Regex.scan(
        ~r{<a class="setup-open" href="([^"]+)" target="_blank" rel="noopener noreferrer"[^>]*>([^<]+)<span aria-hidden="true"> ↗</span></a>},
        page,
        capture: :all_but_first
      )

    assert links ==
             [
               ["https://console.cloud.google.com/auth/clients", "Clients"],
               ["https://myaccount.google.com/signinoptions/twosv", "2-Step Verification"],
               ["https://console.cloud.google.com/projectcreate", "New Project"],
               ["https://console.cloud.google.com/auth/overview", "Google Auth Platform"],
               ["https://console.cloud.google.com/auth/clients/create", "Create OAuth client ID"]
             ]
             |> Enum.sort_by(fn [to, _] -> :binary.match(page, ~s(href="#{to}")) end)
  end

  test "the language picker: every language in its own words, the page's own picked — here and on the admin sign-in" do
    for {conn, path} <- [{linked(), "/admin/setup"}, {build_conn(), "/admin"}] do
      body =
        conn
        |> recycle()
        |> put_req_cookie("hoodride_lang", "es")
        |> get(path)
        |> html_response(200)

      assert body =~ ~r{<button type="button" id="admin-lang"[^>]*>Español</button>}
      [list] = Regex.run(~r{<div id="lang-list".*?</div>}s, body)

      assert list =~
               ~s(<button type="button" data-tag="es" lang="es" aria-current="true"><span dir="auto">Español</span></button>)

      assert list =~ ">日本語</span>"
      refute list =~ "en-XA"
      assert length(String.split(list, "<button")) - 1 == length(Hoodride.I18n.on()) - 1
      assert length(String.split(list, "aria-current")) == 2
    end

    # one language on: nothing to pick
    Application.put_env(:hoodride, :languages, ["en"])
    on_exit(fn -> Application.put_env(:hoodride, :languages, :all) end)
    refute build_conn() |> get("/admin") |> html_response(200) =~ "admin-lang"
  end

  test "anyone else: sent away, nothing asked", %{paths: paths} do
    assert build_conn() |> get("/admin/setup") |> redirected_to() == "/admin"

    # (an older link, replaced by a newer one)
    old = linked()
    Admin.new_claim_code()
    assert old |> get("/admin/setup") |> redirected_to() == "/admin"
    refute File.exists?(paths[:request])
  end

  test "setup over — the mark gone, or an admin there: closed even with a good link", %{
    paths: paths
  } do
    conn = linked()
    Repo.insert_all("admins", [%{identity: "google:g-1", inserted_at: 1}])
    assert conn |> get("/admin/setup") |> redirected_to() == "/admin"
    Repo.delete_all("admins")
    assert conn |> get("/admin/setup") |> html_response(200)
    File.rm!(paths[:open])
    assert conn |> get("/admin/setup") |> redirected_to() == "/admin"
    Application.delete_env(:hoodride, :setup)
    assert conn |> get("/admin/setup") |> redirected_to() == "/admin"
    # (and a later admin link goes to the panel's sign-in, as ever)
    assert redirected_to(linked()) == "/admin"
  end

  test "the keys: asked for in the helper's own form, then waited for, saved, never shown again",
       %{paths: paths} do
    conn = save(linked(), "  #{@id} ", @secret <> "\n")
    assert redirected_to(conn) == "/admin/setup?saving=1"
    assert File.read!(paths[:request]) == "keys\n#{@id}\n#{@secret}\n"
    assert File.ls!(Path.dirname(paths[:request])) |> Enum.sort() == ["open", "request"]

    # asked; taken, no answer yet; saved, and the app back with its keys
    assert conn |> get("/admin/setup?saving=1") |> html_response(200) =~ ~s(id="setup-wait")
    File.rm!(paths[:request])
    assert conn |> get("/admin/setup?saving=1") |> html_response(200) =~ ~s(id="setup-wait")
    File.write!(paths[:answer], "saved\n")
    keys(@id, @secret)

    for path <- ["/admin/setup?saving=1", "/admin/setup", "/admin/setup?change=1"] do
      body = conn |> get(path) |> html_response(200)
      refute body =~ ~s(id="setup-wait")
      refute body =~ @secret
    end

    body = conn |> get("/admin/setup") |> html_response(200)
    assert body =~ ~s(href="/auth/google?admin=1")
    assert body =~ ~s(href="/admin/setup?change=1")
  end

  test "keys that can't be right: which one is said, nothing asked", %{paths: paths} do
    for {id, secret, which} <- [
          {"me.example.com", @secret, "id"},
          {"", "", "id"},
          {@id <> "\nX=1", @secret, "id"},
          {@id, "short", "secret"},
          {@id, @secret <> "\nSECRET_KEY_BASE=x", "secret"},
          {@id, "a b c d e f g h i j k", "secret"}
        ] do
      conn = save(linked(), id, secret)
      assert redirected_to(conn) == "/admin/setup?change=1&wrong=" <> which

      assert conn |> get("/admin/setup?change=1&wrong=" <> which) |> html_response(200) =~
               "That isn"
    end

    assert Setup.keys(<<255>>, @secret) == {:error, "id"}
    assert Setup.keys(nil, %{}) == {:error, "id"}
    refute File.exists?(paths[:request])
  end

  test "the helper refused them, or couldn't save: said, the boxes back", %{paths: paths} do
    for word <- ["refused", "failed"] do
      File.write!(paths[:answer], word <> "\n")
      body = linked() |> get("/admin/setup?saving=1") |> html_response(200)
      assert body =~ ~s(name="secret")
      assert body =~ ~s(role="alert")
    end
  end

  test "the link to the screenshots: a heading the guide has, its pictures there" do
    body = linked() |> get("/admin/setup") |> html_response(200)
    assert body =~ "/blob/main/GOOGLE_SETUP.md#1-create-the-keys"

    guide = File.read!("GOOGLE_SETUP.md")
    assert guide =~ "\n## 1. Create the keys\n"
    pictures = Regex.scan(~r{\]\((docs/images/[^)]+)\)}, guide, capture: :all_but_first)
    assert length(pictures) == 14
    for [picture] <- pictures, do: assert(File.exists?(picture), picture)
  end

  # (review, 2026-12-30: an earlier answer's words hid which key was wrong)
  test "a wrong key typed after a refusal: that one is said", %{paths: paths} do
    for word <- ["refused", "failed"] do
      File.write!(paths[:answer], word <> "\n")
      body = linked() |> get("/admin/setup?change=1&wrong=id") |> html_response(200)
      assert body =~ "That isn&#39;t a Client ID."
    end
  end

  # (…a wrong secret ended on /admin, no way back to the keys)
  test "a sign-in that failed comes back to setup, where the keys can be typed again" do
    keys(@id, @secret)
    conn = get(linked(), "/admin?signin=failed")
    assert redirected_to(conn) == "/admin/setup?signin=failed"
    body = conn |> get("/admin/setup?signin=failed") |> html_response(200)
    assert body =~ "Sign-in didn&#39;t work"
    assert body =~ ~s(href="/admin/setup?change=1")
    # nothing of the address itself is shown
    refute conn |> get("/admin/setup?signin=<b>x") |> html_response(200) =~ "<b>x"
  end

  # (…and an hour-old link: a button to a sign-in that wasn't set up yet)
  test "the link too old, or none, while setup is open: said, with what to do" do
    conn = linked()
    Repo.update_all("admin_claims", set: [inserted_at: System.os_time(:second) - 3700])

    for conn <- [conn, build_conn()] do
      conn = get(conn, "/admin/setup")
      assert redirected_to(conn) == "/admin"
      body = conn |> get("/admin") |> html_response(200)
      assert body =~ "more than 60 minutes old"
      assert body =~ "Go back to your terminal and run the install line again."
      refute body =~ "/auth/google"
    end
  end

  test "the form needs the page's own token" do
    assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
      linked()
      |> recycle()
      # (ConnTest switches the check off; a real request has it on)
      |> put_private(:plug_skip_csrf_protection, false)
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> post("/admin/setup/keys", URI.encode_query(%{"id" => @id, "secret" => @secret}))
    end
  end

  test "the first admin's sign-in ends setup; a failed one doesn't", %{paths: paths} do
    {:ok, u} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-1", name: "Ann"})
    code = Admin.new_claim_code()

    open = fn code ->
      build_conn() |> init_test_session(%{admin_claim: code}) |> HoodrideWeb.AdminAuth.open(u)
    end

    assert {_, "link"} = open.("made-up")
    refute File.exists?(paths[:request])
    assert Setup.open?()

    assert {_, :ok} = open.(code)
    assert File.read!(paths[:request]) == "done\n"
    refute Setup.open?()
  end

  test "the link lasts an hour while setup is open, 15 minutes after", %{paths: paths} do
    code = Admin.new_claim_code()

    ago = fn s ->
      Repo.update_all("admin_claims", set: [inserted_at: System.os_time(:second) - s])
    end

    ago.(50 * 60)
    assert Admin.claim_pending?(code)
    ago.(61 * 60)
    refute Admin.claim_pending?(code)
    ago.(50 * 60)
    File.rm!(paths[:open])
    refute Admin.claim_pending?(code)
  end
end
