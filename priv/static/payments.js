// A driver's payment methods — "Payment I accept" (owner, 2026-12-02): tags
// as on YouTube, each a bubble with ✕. The SAME rules as the server's
// (Hoodride.Payments — the server decides; this only answers at once), both
// checked against test/fixtures/payment_tags.json:
//   - 1 to MAX_TAGS (5); going online needs at least one, as it needs a car
//   - tidied as a name is (hidden characters dropped, NFC, spaces squeezed)
//   - MIN..MAX (2..24) counted as X counts (HoodMsgCount: CJK and emoji 2 —
//     the chat's own counter), and at most BYTES (96) bytes
//   - NAMES only: no links, emails, @handles, $cashtags or phone numbers —
//     every rider who taps the car reads them (a handle goes in chat)
//   - no two alike, capitals ignored
// Suggestions are only "Free" and "Cash" (owner: no brand names — a
// driver's country is unknown): SUGGEST. Kept and sent as themselves
// ("Cash"), shown in each reader's own language (owner, 2027-01-01: picked
// in English, still "Cash" in Spanish, "+ Efectivo" offered beside it, and
// riders read the driver's language — Django's i18n guide: stored in the
// source language, translated at the last moment). A typed tag stays typed.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory(require("./msgcount.js"));
  else root.HoodPayments = factory(root.HoodMsgCount);
})(typeof self !== "undefined" ? self : this, function (MsgCount) {
  // Hoodride.Limits payment_tags_max / payment_tag_min / payment_tag_max /
  // payment_tag_bytes (test_js/payments.test.mjs reads limits.ex)
  const MAX_TAGS = 5;
  const MIN = 2;
  const MAX = 24;
  const BYTES = 96;
  const SUGGEST = ["Free", "Cash"];

  const CONTACT = [/:\/\//u, /\bwww\./iu, /[\p{L}\p{N}-]\.\p{L}{2,}/u, /@/u, /\$\p{L}/u];

  // as a name is tidied (Hoodride.Payments.tidy)
  function tidy(text) {
    return String(text)
      .replace(/[\p{Cc}\p{Cf}]/gu, "")
      .normalize("NFC")
      .replace(/\s+/gu, " ")
      .trim();
  }

  const bytes = (s) => new TextEncoder().encode(s).length;
  const fold = (s) => tidy(s).toLowerCase();
  // judged on a probe, never what's kept: lookalikes made plain (NFKC: "．",
  // "＠", "＄", "․", ① → ".", "@", "$", "1") and invisible marks dropped —
  // as the server's (review 2026-12-02)
  const probe = (s) => s.normalize("NFKC").replace(/[\p{M}\p{Cf}]/gu, "");
  const contact = (s) => {
    const p = probe(s);
    return CONTACT.some((r) => r.test(p)) || (p.match(/\p{Nd}/gu) || []).length >= 5;
  };

  // one tag after the ones before it → { ok: tidied } or { problem: why }
  // ("short", "long", "contact", "duplicate" — the server's words)
  function problem(tag, before = []) {
    const kept = tidy(tag);
    const n = kept === "" ? 0 : MsgCount.count(kept);
    if (n < MIN) return { problem: "short" };
    if (n > MAX || bytes(kept) > BYTES) return { problem: "long" };
    if (contact(kept)) return { problem: "contact" };
    if (before.some((b) => fold(b) === fold(kept))) return { problem: "duplicate" };
    return { ok: kept };
  }

  // `words`: the two in the reader's language, { Free: "Gratis", … }.
  // A tag as it's kept: one of the two — tapped, typed in this language or
  // in English, or saved as the word itself before 2027-01-01 — as itself
  // (a phone's capitals — Turkish "NAKİT", Greek "ΜΕΤΡΗΤΑ" — and a word typed
  // without its accents: the same one. Only accents, U+0300–036F: another
  // script's vowel signs are letters)
  const plain = (s) => fold(fold(s).normalize("NFD").replace(/[\u0300-\u036f]/g, "")).replace(/ı/g, "i").replace(/ς/g, "σ");
  const keep = (tag, words) => SUGGEST.find((s) => [s, words[s]].some((w) => plain(w) === plain(tag))) || tag;
  const unique = (tags) => [...new Set(tags)];
  // a list as it's kept, and as its reader sees it (never one twice)
  const kept = (tags, words) => unique(tags.map((tag) => keep(tag, words)));
  const shown = (tags, words) => kept(tags, words).map((tag) => (SUGGEST.includes(tag) ? words[tag] : tag));

  return { problem, tidy, keep, kept, shown, MAX_TAGS, MIN, MAX, BYTES, SUGGEST };
});
