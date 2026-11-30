// How long a chat message is, counted as X (Twitter) counts a post
// (owner, 2026-11-22): its "weighted" length — twitter-text's config v3.
// Shared by the browser (HoodMsgCount) and test_js/msgcount.test.mjs; the
// server counts the same way (Hoodride.MsgCount) with the SAME pattern, and
// both are checked against twitter-text's own conformance file.
//
// WHY this way (owner asked: say why in the code):
//   - Most letters of most languages count 1; CJK, emoji and the rest count
//     2 — they carry more per character, so 160 of them would be a much
//     longer message. These are X's rules, which people already know.
//   - Code points U+0000–U+10FF, U+2000–U+200D, U+2010–U+201F and
//     U+2032–U+2037 weigh 1 (twitter-text v3 "ranges"); everything else 2.
//   - An emoji is ONE thing on screen, however many pieces build it (a
//     family is 7, a skin-toned person 2): it counts 2 — as on X.
//   - …but only up to 10 pieces: the longest real emoji (a kiss with two
//     skin tones, Emoji 18.0) has 10. Longer "emoji" are glued junk —
//     joiners and pieces stuck on to look like one character while
//     carrying kilobytes — and every piece counts.
//   - Emoji are found by ONE pattern (the shape of an emoji sequence: a
//     pictograph, a skin tone or VS16, a tag flag, joined by ZWJ; a flag
//     pair; a keycap), not by the platform's character splitting: the
//     browser's (ICU) and the server's (Elixir) split some junk apart
//     differently — an emoji, a joiner, a Thai vowel — and the two counts
//     must never differ (the app would say "fits", the server refuse it).
//   - Text is put in its composed form first (NFC), as twitter-text does: an
//     "é" typed as e + accent counts as the one letter it shows.
// A link counts as its characters here — X counts every link as 23, but
// we don't shorten links.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.HoodMsgCount = factory();
})(typeof self !== "undefined" ? self : this, function () {
  // the most a message may weigh (Hoodride.Limits app_message_chars)
  const MAX = 160;
  // the longest real emoji, in code points (see above)
  const EMOJI_MAX_PIECES = 10;
  const LIGHT = [
    [0x0000, 0x10ff],
    [0x2000, 0x200d],
    [0x2010, 0x201f],
    [0x2032, 0x2037],
  ];
  // (the same pattern as Hoodride.MsgCount @token — both are checked
  // against one fixture, test/fixtures/msgcount.json: they never disagree)
  const ELEM = String.raw`\p{Extended_Pictographic}(?:\u{FE0F}|[\u{1F3FB}-\u{1F3FF}])?(?:[\u{E0020}-\u{E007E}]+\u{E007F})?`;
  const EMOJI = String.raw`[0-9#*]\u{FE0F}?\u{20E3}|[\u{1F1E6}-\u{1F1FF}]{2}|${ELEM}(?:\u{200D}${ELEM})*`;
  const TOKEN = new RegExp(`(${EMOJI})|[\\s\\S]`, "gu");

  function weightOf(cp) {
    for (const [lo, hi] of LIGHT) if (cp >= lo && cp <= hi) return 1;
    return 2;
  }

  function count(text) {
    const s = String(text == null ? "" : text).normalize("NFC");
    let n = 0;
    for (const [piece, emoji] of s.matchAll(TOKEN)) {
      const cps = Array.from(piece);
      if (emoji && cps.length <= EMOJI_MAX_PIECES) n += 2;
      else for (const c of cps) n += weightOf(c.codePointAt(0));
    }
    return n;
  }

  return { count, MAX, EMOJI_MAX_PIECES, EMOJI };
});
