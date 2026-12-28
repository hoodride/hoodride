defmodule Hoodride.TranslationsTest do
  @moduledoc """
  Every translation (priv/gettext/<lang>/LC_MESSAGES/default.po), checked
  the way a reviewer would — languages, stage 2 (owner, 2026-11-04):

  - complete: every message translated, every plural form — a gap would
    show English in the middle of the language;
  - the same {placeholders}: a lost {name} drops the name; a misspelled one
    shows "{nombre}" on screen;
  - names stay names: Hood Ride, Google, GitHub… are never translated (the
    owner: "Hood Ride stays the same in all languages");
  - the glossary's never-words (Spanish: "coger" — vulgar in much of Latin
    America);
  - a message starting with an emoji starts with the same one (it's an icon);
  - Spanish: a question or exclamation opens with ¿ or ¡.
  """
  use ExUnit.Case, async: true

  alias Expo.Message

  @names ["Hood Ride", "Google", "GitHub", "Discord", "Facebook", "Safari"]
  # (every form of "coger": cog- before e/i, coj- before a/o — "cojo" slipped
  # past the first version)
  @never %{
    "es" => [
      ~r/\b(cog(e|er|es|en|emos|ió|í|ía|ías|ían|iendo|ido|ida|erá|ería)|coj(o|a|as|an|amos))\b/iu
    ]
  }

  defp text(nil), do: nil
  defp text(iodata), do: IO.iodata_to_binary(iodata)

  # {english, translation} per form: a plural's every form against its
  # plural English (Spanish's one-form against the singular)
  defp pairs(lang) do
    po =
      Expo.PO.parse_file!("priv/gettext/#{String.replace(lang, "-", "_")}/LC_MESSAGES/default.po")

    Enum.flat_map(po.messages, fn
      %Message.Singular{} = m ->
        [{text(m.msgid), text(m.msgstr)}]

      %Message.Plural{} = m ->
        Enum.map(Enum.sort(m.msgstr), fn {i, str} ->
          {if(i == 0, do: text(m.msgid), else: text(m.msgid_plural)), text(str)}
        end)
    end)
  end

  defp languages,
    do: Hoodride.I18n.known() -- ["en", Hoodride.I18n.pseudo()]

  test "there are translations to check" do
    assert "es" in languages()
  end

  test "complete: every message, every plural form" do
    for lang <- languages() do
      po =
        Expo.PO.parse_file!(
          "priv/gettext/#{String.replace(lang, "-", "_")}/LC_MESSAGES/default.po"
        )

      pot = Expo.PO.parse_file!("priv/gettext/default.pot")
      assert length(po.messages) == length(pot.messages), lang

      blank = for {en, tr} <- pairs(lang), String.trim(tr) == "", do: en
      assert blank == [], "#{lang}: not translated: #{inspect(blank)}"
    end
  end

  # (review of 4b, 2026-11-30) a plural with fewer forms than the language
  # has (French 3, Russian 3, Arabic 6 — its Plural-Forms header): the
  # missing ones built to nothing, and the app showed English ("20 left")
  test "every plural has exactly the forms its language has (Plural-Forms)" do
    for lang <- languages() do
      file = "priv/gettext/#{String.replace(lang, "-", "_")}/LC_MESSAGES/default.po"
      [_, n] = Regex.run(~r/nplurals=(\d+)/, File.read!(file))
      n = String.to_integer(n)

      wrong =
        for %Message.Plural{} = m <- Expo.PO.parse_file!(file).messages,
            map_size(m.msgstr) != n,
            do: {text(m.msgid), map_size(m.msgstr)}

      assert wrong == [], "#{lang} (#{n} forms): #{inspect(wrong)}"
    end
  end

  test "the same placeholders, each one" do
    holes = &(Regex.scan(~r/\{\w+\}/, &1) |> List.flatten() |> Enum.sort())

    for lang <- languages(), {en, tr} <- pairs(lang) do
      assert holes.(tr) == holes.(en), "#{lang}: #{inspect(en)} → #{inspect(tr)}"
    end
  end

  test "names stay names" do
    for lang <- languages(),
        {en, tr} <- pairs(lang),
        name <- @names,
        String.contains?(en, name) do
      assert String.contains?(tr, name), "#{lang}: #{name} lost in #{inspect(tr)}"
    end
  end

  # (review round N1) one word per idea: the history views' tags — a
  # report dismissed (Reports, Resolved) and a person turned down (People,
  # Rejected) — never the same words in any language (10 had one word for
  # both: an admin couldn't tell them apart)
  test "the history tags: Dismissed and Rejected never the same words" do
    # (round N2: Dismissed counted — each of its forms)
    for lang <- languages() do
      ps = pairs(lang)
      rejected = for {"Rejected", tr} <- ps, do: tr
      dismissed = for {"Dismissed", tr} <- ps, do: tr
      assert rejected != [] and dismissed != [], lang

      # (never the same — nor nearly: Polish had Odrzucone / Odrzucono, one
      # letter apart — round N3)
      for d <- dismissed, r <- rejected do
        refute d == r, "#{lang}: both #{inspect(d)}"

        assert String.jaro_distance(d, r) < 0.9,
               "#{lang}: #{inspect(d)} and #{inspect(r)} nearly the same"
      end
    end
  end

  # (wizard part 2) a command the admin types on the server is the same in
  # every language — a translated one runs nothing
  @commands [
    "journalctl -u hoodride-update",
    "systemctl status hoodride-update",
    "sudo bash deploy/setup.sh",
    "deploy/deploy.sh"
  ]
  test "server commands stay as they are" do
    for lang <- languages(),
        {en, tr} <- pairs(lang),
        cmd <- @commands,
        String.contains?(en, cmd) do
      assert String.contains?(tr, cmd), "#{lang}: #{inspect(cmd)} lost in #{inspect(tr)}"
    end
  end

  test "the glossary's never-words" do
    for lang <- languages(), {_en, tr} <- pairs(lang), re <- Map.get(@never, lang, []) do
      refute tr =~ re, "#{lang}: #{inspect(tr)}"
    end
  end

  test "an icon first stays first" do
    first = fn s -> s |> String.graphemes() |> List.first() end
    icon? = fn g -> g =~ ~r/^[\x{1F000}-\x{1FAFF}\x{2190}-\x{2BFF}\x{2600}-\x{27BF}]/u end

    for lang <- languages(), {en, tr} <- pairs(lang), icon?.(first.(en)) do
      assert first.(tr) == first.(en), "#{lang}: #{inspect(en)} → #{inspect(tr)}"
    end
  end

  test "Spanish: questions open with ¿, exclamations with ¡" do
    for {en, tr} <- pairs("es") do
      if tr =~ "?", do: assert(tr =~ "¿", "#{inspect(en)} → #{inspect(tr)}")
      if tr =~ "!", do: assert(tr =~ "¡", "#{inspect(en)} → #{inspect(tr)}")
    end
  end

  # (round AG3 review, 2026-12-06) "chce svézt" / "chce odviezť" without
  # se/sa is GIVING a ride — the driver's banner said the rider offered
  # one. (2026-12-09) Said as LOOKING for a ride, with the glossary's ride
  # word — "hledá jízdu" / "hľadá jazdu", as the "Need a ride" lines — and
  # never the giving verbs
  test "Czech and Slovak: wanting a ride is asking for one, not giving it" do
    for {lang, asking} <- [{"cs", ~r/hledá jízdu/u}, {"sk", ~r/hľadá jazdu/u}] do
      tr = pairs(lang) |> Map.new() |> Map.fetch!("{name} wants a ride")
      assert tr =~ asking, "#{lang}: #{inspect(tr)}"
      refute tr =~ ~r/svézt|odviezť|odvézt|sveze|odvezie/u, "#{lang}: #{inspect(tr)}"
    end
  end

  # (round AH3 review, 2026-12-06) Kannada "where you should be TAKEN" —
  # the destination: a rider pinned it as her pickup. Said with the
  # Pickup label's own word, here and in Amharic ("place you're taken")
  test "Kannada and Amharic: setting the pickup names the Pickup, not where she's taken" do
    for lang <- ["kn", "am"] do
      tr = pairs(lang) |> Map.new()
      label = Map.fetch!(tr, "Pickup")
      ask = Map.fetch!(tr, "Set where to pick you up — tap 📍 and pick it on the map")
      assert String.starts_with?(ask, label), "#{lang}: #{inspect(ask)} (label #{inspect(label)})"
    end
  end

  # (round AW2 review, 2026-12-07) Turkish "sürücü olmak için" — "to BECOME
  # a driver": said to someone driving already, why location is needed
  test "Turkish: location 'to drive' is driving, not becoming a driver" do
    tr = pairs("tr") |> Map.new() |> Map.fetch!("to drive")
    refute tr =~ "olmak", inspect(tr)
  end

  test "the checks see what they guard (each on a made-up bad line)" do
    holes = &(Regex.scan(~r/\{\w+\}/, &1) |> List.flatten() |> Enum.sort())
    refute holes.("Viaje con {nombre}") == holes.("Ride with {name}")
    assert "Lo cogí" =~ hd(@never["es"])
    assert "Sí, te cojo" =~ hd(@never["es"])
    assert "Que lo coja" =~ hd(@never["es"])
    refute "Recoger a Ana" =~ hd(@never["es"]), "recoger is fine"
    refute "Escoge un color" =~ hd(@never["es"]), "escoger is fine"
  end
end
