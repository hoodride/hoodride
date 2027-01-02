defmodule Hoodride.I18nTest do
  @moduledoc """
  The languages (stage 1f, 2026-11-04): which are known and switched on,
  the catalogs built from the translations, the made-up language, and the
  server's own words.
  """
  use ExUnit.Case, async: false

  alias Expo.Message
  alias Hoodride.I18n

  test "the languages known are English, the made-up en-XA, and one per translation folder" do
    folders =
      "priv/gettext/*/LC_MESSAGES/default.po"
      |> Path.wildcard()
      |> Enum.map(&(&1 |> Path.split() |> Enum.at(2) |> String.replace("_", "-")))

    assert Enum.sort(I18n.known()) == Enum.sort(["en", I18n.pseudo() | folders])
    assert hd(I18n.known()) == "en"
  end

  describe "switched on (LANGUAGES)" do
    setup do
      before = Application.get_env(:hoodride, :languages)
      on_exit(fn -> Application.put_env(:hoodride, :languages, before) end)
    end

    test "English always; only known ones; the code's order" do
      Application.put_env(:hoodride, :languages, ["en-XA", "xx", "klingon"])
      assert I18n.on() == ["en", "en-XA"]
      Application.delete_env(:hoodride, :languages)
      assert I18n.on() == ["en"]
    end

    # (2026-12-31, the owner on a new install: "i didn't come across language
    # picker" — it was on English alone, and one language has no picker. The
    # tests have every language on, so only the server's real settings show it)
    test "a server's own settings: every language, unless LANGUAGES names some" do
      env = %{
        "LANGUAGES" => nil,
        "DATABASE_PATH" => "/tmp/none.db",
        "SECRET_KEY_BASE" => String.duplicate("x", 64),
        "PHX_HOST" => "rides.example.com"
      }

      before = Map.new(env, fn {k, _} -> {k, System.get_env(k)} end)
      on_exit(fn -> System.put_env(before) end)

      on = fn languages ->
        System.put_env(%{env | "LANGUAGES" => languages})

        set =
          Config.Reader.merge(
            Config.Reader.read!("config/config.exs", env: :prod),
            Config.Reader.read!("config/runtime.exs", env: :prod)
          )[:hoodride][:languages]

        Application.put_env(:hoodride, :languages, set)
        I18n.on()
      end

      # the made-up language is for tests: never on a real site
      assert on.(nil) == I18n.known() -- [I18n.pseudo()]
      assert length(on.(nil)) == 51
      assert on.("") == on.(nil)
      assert on.("en") == ["en"]
      assert on.("es, fr") == ["en", "es", "fr"]

      # (a new server's settings file leaves it unset)
      refute File.read!("deploy/env.example") =~ ~r/^LANGUAGES=/m
    end

    test ":all (tests) is every language the code knows" do
      Application.put_env(:hoodride, :languages, :all)
      assert I18n.on() == I18n.known()
    end
  end

  test "a catalog: plain, with a context, plurals by name; untranslated left out" do
    messages = %Expo.Messages{
      messages: [
        %Message.Singular{msgid: ["Save"], msgstr: ["Guardar"]},
        %Message.Singular{msgctxt: ["car color"], msgid: ["Gray"], msgstr: ["Gris"]},
        %Message.Singular{msgid: ["Not yet"], msgstr: [""]},
        %Message.Plural{
          msgid: ["{count} car"],
          msgid_plural: ["{count} cars"],
          msgstr: %{0 => ["{count} auto"], 1 => ["{count} autos"]}
        },
        %Message.Plural{msgid: ["a"], msgid_plural: ["b"], msgstr: %{0 => [""], 1 => [""]}}
      ]
    }

    assert I18n.catalog("en-XA", messages) == %{
             "lang" => "en-XA",
             "messages" => %{
               "Save" => "Guardar",
               "car color\u0004Gray" => "Gris",
               "{count} car\u0000{count} cars" => %{
                 "one" => "{count} auto",
                 "other" => "{count} autos"
               }
             }
           }
  end

  test "the made-up language: letters accented, placeholders kept, a third longer" do
    assert I18n.pseudo_text("Need a ride") == "⟦Ñééð á ŕíðé ~~~~⟧"
    assert I18n.pseudo_text("Ride with {name}") =~ "{name}"
    # every ASCII letter swapped: no plain English left
    refute I18n.pseudo_text("The quick brown fox jumps over the lazy dog") =~ ~r/[A-Za-z]/
    refute I18n.pseudo_text("THE QUICK BROWN FOX JUMPS OVER THE LAZY DOG") =~ ~r/[A-Za-z]/
  end

  test "a catalog's script: loads it, then translates the page; read back the same" do
    catalog = %{
      "lang" => "en-XA",
      "messages" => %{"b" => "B", "a" => %{"other" => "x", "one" => "y"}}
    }

    js = I18n.script_source(catalog)

    assert js =~
             ~s[HoodI18n.load({"lang":"en-XA","messages":{"a":{"one":"y","other":"x"},"b":"B"}});]

    assert js =~ "HoodI18n.translatePage(document);"
    [_, json] = Regex.run(~r/^HoodI18n\.load\((.*)\);$/m, js)
    assert Jason.decode!(json) == catalog
  end

  test "the built scripts are the ones served, each up to date" do
    for lang <- I18n.known(), script = I18n.script(lang) do
      assert script in HoodrideWeb.static_paths()
      assert File.read!(Path.join("priv/static", script)) =~ ~s[HoodI18n.load({"lang":"#{lang}"]
    end

    assert I18n.script("en") == nil
    assert "hoodride.i18n.build --check" in Mix.Project.config()[:aliases][:precommit]
  end

  # the typed delete word, compared the forgiving way (translators,
  # 2026-11-04: Romanians type STERGE for ȘTERGE; Turkish has two i's)
  test "a typed word: no capitals, no accents or dots, spaces around ignored" do
    same = &(I18n.typed_word(&1) == I18n.typed_word(&2))
    assert same.("ȘTERGE", "sterge")
    assert same.("ŞTERGE", "Sterge"), "the older cedilla Ş too"
    assert same.("SİL", "sil") and same.("SIL", "sil") and same.("sıl", "sil")
    assert same.("USUŃ", " usun ")
    assert same.("LÖSCHEN", "loschen")
    refute same.("ELIMINAR", "ELIMINA")
    refute same.("delete", "deletes")
    # the app compares the same way (app.js plainWord)
    assert File.read!("priv/static/app.js") =~
             ~s[s.trim().normalize("NFD").replace(/\\p{M}/gu, "").toLowerCase().replace(/ı/g, "i")]
  end

  test "the server's own words: in the language's catalog, English if none" do
    msg = "Sign-in is busy right now — try again in a moment."
    assert I18n.t("en", msg) == msg
    assert I18n.t("en-XA", msg) == I18n.pseudo_text(msg)
    assert I18n.t("en-XA", "not one of ours") == "not one of ours"
    assert I18n.t("xx", msg) == msg
  end

  # (owner, 2026-12-31) a short message shown on its own has no period, in
  # any language: every text given to short/1, in all of them
  test "short messages: no final mark left in any language, nothing else changed" do
    files = Path.wildcard("lib/hoodride_web/**/*.ex") ++ ["priv/static/app.js"]

    said =
      for f <- files,
          [_, text] <-
            Regex.scan(~r/short\((?:I18n\.)?t\((?:lang, )?"([^"]+)"\)\)/, File.read!(f)),
          uniq: true,
          do: text

    assert "Approved." in said and "No reports waiting." in said and "Report sent." in said

    for lang <- I18n.on(), text <- said do
      full = I18n.t(lang, text)
      shown = I18n.short(full)
      refute shown =~ ~r/[.。।።۔]\s*$/u, "#{lang}: #{shown}"

      assert String.starts_with?(full, shown) and String.length(full) - String.length(shown) <= 1,
             "#{lang}: #{full}"
    end

    # the app's own, the same marks (i18n.js)
    assert File.read!("priv/static/i18n.js") =~ "text.replace(/\\s*[.。।።۔]$/u"
  end
end
