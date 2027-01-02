defmodule Hoodride.I18n do
  @moduledoc """
  The languages Hood Ride can show (owner, 2026-11-04), and their catalogs.

  The translators work in gettext's `.po` files
  (`priv/gettext/<lang>/LC_MESSAGES/default.po`, from the list
  `default.pot` — Hoodride.I18n.Extract). `mix hoodride.i18n.build` turns
  each into one small script the page loads right after i18n.js, before
  the app: `priv/static/i18n-<lang>.js`, which loads the catalog
  (HoodI18n.load) and translates the page's marked words
  (HoodI18n.translatePage). English is the messages themselves: no file.

  `en-XA` is a made-up language (pseudo-localization: every letter
  accented, a third longer) made from the list itself — the check that no
  English is left and longer words fit (the languages journey). Switched
  on in tests only.

  A server has every one of them on, unless its `LANGUAGES` setting names
  some (on/0): so a new language goes into the list below only once its
  translation and its legal pages are reviewed.
  """

  # every language with a catalog, English first. A new one: its .po, then
  # its tag here (a test keeps the two the same)
  # (Apple's App Store list, one version of each language, plus Filipino
  # and Swahili — owner, 2026-11-04; Arabic, Hebrew, Urdu read right to
  # left: rtl/0)
  @known ~w(en es pt-BR fr it ca de nl sv da nb fi zh-Hans zh-Hant ja ko vi th id ms fil tr ru uk pl cs sk hr sl ro hu el sw hi bn mr te ta gu kn ml or pa ar he ur ht so am fa hmn en-XA)

  # the pseudo-language's catalog comes from the list, not a .po
  @pseudo "en-XA"

  @doc "Every language the code knows."
  def known, do: @known

  @doc "The pseudo-language (made from the list itself)."
  def pseudo, do: @pseudo

  @doc """
  The languages switched on (`config :hoodride, :languages` — the
  LANGUAGES setting), English always among them, in the code's order.
  """
  def on do
    case Application.get_env(:hoodride, :languages, ["en"]) do
      # (tests: every language the code knows)
      :all -> @known
      # (a server's default: config/runtime.exs)
      :translated -> @known -- [@pseudo]
      wanted -> Enum.filter(@known, &(&1 == "en" or &1 in wanted))
    end
  end

  # each language in its own words, for the legal pages' language links
  # (plain pages, no app code): the same names as the app's switch, which
  # gets them from the browser (HoodLang.name — test_js/langswitch.test.mjs
  # checks these match it)
  @names %{
    "en" => "English",
    "es" => "Español",
    "pt-BR" => "Português (Brasil)",
    "fr" => "Français",
    "it" => "Italiano",
    "ca" => "Català",
    "de" => "Deutsch",
    "nl" => "Nederlands",
    "sv" => "Svenska",
    "da" => "Dansk",
    "nb" => "Norsk bokmål",
    "fi" => "Suomi",
    "zh-Hans" => "简体中文",
    "zh-Hant" => "繁體中文",
    "ja" => "日本語",
    "ko" => "한국어",
    "vi" => "Tiếng Việt",
    "th" => "ไทย",
    "id" => "Bahasa Indonesia",
    "ms" => "Bahasa Melayu",
    "fil" => "Filipino",
    "tr" => "Türkçe",
    "ru" => "Русский",
    "uk" => "Українська",
    "pl" => "Polski",
    "cs" => "Čeština",
    "sk" => "Slovenčina",
    "hr" => "Hrvatski",
    "sl" => "Slovenščina",
    "ro" => "Română",
    "hu" => "Magyar",
    "el" => "Ελληνικά",
    "sw" => "Kiswahili",
    "hi" => "हिन्दी",
    "bn" => "বাংলা",
    "mr" => "मराठी",
    "te" => "తెలుగు",
    "ta" => "தமிழ்",
    "gu" => "ગુજરાતી",
    "kn" => "ಕನ್ನಡ",
    "ml" => "മലയാളം",
    "or" => "ଓଡ଼ିଆ",
    "pa" => "ਪੰਜਾਬੀ",
    "ar" => "العربية",
    "he" => "עברית",
    "ur" => "اردو",
    # Haitian Creole and Hmong aren't in CLDR (browsers show their English
    # names): their own names as Wikipedia lists them (MediaWiki Names.php:
    # "Kreyòl ayisyen") and as the language writes itself ("lus Hmoob")
    "ht" => "Kreyòl ayisyen",
    "so" => "Soomaali",
    "am" => "አማርኛ",
    "fa" => "فارسی",
    "hmn" => "Hmoob"
  }

  @doc "A language's name in its own words (the pseudo-language: its tag)."
  def name(lang), do: Map.get(@names, lang, lang)

  @doc """
  The languages that have their own addresses (/ja, /ja/privacy…) and are
  announced to search engines: those switched on, English aside (it lives
  at /), and never the pseudo-language (a test tool, not a language).
  """
  def addressed, do: Enum.reject(on(), &(&1 in ["en", @pseudo]))

  @rtl ~w(ar he ur fa)

  @doc "Whether a language reads right to left (the page then mirrors: dir=\"rtl\")."
  def rtl?(lang), do: lang in @rtl

  @doc "A language's script, as the page asks for it (none for English)."
  def script("en"), do: nil
  def script(lang), do: "i18n-#{lang}.js"

  # ----- catalogs: .po → the JSON i18n.js reads -----

  # CLDR's plural categories in gettext's msgstr[n] order, per language
  # (a .po's Plural-Forms numbers them; i18n.js picks by name, with
  # Intl.PluralRules). English and the pseudo-language: one, other
  # Spanish: "many" is exact millions ("1 000 000 de autos" — CLDR 42+)
  # (each language's forms for whole numbers, from Unicode CLDR as the
  # browser's Intl.PluralRules gives them; "many" in es/fr/it/pt/ca is
  # exact millions)
  @plural_categories %{
    "en-XA" => ~w(one other),
    "es" => ~w(one many other),
    "pt-BR" => ~w(one many other),
    "fr" => ~w(one many other),
    "it" => ~w(one many other),
    "ca" => ~w(one many other),
    "de" => ~w(one other),
    "nl" => ~w(one other),
    "sv" => ~w(one other),
    "da" => ~w(one other),
    "nb" => ~w(one other),
    "fi" => ~w(one other),
    "zh-Hans" => ~w(other),
    "zh-Hant" => ~w(other),
    "ja" => ~w(other),
    "ko" => ~w(other),
    "vi" => ~w(other),
    "th" => ~w(other),
    "id" => ~w(other),
    "ms" => ~w(other),
    "fil" => ~w(one other),
    "tr" => ~w(one other),
    "ru" => ~w(one few many),
    "uk" => ~w(one few many),
    "pl" => ~w(one few many),
    "cs" => ~w(one few other),
    "sk" => ~w(one few other),
    "hr" => ~w(one few other),
    "sl" => ~w(one two few other),
    "ro" => ~w(one few other),
    "hu" => ~w(one other),
    "el" => ~w(one other),
    "sw" => ~w(one other),
    "hi" => ~w(one other),
    "bn" => ~w(one other),
    "mr" => ~w(one other),
    "te" => ~w(one other),
    "ta" => ~w(one other),
    "gu" => ~w(one other),
    "kn" => ~w(one other),
    "ml" => ~w(one other),
    "or" => ~w(one other),
    "pa" => ~w(one other),
    "ar" => ~w(zero one two few many other),
    "he" => ~w(one two other),
    "ur" => ~w(one other),
    # the five US-community languages (owner, 2026-11-05: Haitian Creole,
    # Somali, Amharic, Persian, Hmong — the languages US cities and states
    # translate into that Hood Ride lacked). CLDR has Somali's, Amharic's
    # and Persian's; Haitian Creole and Hmong have no CLDR plural rules
    # (browsers fall back to another language's) — both use one form
    # whatever the number: "other" alone, so no fallback is ever asked
    "ht" => ~w(other),
    "so" => ~w(one other),
    "am" => ~w(one other),
    "fa" => ~w(one other),
    "hmn" => ~w(other)
  }

  @doc "A language's CLDR plural categories, in its translation file's order."
  def plural_categories(lang), do: Map.fetch!(@plural_categories, lang)

  @doc """
  The catalog i18n.js loads — `%{"lang" => lang, "messages" => %{key => text}}`
  — from a language's messages (Expo.Messages). Keys as i18n.js looks them
  up: context <> "\\u0004" <> msgid; singular <> "\\u0000" <> plural. Untranslated
  messages are left out (the English shows).
  """
  def catalog(lang, %Expo.Messages{messages: messages}) do
    categories = Map.fetch!(@plural_categories, lang)

    entries =
      for m <- messages, entry = entry(m, categories), entry != nil, into: %{}, do: entry

    %{"lang" => lang, "messages" => entries}
  end

  defp entry(%Expo.Message.Singular{msgctxt: ctx, msgid: id, msgstr: str}, _categories) do
    case text(str) do
      "" -> nil
      text -> {key(ctx, text(id)), text}
    end
  end

  defp entry(%Expo.Message.Plural{} = m, categories) do
    forms =
      for {cat, i} <- Enum.with_index(categories),
          text = text(Map.get(m.msgstr, i, [])),
          text != "",
          into: %{},
          do: {cat, text}

    if forms == %{},
      do: nil,
      else: {key(m.msgctxt, text(m.msgid) <> "\u0000" <> text(m.msgid_plural)), forms}
  end

  defp key(nil, id), do: id
  defp key(ctx, id), do: text(ctx) <> "\u0004" <> id

  defp text(iodata), do: IO.iodata_to_binary(iodata)

  @letters ~c"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
  @accented String.graphemes("áƀçðéƒĝĥíĵķĺɱñóþǫŕšţúṽŵẋýžÁƁÇÐÉƑĜĤÍĴĶĹṀÑÓÞǪŔŠŢÚṼŴẊÝŽ")
  @swap Map.new(Enum.zip(@letters, @accented))

  @doc """
  The made-up language's text for an English message: each letter
  accented, `{placeholders}` kept, a third longer — "⟦Ñééð á ŕíðé ~~~~⟧".
  """
  def pseudo_text(english) do
    swapped =
      ~r/(\{\w+\})/
      |> Regex.split(english, include_captures: true)
      |> Enum.map_join(fn part ->
        if part =~ ~r/^\{\w+\}$/,
          do: part,
          else: for(<<c::utf8 <- part>>, into: "", do: Map.get(@swap, c, <<c::utf8>>))
      end)

    "⟦#{swapped} #{String.duplicate("~", div(String.length(english) + 2, 3))}⟧"
  end

  @doc "The made-up language's messages: the list, every message given its pseudo text."
  def pseudo_messages(%Expo.Messages{} = pot) do
    messages =
      Enum.map(pot.messages, fn
        %Expo.Message.Singular{} = m ->
          %{m | msgstr: [pseudo_text(text(m.msgid))]}

        %Expo.Message.Plural{} = m ->
          %{
            m
            | msgstr: %{
                0 => [pseudo_text(text(m.msgid))],
                1 => [pseudo_text(text(m.msgid_plural))]
              }
          }
      end)

    %{pot | messages: messages}
  end

  @doc "The script for a catalog: load it, then translate the page's marked words."
  def script_source(%{"lang" => lang, "messages" => messages}) do
    # sorted: the file changes only when a translation does
    ordered =
      Jason.OrderedObject.new([
        {"lang", lang},
        {"messages", messages |> Enum.sort() |> Enum.map(&ordered/1) |> Jason.OrderedObject.new()}
      ])

    # (letters as they are; only the two line breaks JavaScript can't hold
    # in a string escaped)
    "// Made by `mix hoodride.i18n.build` from the translations; don't edit by hand.\n" <>
      "HoodI18n.load(" <>
      Jason.encode!(ordered, escape: :javascript_safe) <>
      ");\n" <>
      "HoodI18n.translatePage(document);\n"
  end

  defp ordered({key, forms}) when is_map(forms),
    do: {key, forms |> Enum.sort() |> Jason.OrderedObject.new()}

  defp ordered(pair), do: pair

  # ----- the server's own words -----

  @doc """
  A typed word compared the forgiving way (the app does the same,
  app.js plainWord): spaces around dropped, accents and dots dropped
  (decomposed, marks removed — "ȘTERGE" → "sterge", Turkish "SİL" → "sil"),
  lowercase, Turkish's dotless ı as i.
  """
  def typed_word(word) do
    word
    |> String.trim()
    |> :unicode.characters_to_nfd_binary()
    |> String.replace(~r/\p{M}/u, "")
    |> String.downcase()
    |> String.replace("ı", "i")
  end

  @doc """
  The words that confirm deleting an account, compared by typed_word/1: "delete" and its
  translation in every language the code knows (`tc("the word typed to
  delete the account", "DELETE")` — what each screen asks for).
  """
  def delete_words do
    key = "the word typed to delete the account\u0004DELETE"

    for lang <- @known, reduce: ["delete"] do
      words ->
        case messages(lang) do
          %{^key => word} when is_binary(word) and word != "" ->
            Enum.uniq([typed_word(word) | words])

          _ ->
            words
        end
    end
  end

  @doc """
  A counted message in `lang` — `tn(lang, "{count} person", "{count}
  people", n)`, as the app's HoodI18n.tn: the language's form for `n`
  (plural_category/2), `{count}` filled; English's by the number if none.
  """
  def tn(lang, one, many, n) when is_integer(n) and n >= 0 do
    text =
      case messages(lang) do
        %{(^one <> "\u0000" <> ^many) => forms} when is_map(forms) ->
          forms[plural_category(lang, n)] || forms["other"]

        _ ->
          nil
      end

    text = if is_binary(text) and text != "", do: text, else: if(n == 1, do: one, else: many)
    String.replace(text, "{count}", Integer.to_string(n))
  end

  @doc """
  Unicode CLDR's plural category for a whole number `n` in `lang` — the
  rules the browser's Intl.PluralRules applies (i18n.js), written out for
  whole numbers (checked against it: I18nPluralTest).
  """
  def plural_category(lang, n) when is_integer(n) and n >= 0 do
    m10 = rem(n, 10)
    m100 = rem(n, 100)

    case lang do
      l when l in ~w(zh-Hans zh-Hant ja ko vi th id ms ht hmn) ->
        "other"

      l when l in ~w(es it ca) ->
        cond do
          n == 1 -> "one"
          n != 0 and rem(n, 1_000_000) == 0 -> "many"
          true -> "other"
        end

      l when l in ~w(fr pt-BR) ->
        cond do
          n in [0, 1] -> "one"
          rem(n, 1_000_000) == 0 -> "many"
          true -> "other"
        end

      l when l in ~w(hi bn gu kn am fa pa) ->
        if n in [0, 1], do: "one", else: "other"

      "fil" ->
        if n in [1, 2, 3] or m10 not in [4, 6, 9], do: "one", else: "other"

      l when l in ~w(ru uk) ->
        cond do
          m10 == 1 and m100 != 11 -> "one"
          m10 in 2..4 and m100 not in 12..14 -> "few"
          true -> "many"
        end

      "pl" ->
        cond do
          n == 1 -> "one"
          m10 in 2..4 and m100 not in 12..14 -> "few"
          true -> "many"
        end

      l when l in ~w(cs sk) ->
        cond do
          n == 1 -> "one"
          n in 2..4 -> "few"
          true -> "other"
        end

      "hr" ->
        cond do
          m10 == 1 and m100 != 11 -> "one"
          m10 in 2..4 and m100 not in 12..14 -> "few"
          true -> "other"
        end

      "sl" ->
        case m100 do
          1 -> "one"
          2 -> "two"
          x when x in 3..4 -> "few"
          _ -> "other"
        end

      "ro" ->
        cond do
          n == 1 -> "one"
          n == 0 or m100 in 1..19 -> "few"
          true -> "other"
        end

      "ar" ->
        cond do
          n == 0 -> "zero"
          n == 1 -> "one"
          n == 2 -> "two"
          m100 in 3..10 -> "few"
          m100 in 11..99 -> "many"
          true -> "other"
        end

      "he" ->
        case n do
          1 -> "one"
          2 -> "two"
          _ -> "other"
        end

      _ ->
        if n == 1, do: "one", else: "other"
    end
  end

  @doc """
  The server's own message in `lang` (`t(lang, "…")`, collected like the
  app's): from that language's script, read once; English if none.
  """
  def t(lang, msgid) do
    case messages(lang) do
      %{^msgid => text} when is_binary(text) and text != "" -> text
      _ -> msgid
    end
  end

  @doc """
  A short message as it's shown on its own ("Approved", "No reports
  waiting"): without the period its text ends in — Material's writing guide:
  no period where none is needed (owner, 2026-12-31). The text itself keeps
  it: "Approved" alone is already a list's heading, in 40 languages another
  word (Spanish "Aprobados" / "Aprobado."). The marks: Latin, Chinese and
  Japanese, Hindi and its neighbors, Amharic, Urdu. app.js has the same.
  """
  def short(text), do: String.replace(text, ~r/\s*[.。।።۔]$/u, "")

  @doc """
  The server's message with a context (`tc(lang, "people filter",
  "Approved")`, as the app's HoodI18n.tc — gettext's msgctxt): the same
  English word for another idea, translated on its own (review round N6).
  """
  def tc(lang, context, msgid) do
    key = context <> "\u0004" <> msgid

    case messages(lang) do
      %{^key => text} when is_binary(text) and text != "" -> text
      _ -> msgid
    end
  end

  defp messages("en"), do: %{}

  defp messages(lang) do
    case :persistent_term.get({__MODULE__, lang}, nil) do
      nil ->
        found = read_messages(lang)
        :persistent_term.put({__MODULE__, lang}, found)
        found

      found ->
        found
    end
  end

  # Reviewed (2026-11-04): `lang` is one of @known (callers pick it with
  # HoodrideWeb.Lang, from on/0) — never a name from a request as written
  # sobelow_skip ["Traversal.FileModule"]
  defp read_messages(lang) do
    with true <- lang in @known,
         path = Application.app_dir(:hoodride, Path.join("priv/static", script(lang))),
         {:ok, source} <- File.read(path),
         [_, json] <- Regex.run(~r/^HoodI18n\.load\((.*)\);$/m, source),
         {:ok, %{"messages" => messages}} <- Jason.decode(json) do
      messages
    else
      _ -> %{}
    end
  end
end
