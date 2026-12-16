defmodule Hoodride.BrandTest do
  @moduledoc """
  The install's own name and color (admin batch 2, part 8 — owner,
  2026-12-11; Hoodride.Brand). MIT lets anyone run it under their own name
  (only the LICENSE file must stay); never set, it's Hood Ride, yellow, as
  ever. The color must stay readable on the app's dark cards (WCAG 2.2:
  4.5:1) or it's refused.
  """
  use Hoodride.DataCase, async: false

  alias Hoodride.{Admin, Brand, Repo}

  setup do
    Repo.delete_all("settings")
    Admin.forget_settings()
    on_exit(&Admin.forget_settings/0)
    :ok
  end

  test "never set: Hood Ride, its yellow" do
    assert Brand.name() == "Hood Ride"
    assert Brand.accent() == "#ffc107"
  end

  describe "the name" do
    test "saved trimmed, spaces squeezed; recorded" do
      assert Brand.save_name("  Southside   Rides ", "google:a") == :ok
      assert Brand.name() == "Southside Rides"
      assert [%{action: "setting", note: "brand"} | _] = Admin.actions()
    end

    # (round 38) a space-like character `\s` takes but String.trim doesn't
    # (U+180E, Mongolian vowel separator) at an edge: dropped there, as any
    # space — not saved as a leading or trailing space; the line too, and a
    # line of only that: the app's own; the legal page's operator the same
    test "a space at an edge that only the squeezing knows (U+180E): dropped, not a stray space" do
      assert Brand.save_name("\u180EHood\u180ERides\u180E", "google:a") == :ok
      assert Brand.name() == "Hood Rides"
      :ok = Brand.save_preview_line("\u180ERides at night\u180E", "google:a")
      assert Brand.preview_line() == "Rides at night"
      :ok = Brand.save_preview_line("\u180E", "google:a")
      assert Brand.preview_line() == Brand.default_preview_line()
      :ok = Hoodride.Legal.save(%{"operator" => "\u180EAcme Rides\u180E"}, "google:a")
      assert Hoodride.Legal.operator() == "Acme Rides"
    end

    # (round 5) the preview line: no slots either — "{brand}" was filled in
    # English pages only
    test "the preview line: a slot refused" do
      assert Brand.save_preview_line("Rides by {brand}", "google:a") == {:error, :text}
    end

    test "refused: empty, too long, invisible or disguising characters" do
      for bad <- [
            "",
            "   ",
            String.duplicate("x", Hoodride.Limits.brand_chars() + 1),
            "Ride\u{202E}evil",
            "A\u{200B}B",
            "x<b>",
            # (round 5: a slot in the name was filled in on the legal pages)
            "Acme {email}"
          ] do
        assert Brand.save_name(bad, "google:a") == {:error, :name}, inspect(bad)
      end

      assert Brand.name() == "Hood Ride"
    end

    test "back to Hood Ride: reset" do
      :ok = Brand.save_name("Other", "google:a")
      :ok = Brand.reset_name("google:a")
      assert Brand.name() == "Hood Ride"
    end
  end

  describe "the color (WCAG 2.2 contrast, 4.5:1)" do
    test "a readable one: saved, lower case" do
      assert Brand.save_accent("#66BB6A", "google:a") == :ok
      assert Brand.accent() == "#66bb6a"
    end

    # (the app is dark only: the color is text, icons and links on its dark
    # cards — #1d1d1f, the lighter of its two — and the background of its
    # buttons, whose text is then black or white, whichever reads better:
    # anything readable on the cards is light enough for black text)
    test "unreadable on the app's dark cards: refused" do
      assert Brand.save_accent("#0d1b4c", "google:a") == {:error, :dark}
      assert Brand.save_accent("#7a1f1f", "google:a") == {:error, :dark}
      assert Brand.accent() == "#ffc107"
    end

    test "light colors are fine on the dark app" do
      assert Brand.save_accent("#fff59d", "google:a") == :ok
    end

    test "not a color: refused" do
      for bad <- ["red", "#12345", "#gggggg", "url(x)", "#1234567"] do
        assert Brand.save_accent(bad, "google:a") == {:error, :color}
      end
    end

    test "the text on it: black or white, whichever reads better" do
      assert Brand.on_accent("#ffc107") == "#111111"
      assert Brand.on_accent("#1565c0") == "#ffffff"
    end

    test "contrast ratios as WCAG defines them" do
      assert_in_delta Brand.contrast("#000000", "#ffffff"), 21.0, 0.01
      assert_in_delta Brand.contrast("#777777", "#ffffff"), 4.48, 0.01
    end
  end

  # (coverage audit, round 37)
  test "the preview line: blank goes back to the app's own; recorded" do
    :ok = Brand.save_preview_line("Rides at night", "google:a")
    assert Brand.preview_line() == "Rides at night"
    :ok = Brand.save_preview_line("   ", "google:a")
    assert Brand.preview_line() == Brand.default_preview_line()
    assert [%{action: "setting", note: "preview_line"} | _] = Admin.actions()
  end

  test "the color: back to the app's own yellow" do
    :ok = Brand.save_accent("#66bb6a", "google:a")
    :ok = Brand.reset_accent("google:a")
    assert Brand.accent() == "#ffc107"
  end

  test "not text at all: refused" do
    assert Brand.save_name(nil, "google:a") == {:error, :name}
    assert Brand.save_preview_line(42, "google:a") == {:error, :line}
    assert Brand.save_accent(nil, "google:a") == {:error, :color}
  end

  # (round 65) the name is shown between the server's own isolate pair on a
  # right-to-left page: a name carrying one of its own (U+2066–2069, any
  # bidi control) is refused — an unmatched one swallowed the sentence
  # around it (Unicode TR9 X6a; Trojan Source, CVE-2021-42574)
  test "a name with a bidi control of its own: refused" do
    for c <- [0x2066, 0x2067, 0x2068, 0x2069, 0x202A, 0x202E, 0x200F] do
      assert Hoodride.Brand.save_name("Go" <> <<c::utf8>> <> "!", "google:a") == {:error, :name},
             Integer.to_string(c, 16)
    end
  end
end
