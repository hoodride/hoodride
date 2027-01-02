defmodule Hoodride.LinksTest do
  @moduledoc """
  Community links (admin batch 2, part 7 — owner, 2026-12-11;
  Hoodride.Links): the admin sets the install's own pages on Discord,
  WhatsApp, Telegram, Facebook, Instagram, X, TikTok, YouTube, Reddit and
  a website — each optional, https only, on that network's own address.
  Never set: Hood Ride's Discord at hoodride.app, none on any other
  server (config/runtime.exs). Shown where the
  Discord mark was: under the sign-in buttons and in the menu.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{Admin, Links, Repo}

  setup do
    Repo.delete_all("settings")
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)
    :ok
  end

  test "the ten, in order" do
    assert Enum.map(Links.networks(), & &1.key) ==
             ~w(discord whatsapp telegram facebook instagram x tiktok youtube reddit website)
  end

  test "never set: Hood Ride's Discord (config), as before" do
    assert Links.current() == [{"discord", "https://discord.gg/ehce7eGQFt"}]
  end

  # (owner, 2026-12-31) a new install showed Hood Ride's Discord as its own:
  # its people were sent there. Only hoodride.app starts with it
  test "on a server: hoodride.app starts with its Discord, any other address with none" do
    env = %{
      "PHX_HOST" => nil,
      "SECRET_KEY_BASE" => String.duplicate("k", 64),
      "DATABASE_PATH" => "/tmp/x.db"
    }

    before = Map.new(env, fn {k, _} -> {k, System.get_env(k)} end)
    on_exit(fn -> System.put_env(before) end)

    links = fn host ->
      System.put_env(%{env | "PHX_HOST" => host})

      Config.Reader.merge(
        Config.Reader.read!("config/config.exs", env: :prod),
        Config.Reader.read!("config/runtime.exs", env: :prod)
      )[:hoodride][:community_links]
    end

    assert links.("hoodride.app") == [{"discord", "https://discord.gg/ehce7eGQFt"}]

    for host <- ~w(rides.example.com example.com test.hoodride.app),
        do: assert(links.(host) == [], host)
  end

  test "saved: the ones filled in, in the list's order; empty ones gone; recorded" do
    assert Links.save(
             %{
               "youtube" => " https://www.youtube.com/@ourhood ",
               "discord" => "",
               "website" => "https://ourhood.example"
             },
             "google:a"
           ) == :ok

    assert Links.current() == [
             {"youtube", "https://www.youtube.com/@ourhood"},
             {"website", "https://ourhood.example"}
           ]

    assert [%{action: "setting", note: "links"} | _] = Admin.actions()
  end

  test "all cleared: none shown (not Hood Ride's Discord again)" do
    :ok = Links.save(%{"discord" => ""}, "google:a")
    assert Links.current() == []
  end

  test "refused, nothing saved: not https, another site than the network's, too long, odd characters" do
    for {k, v} <- [
          {"discord", "http://discord.gg/x"},
          {"instagram", "https://evil.example/instagram.com"},
          {"x", "https://x.com.evil.example/a"},
          {"website", "javascript:alert(1)"},
          {"website", "https://a.example/" <> String.duplicate("x", 300)},
          {"youtube", "https://youtube.com/\"><script>"},
          # (round 38) invisible or reordering characters (Unicode C)
          {"website", "https://example.com/\u202Ex"},
          {"reddit", "https://reddit.com/r/a\u200Bb"}
        ] do
      assert Links.save(%{k => v}, "google:a") == {:error, k}, "#{k}: #{v}"
    end

    assert Links.current() == [{"discord", "https://discord.gg/ehce7eGQFt"}]
  end

  # (round 51) an apostrophe is a URL's own character (RFC 3986's
  # sub-delims): "o'neill-garage" refused, and told "not a link to that
  # site" — a reason that wasn't it. Kept, and shown escaped
  test "a link with an apostrophe in its path: kept, shown escaped" do
    assert :ok =
             Links.save(
               %{
                 "website" => "https://example.com/o'neill-garage",
                 "reddit" => "https://www.reddit.com/r/joe's_town"
               },
               "google:a"
             )

    assert {"website", "https://example.com/o'neill-garage"} in Links.current()
    html = Links.html(20)
    assert html =~ "o&#39;neill-garage"
    refute html =~ "o'neill-garage"
  end

  test "each network's own addresses, subdomains too (www., m.)" do
    ok = [
      {"discord", "https://discord.com/invite/abc"},
      {"whatsapp", "https://chat.whatsapp.com/AbC"},
      {"whatsapp", "https://whatsapp.com/channel/0029"},
      {"telegram", "https://t.me/ourhood"},
      {"facebook", "https://m.facebook.com/groups/1"},
      {"instagram", "https://www.instagram.com/ourhood"},
      {"x", "https://twitter.com/ourhood"},
      {"tiktok", "https://www.tiktok.com/@ourhood"},
      {"youtube", "https://youtu.be/abc"},
      {"reddit", "https://www.reddit.com/r/ourhood"}
    ]

    for {k, v} <- ok, do: assert(Links.save(%{k => v}, "google:a") == :ok, "#{k}: #{v}")
  end

  # (review round 2) a host in capitals — as a phone's paste can give —
  # is the same site (host names ignore case)
  # (round 6) a slot in a link was filled in on the page
  test "a link with { }: refused" do
    assert {:error, _} = Links.save(%{"website" => "https://example.com/{brand}"}, "google:a")
  end

  test "a host in capital letters: the same site" do
    assert Links.save(
             %{"discord" => "https://Discord.gg/abc", "facebook" => "https://www.Facebook.com/x"},
             "google:a"
           ) ==
             :ok
  end

  test "the page's marks: each a link in a new tab, its icon, its name — escaped" do
    :ok = Links.save(%{"reddit" => "https://reddit.com/r/a?b=1&c=2"}, "google:a")
    html = Links.html(20)
    assert html =~ ~s(href="https://reddit.com/r/a?b=1&amp;c=2")
    assert html =~ ~s(target="_blank" rel="noopener")
    assert html =~ ~s(title="Reddit" aria-label="Reddit")
    assert html =~ ~s(<img src="social-reddit.svg" alt="" width="20" height="20" />)
    # (a brand's name is its own in every language: not translated)
    refute html =~ "data-t-attr"
  end

  # (round 38) "Website" isn't a brand: said in the page's language, as the
  # GitHub mark beside it (data-t-attr — HoodI18n.translatePage)
  test "the Website mark: its name translated with the page" do
    :ok = Links.save(%{"website" => "https://ourhood.example"}, "google:a")

    assert Links.html(20) =~
             ~s(title="Website" aria-label="Website" data-t-attr="title aria-label")
  end

  # (coverage audit, round 37)
  test "only spaces: left out, as empty; not text: refused, nothing saved" do
    assert Links.save(%{"discord" => "   ", "website" => "https://ourhood.example"}, "google:a") ==
             :ok

    assert Links.current() == [{"website", "https://ourhood.example"}]
    assert Links.save(%{"discord" => 42}, "google:a") == {:error, "discord"}
    assert Links.current() == [{"website", "https://ourhood.example"}]
  end
end
