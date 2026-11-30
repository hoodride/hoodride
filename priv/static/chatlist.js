// The chat list — shared by the browser (HoodChatList) and
// test_js/chatlist.test.mjs. ARCHITECTURE.md "Chat list".
//
// Like chat apps do (Messenger, Instagram, WhatsApp): the conversation with
// the newest message on top, unread ones bold (app.js), and how long ago
// its last message came — "now", "2m", "1h" — redrawn as time passes.
// Relative, not a clock time: Hood Ride's chats are short-lived.
(function (root, factory) {
  // (the message box counts with HoodMsgCount — msgcount.js, loaded first)
  if (typeof module === "object" && module.exports) module.exports = factory(require("./msgcount.js"));
  else root.HoodChatList = factory(root.HoodMsgCount);
})(typeof self !== "undefined" ? self : this, function (MsgCount) {
  // the words in the reader's language (i18n.js): HoodI18n in the page,
  // the file itself in the Node tests
  const I18n = typeof HoodI18n !== "undefined" ? HoodI18n : require("./i18n.js");
  const { t, tn } = I18n;
  const MIN = 60_000;
  const HOUR = 60 * MIN;
  const DAY = 24 * HOUR;

  // "now" | "5m" | "3h" | "2d" — a time slightly ahead (two clocks a hair
  // apart) reads "now"
  function ago(ms) {
    if (ms < MIN) return t("now");
    if (ms < HOUR) return t("{n}m", { n: Math.floor(ms / MIN) });
    if (ms < DAY) return t("{n}h", { n: Math.floor(ms / HOUR) });
    return t("{n}d", { n: Math.floor(ms / DAY) });
  }

  // the conversations, newest last message first (a copy). Server times are
  // whole seconds, so two last messages in the same second tie: the later
  // one has the higher server id (lastId; owner, 2026-11-07 — after a reload
  // the older chat could sit on top). Still tied: the given order
  function newestFirst(chats) {
    const id = (c) => (typeof c.lastId === "number" ? c.lastId : -1);
    return chats
      .map((c, i) => [c, i])
      .sort((x, y) => y[0].lastAt - x[0].lastAt || id(y[0]) - id(x[0]) || x[1] - y[1])
      .map(([c]) => c);
  }

  // how far the server's clock is ahead of this phone's (ms): the server's
  // time when the phone read `phoneNow`. Unknown: 0 (trust the phone).
  function skew(serverNowMs, phoneNow) {
    return typeof serverNowMs === "number" ? serverNowMs - phoneNow : 0;
  }

  // a server timestamp (seconds) on this phone's clock (ms)
  function localAt(serverSeconds, skewMs) {
    return serverSeconds * 1000 - skewMs;
  }

  // ── the message box's limit. A WARNING, never a cut: GOV.UK and the
  // Scottish Government design systems ("non-destructive… a warning instead
  // of losing any of it"). The counter shows from 80% (GOV.UK's threshold
  // option).
  //   - 160, counted as X counts a post (owner, 2026-11-22 — HoodMsgCount:
  //     a letter 1, CJK and the rest 2, an emoji 2 however many pieces). An
  //     SMS's length: an address and directions fit.
  //   - 640 bytes, the server's own cap (Hoodride.Limits message_bytes): 160
  //     of the heaviest letters weighing 1 are 480, 80 of the rest 320 — but
  //     a message stuffed with heavy emoji (a family is 25 bytes) can weigh
  //     160 and carry kilobytes; past 640 it's "too long" here too, never a
  //     count that says it fits and then the server refusing it.
  // The server counts the same way with the same rules (Hoodride.MsgCount).
  const MAX_CHARS = 160;
  const COUNT_FROM = 128;
  const MAX_BYTES = 640;

  function count(text) {
    return MsgCount.count(text);
  }

  // UTF-8 bytes, as the server counts them
  function bytes(text) {
    return new TextEncoder().encode(String(text)).length;
  }

  // n characters (and its bytes, if known) → { show, over, text }
  function limit(n, size = 0) {
    if (size > MAX_BYTES) return { show: true, over: true, text: t("Too long — shorten your message to send") };
    const over = n > MAX_CHARS;
    return {
      show: n >= COUNT_FROM,
      over,
      text: over
        // (no unit: the count is X's — a CJK letter or an emoji 2 — so
        // "20 characters left" promised a Japanese user twice the room;
        // owner, 2026-11-30)
        ? tn("{count} too many", "{count} too many", n - MAX_CHARS)
        : tn("{count} left", "{count} left", MAX_CHARS - n),
    };
  }

  // an unread count on a badge: the number, "99+" past 99 (the common
  // badge cap: Material-style badges, Siemens iX)
  function unreadLabel(n) {
    return n > 99 ? "99+" : String(n);
  }

  // a chat's line in the list: what you typed and didn't send over its last
  // message — shown after "Draft", as WhatsApp (owner, 2026-11-07). A chat
  // the reload brought as a summary, not opened yet (light reload,
  // 2026-11-08): its last message's preview — unless something newer
  // came while it waits to load
  function preview(chat) {
    const draft = (chat.draft || "").trim();
    if (draft) return { draft: true, text: draft };
    const last = chat.msgs[chat.msgs.length - 1];
    const s = chat.summary && chat.summary.last;
    // (a note put back by a reload, older than the summary's last message —
    // `behind`: that message is the newer one; restoreRequestNote)
    if (last && !(last.behind && s)) return { draft: false, text: last.text };
    return { draft: false, text: s ? s.preview : "" };
  }

  // a rebuild (a reconnect, reopening the app) starts the chats over from
  // the server: what it doesn't hold comes back from here — every draft,
  // and, while the chat window is open, the chats nothing was sent in yet
  // (✕ drops those anyway). held: [{id, server, msgs, draft}]
  function carried(held, panelOpen) {
    return held
      .filter((c) => (c.draft || "").trim() || (panelOpen && !c.server && !c.msgs.length))
      .map((c) => ({ id: c.id, draft: c.draft || "" }));
  }

  return { ago, newestFirst, skew, localAt, MAX_CHARS, COUNT_FROM, MAX_BYTES, count, bytes, limit, unreadLabel, preview, carried };
});
