defmodule Hoodride.MsgCount do
  @moduledoc """
  How long a chat message is, counted as X (Twitter) counts a post (owner,
  2026-11-22): its "weighted" length — twitter-text's config v3. The app
  counts the same way with the SAME pattern (priv/static/msgcount.js); both
  are checked against twitter-text's own conformance file and each other.

  WHY this way (the owner asked for the why in the code):

    * Most letters of most languages count 1; CJK, emoji and the rest count
      2 — they carry more per character. X's rules, which people know.
    * Code points U+0000–U+10FF, U+2000–U+200D, U+2010–U+201F and
      U+2032–U+2037 weigh 1 (twitter-text v3 "ranges"); everything else 2.
    * An emoji is ONE thing on screen, however many pieces build it: it
      counts 2 — as on X.
    * …but only up to 10 pieces: the longest real emoji (a kiss with two
      skin tones, Emoji 18.0) has 10. Longer "emoji" are glued junk carrying
      kilobytes in one "character", and every piece counts.
    * Emoji found by ONE pattern (an emoji sequence's shape), never the
      platform's character splitting: Elixir's and the browser's split some
      junk apart differently, and the two counts must never differ.
    * NFC first, as twitter-text does: "é" typed as e + accent is one letter.

  A link counts as its characters (X counts each as 23; we don't shorten).
  """

  @emoji_max_pieces 10
  @light [{0x0000, 0x10FF}, {0x2000, 0x200D}, {0x2010, 0x201F}, {0x2032, 0x2037}]
  @elem "\\p{Extended_Pictographic}(?:\\x{FE0F}|[\\x{1F3FB}-\\x{1F3FF}])?(?:[\\x{E0020}-\\x{E007E}]+\\x{E007F})?"
  @emoji "[0-9#*]\\x{FE0F}?\\x{20E3}|[\\x{1F1E6}-\\x{1F1FF}]{2}|#{@elem}(?:\\x{200D}#{@elem})*"
  @token Regex.compile!("(#{@emoji})|.", "su")

  @doc "The weighted length of `text`."
  def count(text) when is_binary(text) do
    case :unicode.characters_to_nfc_binary(text) do
      nfc when is_binary(nfc) -> weigh_text(nfc)
      # not valid UTF-8 (a message arrives as JSON, always valid — but never
      # a crash): every byte as a heavy character
      _ -> byte_size(text) * 2
    end
  end

  defp weigh_text(nfc) do
    Regex.scan(@token, nfc)
    |> Enum.reduce(0, fn
      [piece, _emoji], n ->
        cps = String.to_charlist(piece)
        if length(cps) <= @emoji_max_pieces, do: n + 2, else: n + weigh(cps)

      [piece], n ->
        n + weigh(String.to_charlist(piece))
    end)
  end

  defp weigh(cps), do: Enum.reduce(cps, 0, &(&2 + weight(&1)))

  for {lo, hi} <- @light do
    defp weight(cp) when cp >= unquote(lo) and cp <= unquote(hi), do: 1
  end

  defp weight(_cp), do: 2
end
