defmodule HoodrideWeb.AdminBrandTest do
  # The admin's Look card (admin batch 2, part 8 — owner, 2026-12-11):
  # the app's name, its color (refused when unreadable), the logo and the
  # link preview's picture (drawn in the admin's browser at each size —
  # admin.js — and checked here by their bytes), the preview's line; each
  # back to the app's own. Admins only.
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Admin, Brand, BrandFiles, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("settings")
    Admin.forget_settings()
    File.rm_rf!(BrandFiles.dir())

    on_exit(fn ->
      Admin.forget_settings()
      File.rm_rf!(BrandFiles.dir())
    end)

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "g-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)
    Repo.insert_all("admins", [%{identity: "google:g-ann", inserted_at: System.os_time(:second)}])
    %{ann: Accounts.get_user(ann.id)}
  end

  defp admin_conn(u) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:" <> u.provider_id, now, now))

    init_test_session(build_conn(), session)
  end

  defp upload(bytes, name) do
    path = Path.join(System.tmp_dir!(), "hr-#{System.unique_integer([:positive])}-#{name}")
    File.write!(path, bytes)
    %Plug.Upload{path: path, filename: name, content_type: "image/png"}
  end

  # a PNG's signature and IHDR (what's checked), then padding
  defp png(w, h),
    do:
      <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, "IHDR", w::32, h::32, 8, 6, 0, 0, 0>> <>
        :binary.copy(<<0>>, 100)

  test "Home: the Look card — name, color, logo, the preview's picture and line", %{ann: ann} do
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)
    assert body =~ ~s(action="/admin/look/name")
    assert body =~ ~s(value="Hood Ride")
    assert body =~ ~s(action="/admin/look/accent")
    assert body =~ ~s(type="color")
    assert body =~ ~s(id="logo-file")
    assert body =~ ~s(id="preview-file")
    assert body =~ ~s(action="/admin/look/preview-line")
  end

  # (round 25) the uploads' time limit, from Limits (never a number in admin.js)
  test "the Look card carries the uploads' time limit", %{ann: ann} do
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)
    assert body =~ ~s(data-upload-ms="#{Hoodride.Limits.admin_upload_ms()}")
  end

  test "the name: saved; a bad one refused, told", %{ann: ann} do
    conn = ann |> admin_conn() |> post("/admin/look/name", %{"name" => "Southside Rides"})
    assert redirected_to(conn) == "/admin?saved=look"
    assert Brand.name() == "Southside Rides"
    conn = ann |> admin_conn() |> post("/admin/look/name", %{"name" => "x<b>"})
    assert redirected_to(conn) == "/admin?error=name"
  end

  test "the color: saved; unreadable refused, told why", %{ann: ann} do
    conn = ann |> admin_conn() |> post("/admin/look/accent", %{"accent" => "#66bb6a"})
    assert redirected_to(conn) == "/admin?saved=look"
    conn = ann |> admin_conn() |> post("/admin/look/accent", %{"accent" => "#0d1b4c"})
    assert redirected_to(conn) == "/admin?error=dark"
    body = conn |> recycle() |> get("/admin?error=dark") |> html_response(200)
    assert body =~ "Too dark to read on the app"
  end

  test "back to the app's own: name and color", %{ann: ann} do
    :ok = Brand.save_name("Other", "google:g-ann")
    conn = ann |> admin_conn() |> post("/admin/look/reset", %{"what" => "name"})
    assert redirected_to(conn) == "/admin?saved=look"
    assert Brand.name() == "Hood Ride"
  end

  test "the logo: its four sizes — kept; a missing size refused", %{ann: ann} do
    files = %{
      "i512" => upload(png(512, 512), "a.png"),
      "i192" => upload(png(192, 192), "b.png"),
      "i180" => upload(png(180, 180), "c.png"),
      "i32" => upload(png(32, 32), "d.png")
    }

    conn = ann |> admin_conn() |> post("/admin/look/logo", files)
    assert json_response(conn, 200) == %{"ok" => true}
    assert "/brand/icon-192.png?v=" <> _ = BrandFiles.icon(192)

    conn = ann |> admin_conn() |> post("/admin/look/logo", Map.delete(files, "i32"))
    assert json_response(conn, 422) == %{"error" => "logo"}
  end

  # a browser's own request: the body as it's sent, read by the app's parser
  # (the other tests hand over files already read)
  defp sent(u, path, parts) do
    body =
      for({name, file, bytes} <- parts, into: "") do
        file = if file, do: ~s(; filename="#{file}"\r\ncontent-type: image/png), else: ""

        ~s(--B\r\ncontent-disposition: form-data; name="#{name}"#{file}\r\n\r\n) <>
          bytes <> "\r\n"
      end <> "--B--\r\n"

    u
    |> admin_conn()
    |> put_req_header("content-type", "multipart/form-data; boundary=B")
    |> post(path, body)
  end

  # (plug 1.21.0, 2026-12-31) the files' limit and the words' are two: files
  # up to Limits.brand_upload_bytes, over all of them; words, kept in memory,
  # only a form's (Limits.admin_form_bytes) — even with no size declared
  test "uploads as a browser sends them: pictures to their limit, words to a form's", %{ann: ann} do
    fat = png(1200, 630) <> :binary.copy(<<0>>, 1_100_000)
    conn = sent(ann, "/admin/look/preview", [{"image", "p.png", fat}])
    assert json_response(conn, 200) == %{"ok" => true}
    assert BrandFiles.preview_bytes() == byte_size(fat)

    four = for s <- [512, 192, 180, 32], do: {"i#{s}", "#{s}.png", png(s, s)}
    assert ann |> sent("/admin/look/logo", four) |> json_response(200) == %{"ok" => true}

    max = Hoodride.Limits.brand_upload_bytes()
    half = :binary.copy(<<0>>, div(max, 2) + 1)
    words = String.duplicate("a", Hoodride.Limits.admin_form_bytes() + 1)

    for parts <- [
          [{"image", "p.png", :binary.copy(<<0>>, max + 1)}],
          # (all the files together, not each)
          [{"a", "a.png", half}, {"b", "b.png", half}],
          [{"kind", nil, words}, {"image", "p.png", png(1200, 630)}]
        ] do
      assert_error_sent(413, fn -> sent(ann, "/admin/look/preview", parts) end)
    end

    assert BrandFiles.preview_bytes() == byte_size(fat)
  end

  # (round 41) a real picture's request is far over the app's 64 KB for
  # its JSON: the endpoint's BodyGate refused it (413) before it reached
  # the upload — only near-blank pictures saved. The uploads have their own
  # limit (Limits.brand_upload_bytes); everywhere else keeps 64 KB
  test "a real-sized logo or preview upload reaches the upload; over its own limit, refused",
       %{ann: ann} do
    big = Integer.to_string(200_000)
    over = Integer.to_string(Hoodride.Limits.brand_upload_bytes() + 1)

    files = %{
      "i512" => upload(png(512, 512), "a.png"),
      "i192" => upload(png(192, 192), "b.png"),
      "i180" => upload(png(180, 180), "c.png"),
      "i32" => upload(png(32, 32), "d.png")
    }

    conn =
      ann
      |> admin_conn()
      |> put_req_header("content-length", big)
      |> post("/admin/look/logo", files)

    assert json_response(conn, 200) == %{"ok" => true}

    conn =
      ann
      |> admin_conn()
      |> put_req_header("content-length", big)
      |> post("/admin/look/preview", %{"image" => upload(png(1200, 630), "p.png")})

    assert json_response(conn, 200) == %{"ok" => true}

    for path <- ["/admin/look/logo", "/admin/look/preview"] do
      conn = ann |> admin_conn() |> put_req_header("content-length", over) |> post(path, files)
      assert conn.status == 413, path
    end

    # (any other address: the app's 64 KB, as before)
    conn =
      ann
      |> admin_conn()
      |> put_req_header("content-length", big)
      |> post("/admin/look/name", %{})

    assert conn.status == 413
  end

  # (round 10) the database refusing an upload's save: a JSON refusal the
  # page shows — a redirect, followed by fetch, read as "saved"
  test "the logo while the database refuses: refused as JSON, never a redirect", %{ann: ann} do
    Hoodride.Repo.query!(
      "CREATE TRIGGER refuse_set BEFORE INSERT ON settings BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    files = %{
      "i512" => upload(png(512, 512), "a.png"),
      "i192" => upload(png(192, 192), "b.png"),
      "i180" => upload(png(180, 180), "c.png"),
      "i32" => upload(png(32, 32), "d.png")
    }

    conn = ann |> admin_conn() |> post("/admin/look/logo", files)
    assert json_response(conn, 503) == %{"error" => "busy"}
    # (round 43: when to try again — 2 or 3 s, as every "busy")
    assert get_resp_header(conn, "retry-after") in [["2"], ["3"]]
    # (nothing changed: the app's own icons still — round 11)
    assert BrandFiles.icon(192) == "icon-192.png"
  end

  # (round 10) a setting and its record: both or neither — the setting saved,
  # its record refused, said "couldn't save"
  test "the color while the record is refused: nothing saved, told", %{ann: ann} do
    Hoodride.Repo.query!(
      "CREATE TRIGGER refuse_log BEFORE INSERT ON admin_actions BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    conn = ann |> admin_conn() |> post("/admin/look/accent", %{"accent" => "#66bb6a"})
    assert redirected_to(conn) == "/admin?error=failed"
    refute Hoodride.Brand.accent() == "#66bb6a"
  end

  # (round 40) the line: too long → "too long"; a short one with { } or a
  # control character → told to check it, never "too long"; nothing saved
  test "the preview line refused: too long, or a character it can't use — each told its own",
       %{ann: ann} do
    long = String.duplicate("a", Hoodride.Limits.preview_chars() + 1)
    conn = ann |> admin_conn() |> post("/admin/look/preview-line", %{"line" => long})
    assert redirected_to(conn) == "/admin?error=line"
    body = ann |> admin_conn() |> get("/admin?error=line") |> html_response(200)
    assert body =~ "That line is too long."

    for bad <- ["Rides {fast}", "Rides " <> <<7>> <> "fast"] do
      conn = ann |> admin_conn() |> post("/admin/look/preview-line", %{"line" => bad})
      assert redirected_to(conn) == "/admin?error=text", bad
    end

    body = ann |> admin_conn() |> get("/admin?error=text") |> html_response(200)
    assert body =~ "Couldn&#39;t use that text — check it and save again."
    refute body =~ "too long"
    assert Hoodride.Admin.setting("preview_line") == nil
  end

  test "the preview picture and line", %{ann: ann} do
    conn =
      ann
      |> admin_conn()
      |> post("/admin/look/preview", %{"image" => upload(png(1200, 630), "p.png")})

    assert json_response(conn, 200) == %{"ok" => true}
    assert BrandFiles.preview()

    conn =
      ann
      |> admin_conn()
      |> post("/admin/look/preview-line", %{"line" => "Neighbors driving neighbors"})

    assert redirected_to(conn) == "/admin?saved=look"

    home = build_conn() |> get("/") |> html_response(200)
    assert home =~ ~s(<meta property="og:description" content="Neighbors driving neighbors">)
    # (round 38: the shared link's picture is the admin's — in full, its
    # versioned address — untested till now)
    "/brand/preview.png?v=" <> _ = path = BrandFiles.preview()

    assert home =~
             ~s(<meta property="og:image" content="#{HoodrideWeb.Endpoint.url() <> path}">)
  end

  # (next batch, owner OK 2026-12-20: WhatsApp reportedly shows no picture
  # past ~300 KB — not official) the preview picture's size on the card;
  # past Limits.preview_target_bytes, said; the browser's quality steps
  # (admin.js) on its box
  test "the preview picture's size on the card; past the target, said", %{ann: ann} do
    target = Hoodride.Limits.preview_target_bytes()
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)
    refute body =~ ~s(id="preview-size")
    assert body =~ ~s(data-target="#{target}")
    assert body =~ ~s(data-min-quality="#{Hoodride.Limits.preview_min_quality()}")

    small = png(1200, 630) <> :binary.copy(<<0>>, 50_000)
    :ok = BrandFiles.save_preview(small, "google:g-ann")
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)
    kb = div(byte_size(small) + 1023, 1024)
    assert body =~ ~r/id="preview-size"[^>]*>#{kb} KB</
    refute body =~ ~s(id="preview-big")

    big = png(1200, 630) <> :binary.copy(<<0>>, target)
    :ok = BrandFiles.save_preview(big, "google:g-ann")
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)
    assert body =~ ~s(id="preview-big")
    assert body =~ "WhatsApp may show no picture."
  end

  describe "Legal pages (Hoodride.Legal)" do
    test "the card: who runs it, email, both countries (named in the admin's language), own pages — and the note",
         %{ann: ann} do
      body = ann |> admin_conn() |> get("/admin") |> html_response(200)
      assert body =~ ~s(action="/admin/legal")

      for f <- ~w(operator email country server_country privacy_url terms_url),
          do: assert(body =~ ~s(name="#{f}"))

      assert body =~ ~s(<option value="US" selected>United States</option>)
      assert body =~ "These pages are a template"
    end

    # (owner, 2026-12-31) a new install's Privacy Policy named Hood Ride and
    # its email: its people would write to someone else about their data.
    # Said on top of the panel, with the way to the card, until it's done
    test "Hood Ride's details still shown: said on top, until the admin's own are in", %{ann: ann} do
      home = fn -> ann |> admin_conn() |> get("/admin") |> html_response(200) end
      told? = fn -> home.() =~ ~s(id="legal-unset") end
      set = fn map -> :ok = Hoodride.Legal.save(map, "google:ann") end
      ours = %{"operator" => "Bob's Rides", "email" => "bob@example.com"}

      body = home.()
      [_, note] = Regex.run(~r{<div class="admin-note" id="legal-unset">(.*?)</div>}s, body)

      assert note =~
               "Your legal pages don&#39;t have your details yet. Add your name or your company&#39;s name, and a contact email."

      assert note =~ ~s(href="#legal-card")
      assert body =~ ~s(id="legal-card")
      # above every card
      assert :binary.match(body, "legal-unset") < :binary.match(body, "admin-card")

      # half of it: still Hood Ride's name, or its email
      set.(Map.delete(ours, "email"))
      assert told?.()
      set.(Map.delete(ours, "operator"))
      assert told?.()

      set.(ours)
      refute told?.()

      # pages of their own instead: both, not one
      own = %{"privacy_url" => "https://bob.example/privacy"}
      set.(own)
      assert told?.()
      set.(Map.put(own, "terms_url", "https://bob.example/terms"))
      refute told?.()

      # Hood Ride's own email typed in (the box shows it as its example):
      # still Hood Ride's
      set.(%{ours | "email" => "contact@hoodride.app"})
      assert told?.()

      # their own Privacy Policy, the Terms still the template: those show
      # the email only — a name would change nothing there
      set.(Map.put(own, "email", "bob@example.com"))
      refute told?.()
      refute File.read!("priv/static/terms.html") =~ "{operator}"

      # the app renamed: its name is the operator's, only the email is asked
      :ok = Hoodride.Brand.save_name("Southside Rides", "google:ann")
      set.(%{"email" => "bob@example.com"})
      refute told?.()
      set.(%{})
      assert told?.()

      # at hoodride.app they're true
      assert Hoodride.Legal.unset?("rides.example.com")
      refute Hoodride.Legal.unset?("hoodride.app")
    end

    # (round 41) "sorted by name" — by the language's own order (CLDR
    # collation), not by code point: Ägypten came after Zypern, every
    # French É… and Î… after Zimbabwe
    test "the country lists: in the language's own alphabetical order", %{ann: ann} do
      names = fn lang ->
        body =
          ann
          |> admin_conn()
          |> put_req_header("accept-language", lang)
          |> get("/admin")
          |> html_response(200)

        [select] = Regex.run(~r/<select name="country".*?<\/select>/s, body)
        Regex.scan(~r/<option value="[A-Z]{2}"[^>]*>([^<]+)</, select) |> Enum.map(&List.last/1)
      end

      de = names.("de")
      at = fn list, name -> Enum.find_index(list, &(&1 == name)) end
      assert at.(de, "Ägypten") < at.(de, "Albanien")
      assert at.(de, "Österreich") < at.(de, "Pakistan")
      assert List.last(de) =~ "Zypern"

      fr = names.("fr")
      assert at.(fr, "États-Unis") < at.(fr, "Éthiopie")
      assert at.(fr, "États-Unis") < at.(fr, "Fidji")
      assert at.(fr, "Égypte") < at.(fr, "Espagne")
      assert length(fr) == length(Hoodride.Legal.codes())

      # every language the app speaks: its OWN order in the file (round 42:
      # a missing one fell back to English unnoticed), every country once
      order = "priv/countries.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("order")

      for lang <- Hoodride.I18n.known() do
        assert Map.has_key?(order, lang), "#{lang}: run node assets/countries/make.mjs"

        assert Enum.sort(Hoodride.Legal.codes_in_order(lang)) == Enum.sort(Hoodride.Legal.codes()),
               lang
      end

      # (a language without its own: English's order)
      assert Hoodride.Legal.codes_in_order("xx") == order["en"]
    end

    # (review round 2) unset: the boxes empty, the default shown as a
    # placeholder — one Save no longer stores "Hood Ride" as the operator,
    # which then outlived a rename
    test "unset fields stay unset: saving the form as shown, then renaming — the new name", %{
      ann: ann
    } do
      body = ann |> admin_conn() |> get("/admin") |> html_response(200)
      [input] = Regex.run(~r/<input name="operator"[^>]*>/, body)
      assert input =~ ~s(value="")
      assert input =~ ~s(placeholder="Hood Ride")

      fields =
        for f <- ~w(operator email),
            into: %{},
            do: {f, Regex.run(~r/name="#{f}"[^>]*value="([^"]*)"/, body) |> List.last()}

      conn =
        ann
        |> admin_conn()
        |> post("/admin/legal", Map.merge(fields, %{"country" => "US", "server_country" => "US"}))

      assert redirected_to(conn) == "/admin?saved=legal"
      :ok = Brand.save_name("Southside Rides", "google:a")
      html = build_conn() |> get("/privacy") |> html_response(200)
      refute html =~ "Hood Ride"
    end

    test "saved: the Privacy Policy says so; a bad field refused, told which", %{ann: ann} do
      conn =
        ann
        |> admin_conn()
        |> post("/admin/legal", %{
          "operator" => "Southside Co-op",
          "email" => "hi@southside.example",
          "country" => "CA",
          "server_country" => "CA"
        })

      assert redirected_to(conn) == "/admin?saved=legal"

      assert build_conn() |> get("/privacy") |> html_response(200) =~
               "Run by: Southside Co-op (Canada)."

      conn = ann |> admin_conn() |> post("/admin/legal", %{"email" => "nope"})
      assert redirected_to(conn) == "/admin?error=legal&which=email"
    end

    # (round 40) the operator's own Privacy page: /privacy (every language)
    # only redirects there — the sitemap lists canonical pages only (Google:
    # "Build and submit a sitemap"), so not those; Terms still listed
    test "own Privacy page: the sitemap leaves /privacy out, in every language; Terms kept",
         %{ann: ann} do
      before = build_conn() |> get("/sitemap.xml") |> response(200)
      assert before =~ "/privacy</loc>"

      conn =
        ann
        |> admin_conn()
        |> post("/admin/legal", %{"privacy_url" => "https://southside.example/privacy"})

      assert redirected_to(conn) == "/admin?saved=legal"

      assert build_conn() |> get("/privacy") |> redirected_to() ==
               "https://southside.example/privacy"

      body = build_conn() |> get("/sitemap.xml") |> response(200)
      refute body =~ "/privacy</loc>"
      assert body =~ "/terms</loc>"
      assert body =~ "/ja/terms</loc>"

      # (round 41) her own Terms page too: both left out — the homes stay
      ann
      |> admin_conn()
      |> post("/admin/legal", %{
        "privacy_url" => "https://southside.example/privacy",
        "terms_url" => "https://southside.example/terms"
      })

      body = build_conn() |> get("/sitemap.xml") |> response(200)
      refute body =~ "/privacy</loc>"
      refute body =~ "/terms</loc>"
      assert body =~ "/ja</loc>"

      # cleared: ours again — listed again, in every language
      ann |> admin_conn() |> post("/admin/legal", %{"privacy_url" => "", "terms_url" => ""})
      assert build_conn() |> get("/sitemap.xml") |> response(200) == before
    end
  end

  # (round 40: the branches no test reached)
  describe "the other answers" do
    test "Back to the default: the color, the logo, the preview picture; an unknown one or none: nothing changed",
         %{ann: ann} do
      :ok = Brand.save_accent("#66bb6a", "google:a")

      :ok =
        BrandFiles.save_logo(
          %{512 => png(512, 512), 192 => png(192, 192), 180 => png(180, 180), 32 => png(32, 32)},
          "google:a"
        )

      :ok = BrandFiles.save_preview(png(1200, 630), "google:a")
      refute BrandFiles.icon(192) == "icon-192.png"
      assert BrandFiles.preview()

      for what <- ["bogus", nil] do
        params = if what, do: %{"what" => what}, else: %{}
        conn = ann |> admin_conn() |> post("/admin/look/reset", params)
        assert redirected_to(conn) == "/admin?saved=look"
      end

      assert Brand.accent() == "#66bb6a"
      refute BrandFiles.icon(192) == "icon-192.png"

      for what <- ["accent", "logo", "preview"] do
        conn = ann |> admin_conn() |> post("/admin/look/reset", %{"what" => what})
        assert redirected_to(conn) == "/admin?saved=look", what
      end

      refute Brand.accent() == "#66bb6a"
      assert BrandFiles.icon(192) == "icon-192.png"
      refute BrandFiles.preview()
    end

    test "a field that isn't text (a crafted form): refused, told — name, color, line", %{
      ann: ann
    } do
      for {path, field, error} <- [
            {"/admin/look/name", "name", "name"},
            {"/admin/look/accent", "accent", "color"},
            {"/admin/look/preview-line", "line", "line"}
          ] do
        conn = ann |> admin_conn() |> post(path, %{field => %{"x" => "1"}})
        assert redirected_to(conn) == "/admin?error=" <> error, path
        conn = ann |> admin_conn() |> post(path, %{})
        assert redirected_to(conn) == "/admin?error=" <> error, path
      end

      assert Brand.name() == "Hood Ride"
    end

    test "the preview picture refused (422) and while the database refuses (503 — never a redirect)",
         %{ann: ann} do
      conn =
        ann
        |> admin_conn()
        |> post("/admin/look/preview", %{"image" => upload(png(100, 100), "p.png")})

      assert json_response(conn, 422) == %{"error" => "preview"}
      conn = ann |> admin_conn() |> post("/admin/look/preview", %{})
      assert json_response(conn, 422) == %{"error" => "preview"}

      Hoodride.Repo.query!(
        "CREATE TRIGGER refuse_set BEFORE INSERT ON settings BEGIN SELECT RAISE(ABORT, 'busy'); END"
      )

      conn =
        ann
        |> admin_conn()
        |> post("/admin/look/preview", %{"image" => upload(png(1200, 630), "p.png")})

      assert json_response(conn, 503) == %{"error" => "busy"}
      refute BrandFiles.preview()
    end

    test "Legal while the database refuses: told — couldn't save", %{ann: ann} do
      Hoodride.Repo.query!(
        "CREATE TRIGGER refuse_set BEFORE INSERT ON settings BEGIN SELECT RAISE(ABORT, 'busy'); END"
      )

      conn = ann |> admin_conn() |> post("/admin/legal", %{"operator" => "Southside Co-op"})
      assert redirected_to(conn) == "/admin?error=failed"
    end
  end

  test "not an admin: none of it", %{ann: ann} do
    conn = init_test_session(build_conn(), Hoodride.TestHelpers.session_for(ann.id))
    assert conn |> post("/admin/look/name", %{"name" => "X"}) |> redirected_to() == "/admin"
    assert Brand.name() == "Hood Ride"
  end
end
