// The admin's history views (next batch, owner OK 2026-12-20 — Mastodon's
// resolved filter on reports, Discourse's review status filter): Reports
// "Open | Resolved", Appeals "Waiting | Decided", People "All | Approved |
// Rejected". Read-only, newest decision first; the switch says which view
// is shown; a search in People keeps its filter as you type.
import { journey, step, check, server, serverAsk, BASE } from "./cdp.mjs";

async function becomeAdmin(p, name) {
  const code = await serverAsk("admin_link");
  await p.goto(`${BASE}/admin/claim?code=${code}`);
  const r = await p.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}, admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, `${name}: made admin`, r);
}

const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;
async function submitAndWait(p, js, what) {
  const before = await p.eval(LANDED);
  await p.eval(`(${js}, true)`);
  await p.waitFor(`${LANDED} !== ${JSON.stringify(before)} && document.readyState !== "loading"`, what, 15000);
}

const shown = `(document.querySelector("nav.admin-views a[aria-current=page]") || {}).textContent`;
const names = `[...document.querySelectorAll("ul.admin-people > li .admin-person-text > strong")].map((s) => s.textContent.trim())`;

await journey("adminhistory: Resolved reports, Decided appeals, People's Approved and Rejected", async (browser) => {
  await server("history Hy");
  const ann = await browser.person("BT-HyAnn");
  await becomeAdmin(ann, "BT-HyAnn");

  step("Reports: Open first; a tap on Resolved shows what was decided — read-only");
  await ann.goto(`${BASE}/admin/reports`);
  check((await ann.eval(shown)) === "Open", "Open shown first");
  await ann.eval(`(document.querySelector('nav.admin-views a[href$="view=resolved"]').click(), true)`);
  await ann.waitFor(`location.search.includes("view=resolved") && document.readyState === "complete"`, "Resolved opened", 10000);
  check((await ann.eval(shown)) === "Resolved", "Resolved shown");
  check((await ann.eval(names)).includes("HyBo"), "HyBo's dismissed report there", await ann.eval(names));
  const row = await ann.eval(`[...document.querySelectorAll("ul.admin-people > li")].find((li) => li.textContent.includes("HyBo")).textContent`);
  check(row.includes("Dismissed") && row.includes("Rude in chat"), "what was decided, and the report", row);
  check(!(await ann.eval(`!!document.querySelector('form[action="/admin/reports/dismiss"], form[action="/admin/people/ban"]')`)), "nothing to act on");

  step("Appeals: Waiting first; Decided shows the kept ban and the appeal");
  await ann.goto(`${BASE}/admin/appeals`);
  check((await ann.eval(shown)) === "Waiting", "Waiting shown first");
  await ann.goto(`${BASE}/admin/appeals?view=decided`);
  check((await ann.eval(names)).includes("HyKim"), "HyKim's decided appeal there", await ann.eval(names));
  const kim = await ann.eval(`[...document.querySelectorAll("ul.admin-people > li")].find((li) => li.textContent.includes("HyKim")).textContent`);
  check(kim.includes("Ban kept") && kim.includes("I'm sorry"), "the decision and the appeal", kim);

  step("People: Approved, then a search typed — the filter kept, live");
  await ann.goto(`${BASE}/admin/people?view=approved`);
  check((await ann.eval(shown)) === "Approved", "Approved shown");
  const approved = await ann.eval(names);
  check(approved.includes("HyAmy") && !approved.includes("HyTed"), "approved only", approved);
  await ann.eval(`(() => { const i = document.querySelector('form.admin-search input[name="q"]'); i.focus(); i.value = "HyA"; i.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  // (the search's own answer — its words in the address — else this
  // proves nothing: the Approved list matched before it ran)
  await ann.waitFor(`new URL(location.href).searchParams.get("q") === "HyA"`, "the live search's answer", 10000);
  check(new URL(await ann.eval(`location.href`)).searchParams.get("view") === "approved", "the filter in the address", await ann.eval(`location.href`));
  check((await ann.eval(shown)) === "Approved", "still Approved after typing", await ann.eval(shown));
  // (BT-HyAnn's name has "HyA" in it, and she isn't approved: shown only
  // if the filter was dropped)
  check(JSON.stringify(await ann.eval(names)) === JSON.stringify(["HyAmy"]), "within the filter only", await ann.eval(names));

  // (cleanup batch — Fowler's optimistic offline lock, HTTP's If-Match: a
  // save from an old view refused and said, never applied over a newer
  // decision) two admins: Ann's page still shows HyW001 waiting when
  // another admin turns them down; her Approve is refused, said — the
  // other admin's turn-down stays, its reason too
  step("another admin turns HyW001 down; Ann, on her older page, approves — refused, said, the row kept greyed; still rejected, reason kept");
  // (cleanup batch — CSS Scroll Anchoring: what's in view kept still when
  // something above changes) a list long enough to scroll; the refused row
  // stays where her thumb was, though the page's note appears above it
  await server("make_waiting 12 HyW");
  await ann.goto(`${BASE}/admin/approvals`);
  check(await ann.eval(`document.documentElement.scrollHeight - innerHeight > 200`), "a list long enough to scroll (else this proves nothing)");
  const wRow = `[...document.querySelectorAll(".admin-person")].find((li) => li.textContent.includes("HyW001"))`;
  check(await ann.eval(`!!${wRow}`), "HyW001 waiting on Ann's page");
  // (round C1 — web.dev: hold the space when a server's answer changes the
  // page) the refused row stays, greyed, saying so: the row below (HyW002)
  // never slides up into its place. (Measured from the row itself: the
  // page's own failure note above the list moves both alike — kept in the
  // page by the owner's rule, 2026-12-15; its push down is the next batch's)
  const below = (row) => `(() => { const r = ${row}; const n = r && r.nextElementSibling; return n ? [n.textContent.includes("HyW002"), Math.round(n.getBoundingClientRect().top - r.getBoundingClientRect().top)] : null; })()`;
  const before = await ann.eval(below(wRow));
  check(before && before[0], "HyW002 the row below", before);
  const thumb = await ann.eval(`Math.round(${wRow}.getBoundingClientRect().top)`);
  await server("reject_named HyW001 Photo unclear");
  await submitAndWait(ann, `${wRow}.querySelector('form[action="/admin/approvals/approve"] button').click()`, "refused");
  const greyed = `[...document.querySelectorAll(".admin-person.admin-row-done")].find((li) => li.textContent.includes("HyW001"))`;
  check((await ann.eval(`${greyed} ? ${greyed}.textContent : ""`)).includes("Not approved — they were rejected meanwhile."), "the refused row kept, greyed, saying so", await ann.eval(`${greyed} ? ${greyed}.textContent : ""`));
  const after = await ann.eval(below(greyed));
  check(JSON.stringify(after) === JSON.stringify(before), "the row below still one row's height below it", { before, after });
  const still = await ann.eval(`Math.round(${greyed}.getBoundingClientRect().top)`);
  check(Math.abs(still - thumb) <= 1, "the refused row where her thumb was — the note above moved nothing in view", { thumb, still });
  const note = await ann.eval(`[...document.querySelectorAll("[data-result]")].map((n) => n.textContent).join(" | ")`);
  check(note.includes("Not approved — they were rejected meanwhile."), "said: rejected meanwhile", note);
  check(!(await ann.eval(`!!document.querySelector(".admin-undo-form")`)), "no Undo offered — nothing was done");
  await ann.goto(`${BASE}/admin/people?view=rejected&q=HyW001`);
  check(JSON.stringify(await ann.eval(names)) === JSON.stringify(["HyW001"]), "HyW001 still rejected", await ann.eval(names));
  check((await ann.eval(`document.querySelector("ul.admin-people").textContent`)).includes("Photo unclear"), "the other admin's reason kept", await ann.eval(`document.querySelector("ul.admin-people").textContent`));

  // (round C2) a refusal NOT about the row's state — the reason too long —
  // while another admin approved them meanwhile: the row gone, never kept
  // greyed with words that don't fit it (only a refusal saying what became
  // of that row keeps it)
  step("a refusal not about the row (reason too long), approved meanwhile: no greyed row with those words");
  await server("make_waiting 2 HyR");
  await ann.goto(`${BASE}/admin/approvals`);
  const rRow = `[...document.querySelectorAll(".admin-person")].find((li) => li.textContent.includes("HyR001"))`;
  check(await ann.eval(`!!${rRow}`), "HyR001 waiting on Ann's page");
  await ann.eval(`(() => { const r = ${rRow}; r.querySelector("details.admin-confirm").open = true; const t = r.querySelector("textarea[name=reason]"); t.removeAttribute("maxlength"); t.value = "x".repeat(2000); return true; })()`);
  await server("approve_named HyR001");
  await submitAndWait(ann, `${rRow}.querySelector('form[action="/admin/approvals/reject"] button[type=submit]').click()`, "refused: too long");
  const said = await ann.eval(`[...document.querySelectorAll("[data-result]")].map((n) => n.textContent).join(" | ")`);
  check(said.includes("That reason is too long."), "the refusal said in the page: too long", said);
  check(!(await ann.eval(`[...document.querySelectorAll(".admin-row-done")].some((li) => li.textContent.includes("HyR001"))`)), "no greyed HyR001 row with words that don't fit it", await ann.eval(`[...document.querySelectorAll(".admin-row-done")].map((li) => li.textContent).join(" | ")`));

  // (cleanup batch — another admin's done it: the state as it is, a calm
  // note, never silence, never an error) approved meanwhile: "Already
  // approved.", the row kept greyed saying so, no Undo
  step("another admin approves HyQ001 first; Ann's Approve: 'Already approved.' — no error, no Undo");
  await server("make_waiting 2 HyQ");
  await ann.goto(`${BASE}/admin/approvals`);
  const qRow = `[...document.querySelectorAll(".admin-person")].find((li) => li.textContent.includes("HyQ001"))`;
  check(await ann.eval(`!!${qRow}`), "HyQ001 waiting on Ann's page");
  await server("approve_named HyQ001");
  await submitAndWait(ann, `${qRow}.querySelector('form[action="/admin/approvals/approve"] button').click()`, "already approved");
  const qGrey = `[...document.querySelectorAll(".admin-person.admin-row-done")].find((li) => li.textContent.includes("HyQ001"))`;
  check((await ann.eval(`${qGrey} ? ${qGrey}.textContent : ""`)).includes("Already approved."), "the row kept, greyed: Already approved.", await ann.eval(`${qGrey} ? ${qGrey}.textContent : ""`));
  check(!(await ann.eval(`!!document.querySelector("[data-result]")`)), "no error said");
  check(!(await ann.eval(`!!(${qGrey} && ${qGrey}.querySelector(".admin-undo-form"))`)), "no Undo — it wasn't hers");

  step("People: Rejected shows the rejected");
  await ann.goto(`${BASE}/admin/people?view=rejected`);
  check((await ann.eval(shown)) === "Rejected", "Rejected shown");
  check(JSON.stringify(await ann.eval(names)) === JSON.stringify(["HyTed", "HyW001"]), "HyTed and HyW001", await ann.eval(names));

  // (next batch, owner OK 2026-12-20: Activity's bar, as the other lists')
  // another admin acts while Activity is open: the bar says so, the page
  // isn't reloaded under her; Refresh shows the new entry. (The page's next
  // look stood in for by coming back to it: the Page Visibility API)
  step("another admin acts while Activity is open: 'This list has changed.' — Refresh shows it");
  await server("make_waiting 1 HyX");
  await ann.goto(`${BASE}/admin/activity`);
  await ann.eval(`(window.__stay = 1, true)`);
  // (after a poll's answer — before one, "no bar" proves nothing: review
  // round N2)
  const POLLED = `(() => { if (!window.__pollWrap) { window.__pollWrap = 1; window.__polled = 0; const f = window.fetch; window.fetch = function (u) { const p = f.apply(this, arguments); if (String(u).includes("/admin/waiting")) p.then((r) => r.clone().json()).then(() => setTimeout(() => window.__polled++, 300), () => {}); return p; }; } return true; })()`;
  await ann.eval(POLLED);
  const polled0 = await ann.eval(`window.__polled`);
  await ann.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(`window.__polled > ${polled0}`, "a poll answered", 10000);
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 200))`);
  check(await ann.eval(`document.querySelector(".admin-changed").hidden`), "no bar while the list is as shown — after a poll");
  check(!(await ann.eval(`document.querySelector("ul.admin-activity").textContent`)).includes("Too dark"), "the new entry not there yet");
  await server("reject_named HyX001 Too dark");
  // (asked again while it waits — a poll already on its way, answered
  // before the reject, swallows one ask: review round N4)
  await ann.waitFor(`(document.dispatchEvent(new Event("visibilitychange")), !document.querySelector(".admin-changed").hidden)`, "the bar", 15000);
  check((await ann.eval(`window.__stay`)) === 1, "the page as it was — not reloaded under her");
  await submitAndWait(ann, `document.querySelector(".admin-changed button").click()`, "activity");
  check((await ann.eval(`document.querySelector("ul.admin-activity").textContent`)).includes("Too dark"), "Refresh: the new entry shown", await ann.eval(`document.querySelector("ul.admin-activity").textContent`));
  const polled1 = await ann.eval(`window.__polled`);
  await ann.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(`window.__polled > ${polled1}`, "a poll answered after Refresh", 10000);
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 200))`);
  check(await ann.eval(`document.querySelector(".admin-changed").hidden`), "the bar gone after Refresh — and stays, after a poll");

  // (round D1 — CSS Scroll Anchoring, both kinds at once) scrolled down —
  // the browsers' own anchoring at work too, never moving it twice — the
  // row's top off screen, its Approve under the thumb: that button's row
  // kept exactly where it was
  step("scrolled down, a row's top off screen, its Approve pressed and refused: the row where it was — never moved twice; the script alone (no browser anchoring, as Safari); never mid-scroll");
  await ann.phone(360, 640);
  // (round D2: run with the browser's own anchoring, and without it — the
  // script alone, as Safari before 27; and once more while a scroll goes on:
  // nothing moved then. Each counts the script's own scrollBy)
  for (const [n, anchoring, scrolling] of [[1, true, false], [2, false, false], [3, false, true]]) {
    const prefix = `HyS${n}`;
    await server(`make_waiting 12 ${prefix}`);
    await ann.goto(`${BASE}/admin/approvals`);
    await ann.eval(`(document.documentElement.style.overflowAnchor = ${anchoring ? '""' : '"none"'}, window.__by = 0, (() => { const b = window.scrollBy; window.scrollBy = function () { window.__by++; return b.apply(this, arguments); }; })(), true)`);
    const sRow = `[...document.querySelectorAll(".admin-person")].find((li) => li.textContent.includes("${prefix}005"))`;
    await ann.eval(`(() => { const r = ${sRow}; window.scrollTo(0, window.scrollY + r.getBoundingClientRect().top + 20); return true; })()`);
    await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 400))`);
    const pos = await ann.eval(`(() => { const r = ${sRow}; const b = r.querySelector('form[action="/admin/approvals/approve"] button').getBoundingClientRect(); return { y: window.scrollY, row: Math.round(r.getBoundingClientRect().top), btnSeen: b.bottom > 0 && b.top < innerHeight }; })()`);
    check(pos.y > 0 && pos.row < 0 && pos.btnSeen, `run ${n}: scrolled down; the row's top off screen, its Approve in view (else this proves nothing)`, pos);
    await server(`reject_named ${prefix}005 Blurry`);
    // (a flick going on: a scroll event every 40 ms until the answer lands —
    // and one as the answer itself arrives, so the save always lands
    // mid-scroll, however slow the machine: round D3)
    if (scrolling) await ann.eval(`(window.__flick = setInterval(() => window.dispatchEvent(new Event("scroll")), 40), (() => { const f = window.fetch; window.fetch = function () { return f.apply(this, arguments).then((res) => { window.dispatchEvent(new Event("scroll")); return res; }); }; })(), true)`);
    await submitAndWait(ann, `${sRow}.querySelector('form[action="/admin/approvals/approve"] button').click()`, `refused (run ${n})`);
    if (scrolling) await ann.eval(`(clearInterval(window.__flick), true)`);
    const sGrey = `[...document.querySelectorAll(".admin-person.admin-row-done")].find((li) => li.textContent.includes("${prefix}005"))`;
    const after = await ann.eval(`(() => { const g = ${sGrey}; return { at: g ? Math.round(g.getBoundingClientRect().top) : null, by: window.__by }; })()`);
    if (scrolling) {
      check(after.at !== null && after.by === 0, "a save landing mid-scroll: its row kept greyed, nothing moved by the script", after);
    } else {
      check(after.at !== null && Math.abs(after.at - pos.row) <= 1, `run ${n}: the row where it was — the note above moved nothing, never twice`, { before: pos.row, after });
      if (!anchoring) check(after.by === 1, "the script did it, once (the browser's anchoring off)", after);
    }
  }

  // (round C2 — web.dev: held space never hides content) a refused row's
  // words in a long language on a narrow phone (Tamil, Malayalam at 320
  // px): the greyed row holds them all — never spilling over the next
  // row's buttons
  // (round C3: and at 640 px — an iPad upright — where a row's buttons sit
  // beside the name, so the row is short)
  step("a refused row in Tamil and Malayalam at 320 px, English and Tamil at 640 px: its words inside it, never over the next row");
  for (const [w, lang, prefix] of [[320, "ta", "HyT"], [320, "ml", "HyM"], [640, "en", "HyE"], [640, "ta", "HyK"]]) {
    await ann.phone(w, 900);
    await server(`make_waiting 2 ${prefix}`);
    await ann.eval(`(document.cookie = "hoodride_lang=${lang}; path=/; SameSite=Lax", true)`);
    await ann.goto(`${BASE}/admin/approvals`);
    const row = `[...document.querySelectorAll(".admin-person")].find((li) => li.textContent.includes("${prefix}001"))`;
    check(await ann.eval(`!!${row}`), `${prefix}001 waiting (${lang})`);
    await server(`reject_named ${prefix}001 Blurry`);
    await submitAndWait(ann, `${row}.querySelector('form[action="/admin/approvals/approve"] button').click()`, `refused (${lang})`);
    const fit = await ann.eval(`(() => {
      const g = [...document.querySelectorAll(".admin-person.admin-row-done")].find((li) => li.textContent.includes("${prefix}001"));
      if (!g) return null;
      const n = g.nextElementSibling;
      const note = g.querySelector(".admin-done").getBoundingClientRect();
      return { lang: document.documentElement.lang, words: g.querySelector(".admin-done").textContent, inside: note.bottom <= g.getBoundingClientRect().bottom + 1, clear: !n || g.getBoundingClientRect().bottom <= n.getBoundingClientRect().top + 1, h: Math.round(g.getBoundingClientRect().height), sh: g.scrollHeight };
    })()`);
    const want = { ta: "ஒப்புதல் இல்லை — இதற்கிடையில் நிராகரிக்கப்பட்டது.", ml: "അംഗീകരിച്ചിട്ടില്ല — അതിനിടയിൽ നിരസിച്ചു.", en: "Not approved — they were rejected meanwhile." }[lang];
    check(fit && fit.lang === lang && fit.words === want && fit.inside && fit.clear, `the refused row's words inside it (${lang}, ${w} px)`, fit);
  }
  await ann.eval(`(document.cookie = "hoodride_lang=en; path=/; SameSite=Lax", true)`);
});
