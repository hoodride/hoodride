defmodule Hoodride.Legal do
  @moduledoc """
  Who runs this install, for its Privacy Policy and Terms of Use (admin
  batch 2 — owner, 2026-12-11). The legal pages are TEMPLATES (the
  Discourse way: its company_name fills its default Terms and Privacy
  pages; Mastodon ships a default policy each server's admin may replace):
  what's about the software stays as written; what's about who runs it is
  the admin's — the operator's name (a person or a company), a contact
  email, their country, the servers' country — or the admin links pages of
  their own instead (Discourse's privacy_policy_url / tos_url).

  Never set: Hood Ride's own (Hood Ride, contact@hoodride.app, the United
  States) — the pages exactly as they were written.

  **Grammar, in 50 languages.** The name and the email fill slots that
  read the same in every language (the name kept in Latin letters, as the
  translations always did). A country inside a sentence takes a case in
  many languages (Finnish "Yhdysvalloista", Russian "из Соединённых
  Штатов"), so the two running-text sentences that name it are MARKED in
  each page (`<!--op-run-->`, `<!--op-servers-->`): shown as written while
  they're true; otherwise replaced by a neutral line from the catalog —
  "Run by: {operator} ({country})." — whose country stands alone, in its
  plain form (the footer's too: `<!--op-country-->`). Country names: the
  Unicode CLDR's, in each language (priv/countries.json —
  assets/countries/make.mjs).
  """
  alias Hoodride.{Admin, Brand, I18n}

  @default_operator "Hood Ride"
  @default_email "contact@hoodride.app"
  @default_country "US"

  @doc "The operator's name: the admin's, else the app's name."
  def operator do
    case Admin.setting("operator") do
      nil -> if Brand.name() == "Hood Ride", do: @default_operator, else: Brand.name()
      name -> name
    end
  end

  def email, do: Admin.setting("operator_email") || @default_email
  def country, do: Admin.setting("operator_country") || @default_country
  def server_country, do: Admin.setting("server_country") || @default_country

  @doc """
  Does this install (at `host`) still show Hood Ride's own name or email on
  its Privacy Policy or Terms (owner, 2026-12-31)? At hoodride.app they're
  true; elsewhere its people would write to someone else about their data.
  (The Terms show the email only, so the name matters on the Privacy Policy.)
  """
  def unset?(host) do
    host != Brand.qr_host() and
      (own_page("privacy") == nil or own_page("terms") == nil) and
      (email() == @default_email or
         (own_page("privacy") == nil and operator() == @default_operator))
  end

  @doc "The admin's own page for `name` (\"privacy\" | \"terms\"), or nil."
  def own_page("privacy"), do: Admin.setting("privacy_url")
  def own_page("terms"), do: Admin.setting("terms_url")
  def own_page(_), do: nil

  @doc "Every country code (ISO 3166-1), for the admin's list."
  def codes, do: countries()["codes"]

  @doc """
  Every country code in `lang`'s own alphabetical order of their names —
  the CLDR collation, made with the names (assets/countries/make.mjs): a
  sort here, by code point, put German's Ägypten after Zypern (round 41).
  A language without its own: English's.
  """
  def codes_in_order(lang) do
    order = countries()["order"]
    order[lang] || order["en"]
  end

  @doc "A country's name in `lang` (CLDR), else in English, else the code."
  def country_name(code, lang) do
    names = countries()["names"]
    get_in(names, [lang, code]) || get_in(names, ["en", code]) || code
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp countries do
    case :persistent_term.get({__MODULE__, :countries}, nil) do
      nil ->
        data =
          :hoodride
          |> Application.app_dir("priv/countries.json")
          |> File.read!()
          |> Jason.decode!()

        :persistent_term.put({__MODULE__, :countries}, data)
        data

      data ->
        data
    end
  end

  @doc """
  Saves the operator's details — `%{"operator", "email", "country",
  "server_country", "privacy_url", "terms_url"}` (blank: the default) → :ok
  or `{:error, field}` (nothing saved). Recorded.
  """
  def save(params, by) when is_map(params) and is_binary(by) do
    with {:ok, name} <- text(params["operator"], Hoodride.Limits.operator_chars(), :operator),
         {:ok, mail} <- email_of(params["email"]),
         {:ok, c} <- code(params["country"], :country),
         {:ok, sc} <- code(params["server_country"], :server_country),
         {:ok, pu} <- url(params["privacy_url"], :privacy_url),
         {:ok, tu} <- url(params["terms_url"], :terms_url) do
      # (whole or not at all — partway, the pages showed the new name with
      # the old country: round 9; the database refusing → {:error, :failed})
      {:ok, _} =
        Hoodride.Repo.transaction(fn ->
          for {k, v} <- [
                {"operator", name},
                {"operator_email", mail},
                {"operator_country", c},
                {"server_country", sc},
                {"privacy_url", pu},
                {"terms_url", tu}
              ] do
            if v, do: Admin.put_setting(k, v), else: Admin.delete_setting(k)
          end

          Admin.record!(by, "setting", nil, "legal")
        end)

      :ok
    end
  rescue
    e ->
      # (memory follows the database again — each write reloaded it)
      Admin.reload_settings()
      if Hoodride.Repo.down?(e), do: {:error, :failed}, else: reraise(e, __STACKTRACE__)
  end

  defp text(v, max, field) do
    v = if is_binary(v), do: v |> String.replace(~r/\s+/u, " ") |> String.trim(), else: nil

    cond do
      v in [nil, ""] -> {:ok, nil}
      # (and no { } — a slot in the name was filled in, "Acme {email}": round 4)
      String.length(v) > max or Regex.match?(~r/[\p{C}<>"`\\{}]/u, v) -> {:error, field}
      true -> {:ok, v}
    end
  end

  defp email_of(v) do
    v = if is_binary(v), do: String.trim(v), else: ""

    cond do
      v == "" ->
        {:ok, nil}

      # (no { } — a slot in it was filled in: round 6; nothing invisible or
      # reordering, Unicode C, as the name: round 38)
      # (an apostrophe in the name part — WHATWG's valid e-mail address,
      # o'brien@: round 51 — never in the domain)
      String.length(v) <= Hoodride.Limits.email_chars() and
        not Regex.match?(~r/\p{C}/u, v) and
          Regex.match?(~r/\A[^\s@<>"`\\{}]+@[^\s@<>"'`\\{}]+\.[^\s@<>"'`\\{}]+\z/u, v) ->
        {:ok, v}

      true ->
        {:error, :email}
    end
  end

  defp code(v, field) do
    cond do
      v in [nil, ""] -> {:ok, nil}
      is_binary(v) and v in codes() -> {:ok, v}
      true -> {:error, field}
    end
  end

  defp url(v, field) do
    v = if is_binary(v), do: String.trim(v), else: ""

    cond do
      v == "" ->
        {:ok, nil}

      # (an apostrophe: a URL's own character, RFC 3986 — round 51)
      String.length(v) <= Hoodride.Limits.legal_url_chars() and
        not String.match?(v, ~r/[\s\p{C}"<>`\\]/u) and
          match?(%URI{scheme: "https", host: h} when is_binary(h) and h != "", URI.parse(v)) ->
        {:ok, v}

      true ->
        {:error, field}
    end
  end

  @doc """
  A legal page (the file's template) filled for `lang`: the app's name,
  the operator, the email — each escaped — and the marked sentences as
  written while they're true, else the catalog's neutral lines.
  """
  def fill(html, lang) do
    operator = operator()
    country = country()
    server = server_country()
    defaults? = operator == @default_operator and country == @default_country

    html
    |> marked("op-run", defaults?, fn ->
      I18n.t(lang, "Run by: {operator} ({country}).")
      |> esc()
      |> String.replace("{operator}", Brand.bdi(esc(operator), lang))
      |> String.replace("{country}", esc(country_name(country, lang)))
      |> Kernel.<>(" ")
    end)
    # (as written it names Hood Ride: kept only while the app is still
    # called that — review round 1)
    |> marked("op-servers", server == @default_country and Brand.name() == "Hood Ride", fn ->
      I18n.t(lang, "The servers are in: {country}.")
      |> esc()
      |> String.replace("{country}", esc(country_name(server, lang)))
      |> Kernel.<>(" ")
    end)
    |> marked("op-country", country == @default_country, fn ->
      esc(country_name(country, lang))
    end)
    # (the operator — the app's name when none is saved — isolated on a
    # right-to-left page, as the name: round 65)
    |> slot("{operator}", esc(operator), lang)
    # (in a mailto: link, percent-encoded as RFC 6068 §2 says — help?desk@
    # opened a letter to "help": round 52; its text as written, escaped)
    |> String.replace("mailto:{email}", "mailto:" <> esc(mailto(email())))
    |> String.replace("{email}", esc(email()))
    # (a right-to-left page: the name isolated — W3C inline bidi: round 64)
    |> slot("{brand}", esc(Brand.name()), lang)
  end

  # RFC 6068 §2: each part of the address keeps the unreserved characters
  # and ! $ ' ( ) * + : — everything else percent-encoded: ? # % / [ ] and
  # & ; = (item 1's MUST), the comma (it parts two addresses: `to =
  # addr-spec *("," addr-spec)` — round 53) and any non-ASCII byte; the @
  # between the two parts kept
  defp mailto(email) do
    keep? = fn c -> URI.char_unreserved?(c) or c in ~c"!$'()*+:" end

    email
    |> String.split("@")
    |> Enum.map_join("@", &URI.encode(&1, keep?))
  end

  # a name's slot: in the <head> (the title, the description — no markup
  # there) the isolate characters; in the body <bdi> — where directions may
  # clash (W3C inline bidi; round 65)
  defp slot(html, key, text, lang) do
    case String.split(html, "</head>", parts: 2) do
      [head, body] ->
        String.replace(head, key, Brand.isolate(text, lang)) <>
          "</head>" <> String.replace(body, key, Brand.bdi(text, lang))

      [body] ->
        String.replace(body, key, Brand.bdi(text, lang))
    end
  end

  # a marked piece: as written (`keep?`), else `other.()` — the marks gone
  defp marked(html, mark, keep?, other) do
    Regex.replace(~r/<!--#{mark}-->(.*?)<!--\/#{mark}-->/s, html, fn _, written ->
      if keep?, do: written, else: other.()
    end)
  end

  defp esc(text), do: text |> Plug.HTML.html_escape() |> IO.iodata_to_binary()
end
