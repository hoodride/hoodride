// A ride request's amount (owner, 2026-12-04 — Hoodride.RequestDetails):
// what a rider types → a number, and how a number reads. Shared by the
// browser (HoodRequestForm) and test_js/requestform.test.mjs.
(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.HoodRequestForm = factory();
})(typeof self !== "undefined" ? self : this, function () {
  // the server's own (Hoodride.Limits request_amount_max — LimitsTest)
  const AMOUNT_MAX = 9999999;

  // the digits a phone's keyboard may type, each script's 0-9 as ASCII —
  // Arabic-Indic and Persian (an Arabic or Persian keyboard types these by
  // default), Bengali and Devanagari (the grey 0 is in these for Bengali and
  // Marathi — round CA review, 2026-12-07), and Gujarati, Gurmukhi, Odia,
  // Tamil, Telugu, Kannada, Malayalam and Thai (2026-12-08) — and the
  // Arabic decimal mark (\u066b) as "."; and full-width ones — a Japanese,
  // Chinese or Korean input method on a computer types "１０", "７．５０":
  // its point (\uff0e) as ".", its comma (\uff0c) as "," (round SN review)
  const DIGIT_ZEROS = [0x0660, 0x06f0, 0x09e6, 0x0966, 0x0ae6, 0x0a66, 0x0b66, 0x0be6, 0x0c66, 0x0ce6, 0x0d66, 0x0e50, 0xff10];
  const MARKS = { 0x066b: ".", 0xff0e: ".", 0xff0c: "," };
  function asciiDigits(s) {
    let out = "";
    for (const ch of s) {
      const c = ch.codePointAt(0);
      const zero = DIGIT_ZEROS.find((z) => c >= z && c <= z + 9);
      out += zero !== undefined ? String(c - zero) : MARKS[c] || ch;
    }
    return out;
  }

  // what was typed → a number (whole, or with cents: "7.50" or "7,50"),
  // null for nothing, false for something that isn't an amount (a
  // thousands mark is refused: "1,000" could be a thousand or one), or
  // "too_big" for one over AMOUNT_MAX (said as that: round L4, 2026-12-05)
  function parseAmount(raw) {
    const s = asciiDigits(String(raw == null ? "" : raw)).trim().replace(/\s/g, "");
    if (!s) return null;
    if (!/^\d+([.,]\d{1,2})?$/.test(s)) return false;
    const n = Number(s.replace(",", "."));
    return n <= AMOUNT_MAX ? n : "too_big";
  }

  // "$10.00" / "10,00 US$" / "¥7.5" — the reader's own way, never rounding
  // away what was offered (a currency without cents still shows them when
  // there are some); 0 or none: `free` ("Free ride")
  function amountText(amount, lang, currency, free) {
    if (amount == null || amount === 0) return free;
    try {
      return new Intl.NumberFormat(lang, { style: "currency", currency, maximumFractionDigits: 2 }).format(amount);
    } catch (_) {
      return `${amount} ${currency}`;
    }
  }

  return { AMOUNT_MAX, parseAmount, amountText };
});
