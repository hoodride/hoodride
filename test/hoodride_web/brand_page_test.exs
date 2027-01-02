defmodule HoodrideWeb.BrandPageTest do
  # The app's own name and color in its page (admin batch 2, part 8 —
  # Hoodride.Brand): the title, headings, top bar, link preview and the
  # page's meta (i18n.js fills every text's {brand}); the color as a
  # stylesheet by versioned address. Never set: exactly Hood Ride, yellow.
  use HoodrideWeb.ConnCase, async: false

  alias Hoodride.{Admin, Brand, Repo}

  setup do
    Repo.delete_all("settings")
    # (the pictures' bytes kept in memory: none from a test before — round 47)
    :ets.delete_all_objects(:brand_bytes)
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)
    :ok
  end

  defp page(path \\ "/"), do: build_conn() |> get(path) |> html_response(200)

  test "never set: Hood Ride everywhere it was, no slot or mark left" do
    html = page()
    assert html =~ "<title>Hood Ride</title>"
    assert html =~ ~s(<meta name="hoodride-brand" content="Hood Ride">)
    assert html =~ ~s(<meta property="og:title" content="Hood Ride">)
    refute html =~ "__HOODRIDE_"
    refute html =~ "{brand}"
    refute html =~ "{site}"
    # the desktop's line: this site's own address
    assert html =~ ~r{Go to <span data-t-slot="site">[^<]+</span> on your phone}
  end

  # (round 40) the desktop's QR code is a picture made once, for
  # hoodride.app: on any other address (a copy of the project, a renamed
  # install) it would send a phone to hoodride.app — a different service.
  # Hidden there, with its "scan this" line, and "or go to {site}" says
  # "Go to {site}": there's nothing before the "or" (2026-12-31)
  test "the desktop's QR code: only on hoodride.app, the address it was made for" do
    assert HoodrideWeb.PageController.qr_shown?("hoodride.app")
    refute HoodrideWeb.PageController.qr_shown?("rides.example.org")
    refute HoodrideWeb.PageController.qr_shown?("localhost")

    # (the tests' own address: localhost)
    html = page()
    assert html =~ ~s(<div class="desktop-scan" hidden>)
    assert html =~ ~s(src="qr-hoodride.svg?vsn=)
    assert html =~ ~s(<p class="desktop-line desktop-or" hidden data-t>or go to)
    assert html =~ ~s(<p class="desktop-line desktop-go" data-t>Go to)

    # (round 41) and at hoodride.app: shown — the page as made, untouched
    made =
      html
      |> String.replace(~s(<div class="desktop-scan" hidden>), ~s(<div class="desktop-scan">))
      |> String.replace(~s(desktop-or" hidden data-t>), ~s(desktop-or" data-t>))
      |> String.replace(~s(desktop-go" data-t>), ~s(desktop-go" hidden data-t>))

    assert HoodrideWeb.PageController.qr(made, "hoodride.app") == made
    # (the file itself, not one made from the page above: one line, not both)
    file = File.read!("priv/static/index.html")
    assert file =~ ~s(<div class="desktop-scan">)
    assert file =~ ~s(<p class="desktop-line desktop-or" data-t>or go to)
    assert file =~ ~s(<p class="desktop-line desktop-go" hidden data-t>Go to)
    assert HoodrideWeb.PageController.qr(made, "rides.example.org") == html
  end

  # (round 57) the install's logo: on the sign-in screen AND the Terms
  # screen after it — Hood Ride's car was left there, the very next screen
  test "a logo of its own: the sign-in and the Terms screen both show it" do
    # (a PNG's signature and IHDR — what BrandFiles checks — then padding)
    png = fn w, h ->
      <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, "IHDR", w::32, h::32, 8, 6, 0, 0, 0>> <>
        :binary.copy(<<0>>, 100)
    end

    File.rm_rf!(Hoodride.BrandFiles.dir())
    on_exit(fn -> File.rm_rf!(Hoodride.BrandFiles.dir()) end)

    icons = %{
      512 => png.(512, 512),
      192 => png.(192, 192),
      180 => png.(180, 180),
      32 => png.(32, 32)
    }

    :ok = Hoodride.BrandFiles.save_logo(icons, "google:a")
    html = page()
    [_, sign_in] = Regex.run(~r{<img class="brand-car" src="([^"]+)"}, html)
    [_, terms] = Regex.run(~r{<img class="terms-car" src="([^"]+)"}, html)
    assert sign_in =~ "/brand/"
    assert terms == sign_in
    # (round 59) the name unchanged, a logo of its own: the shared link's
    # picture is the logo (never the "Hood Ride" banner), square; the
    # admin pages' tab icon too
    [_, og] = Regex.run(~r/<meta property="og:image" content="([^"]*)">/, html)
    assert og =~ "/brand/icon-512.png?v="
    assert html =~ ~s(<meta name="twitter:card" content="summary">)
    admin = build_conn() |> get("/admin") |> html_response(200)
    assert admin =~ ~r/<link rel="icon" href="\/brand\/icon-32\.png\?v=[0-9a-f]{12}">/
  end

  # (round 58) the brand's color and logo everywhere they show: the 404's
  # button, the legal pages' links (dark — light keeps its readable gold,
  # as the admin panel: the color is checked against dark only), the admin
  # pages' tab icon (none: browsers asked /favicon.ico, the car)
  test "the 404's button, the legal pages' links and the admin tab icon follow the brand" do
    css = File.read!("priv/static/privacy.css")
    assert css =~ ~r/\.notfound \.home \{[^}]*background: var\(--accent\)/
    assert css =~ ~r/\.notfound \.home \{[^}]*color: var\(--accent-text/
    assert css =~ ~r/(^|
)a \{ color: var\(--link\); \}/
    # (round 59) in dark, the links ARE the install's color
    assert css =~ ~r/:root \{ color-scheme: dark light;[^}]*--link: var\(--accent\)/
    assert css =~ ~r/prefers-color-scheme: light\) \{ :root \{[^}]*--link: #8a6100/

    :ok = Brand.save_accent("#3b82f6", "google:a")

    for path <- ["/privacy", "/terms", "/ja/privacy"] do
      html = build_conn() |> get(path) |> html_response(200)
      # (round 59) the admin's color, read AFTER privacy.css (its own
      # --accent would win otherwise)
      assert html =~ ~s(href="/brand.css?c=3b82f6"), path
      [before, _] = String.split(html, "/brand.css?c=", parts: 2)
      assert before =~ "privacy.css", path
      assert html =~ ~r/<link rel="stylesheet" href="\/brand\.css\?c=[0-9a-f]{6}">/, path
    end

    nf = build_conn() |> get("/no-such-page") |> response(404)
    assert nf =~ "/brand.css?c="

    admin = build_conn() |> get("/admin") |> html_response(200)
    assert admin =~ ~r{<link rel="icon" href="/favicon\.ico[^"]*">}
  end

  # (round 58, owner: "their logo") a shared link: Hood Ride's banner (the
  # car and "Hood Ride" in big letters) only while the install is Hood
  # Ride's own; renamed or with a logo of its own and no preview picture —
  # the app's icon (its logo, else the plain car), square: its own size and
  # the square card
  test "the shared link's picture: the banner only for Hood Ride's own; else the logo, square" do
    meta = fn html, key ->
      [_, v] = Regex.run(~r/<meta (?:property|name)="#{key}" content="([^"]*)">/, html)
      v
    end

    html = page()
    assert meta.(html, "og:image") =~ "/og.png"
    assert meta.(html, "og:image:width") == "1200"
    assert meta.(html, "twitter:card") == "summary_large_image"

    :ok = Brand.save_name("Southside Rides", "google:a")
    html = page()
    # (round 59, owner: "plain car icons") the app's 512 icon has "HOOD
    # RIDE" in big letters under the car: a renamed install without a logo
    # gets the car alone — the shared link, the home-screen icons
    assert meta.(html, "og:image") =~ ~r{/icon-plain-512\.png}
    refute meta.(html, "og:image") =~ "og.png"
    assert html =~ ~r{<link rel="apple-touch-icon"[^>]*href="[^"]*icon-plain-180\.png}
    icons = Jason.decode!(build_conn() |> get("/manifest.json") |> response(200))["icons"]
    assert Enum.all?(icons, &(&1["src"] =~ "icon-plain-")), inspect(icons)

    # (round 60) each one really served: a PNG of its size, its address
    # versioned (off the served list, it was a bare name — a 404 no test saw)
    [_, touch] = Regex.run(~r{<link rel="apple-touch-icon"[^>]*href="([^"]+)"}, html)
    og = meta.(html, "og:image") |> URI.parse() |> then(&(&1.path <> "?" <> &1.query))

    # (a page-relative address — "icon-plain-180.png?vsn=" — as the browser
    # reads it from the site's root)
    touch = if String.starts_with?(touch, "/"), do: touch, else: "/" <> touch

    for {addr, size} <-
          [{og, 512}, {touch, 180}] ++
            Enum.map(
              icons,
              &{"/" <> String.trim_leading(&1["src"], "/"),
               String.to_integer(hd(String.split(&1["sizes"], "x")))}
            ) do
      assert addr =~ "?vsn=", addr
      conn = build_conn() |> get(addr)
      assert conn.status == 200, addr
      <<137, 80, 78, 71, 13, 10, 26, 10, _::32, "IHDR", w::32, h::32, _::binary>> = conn.resp_body
      assert {w, h} == {size, size}, addr
    end

    assert meta.(html, "og:image:width") == "512"
    assert meta.(html, "og:image:height") == "512"
    assert meta.(html, "twitter:card") == "summary"

    # (round 59) a preview picture set, its file gone (the database restored
    # without the brand folder): its address served Hood Ride's banner on a
    # renamed install — the logo instead, as if none was set
    :ok =
      Hoodride.Admin.save_setting(
        "preview_image",
        "png:0123456789ab",
        "google:a",
        "preview_image"
      )

    html = page()
    assert meta.(html, "og:image") =~ ~r{/icon-plain-512\.png}
    assert meta.(html, "twitter:card") == "summary"
  end

  # (rounds 64–65) the app's name where directions may clash — a
  # right-to-left page, or right-to-left letters in the name — isolated as
  # W3C's inline bidi says: markup where it can go (<bdi>: page content —
  # WebKit honoured it long before the isolate characters, bugs
  # 208712/130823), U+2068/U+2069 where it can't (the <title>, attributes).
  # "Go!" read "!Go" there. Latin names on left-to-right pages: untouched.
  # (meta tags stay plain: the app reads hoodride-brand and isolates in its
  # own fill; a shared link's og:/twitter: values are laid out by the app
  # showing them)
  defp bare?(html, name) do
    html
    |> then(&Regex.replace(~r/<meta [^>]*>/, &1, ""))
    |> String.replace("<bdi>" <> name <> "</bdi>", "")
    |> String.replace("\u2068" <> name <> "\u2069", "")
    |> String.contains?(name)
  end

  test "a right-to-left page: the title by characters, the page's slots in <bdi>; the meta plain; English untouched" do
    :ok = Brand.save_name("Go!", "google:a")
    ar = page("/ar")
    assert ar =~ "<title>\u2068Go!\u2069</title>"
    assert ar =~ "<h1><bdi>Go!</bdi></h1>"
    assert ar =~ ~s(<meta name="hoodride-brand" content="Go!">)
    en = page()
    assert en =~ "<title>Go!</title>"
    assert en =~ "<h1>Go!</h1>"
    refute en =~ "\u2068"
    refute en =~ "<bdi>Go!"
    ar_privacy = build_conn() |> get("/ar/privacy") |> html_response(200)
    assert ar_privacy =~ "\u2068Go!\u2069"
    assert ar_privacy =~ "<bdi>Go!</bdi>"
    en_privacy = build_conn() |> get("/privacy") |> html_response(200)
    refute en_privacy =~ "\u2068"
    refute en_privacy =~ "<bdi>Go!"
  end

  test "all four right-to-left languages, every page — the name and the operator never bare" do
    :ok = Brand.save_name("Go!", "google:a")

    for lang <- ~w(ar he fa ur), path <- ["/#{lang}", "/#{lang}/privacy", "/#{lang}/terms"] do
      html = build_conn() |> get(path) |> html_response(200)
      assert html =~ "<bdi>Go!</bdi>", path
      refute bare?(html, "Go!"), path
    end

    nf =
      build_conn()
      |> put_req_header("accept-language", "he")
      |> get("/no-such-page")
      |> response(404)

    refute bare?(nf, "Go!")

    # (a typed operator too)
    :ok = Hoodride.Legal.save(%{"operator" => "Acme, Inc."}, "google:a")
    ar = build_conn() |> get("/ar/privacy") |> html_response(200)
    assert ar =~ "<bdi>Acme, Inc.</bdi>"
    refute bare?(ar, "Acme, Inc.")
    refute build_conn() |> get("/privacy") |> html_response(200) =~ "<bdi>Acme"
  end

  # (round 65) the mirror: a name with right-to-left letters on a
  # left-to-right page — "רכב!" read "!רכב" in English
  test "a right-to-left name on an English page: isolated too" do
    name = "רכב!"
    :ok = Brand.save_name(name, "google:a")
    en = page()
    assert en =~ "<title>\u2068" <> name <> "\u2069</title>"
    assert en =~ "<h1><bdi>" <> name <> "</bdi></h1>"
    refute bare?(en, name)
    privacy = build_conn() |> get("/privacy") |> html_response(200)
    refute bare?(privacy, name)
    # (round 66) the 404's tab title: <title> shows tags as text (WHATWG
    # "escapable raw text") — the isolate characters there, <bdi> below
    nf = build_conn() |> get("/no-such-page") |> html_response(404)
    [_, title] = Regex.run(~r{<title[^>]*>(.*?)</title>}s, nf)
    refute title =~ "<", title
    assert title =~ "\u2068" <> name <> "\u2069", title
    refute bare?(nf, name)
  end

  # (round 65) every server fill: the "couldn't load" box (all the reader
  # sees when i18n.js didn't come), the admin tab's title, the admin's
  # "Couldn't reach" note
  test "the name filled by the server on a right-to-left page: isolated everywhere" do
    :ok = Brand.save_name("Go!", "google:a")
    ar = page("/ar")
    [_, box] = Regex.run(~r{<div id="load-fail"[^>]*>(.*?)</div>}s, ar)
    assert box =~ "<bdi>Go!</bdi>", box
    refute bare?(ar, "Go!")

    {:ok, adm} =
      Hoodride.Accounts.upsert_oauth_user(%{
        provider: "google",
        provider_id: "bp-adm",
        name: "Adm"
      })

    :ok = Hoodride.Accounts.agree_to_terms(adm.id)

    Hoodride.Repo.insert_all("admins", [
      %{identity: "google:bp-adm", inserted_at: System.os_time(:second)}
    ])

    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(adm.id)
      |> Map.put("admin_token", HoodrideWeb.AdminAuth.new_session("google:bp-adm", now, now))

    home =
      build_conn()
      |> init_test_session(session)
      |> put_req_header("accept-language", "ar")
      |> get("/admin")
      |> html_response(200)

    assert home =~ ~s(dir="rtl")
    [_, title] = Regex.run(~r{<title>(.*?)</title>}, home)
    assert title =~ "\u2068Go!\u2069", title
    [_, reach] = Regex.run(~r{id="logo-error"[^>]*data-reach="([^"]*)"}, home)
    assert reach =~ "\u2068Go!\u2069", reach
    assert home =~ ~s(<strong id="share-title" data-saved="Go!"><bdi>Go!</bdi></strong>)
  end

  test "a name of its own: in the title, the top bar, the preview, the meta — escaped" do
    :ok = Brand.save_name("Southside Rides", "google:a")
    html = page()
    assert html =~ "<title>Southside Rides</title>"
    assert html =~ ~s(<span class="topbar-title"><img class="car-icon" src="car.png)
    assert html =~ ~r{<span class="topbar-title">.*?Southside Rides</span>}s
    assert html =~ ~s(<meta property="og:site_name" content="Southside Rides">)
    assert html =~ ~s(<span data-t-slot="brand">Southside Rides</span> works on your phone)
    refute html =~ "Hood Ride</title>"
  end

  test "another language: the page's own sentences keep their {brand} for the browser's catalog; the marks are filled" do
    :ok = Brand.save_name("Southside Rides", "google:a")
    html = page("/es")
    assert html =~ "<title>Southside Rides</title>"
    # (the load-fail words are the server's: filled)
    assert html =~ ~r{<p class="load-fail-text">[^<{]*Southside Rides[^<{]*</p>}
  end

  test "the color: a stylesheet named for it, after the app's own — and what it says" do
    :ok = Brand.save_accent("#66bb6a", "google:a")
    html = page()
    # (the tag, its attributes in any order: round 46)
    [link] = Regex.run(~r{<link\b[^>]*\bhref="/brand\.css\?c=66bb6a"[^>]*>}, html)
    assert link =~ ~s(rel="stylesheet")
    {styles, _} = :binary.match(html, "styles.css")
    {brand, _} = :binary.match(html, "/brand.css")
    assert styles < brand

    conn = build_conn() |> get("/brand.css?c=66bb6a")
    assert response(conn, 200) =~ ":root{--accent:#66bb6a;--accent-text:#111111}"
    assert get_resp_header(conn, "cache-control") == ["public, max-age=31536000, immutable"]
  end

  # an address that isn't the current color's (an old page, a saved copy
  # after a change, anyone asking): answered, but never kept a year under
  # that address — Cloudflare's edge would hand the wrong color to
  # everyone (as the app's own files: Endpoint.stale_vsn; review round 1)
  test "brand.css: kept a year only under the current color's address" do
    :ok = Brand.save_accent("#66bb6a", "google:a")

    for old <- ["/brand.css?c=ffc107", "/brand.css", "/brand.css?c=66BB6A&x=1"] do
      conn = build_conn() |> get(old)
      assert response(conn, 200) =~ "--accent:#66bb6a"
      assert get_resp_header(conn, "cache-control") == ["no-cache"], old
    end
  end

  # a PNG's signature and IHDR — what's checked (as BrandFilesTest's)
  defp png(w),
    do:
      <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, "IHDR", w::32, w::32, 8, 6, 0, 0, 0>> <>
        :binary.copy(<<0>>, 100)

  test "the admin's pictures: kept a year only under the current version's address" do
    on_exit(fn -> File.rm_rf!(Hoodride.BrandFiles.dir()) end)
    icons = Map.new([512, 192, 180, 32], &{&1, png(&1)})
    :ok = Hoodride.BrandFiles.save_logo(icons, "google:a")
    "/brand/icon-192.png?v=" <> v = Hoodride.BrandFiles.icon(192)

    conn = build_conn() |> get("/brand/icon-192.png?v=" <> v)
    assert get_resp_header(conn, "cache-control") == ["public, max-age=31536000, immutable"]
    # (round 38) a picture's type alone — no "charset", which only text has
    assert get_resp_header(conn, "content-type") == ["image/png"]

    # (round 39) …a JPEG too: the admin's preview picture
    jpeg =
      <<0xFF, 0xD8, 0xFF, 0xC0, 0, 17, 8, 630::16, 1200::16, 3>> <>
        :binary.copy(<<0>>, 9) <> <<0xFF, 0xD9>>

    :ok = Hoodride.BrandFiles.save_preview(jpeg, "google:a")
    "/brand/preview.jpg?v=" <> pv = Hoodride.BrandFiles.preview()
    conn = build_conn() |> get("/brand/preview.jpg?v=" <> pv)
    assert conn.resp_body == jpeg
    assert get_resp_header(conn, "content-type") == ["image/jpeg"]

    for old <- ["/brand/icon-192.png?v=000000000000", "/brand/icon-192.png"] do
      conn = build_conn() |> get(old)
      assert conn.status == 200
      assert get_resp_header(conn, "cache-control") == ["no-cache"], old
    end
  end

  # (review round 2) the files under fixed names, the version only in the
  # setting: the database restored to an older version (db_copy restores
  # the database, not the pictures) — or a phone asking mid-save — got the
  # newer picture under the older address, kept a year. Each version's
  # bytes under its own address only.
  test "an address names its own picture: never another version's bytes kept a year" do
    on_exit(fn -> File.rm_rf!(Hoodride.BrandFiles.dir()) end)
    a = Map.new([512, 192, 180, 32], &{&1, png(&1)})
    b = Map.new([512, 192, 180, 32], &{&1, png(&1) <> "b"})
    :ok = Hoodride.BrandFiles.save_logo(a, "google:a")
    "/brand/icon-192.png?v=" <> va = Hoodride.BrandFiles.icon(192)
    :ok = Hoodride.BrandFiles.save_logo(b, "google:a")
    # (the database put back to before B)
    :ok = Hoodride.Admin.put_setting("logo", va)
    conn = build_conn() |> get("/brand/icon-192.png?v=" <> va)

    # (A's own file is kept — the one before: its address, its own bytes,
    # kept a year; never B's — round 6: no "if", it can fail)
    assert get_resp_header(conn, "cache-control") == ["public, max-age=31536000, immutable"]
    assert conn.resp_body == a[192]
  end

  # (round 45) an open address, no budget: every ask read the whole picture
  # (a 1200 × 630 preview: up to 3 MB) from disk — a made-up ?v= past
  # Cloudflare's cache each time. A version's bytes never change (its own
  # file name): read once, then served from memory
  test "a picture's bytes read from disk once, then served from memory" do
    on_exit(fn -> File.rm_rf!(Hoodride.BrandFiles.dir()) end)
    icons = Map.new([512, 192, 180, 32], &{&1, png(&1)})
    :ok = Hoodride.BrandFiles.save_logo(icons, "google:a")
    "/brand/icon-192.png?v=" <> v = Hoodride.BrandFiles.icon(192)
    {:exact, path} = Hoodride.BrandFiles.file_for("icon-192.png", v)

    assert (build_conn() |> get("/brand/icon-192.png?v=" <> v)).resp_body == icons[192]
    # (the file's bytes changed under it — never in use: a version's file is
    # written once; here, to see whether the disk is read again)
    File.write!(path, icons[192] <> "changed")

    for addr <- ["/brand/icon-192.png?v=" <> v, "/brand/icon-192.png?v=000000000001"],
        do: assert((build_conn() |> get(addr)).resp_body == icons[192], addr)

    # (round 46) a new version: its own bytes; the old one's entry dropped
    # once its file is gone — never more than what's on disk, plus the app's
    newer = Map.new([512, 192, 180, 32], &{&1, png(&1) <> "new"})
    :ok = Hoodride.BrandFiles.save_logo(newer, "google:a")
    "/brand/icon-192.png?v=" <> v2 = Hoodride.BrandFiles.icon(192)
    assert (build_conn() |> get("/brand/icon-192.png?v=" <> v2)).resp_body == newer[192]
    File.rm!(path)
    third = Map.new([512, 192, 180, 32], &{&1, png(&1) <> "third"})
    :ok = Hoodride.BrandFiles.save_logo(third, "google:a")
    "/brand/icon-192.png?v=" <> v3 = Hoodride.BrandFiles.icon(192)
    assert (build_conn() |> get("/brand/icon-192.png?v=" <> v3)).resp_body == third[192]
    kept = for {{"icon-192.png", p}, _} <- :ets.tab2list(:brand_bytes), do: p
    refute path in kept
    # (…and the one whose file is still there, kept: round 47)
    {:exact, path2} = Hoodride.BrandFiles.file_for("icon-192.png", v2)
    assert path2 in kept
    assert Enum.all?(kept, &File.regular?/1)

    # (the address of a version whose file is gone: never its old bytes from
    # memory — the current one, asked fresh)
    gone = build_conn() |> get("/brand/icon-192.png?v=" <> v)
    assert gone.resp_body == third[192]
    assert get_resp_header(gone, "cache-control") == ["no-cache"]
  end

  # (round 46) the app's own picture (a file gone): read once too
  test "the app's own stand-in picture: read once, then from memory" do
    :ok = Hoodride.Admin.put_setting("logo", "aaaaaaaaaaaa")
    on_exit(fn -> Hoodride.Admin.delete_setting("logo") end)
    # (the car alone — never "HOOD RIDE" lettered: round 59)
    own = Application.app_dir(:hoodride, "priv/static/icon-plain-192.png")
    assert (build_conn() |> get("/brand/icon-192.png?v=aaaaaaaaaaaa")).status == 200
    assert [{_, bytes}] = :ets.lookup(:brand_bytes, {"icon-192.png", own})
    assert bytes == File.read!(own)
  end

  # (review round 3) the setting names a picture whose file is gone (a
  # database restored without the brand folder): the app's own picture,
  # asked for fresh — never a 404 for every icon
  test "a picture whose file is gone: the app's own, not kept" do
    :ok = Hoodride.Admin.put_setting("logo", "aaaaaaaaaaaa")
    on_exit(fn -> Hoodride.Admin.delete_setting("logo") end)
    conn = build_conn() |> get("/brand/icon-192.png?v=aaaaaaaaaaaa")
    assert conn.status == 200

    assert conn.resp_body ==
             File.read!(Application.app_dir(:hoodride, "priv/static/icon-plain-192.png"))

    assert get_resp_header(conn, "cache-control") == ["no-cache"]
  end

  # (round 47) the sign-in screen marked when its language button shows
  # (more than one language on) — by the server: added by the app's script
  # once it ran, the screen moved down as it opened
  test "the sign-in screen marked has-lang by the server only when the language button shows" do
    assert page() =~ ~s(<section id="screen-login" class="screen active has-lang">)
    # (a language's own home page too — /ja: round 48)
    assert page("/ja") =~ ~s(<section id="screen-login" class="screen active has-lang">)

    Application.put_env(:hoodride, :languages, ["en"])
    on_exit(fn -> Application.put_env(:hoodride, :languages, :all) end)
    one = page()
    assert one =~ ~s(<section id="screen-login" class="screen active">)
    refute one =~ "has-lang"
  end

  test "the page not found: the name there too" do
    :ok = Brand.save_name("Southside Rides", "google:a")
    html = build_conn() |> get("/no-such-page/x") |> html_response(404)
    assert html =~ "Page not found — Southside Rides"
    assert html =~ "Go to Southside Rides"
  end

  # (owner OK 2026-12-11) the admin's logo on the page-not-found and the
  # legal pages too — the car and Hood Ride's tab icon were shown there
  test "the page not found and the legal pages: the admin's logo and tab icon" do
    on_exit(fn -> File.rm_rf!(Hoodride.BrandFiles.dir()) end)
    :ok = Hoodride.BrandFiles.save_logo(Map.new([512, 192, 180, 32], &{&1, png(&1)}), "google:a")
    logo = Hoodride.BrandFiles.icon(192)
    fav = Hoodride.BrandFiles.favicon()

    html = build_conn() |> get("/no-such-page/x") |> html_response(404)
    assert html =~ ~s(src="#{logo}")
    refute html =~ "/car.png"
    assert html =~ ~s(<link rel="icon" href="#{fav}")

    for page <- ["/privacy", "/terms", "/de/privacy"] do
      html = build_conn() |> get(page) |> html_response(200)
      assert html =~ ~s(<link rel="icon" href="#{fav}"), page
    end
  end

  test "no logo set: the legal page's tab icon is the app's own, from the root" do
    # (and the page not found: the car, from the root — what the logo test
    # checks is gone once a logo is set: round 24)
    nf = build_conn() |> get("/no-such-page/x") |> html_response(404)
    assert nf =~ ~r{src="/car\.png\?vsn=[0-9a-f]+"}
    html = build_conn() |> get("/de/privacy") |> html_response(200)
    assert html =~ ~r{<link rel="icon" href="/favicon\.ico\?vsn=[0-9a-f]+" />}
  end

  # (the admin's error-log download names the app as the admin named it)
  test "the error log's first line uses the app's name" do
    assert Hoodride.ErrorLog.read() =~ ~r/^Hood Ride error log/
    :ok = Brand.save_name("Southside Rides", "google:a")
    assert Hoodride.ErrorLog.read() =~ ~r/^Southside Rides error log/
  end
end
