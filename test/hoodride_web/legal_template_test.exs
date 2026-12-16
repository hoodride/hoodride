defmodule HoodrideWeb.LegalTemplateTest do
  # The legal pages as templates (admin batch 2, part 8 — owner,
  # 2026-12-11; Hoodride.Legal): never set, exactly as written (checked once
  # against every page as served before — all 102 byte for byte, and here
  # by the pieces); the operator's details filled in, every language's two
  # country sentences swapped for neutral lines that need no grammatical
  # case; escaped; or the operator's own pages instead.
  use HoodrideWeb.ConnCase, async: false

  alias Hoodride.{Admin, Brand, Legal, Repo}

  setup do
    Repo.delete_all("settings")
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)
    :ok
  end

  defp page(path), do: build_conn() |> get(path) |> html_response(200)

  test "the files are templates: no Hood Ride, no contact address, the marks there — in all 102" do
    for f <- Path.wildcard("priv/static/{privacy,terms}*.html") do
      s = File.read!(f)
      # (outside the marked sentences, which keep their words as written)
      outside = Regex.replace(~r/<!--(op-\w+)-->.*?<!--\/\1-->/s, s, "")
      refute outside =~ "Hood Ride", f
      refute s =~ "contact@hoodride.app", f

      if String.contains?(f, "privacy") do
        for m <- ~w(op-run op-servers op-country), do: assert(s =~ "<!--#{m}-->", "#{f}: #{m}")
        assert length(String.split(s, "{operator}")) == 3, f
      end
    end
  end

  test "never set: Hood Ride's own, as written — no mark or slot left" do
    for path <- ["/privacy", "/terms", "/fi/privacy", "/ja/privacy", "/ar/terms"] do
      html = page(path)
      refute html =~ ~r/\{(brand|operator|email)\}|<!--\/?op-/, path
    end

    en = page("/privacy")
    assert en =~ "Hood Ride is run in the United States."
    assert en =~ "Hood Ride's servers are in the United States."

    assert en =~
             ~s(<p>Hood Ride · United States · <a href="mailto:contact@hoodride.app">contact@hoodride.app</a></p>)

    # Finnish keeps its own grammar
    assert page("/fi/privacy") =~ "Hood Ridea ylläpidetään Yhdysvalloista käsin."
  end

  # renamed, nothing else set (the servers' country left as the default):
  # "Hood Ride's servers are in…" was kept as written (review round 1)
  test "only renamed: Hood Ride named nowhere, in any language" do
    :ok = Brand.save_name("Southside Rides", "google:a")

    for path <- ["/privacy", "/terms", "/de/privacy", "/fi/privacy", "/ja/privacy"] do
      html = page(path)
      refute html =~ "Hood Ride", path
      refute html =~ ~r/\{(brand|operator|email)\}|<!--\/?op-/, path
    end

    assert page("/privacy") =~ "The servers are in: United States."
  end

  test "another operator: their name, email, countries — neutral lines, plain country names, every language" do
    :ok = Brand.save_name("Southside Rides", "google:a")

    :ok =
      Legal.save(
        %{
          "operator" => "Southside Co-op",
          "email" => "hi@southside.example",
          "country" => "FI",
          "server_country" => "DE"
        },
        "google:a"
      )

    en = page("/privacy")
    assert en =~ "Run by: Southside Co-op (Finland)."
    assert en =~ "The servers are in: Germany."

    assert en =~
             ~s(<p>Southside Co-op · Finland · <a href="mailto:hi@southside.example">hi@southside.example</a></p>)

    assert en =~ "<strong>Who's responsible:</strong> Southside Co-op,"
    refute en =~ "United States"
    refute en =~ "Hood Ride"

    fi = page("/fi/privacy")
    refute fi =~ "Yhdysvalloista"
    assert fi =~ "Southside Co-op · Suomi ·"

    assert page("/terms") =~ "hi@southside.example"
  end

  test "escaped: an operator name can't become markup" do
    :ok = Legal.save(%{"operator" => "A & B"}, "google:a")
    assert page("/privacy") =~ "A &amp; B ·"
  end

  test "refused, nothing saved: markup in the name, a bad email, a made-up country, a non-https page" do
    for {k, v} <- [
          {"operator", "<b>x</b>"},
          # (round 4: a slot in the name was filled in — "Acme {email}")
          {"operator", "Acme {email}"},
          {"email", "hi{brand}@x.example"},
          {"email", "not an email"},
          {"country", "XX"},
          {"server_country", "usa"},
          {"privacy_url", "http://x.example/p"},
          {"terms_url", "javascript:alert(1)"},
          # (round 38) invisible or reordering characters (Unicode C) — as
          # the name refuses: a right-to-left override showed the address
          # reversed on every legal page; a zero-width space hid in it
          {"email", "abc\u202E@example.com"},
          {"email", "a\u200Bb@example.com"},
          {"privacy_url", "https://x.example/\u202Ep"},
          {"terms_url", "https://x.example/\u200Bt"}
        ] do
      assert {:error, _} = Legal.save(%{k => v}, "google:a"), "#{k}: #{v}"
    end

    assert Legal.operator() == "Hood Ride"
  end

  # (round 9) the database refusing partway: nothing saved — never the new
  # name with the old country on the pages
  test "saved whole or not at all" do
    Hoodride.Repo.query!(
      "CREATE TRIGGER refuse_country BEFORE INSERT ON settings WHEN NEW.key = 'operator_country' " <>
        "BEGIN SELECT RAISE(ABORT, 'busy'); END"
    )

    assert Legal.save(
             %{
               "operator" => "Southside Co-op",
               "email" => "hi@southside.example",
               "country" => "FI"
             },
             "google:a"
           ) ==
             {:error, :failed}

    assert Legal.operator() == "Hood Ride"
    assert Hoodride.Admin.setting("operator") == nil
  end

  test "the operator's own pages instead" do
    :ok = Legal.save(%{"privacy_url" => "https://southside.example/privacy"}, "google:a")
    conn = build_conn() |> get("/privacy")
    assert redirected_to(conn) == "https://southside.example/privacy"

    assert build_conn() |> get("/es/privacy") |> redirected_to() ==
             "https://southside.example/privacy"

    # the Terms: still ours
    assert build_conn() |> get("/terms") |> html_response(200)
  end

  # (coverage audit, round 37) Hoodride.Limits' lengths: at the limit kept,
  # one over refused
  test "the email and pages: at their length limit kept, one over refused" do
    at = fn n, tail -> String.duplicate("a", n - String.length(tail)) <> tail end
    email_n = Hoodride.Limits.email_chars()
    url_n = Hoodride.Limits.legal_url_chars()
    assert :ok = Legal.save(%{"email" => at.(email_n, "@x.example")}, "google:a")
    assert {:error, _} = Legal.save(%{"email" => at.(email_n + 1, "@x.example")}, "google:a")

    assert :ok =
             Legal.save(
               %{"privacy_url" => "https://x.example/" <> String.duplicate("p", url_n - 18)},
               "google:a"
             )

    assert {:error, _} =
             Legal.save(
               %{"privacy_url" => "https://x.example/" <> String.duplicate("p", url_n - 17)},
               "google:a"
             )
  end

  # (round 51) an apostrophe is an email's and a URL's own character
  # (WHATWG's valid e-mail address; RFC 3986): o'brien@ refused, though
  # the browser's own email box took it — never saved
  test "an apostrophe: in an email's name and in a page's address, kept" do
    assert :ok =
             Legal.save(
               %{
                 "email" => "o'brien@example.com",
                 "privacy_url" => "https://example.com/o'brien/privacy"
               },
               "google:a"
             )

    assert Legal.email() == "o'brien@example.com"
    assert Legal.own_page("privacy") == "https://example.com/o'brien/privacy"
    # (never in the domain — not a host's character)
    assert {:error, _} = Legal.save(%{"email" => "a@exa'mple.com"}, "google:a")
  end

  # (round 52) the email in a mailto: link — RFC 6068 §2: ? # % / [ ] (and
  # & ; = — and the comma between addresses: round 53) percent-encoded there. help?desk@ opened a letter to "help"; the
  # text shown as it is, escaped. An apostrophe, as allowed: RFC 6068
  test "the email's link: what RFC 6068 says to, percent-encoded; its text as written" do
    :ok = Legal.save(%{"email" => "help?desk#1%&o'b@example.com"}, "google:a")
    html = build_conn() |> get("/privacy") |> html_response(200)
    assert html =~ ~s(href="mailto:help%3Fdesk%231%25%26o&#39;b@example.com")
    assert html =~ ">help?desk#1%&amp;o&#39;b@example.com</a>"
    refute html =~ "mailto:help?"
    terms = build_conn() |> get("/terms") |> html_response(200)
    assert terms =~ ~s(href="mailto:help%3Fdesk%231%25%26o&#39;b@example.com")
    # (round 53) a comma parts two addresses in a mailto: (RFC 6068's
    # `to = addr-spec *("," addr-spec)`) and ; must be encoded too (§2):
    # billing,support@ wrote to "billing" and "support@…"
    :ok = Legal.save(%{"email" => "billing,sup;port=x@example.com"}, "google:a")
    html = build_conn() |> get("/privacy") |> html_response(200)
    assert html =~ ~s(href="mailto:billing%2Csup%3Bport%3Dx@example.com")
  end
end
