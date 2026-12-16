defmodule Hoodride.I18nPluralTest do
  # The server's own counted words — "Reported by 3 people" — in each
  # language's forms (round 37: one fixed text was wrong in Russian, Polish,
  # Arabic…). Its rules are Unicode CLDR's, checked here against the
  # browser engine's own (Node's Intl.PluralRules — what the app's i18n.js
  # uses) for every language and many numbers.
  use ExUnit.Case, async: true

  alias Hoodride.I18n

  @numbers Enum.to_list(0..250) ++
             [1000, 1001, 1002, 1011, 1021, 100_000, 1_000_000, 2_000_000, 1_000_001]

  test "each language's form for a number: as CLDR's (the browser's own)" do
    langs = Enum.reject(I18n.known(), &(&1 in ["ht", "hmn"]))

    script = """
    const langs = #{Jason.encode!(langs)}, ns = #{Jason.encode!(@numbers)};
    const out = {};
    for (const l of langs) out[l] = ns.map((n) => new Intl.PluralRules(l === "en-XA" ? "en" : l).select(n));
    process.stdout.write(JSON.stringify(out));
    """

    {json, 0} = System.cmd("node", ["-e", script])
    expected = Jason.decode!(json)

    for lang <- langs, {n, want} <- Enum.zip(@numbers, expected[lang]) do
      assert I18n.plural_category(lang, n) == want, "#{lang} #{n}: #{want}"
    end
  end

  test "Haitian Creole and Hmong: one form whatever the number (no CLDR rules)" do
    for lang <- ["ht", "hmn"],
        n <- [0, 1, 2, 5, 21],
        do: assert(I18n.plural_category(lang, n) == "other")
  end

  test "every category a language's rules give is one its translations have" do
    for lang <- I18n.known() -- ["en"],
        n <- @numbers,
        do: assert(I18n.plural_category(lang, n) in I18n.plural_categories(lang), "#{lang} #{n}")
  end

  test "tn: English by the number; {count} filled" do
    assert I18n.tn("en", "{count} person", "{count} people", 1) == "1 person"
    assert I18n.tn("en", "{count} person", "{count} people", 3) == "3 people"
  end

  # the admin's "Reported by…" in a language with more forms: the right one
  test "tn: Russian's three forms, Arabic's two, from the translations" do
    one = "Reported by {count} person"
    many = "Reported by {count} people"
    assert I18n.tn("ru", one, many, 21) == "Пожаловался 21 человек"
    assert I18n.tn("ru", one, many, 2) == "Пожаловались 2 человека"
    assert I18n.tn("ru", one, many, 5) == "Пожаловались 5 человек"
    assert I18n.tn("ar", one, many, 2) == "بلاغ من 2 شخصين"
    assert I18n.tn("ar", one, many, 3) == "بلاغ من 3 أشخاص"
  end
end
