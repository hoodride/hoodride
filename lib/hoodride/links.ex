defmodule Hoodride.Links do
  @moduledoc """
  Community links (admin batch 2 — owner, 2026-12-11): the install's own
  pages on Discord, WhatsApp, Telegram, Facebook, Instagram, X, TikTok,
  YouTube, Reddit and a website — set in the admin panel, each optional.
  Shown as small white marks where Hood Ride's Discord mark was: under the
  sign-in buttons and in the menu (HoodrideWeb.PageController fills them in
  at each request, from memory). GitHub's mark stays: "powered by Hood
  Ride" (the code is public), not the community's.

  Each address: https only, on that network's own site (or one of its
  subdomains — www., m.), at most Limits.link_chars characters, nothing that could break
  out of the link — anything else refused, nothing saved. Never set: Hood
  Ride's own Discord at hoodride.app, none on any other install
  (`config :hoodride, :community_links`; runtime.exs); all cleared: none.

  The marks: Discord's own white symbol (discord.com/branding); the others
  Simple Icons (CC0) in white, the website Fluent's globe (MIT) —
  priv/static/social-icons.LICENSE.txt. Their names are the brands' own, in every
  language — but "Website", not a brand: said in the page's language.
  """
  alias Hoodride.Admin

  @networks [
    %{
      key: "discord",
      name: "Discord",
      hosts: ~w(discord.gg discord.com),
      icon: "discord-symbol-white.svg",
      w: 26
    },
    %{
      key: "whatsapp",
      name: "WhatsApp",
      hosts: ~w(whatsapp.com wa.me),
      icon: "social-whatsapp.svg",
      w: 20
    },
    %{
      key: "telegram",
      name: "Telegram",
      hosts: ~w(t.me telegram.me),
      icon: "social-telegram.svg",
      w: 20
    },
    %{
      key: "facebook",
      name: "Facebook",
      hosts: ~w(facebook.com fb.com),
      icon: "social-facebook.svg",
      w: 20
    },
    %{
      key: "instagram",
      name: "Instagram",
      hosts: ~w(instagram.com),
      icon: "social-instagram.svg",
      w: 20
    },
    %{key: "x", name: "X", hosts: ~w(x.com twitter.com), icon: "social-x.svg", w: 20},
    %{key: "tiktok", name: "TikTok", hosts: ~w(tiktok.com), icon: "social-tiktok.svg", w: 20},
    %{
      key: "youtube",
      name: "YouTube",
      hosts: ~w(youtube.com youtu.be),
      icon: "social-youtube.svg",
      w: 20
    },
    %{key: "reddit", name: "Reddit", hosts: ~w(reddit.com), icon: "social-reddit.svg", w: 20},
    %{key: "website", name: "Website", hosts: :any, icon: "social-globe.svg", w: 20}
  ]

  @doc "The networks, in the order they're shown."
  def networks, do: @networks

  @doc "The links set now, in order: `[{key, url}]`."
  def current do
    case Admin.setting("links") do
      nil -> Application.get_env(:hoodride, :community_links, [])
      json -> decode(json)
    end
  end

  defp decode(json) do
    case Jason.decode(json) do
      {:ok, map} when is_map(map) ->
        for %{key: k} <- @networks, is_binary(map[k]), map[k] != "", do: {k, map[k]}

      _ ->
        []
    end
  end

  @doc """
  Saves the links (`%{key => url}`; empty: none), `by` an admin → :ok, or
  `{:error, key}` — the first address refused; nothing saved then.
  Recorded.
  """
  def save(params, by) when is_map(params) and is_binary(by) do
    checked =
      Enum.reduce_while(@networks, {:ok, %{}}, fn net, {:ok, acc} ->
        case params[net.key] do
          v when v in [nil, ""] ->
            {:cont, {:ok, acc}}

          v when is_binary(v) ->
            v = String.trim(v)

            cond do
              v == "" -> {:cont, {:ok, acc}}
              ok_url?(v, net.hosts) -> {:cont, {:ok, Map.put(acc, net.key, v)}}
              true -> {:halt, {:error, net.key}}
            end

          _ ->
            {:halt, {:error, net.key}}
        end
      end)

    with {:ok, map} <- checked do
      :ok = Admin.save_setting("links", Jason.encode!(map), by, "links")
      :ok
    end
  end

  # https, the network's own host (or a subdomain), short, and nothing
  # that could leave the attribute or the link (quotes, <, >, spaces)
  defp ok_url?(url, hosts) do
    with true <- String.length(url) <= Hoodride.Limits.link_chars(),
         # (no { } — a slot in a link was filled in on the page: round 6)
         # (nothing invisible or reordering either, Unicode C: round 38)
         # (an apostrophe is a URL's own character — RFC 3986's sub-delims —
         # kept, shown escaped: refused, "not a link to that site": round 51)
         false <- String.match?(url, ~r/[\s\p{C}"<>`\\{}]/u),
         %URI{scheme: "https", host: host} when is_binary(host) and host != "" <- URI.parse(url) do
      # (host names ignore case: "Discord.gg" is discord.gg — round 2)
      host = String.downcase(host)
      hosts == :any or Enum.any?(hosts, &(host == &1 or String.ends_with?(host, "." <> &1)))
    else
      _ -> false
    end
  end

  @doc """
  The marks for the page, `size` px tall: each a link in a new tab with its
  icon and the brand's name — every value escaped. `src`: the icon's
  address as the page gives it (its version stamp — PageController).
  """
  def html(size, src \\ & &1) do
    Enum.map_join(current(), fn {key, url} ->
      net = Enum.find(@networks, &(&1.key == key))
      w = round(net.w * size / 20)

      # (brands' names are their own; "Website" isn't one — said in the
      # page's language, as the GitHub mark beside it: round 38)
      t = if key == "website", do: ~s( data-t-attr="title aria-label"), else: ""

      ~s(<a class="source-link" href="#{e(url)}" target="_blank" rel="noopener" title="#{net.name}" aria-label="#{net.name}"#{t}>) <>
        ~s(<img src="#{e(src.(net.icon))}" alt="" width="#{w}" height="#{size}" /></a>)
    end)
  end

  defp e(text), do: text |> Plug.HTML.html_escape() |> IO.iodata_to_binary()
end
