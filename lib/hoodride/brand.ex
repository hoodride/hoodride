defmodule Hoodride.Brand do
  @moduledoc """
  The install's own name and color (admin batch 2 — owner, 2026-12-11).
  The MIT license lets anyone run Hood Ride under their own name — it asks
  only that the LICENSE file stays with the code — so an install's admin
  can call it "Southside Rides" and give it its own color. Never set: Hood
  Ride, its yellow, as ever. (Kept as "Hood Ride" whatever the name: the
  LICENSE, the "powered by" link to the code, the developer docs.)

  **The name** shows wherever "Hood Ride" did: the app's texts (their
  `{brand}` — I18n; the 50 languages kept the name in Latin letters, so
  every translation has the same slot), the page's title, the home-screen
  name (manifest), the link preview, the admin panel, the legal pages. At
  most Limits.brand_chars; nothing invisible or disguising (Unicode C), no
  markup characters.

  **The color** is the app's `--accent`: buttons, highlights, links, the
  map's zoomed-out groups (its hexagons) — not the car and ✋ markers,
  pictures the same on every install (round 54). The app is dark only, so the color is read as text on its
  dark cards (#1d1d1f, the lighter of its two backgrounds): WCAG 2.2's
  4.5:1 there (success criterion 1.4.3), or it's refused. The text ON the
  color (buttons) is black or white, whichever has the higher contrast —
  anything readable on the cards is light enough for black.
  """
  alias Hoodride.{Admin, Limits}

  @default_name "Hood Ride"
  @default_accent "#ffc107"
  @card "#1d1d1f"

  @doc """
  The address the desktop's QR code (qr-hoodride.svg) was made for: the
  picture is shown only there (PageController.qr_shown?/1).
  """
  def qr_host, do: "hoodride.app"

  @doc "The app's name."
  def name, do: Admin.setting("brand") || @default_name

  @doc "Is the app still called by its own name (never renamed, or reset)?"
  def own_name?, do: name() == @default_name

  @doc "A text's {brand}, the app's name (the caller escapes the result)."
  def fill(text) when is_binary(text), do: String.replace(text, "{brand}", name())

  @doc """
  As fill/1, for a page in `lang`: on a right-to-left page the name
  isolated (isolate/2) — "Go!" read "!Go" there (round 65).
  """
  def fill(text, lang) when is_binary(text),
    do: String.replace(text, "{brand}", isolate(name(), lang))

  @doc """
  `text` (a name — the app's, an operator's) between U+2068 and U+2069 on a
  right-to-left page, where markup can't go (a title, an attribute, a
  plain-text fill) — W3C's inline bidi; else as it is. The name itself can
  carry no bidi control (save_name refuses \\p{C}), so the pair stays
  balanced (Unicode TR9; rounds 64–65).
  """
  def isolate(text, lang) when is_binary(text),
    do: if(isolate?(text, lang), do: "\u2068" <> text <> "\u2069", else: text)

  @doc """
  `html` (escaped) in <bdi> where directions may clash — markup, the W3C's
  first choice wherever it can go (page content); WebKit honoured <bdi>
  long before the isolate characters (bugs 208712/130823): round 65.
  """
  def bdi(html, lang) when is_binary(html),
    do: if(isolate?(html, lang), do: "<bdi>" <> html <> "</bdi>", else: html)

  # (a right-to-left page, or right-to-left letters in the text — a Hebrew
  # name on an English page: the mirror case, round 65)
  @rtl_letters ~r/[\x{0590}-\x{08FF}\x{FB1D}-\x{FDFF}\x{FE70}-\x{FEFF}]/u
  defp isolate?(text, lang), do: Hoodride.I18n.rtl?(lang) or Regex.match?(@rtl_letters, text)

  @default_preview "Rides from your neighborhood"

  @doc "The app's own link preview line (a blank one saved comes back to it)."
  def default_preview_line, do: @default_preview

  @doc "The link preview's line (the admin's, else the app's own)."
  def preview_line, do: Admin.setting("preview_line") || @default_preview

  @doc """
  Saves the link preview's line (one text, as the admin writes it) → :ok |
  {:error, :line} (too long) | {:error, :text} (a character it can't use); blank: back to the app's own. Recorded.
  """
  def save_preview_line(text, by) when is_binary(text) and is_binary(by) do
    text = text |> String.replace(~r/\s+/u, " ") |> String.trim()

    cond do
      text == "" ->
        :ok = Admin.save_setting("preview_line", nil, by, "preview_line")
        :ok

      String.length(text) > Limits.preview_chars() ->
        {:error, :line}

      # (no { } — "{brand}" was filled in English pages only: round 5; its
      # own answer, never "too long": round 40)
      Regex.match?(~r/[\p{C}{}]/u, text) ->
        {:error, :text}

      true ->
        :ok = Admin.save_setting("preview_line", text, by, "preview_line")
        :ok
    end
  end

  def save_preview_line(_text, _by), do: {:error, :line}

  @doc "The app's color (#rrggbb)."
  def accent, do: Admin.setting("accent") || @default_accent

  @doc "Saves the name (trimmed, spaces squeezed) → :ok | {:error, :name}. Recorded."
  def save_name(name, by) when is_binary(name) and is_binary(by) do
    name = name |> String.replace(~r/\s+/u, " ") |> String.trim()

    # (no { } either: a slot in the name was filled in — round 5)
    if name != "" and String.length(name) <= Limits.brand_chars() and
         not Regex.match?(~r/[\p{C}<>"'&`\\{}]/u, name) do
      :ok = Admin.save_setting("brand", name, by, "brand")
      :ok
    else
      {:error, :name}
    end
  end

  def save_name(_name, _by), do: {:error, :name}

  @doc "Back to Hood Ride."
  def reset_name(by), do: save_name(@default_name, by)

  @doc """
  Saves the color ("#rrggbb", any case) → :ok | {:error, :color} (not
  one) | {:error, :dark} (unreadable on the app's dark cards). Recorded.
  """
  def save_accent(hex, by) when is_binary(hex) and is_binary(by) do
    hex = String.downcase(String.trim(hex))

    cond do
      not Regex.match?(~r/\A#[0-9a-f]{6}\z/, hex) -> {:error, :color}
      contrast(hex, @card) < 4.5 -> {:error, :dark}
      true -> save(hex, by)
    end
  end

  def save_accent(_hex, _by), do: {:error, :color}

  defp save(hex, by) do
    :ok = Admin.save_setting("accent", hex, by, "accent")
    :ok
  end

  @doc "Back to Hood Ride's yellow."
  def reset_accent(by), do: save(@default_accent, by)

  @doc "The text color on `hex`: near-black or white, whichever reads better."
  def on_accent(hex) do
    if contrast(hex, "#111111") >= contrast(hex, "#ffffff"), do: "#111111", else: "#ffffff"
  end

  @doc "WCAG 2.2's contrast ratio of two #rrggbb colors (1 to 21)."
  def contrast(a, b) do
    {la, lb} = {luminance(a), luminance(b)}
    (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
  end

  # WCAG's relative luminance (sRGB)
  defp luminance("#" <> hex) do
    [r, g, b] =
      for i <- [0, 2, 4] do
        c = String.to_integer(binary_part(hex, i, 2), 16) / 255
        if c <= 0.04045, do: c / 12.92, else: :math.pow((c + 0.055) / 1.055, 2.4)
      end

    0.2126 * r + 0.7152 * g + 0.0722 * b
  end
end
