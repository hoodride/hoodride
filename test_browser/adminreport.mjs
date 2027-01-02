// Reports (admin batch 2, part 4 — owner, 2026-12-11; Hoodride.Reports): a
// rider reports a driver from his card — a reason, details, "Also block"
// ticked — and he's gone from her map (blocked); the admin sees him on the
// Reports page (the menu's badge), how many reported him and why, and
// dismisses it. He's never told.
import { journey, step, check, server, serverAsk, BASE, HOME } from "./cdp.mjs";
import { goOnline, sees } from "./app.mjs";
// (a page landed: loaded, or put in place after a save — admin.js
// counts those on <html data-swaps>: owner, 2026-12-15)
const LANDED = `(performance.timeOrigin + ":" + document.documentElement.getAttribute("data-swaps"))`;

const text = (p) => p.eval(`document.body.innerText`);

async function becomeAdmin(p, name) {
  const code = await serverAsk("admin_link");
  await p.goto(`${BASE}/admin/claim?code=${code}`);
  const r = await p.eval(
    `fetch("/api/dev_login", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({name: ${JSON.stringify(name)}, admin: true})}).then((r) => r.json())`
  );
  check(r.admin === true, `${name}: made admin`, r);
}

async function submitAndWait(p, js, what) {
  const before = await p.eval(LANDED);
  await p.eval(`(${js}, true)`);
  await p.waitFor(`${LANDED} !== ${JSON.stringify(before)} && document.readyState !== "loading"`, what, 15000);
}

await journey("adminreport: a rider reports a driver from his card (and blocks him); the admin sees it on Reports and dismisses it", async (browser) => {
  await server("admin_reset");

  step("Bo drives; Cy rides and sees his car; Ann is an admin");
  const bo = await browser.person("BT-RepBo", { latitude: HOME.latitude + 0.004, longitude: HOME.longitude });
  await goOnline(bo);
  const boId = await bo.id();
  const cy = await browser.person("BT-RepCy");
  await sees(cy, boId, "(Bo's car)");
  const ann = await browser.person("BT-RepAnn");
  await becomeAdmin(ann, "BT-RepAnn");

  step("Cy opens Bo's card: Report — a reason, details; Also block ticked");
  await cy.eval(`(openMarkerCard(realPeersById.get(${boId}), "driver"), true)`);
  await cy.waitFor(`!document.getElementById("peer-card").classList.contains("hidden") && !document.getElementById("btn-msg").disabled`, "the card, named");
  check(!(await cy.eval(`document.getElementById("peer-report").classList.contains("hidden")`)), "Report on the card");
  // (round 42) Block and Report, stacked on the card: each a target a thumb
  // can hit — at least 24 px tall (WCAG 2.2, 2.5.8); they were about 20,
  // 2 px apart
  const targets = await cy.eval(`["peer-block", "peer-report"].map((id) => Math.round(document.getElementById(id).getBoundingClientRect().height))`);
  check(targets.every((h) => h >= 24), "Block and Report: each at least 24 px tall", targets);
  await cy.click("peer-report");
  await cy.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report sheet");
  check((await cy.eval(`document.getElementById("report-title").textContent`)) === "Report BT-RepBo", "named");
  // (round 42) a first name of one long word (30 letters, the most there can be): the
  // sheet's title and "Also block {name}" wrap — the sheet never scrolled
  // sideways on a small phone
  await cy.phone(320, 640);
  const longName = await cy.eval(`(() => {
    const t = document.getElementById("report-title"), l = document.getElementById("report-block-label"), was = [t.textContent, l.textContent];
    t.textContent = "Report Wolfeschlegelsteinhausenbergen"; l.textContent = "Also block Wolfeschlegelsteinhausenbergen";
    // (the words' own extent — a block's box is the sheet's width however
    // far its text runs past it)
    const words = (e) => { const r = document.createRange(); r.selectNodeContents(e); return Math.round(r.getBoundingClientRect().right); };
    const sheet = document.getElementById("report-sheet"), out = { sideways: sheet.scrollWidth > sheet.clientWidth + 1, title: words(t), label: words(l), edge: Math.round(sheet.getBoundingClientRect().right) };
    [t.textContent, l.textContent] = was;
    return out;
  })()`);
  check(!longName.sideways && longName.title <= longName.edge && longName.label <= longName.edge, "a long name: the sheet's words wrap, nothing sideways", longName);
  await cy.normalView();
  check(await cy.eval(`document.getElementById("report-also-block").checked`), "Also block: ticked");
  // (no reason picked: asked for one, nothing sent)
  await cy.click("report-send");
  await cy.waitFor(`document.getElementById("report-error").textContent === "Pick a reason"`, "asked for a reason");
  await cy.eval(`(document.querySelector('input[name="report-reason"][value="unsafe_driving"]').checked = true, document.getElementById("report-details").value = "Ran a red light", true)`);
  await cy.click("report-send");
  await cy.waitFor(`document.getElementById("report-sheet").classList.contains("hidden") && document.getElementById("toast").textContent === "Report sent"`, "Report sent", 10000);

  step("blocked too: Bo gone from Cy's map — the block's own word in the banner");
  await cy.waitFor(`!realEntries.has(${boId})`, "Bo's car gone from her map", 10000);
  await cy.waitFor(`(b => !b.classList.contains("hidden") && b.textContent.startsWith("Blocked."))(document.getElementById("banner"))`, "Blocked.", 10000);

  step("Ann: the menu's badge; Reports — Bo, reported by one, why; Dismiss");
  await ann.goto(`${BASE}/admin`);
  const badge = await ann.eval(`(document.querySelector('nav.admin-nav a[href="/admin/reports"] .admin-badge') || {}).textContent`);
  check(badge === "1", "Reports: 1", badge);
  await ann.goto(`${BASE}/admin/reports`);
  const t = await text(ann);
  check(t.includes("BT-RepBo") && t.includes("Reported by 1 person") && t.includes("Unsafe driving") && t.includes("Ran a red light") && t.includes("BT-RepCy"), "the report, whole", t);
  // (the confirm folds' tap guards — double-clicks, iPhone double taps, a
  // press just after a fold opens or shuts: journey adminfold, round B7)
  await ann.eval(`(document.querySelector('[id^="dismiss-fold-"]').open = true, true)`);
  await submitAndWait(ann, `document.querySelector('form[action="/admin/reports/dismiss"] button').click()`, "dismissed");
  check((await text(ann)).includes("No reports waiting"), "none left", await text(ann));
  // (round 6/7) the last one dismissed: the list empty on the new page —
  // Bo's row kept all the same, greyed, above the note
  const lastDone = await ann.eval(`(() => {
    const ul = document.querySelector("ul.admin-people"), note = document.querySelector("[data-empty]");
    const row = ul && ul.querySelector(".admin-row-done");
    return { row: !!row && row.textContent.includes("BT-RepBo"), says: row ? (row.querySelector(".admin-done") || {}).textContent : "", above: !!(ul && note && ul.compareDocumentPosition(note) & Node.DOCUMENT_POSITION_FOLLOWING) };
  })()`);
  check(lastDone.row && lastDone.says === "Dismissed" && lastDone.above, "the last one: Bo's row kept, greyed, 'Dismissed.', above the note", lastDone);

  // (owner, 2026-12-13: as the app's update bar) the list changes while
  // the page is open: the menu's badge follows and a bar says so, with
  // Refresh — never a reload under the admin's hands. (The page's next
  // look stood in for by coming back to it: the Page Visibility API)
  step("a report sent while Reports is open: the badge follows, 'This list has changed.' — Refresh shows it");
  await ann.eval(`(window.__stay = 1, true)`);
  check(await ann.eval(`document.querySelector(".admin-changed").hidden`), "no bar while the list is as shown");
  await server(`report ${await cy.id()} ${await bo.id()}`);
  await ann.eval(`(document.dispatchEvent(new Event("visibilitychange")), true)`);
  await ann.waitFor(`!document.querySelector(".admin-changed").hidden`, "the bar", 10000);
  check((await ann.eval(`(document.querySelector('nav.admin-nav a[href="/admin/reports"] .admin-badge') || {}).textContent`)) === "1", "the badge: 1");
  // (owner, 2026-12-31) the tab's own number too, by itself; Appeals none
  check((await ann.eval(`(document.querySelector('nav.admin-tabs a[href="/admin/reports"] .admin-badge') || {}).textContent`)) === "1", "the Reports tab: 1, without a reload");
  check((await ann.eval(`!!document.querySelector('nav.admin-tabs a[href="/admin/appeals"] .admin-badge')`)) === false, "the Appeals tab: no number");
  check((await ann.eval(`window.__stay`)) === 1 && (await text(ann)).includes("No reports waiting"), "the page as it was — not reloaded under her");
  // (round 66) the bar's Refresh sits in its line: no empty band above
  check(await ann.eval(`(b => { b.hidden = false; const m = getComputedStyle(b.querySelector("button")).marginTop; b.hidden = false; return m; })(document.querySelector(".admin-changed"))`) === "0px", "Refresh: no top margin");
  // (owner, 2026-12-15: in place) the Dismiss said in its corner, the
  // address without its one-time "done" — a Refresh or reload never says it
  // again
  check(!(await ann.eval(`location.search`)).includes("done="), "after Dismiss: the address its own", await ann.eval(`location.href`));
  // (review round 1) an address still carrying the last action's word — a
  // browser that loads pages itself: the Refresh asks without it
  await ann.eval(`(history.replaceState(history.state, "", location.pathname + "?done=dismissed"), document.querySelectorAll(".admin-toast").forEach((t) => t.remove()), true)`);
  await submitAndWait(ann, `document.querySelector(".admin-changed button").click()`, "reports");
  check((await text(ann)).includes("while the page was open"), "Refresh: the new report shown", await text(ann));
  // (round 66) the note was said once — not again as if just done
  check((await ann.eval(`!document.querySelector("main").innerText.includes("Dismissed") && !document.querySelector("main .admin-ok") && !location.search.includes("done=")`)) === true, "Refresh: the old note gone", await ann.eval(`location.search`));
  check((await ann.eval(`(document.querySelector(".admin-toast") || {}).textContent || ""`)) !== "Dismissed", "Refresh: not said again in its corner");
  await submitAndWait(ann, `document.querySelector('form[action="/admin/reports/dismiss"] button').click()`, "dismissed");

  step("Bo was never told: no banner, still online");
  check(await bo.eval(`state.online && !document.getElementById("banner").textContent.includes("report")`), "nothing said to him");

  // (review round 1) a quick double tap on the sheet's Cancel: closed, the
  // second tap on its fading backdrop — nothing else, no page error
  step("Dan drives too; Cy opens his report sheet and double-taps Cancel: closed, nothing else");
  const dan = await browser.person("BT-RepDan", { latitude: HOME.latitude - 0.004, longitude: HOME.longitude });
  await goOnline(dan);
  const danId = await dan.id();
  await sees(cy, danId, "(Dan's car)");
  const openReport = async () => {
    await cy.eval(`(openMarkerCard(realPeersById.get(${danId}), "driver"), true)`);
    await cy.waitFor(`!document.getElementById("peer-card").classList.contains("hidden") && !document.getElementById("btn-msg").disabled`, "Dan's card, named");
    await cy.click("peer-report");
    await cy.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report sheet");
  };
  await openReport();
  // (the standard — a positive sign, never a guessed sleep: Cancel laid out,
  // with its size and place, so the taps can land; the sheet opens with no
  // animation, only its close fades — rounds 31–32)
  await cy.waitFor(`(() => { const r = document.getElementById("report-cancel").getBoundingClientRect(); return r.width > 0 && r.height > 0; })()`, "Cancel laid out", 5000);
  const cancelAt = await cy.eval(`(() => { const r = document.getElementById("report-cancel").getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
  await cy.fingerTaps([cancelAt, cancelAt], { holdMs: 40, gapMs: 50, pauseMs: 0 });
  await cy.waitFor(`!document.querySelector(".closing")`, "faded", 5000);
  check(await cy.eval(`document.getElementById("report-sheet").classList.contains("hidden") && realEntries.has(${danId})`), "closed; Dan still on her map");
  check(cy.errors.length === 0, "no page error", cy.errors);

  // (review round 1) the sheet closed before the server answered: the
  // report went all the same — so does the block she asked for
  step("Cy reports Dan, closing the sheet before the answer: Report sent — and Dan blocked, as she asked");
  await cy.eval(`(closePeerCard(), true)`);
  await openReport();
  await cy.eval(`(document.getElementById("toast").textContent = "", document.querySelector('input[name="report-reason"][value="scam"]').checked = true, document.getElementById("report-send").click(), document.getElementById("report-cancel").click(), true)`);
  await cy.waitFor(`document.getElementById("toast").textContent === "Report sent"`, "Report sent", 10000);
  await cy.waitFor(`!realEntries.has(${danId})`, "Dan gone from her map (blocked)", 10000);

  // (review round 2) reported already: said in a banner when the sheet had
  // closed (it was silent); "Also block" ticked: the block done all the
  // same (an earlier Send's lost answer left her reported, never blocked)
  step("Eli drives; Cy reports him (no block); again with the sheet closed at once — the banner says so");
  const eli = await browser.person("BT-RepEli", { latitude: HOME.latitude, longitude: HOME.longitude + 0.004 });
  await goOnline(eli);
  const eliId = await eli.id();
  await sees(cy, eliId, "(Eli's car)");
  const reportEli = async (js) => {
    await cy.eval(`(closePeerCard(), openMarkerCard(realPeersById.get(${eliId}), "driver"), true)`);
    await cy.waitFor(`!document.getElementById("peer-card").classList.contains("hidden") && !document.getElementById("btn-msg").disabled`, "Eli's card, named");
    await cy.click("peer-report");
    await cy.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report sheet");
    await cy.eval(`(document.getElementById("toast").textContent = "", document.getElementById("banner").textContent = "", document.querySelector('input[name="report-reason"][value="other"]').checked = true, ${js}, true)`);
  };
  // (owner OK 2026-12-11) the first Send's answer lost (a timeout): asked
  // again — the server's answer said, never "Couldn't send" for one that
  // may have gone through
  await cy.eval(`(() => {
    const real = userChannel.push.bind(userChannel);
    let n = 0;
    window.__realPush = real;
    userChannel.push = (ev, payload, ms) => {
      if (ev !== "report" || n >= 3) return real(ev, payload, ms);
      n++;
      // (the first answer lost; the resend refused by the minute's budget —
      // round 16: "Couldn't send" for one that may have gone through)
      const fake = n === 1
        ? { receive: (s, cb) => (s === "timeout" && setTimeout(cb, 50), fake) }
        : n === 2
        ? { receive: (s, cb) => (s === "error" && setTimeout(() => cb({ reason: "rate_limited" }), 50), fake) }
        // (round 28: "busy" — the database refusing for now — asked again too)
        : { receive: (s, cb) => (s === "error" && setTimeout(() => cb({ reason: "busy" }), 50), fake) };
      return fake;
    };
    return true;
  })()`);
  await reportEli(`document.getElementById("report-also-block").checked = false, document.getElementById("report-send").click()`);
  await cy.waitFor(`document.getElementById("toast").textContent === "Report sent"`, "the first answer lost, the resends refused for now: asked again — Report sent", 45000);
  check(!(await cy.eval(`document.getElementById("banner").textContent.includes("Couldn't send") || document.getElementById("report-error").textContent.includes("Couldn't send")`)), "never 'Couldn't send'");
  await cy.eval(`(userChannel.push = window.__realPush, true)`);
  check(await cy.eval(`realEntries.has(${eliId})`), "Eli not blocked");
  await reportEli(`document.getElementById("report-also-block").checked = false, document.getElementById("report-send").click(), document.getElementById("report-cancel").click()`);
  await cy.waitFor(`(b => !b.classList.contains("hidden") && b.textContent.startsWith("You've already reported"))(document.getElementById("banner"))`, "the banner: already reported", 10000);

  step("Cy reports Eli again, Also block ticked: already reported — and he's blocked, as she asked");
  await reportEli(`document.getElementById("report-also-block").checked = true, document.getElementById("report-send").click()`);
  await cy.waitFor(`document.getElementById("report-sheet").classList.contains("hidden") && document.getElementById("toast").textContent.startsWith("You've already reported")`, "the sheet closed, said", 10000);
  await cy.waitFor(`!realEntries.has(${eliId})`, "Eli gone from her map (blocked)", 10000);
  // (round 17) a report still being sent — its resend held — the sheet
  // closed and opened again, Send again: it joins the one being sent (one
  // resend, one answer, one block); and the person kept while it's sent
  step("Fin: a report's resend held, the sheet reopened, Send again — joined: one answer, one block; Fin kept meanwhile");
  const fin = await browser.person("BT-RepFin", { latitude: HOME.latitude - 0.004, longitude: HOME.longitude + 0.004 });
  await goOnline(fin);
  const finId = await fin.id();
  await sees(cy, finId, "(Fin's car)");
  await cy.eval(`(() => {
    const real = userChannel.push.bind(userChannel);
    window.__realPush = real;
    window.__reports = 0;
    window.__blocks = 0;
    userChannel.push = (ev, payload, ms) => {
      if (ev === "block") window.__blocks++;
      if (ev !== "report") return real(ev, payload, ms);
      window.__reports++;
      if (window.__reports === 1) {
        const fake = { receive: (s, cb) => (s === "timeout" && setTimeout(cb, 50), fake) };
        return fake;
      }
      // (the resend: held until the test lets it go)
      const hooks = [];
      window.__release = () => { const p = real(ev, payload, ms); for (const [s, cb] of hooks) p.receive(s, cb); };
      const fake = { receive: (s, cb) => (hooks.push([s, cb]), fake) };
      return fake;
    };
    return true;
  })()`);
  const reportFin = async () => {
    await cy.eval(`(closePeerCard(), openMarkerCard(realPeersById.get(${finId}), "driver"), true)`);
    await cy.waitFor(`!document.getElementById("peer-card").classList.contains("hidden") && !document.getElementById("btn-msg").disabled`, "Fin's card, named");
    await cy.click("peer-report");
    await cy.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report sheet");
    await cy.eval(`(document.getElementById("toast").textContent = "", document.querySelector('input[name="report-reason"][value="other"]').checked = true, document.getElementById("report-also-block").checked = true, document.getElementById("report-send").click(), true)`);
  };
  await reportFin();
  await cy.waitFor(`typeof window.__release === "function"`, "the resend held");
  await cy.eval(`(document.getElementById("report-cancel").click(), true)`);
  check(await cy.eval(`peerInUse(realPeersById.get(${finId})) && reportSending.has(realPeersById.get(${finId}))`), "Fin kept while his report is sent");
  await reportFin();
  await cy.waitFor(`document.getElementById("report-error").textContent === "Checking…"`, "the second Send: Checking… (joined)");
  check((await cy.eval(`window.__reports`)) === 2, "no second report sent", await cy.eval(`window.__reports`));
  await cy.eval(`(window.__release(), true)`);
  await cy.waitFor(`document.getElementById("report-sheet").classList.contains("hidden") && document.getElementById("toast").textContent === "Report sent"`, "one answer: Report sent", 10000);
  await cy.waitFor(`!realEntries.has(${finId})`, "Fin blocked", 10000);
  // (the standard: no report left being sent — nothing more can block —
  // then counted once; never a sleep: round 30)
  await cy.waitFor(`reportSending.size === 0`, "no report still being sent", 10000);
  check((await cy.eval(`window.__blocks`)) === 1 && (await cy.eval(`window.__reports`)) === 2, "one block, two report pushes", [await cy.eval(`window.__blocks`), await cy.eval(`window.__reports`)]);
  await cy.eval(`(userChannel.push = window.__realPush, true)`);

  // (round 36) "Pick a reason", then a reason picked and Send: the old
  // message gone while the report is sent
  step("'Pick a reason', then a reason and Send: the old message gone while it's sent");
  await cy.eval(`(() => {
    window.__realPush36 = userChannel.push.bind(userChannel);
    userChannel.push = (ev, p, ms) => {
      if (ev !== "report") return window.__realPush36(ev, p, ms);
      const fake = { receive: () => fake };
      window.__sent36 = true;
      return fake;
    };
    const z = { id: 987654322, name: "Zoe" };
    realPeersById.set(z.id, z);
    window.__zoe = z;
    openReportSheet(z, document.getElementById("peer-report"));
    document.getElementById("report-send").click();
    return true;
  })()`);
  await cy.waitFor(`document.getElementById("report-error").textContent === "Pick a reason"`, "asked for a reason");
  await cy.eval(`(document.querySelector('input[name="report-reason"][value="other"]').checked = true, document.getElementById("report-also-block").checked = false, document.getElementById("report-send").click(), true)`);
  await cy.waitFor(`window.__sent36 === true`, "the report on its way");
  check(await cy.eval(`document.getElementById("report-error").classList.contains("hidden")`), "'Pick a reason' gone while it's sent");
  await cy.eval(`(userChannel.push = window.__realPush36, reportSending.delete(window.__zoe), closeReportSheet(), realPeersById.delete(window.__zoe.id), true)`);

  // (round 18) the day's limit reached, "Also block" ticked: the limit
  // said — and the block she asked for done all the same (as "already
  // reported" does)
  step("Gus: the day's report limit reached, Also block ticked — said so, and Gus blocked");
  const gus = await browser.person("BT-RepGus", { latitude: HOME.latitude + 0.004, longitude: HOME.longitude + 0.004 });
  await goOnline(gus);
  const gusId = await gus.id();
  await sees(cy, gusId, "(Gus's car)");
  await cy.eval(`(() => {
    const real = userChannel.push.bind(userChannel);
    window.__realPush = real;
    userChannel.push = (ev, payload, ms) => {
      if (ev !== "report") return real(ev, payload, ms);
      const fake = { receive: (s, cb) => (s === "error" && setTimeout(() => cb({ reason: "reports_today" }), 50), fake) };
      return fake;
    };
    return true;
  })()`);
  await cy.eval(`(closePeerCard(), openMarkerCard(realPeersById.get(${gusId}), "driver"), true)`);
  await cy.waitFor(`!document.getElementById("peer-card").classList.contains("hidden") && !document.getElementById("btn-msg").disabled`, "Gus's card, named");
  await cy.click("peer-report");
  await cy.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report sheet");
  await cy.eval(`(document.getElementById("toast").textContent = "", document.querySelector('input[name="report-reason"][value="other"]').checked = true, document.getElementById("report-also-block").checked = true, document.getElementById("report-send").click(), true)`);
  await cy.waitFor(`document.getElementById("toast").textContent.startsWith("You've sent too many reports today")`, "the limit said", 10000);
  await cy.waitFor(`!realEntries.has(${gusId})`, "Gus blocked, as she asked", 10000);
  await cy.eval(`(userChannel.push = window.__realPush, true)`);

  // (owner, 2026-12-12) an admin turned Cy's reporting off: told so — the
  // server's word — and Also block done all the same (a block is her own
  // safety, never taken away); on again after
  step("Cy's reporting turned off by an admin: said so, and Hal blocked as she asked");
  const hal = await browser.person("BT-RepHal", { latitude: HOME.latitude + 0.0045, longitude: HOME.longitude + 0.0045 });
  await goOnline(hal);
  const halId = await hal.id();
  await sees(cy, halId, "(Hal's car)");
  const cyId = await cy.id();
  await server(`reports_off ${cyId}`);
  // (round 63: told live — then, as an app that missed it (offline a
  // moment), not knowing: the form opens, Send refused, said)
  await cy.waitFor(`state.reportsOff === true`, "told live: reporting off", 10000);
  await cy.eval(`(state.reportsOff = false, true)`);
  await cy.eval(`(closePeerCard(), openMarkerCard(realPeersById.get(${halId}), "driver"), true)`);
  await cy.waitFor(`!document.getElementById("peer-card").classList.contains("hidden") && !document.getElementById("btn-msg").disabled`, "Hal's card, named");
  await cy.click("peer-report");
  await cy.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report sheet");
  await cy.eval(`(document.getElementById("toast").textContent = "", document.querySelector('input[name="report-reason"][value="other"]').checked = true, document.getElementById("report-also-block").checked = true, document.getElementById("report-send").click(), true)`);
  await cy.waitFor(`(t => !t.classList.contains("hidden") && t.textContent.startsWith("Reporting is turned off for your account"))(document.getElementById("toast"))`, "reporting off, said", 10000);
  await cy.waitFor(`!realEntries.has(${halId})`, "Hal blocked, as she asked", 10000);

  // (owner, 2026-12-12: the standard — a temporary limit explained where
  // it's tried) learned once: from now on said ON TAP, the form never
  // opened; and on a fresh page too (the state says so)
  step("reporting still off: said on tap — no form; on a fresh page too");
  const ivy = await browser.person("BT-RepIvy", { latitude: HOME.latitude + 0.005, longitude: HOME.longitude + 0.005 });
  await goOnline(ivy);
  const ivyId = await ivy.id();
  await sees(cy, ivyId, "(Ivy's car)");
  const tapIvy = async () => {
    await cy.eval(`(closePeerCard(), document.getElementById("toast").textContent = "", openMarkerCard(realPeersById.get(${ivyId}), "driver"), true)`);
    await cy.waitFor(`!document.getElementById("peer-card").classList.contains("hidden") && !document.getElementById("btn-msg").disabled`, "Ivy's card, named");
    await cy.click("peer-report");
  };
  await tapIvy();
  await cy.waitFor(`(t => !t.classList.contains("hidden") && t.textContent.startsWith("Reporting is turned off for your account"))(document.getElementById("toast"))`, "said on tap", 5000);
  check(await cy.eval(`document.getElementById("report-sheet").classList.contains("hidden")`), "the form never opened");
  check(!(await cy.eval(`document.getElementById("peer-block").classList.contains("hidden")`)), "Block still offered on the card");
  await cy.eval(`(window.__marker = 1, location.reload(), true)`);
  await cy.waitFor(`window.__marker === undefined && typeof hydrated !== "undefined" && hydrated`, "Cy's page again", 30000);
  await sees(cy, ivyId, "(Ivy's car, after the reload)");
  await tapIvy();
  await cy.waitFor(`(t => !t.classList.contains("hidden") && t.textContent.startsWith("Reporting is turned off for your account"))(document.getElementById("toast"))`, "said on tap, fresh page", 5000);
  check(await cy.eval(`document.getElementById("report-sheet").classList.contains("hidden")`), "the form never opened, fresh page");

  // …and on again: the next state lets the form open
  step("reporting on again: the form opens");
  // (round 63) told live — no reload: "off" said on tap after "Allow
  // reports again" until one, untrue
  await server(`reports_on ${cyId}`);
  await cy.waitFor(`state.reportsOff === false`, "told live: reporting is on", 10000);
  await tapIvy();
  await cy.waitFor(`!document.getElementById("report-sheet").classList.contains("hidden")`, "the report form, open again", 5000);

  // (round 63) turned off while the form was open, Also block NOT ticked:
  // said in the form — nothing blocked; from then on said on tap
  step("turned off while the form is open, no block asked: said, the form closed, nobody blocked");
  await server(`reports_off ${cyId}`);
  await cy.eval(`(document.getElementById("report-error").classList.add("hidden"), document.querySelector('input[name="report-reason"][value="other"]').checked = true, document.getElementById("report-also-block").checked = false, document.getElementById("report-send").click(), true)`);
  // (as on tap: the form closed, said — Send again could only be refused)
  await cy.waitFor(`(t => !t.classList.contains("hidden") && t.textContent.startsWith("Reporting is turned off for your account"))(document.getElementById("toast")) && document.getElementById("report-sheet").classList.contains("hidden")`, "said; the form closed", 10000);
  check(await cy.eval(`realEntries.has(${ivyId})`), "Ivy not blocked (not asked)");
  check(await cy.eval(`state.reportsOff === true`), "known: said on tap from now on");
  await server(`reports_on ${cyId}`);
  // (told before the next step taps Report: else the sheet stayed shut,
  // "off" said — the next step's "answered" never came: round 8, two in
  // five runs)
  await cy.waitFor(`state.reportsOff === false`, "told live: reporting is on again", 10000);

  // (round 20) reporting someone whose account is gone ("none"): said as
  // that — never "Couldn't send — try again", which can't work
  step("a report on an account that's gone: 'isn't available right now', not 'try again'");
  await cy.eval(`(() => {
    const real = userChannel.push.bind(userChannel);
    window.__realPush = real;
    userChannel.push = (ev, payload, ms) => {
      if (ev !== "report") return real(ev, payload, ms);
      const fake = { receive: (s, cb) => (s === "error" && setTimeout(() => cb({ reason: "none" }), 50), fake) };
      return fake;
    };
    // (someone this phone knows — the sheet opens only for them)
    const zed = { id: 987654321, name: "Zed" };
    realPeersById.set(zed.id, zed);
    window.__zed = zed;
    openReportSheet(zed, document.getElementById("peer-report"));
    document.querySelector('input[name="report-reason"][value="other"]').checked = true;
    document.getElementById("report-also-block").checked = false;
    document.getElementById("report-send").click();
    return true;
  })()`);
  // (shown, not only text: a hidden line keeps the last sheet's words —
  // round 36)
  await cy.waitFor(`!document.getElementById("report-error").classList.contains("hidden") && document.getElementById("report-error").textContent.length > 0 && document.getElementById("report-error").textContent !== "Checking…" && document.getElementById("report-error").textContent !== "Pick a reason"`, "answered", 10000);
  check((await cy.eval(`document.getElementById("report-error").textContent`)) === "Zed isn't available right now", "said as gone", await cy.eval(`document.getElementById("report-error").textContent`));
  await cy.eval(`(userChannel.push = window.__realPush, closeReportSheet(), realPeersById.delete(window.__zed.id), true)`);

  // (round 40: the answers no journey reached) "Also block" not ticked:
  // "already reported" and the day's limit said in the sheet, nothing
  // blocked; every try unanswered: "Couldn't send — try again" after the
  // resends; no connection at all: "Can't reach"
  step("without Also block: 'already reported' and the day's limit said in the sheet; all tries unanswered; no connection");
  const sheetSays = async (answer, text, what) => {
    await cy.eval(`(() => {
      window.__blocksSent = 0;
      if (userChannel) userChannel.push = (ev, payload, ms) => {
        if (ev === "block") window.__blocksSent++;
        if (ev !== "report") return window.__realPush(ev, payload, ms);
        const a = ${JSON.stringify(answer)};
        // (a.drop: the connection lost as the try goes unanswered — the
        // resend finds none)
        const fake = { receive: (s, cb) => ((s === a.kind) && setTimeout(() => { if (a.drop) { window.__chan = userChannel; userChannel = null; } cb(a.reason ? { reason: a.reason } : undefined); }, 20), fake) };
        return fake;
      };
      openReportSheet(window.__zed, document.getElementById("peer-report"));
      document.querySelector('input[name="report-reason"][value="other"]').checked = true;
      document.getElementById("report-also-block").checked = false;
      document.getElementById("report-send").click();
      return true;
    })()`);
    await cy.waitFor(`reportSending.size === 0 && !document.getElementById("report-error").classList.contains("hidden") && document.getElementById("report-error").textContent !== "Checking…"`, what, 15000);
    const got = await cy.eval(`document.getElementById("report-error").textContent`);
    check(got === text, what, got);
    check((await cy.eval(`window.__blocksSent`)) === 0 && !(await cy.eval(`document.getElementById("report-sheet").classList.contains("hidden")`)), `${what}: nothing blocked, the sheet still open`);
    await cy.eval(`(closeReportSheet(), true)`);
  };
  await cy.eval(`(window.__realPush = userChannel.push.bind(userChannel), realPeersById.set(window.__zed.id, window.__zed), window.__jit = HoodSync.jittered, HoodSync.jittered = () => 10, true)`);
  await sheetSays({ kind: "error", reason: "exists" }, "You've already reported Zed — an admin will look at it.", "reported already: said in the sheet");
  await sheetSays({ kind: "error", reason: "reports_today" }, "You've sent too many reports today — try again tomorrow", "the day's limit: said in the sheet");
  await sheetSays({ kind: "timeout" }, "Couldn't send — try again", "every try unanswered: try again");
  await sheetSays({ kind: "timeout", drop: true }, "Can't reach Hood Ride — try again", "unanswered, then the connection lost before the resend: can't reach");
  await cy.eval(`(userChannel = window.__chan, true)`);
  await cy.eval(`(userChannel.push = window.__realPush, window.__chan = userChannel, userChannel = null, true)`);
  await sheetSays({ kind: "none" }, "Can't reach Hood Ride — try again", "no connection at Send: can't reach");
  await cy.eval(`(userChannel = window.__chan, HoodSync.jittered = window.__jit, realPeersById.delete(window.__zed.id), true)`);
  check(await cy.eval(`userChannel === window.__chan && HoodSync.jittered === window.__jit`), "put back");

  // (round 7) a Ban reason half typed for Dan; Dan starts a ride meanwhile
  // (his Ban form's hidden "ride" changes with it); Ann dismisses Eli: what
  // she typed is still there, the Ban still open — the form known by whom
  // it's about, not by every hidden field
  step("a Ban reason half typed for Dan; he starts a ride meanwhile; Ann dismisses Eli: her words still there");
  await ann.goto(`${BASE}/admin/reports`);
  const row = (name) => `[...document.querySelectorAll("ul.admin-people > li:not(.admin-row-done)")].find((li) => li.textContent.includes(${JSON.stringify(name)}))`;
  check(await ann.eval(`!!${row("BT-RepDan")} && !!${row("BT-RepEli")}`), "Dan and Eli listed", await text(ann));
  await ann.eval(`(() => {
    const d = ${row("BT-RepDan")}.querySelector("details.admin-ban");
    d.open = true;
    const r = d.querySelector('textarea[name="reason"]');
    r.value = "Asked riders for cash up front";
    r.dispatchEvent(new Event("input", { bubbles: true }));
    return true;
  })()`);
  await server(`start_ride ${cyId} ${danId}`);
  await submitAndWait(ann, `${row("BT-RepEli")}.querySelector('form[action="/admin/reports/dismiss"] button').click()`, "Eli dismissed");
  const kept = await ann.eval(`(() => {
    const li = ${row("BT-RepDan")}, d = li && li.querySelector("details.admin-ban");
    return { open: !!d && d.open, reason: d ? d.querySelector('textarea[name="reason"]').value : null, ride: d ? d.querySelector('input[name="ride"]').value : null };
  })()`);
  check(kept.open && kept.reason === "Asked riders for cash up front" && kept.ride === "1", "Dan's Ban still open, her words in it — and the new page's ride warning", kept);

  // (round 8) Eli, greyed "Dismissed.", is reported again meanwhile; Ann
  // dismisses Fin: Eli's live row is the server's — shown once, never his
  // greyed copy beside it
  step("Eli reported again while his greyed row is shown; Ann dismisses Fin: Eli once, live");
  await server(`report ${cyId} ${eliId}`);
  await submitAndWait(ann, `${row("BT-RepFin")}.querySelector('form[action="/admin/reports/dismiss"] button').click()`, "Fin dismissed");
  const elis = await ann.eval(`[...document.querySelectorAll("ul.admin-people > li")].filter((li) => li.textContent.includes("BT-RepEli")).map((li) => li.classList.contains("admin-row-done"))`);
  check(JSON.stringify(elis) === JSON.stringify([false]), "Eli: one row, live", elis);

  // (owner, 2026-12-18) Cy's own open reports (Dan, Eli): Stop offers to
  // dismiss them, ticked; Ban offers it unticked. Unticked: kept, each
  // marked "Reporter can't report" on Reports; on again, Stop ticked: gone
  step("Stop Cy's reports, the offer unticked: hers kept, marked; again ticked: dismissed");
  const peopleCy = `${BASE}/admin/people?q=BT-RepCy`;
  const offer = `(() => {
    const li = [...document.querySelectorAll("ul.admin-people > li")].find((l) => l.textContent.includes("BT-RepCy"));
    const box = (sel) => { const b = li && li.querySelector(sel + ' input[name="dismiss_sent"]'); return b ? { checked: b.checked, words: b.parentElement.textContent.trim() } : null; };
    return { stop: box('form[action="/admin/people/reports"]'), ban: box('form[action="/admin/people/ban"]') };
  })()`;
  await ann.goto(peopleCy);
  const o1 = await ann.eval(offer);
  check(o1.stop && o1.stop.checked && o1.stop.words === "Also dismiss their open reports about others (2)", "Stop: offered, ticked, the count", o1);
  check(o1.ban && !o1.ban.checked, "Ban: offered, not ticked", o1);
  const rowOf = (name) => `[...document.querySelectorAll("ul.admin-people > li")].find((l) => l.textContent.includes(${JSON.stringify(name)}))`;
  const stopForm = `${rowOf("BT-RepCy")}.querySelector('form[action="/admin/people/reports"]')`;
  // (round 19) her untick kept through another save on the page, though her
  // newest open report changed meanwhile — the box was found again by its
  // value, that report's id, and came back ticked: a Stop then dismissed
  // what the admin chose to keep
  await ann.goto(`${BASE}/admin/people?q=BT-Rep`);
  await ann.eval(`(${stopForm}.querySelector('input[name="dismiss_sent"]').checked = false, true)`);
  await server(`dismiss ${eliId}`);
  await submitAndWait(ann, `${rowOf("BT-RepDan")}.querySelector('form[action="/admin/people/reports"] button').click()`, "Dan's reporting off");
  const o2 = await ann.eval(offer);
  check(o2.stop && !o2.stop.checked && o2.stop.words.endsWith("(1)"), "her untick kept, the count now", o2);
  // (round 21) the browser puts unsaved form state back after Back (or a
  // reload) by its PLACE on the page, not by whom it's about — a list
  // changed meanwhile put the untick on another person's form: each row's
  // form as the server drew it, after a fresh load
  await ann.eval(`(${rowOf("BT-RepDan")}.querySelector('form[action="/admin/people/ban"] textarea[name="reason"]').value = "half typed", ${stopForm}.querySelector('input[name="dismiss_sent"]').checked = !${stopForm}.querySelector('input[name="dismiss_sent"]').defaultChecked, true)`);
  const boxWas = await ann.eval(`${stopForm}.querySelector('input[name="dismiss_sent"]').defaultChecked`);
  await ann.goto(`${BASE}/admin/reports`);
  await ann.eval(`(window.__left = 1, history.back(), true)`);
  await ann.waitFor(`window.__left === undefined && document.readyState === "complete" && !!document.querySelector("ul.admin-people")`, "People again, after Back", 15000);
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 300))`);
  const back = await ann.eval(`({ box: ${stopForm}.querySelector('input[name="dismiss_sent"]').checked, reason: ${rowOf("BT-RepDan")}.querySelector('form[action="/admin/people/ban"] textarea[name="reason"]').value })`);
  check(back.box === boxWas && back.reason === "", "after Back: each row's form as the server drew it", { back, boxWas });
  // (round 23) …and after a reload
  await ann.eval(`(${rowOf("BT-RepDan")}.querySelector('form[action="/admin/people/ban"] textarea[name="reason"]').value = "half typed", ${stopForm}.querySelector('input[name="dismiss_sent"]').checked = !${stopForm}.querySelector('input[name="dismiss_sent"]').defaultChecked, window.__left = 1, location.reload(), true)`);
  await ann.waitFor(`window.__left === undefined && document.readyState === "complete" && !!document.querySelector("ul.admin-people")`, "People again, after a reload", 15000);
  await ann.eval(`new Promise((ok) => setTimeout(() => ok(true), 300))`);
  const reloaded = await ann.eval(`({ box: ${stopForm}.querySelector('input[name="dismiss_sent"]').checked, reason: ${rowOf("BT-RepDan")}.querySelector('form[action="/admin/people/ban"] textarea[name="reason"]').value })`);
  check(reloaded.box === boxWas && reloaded.reason === "", "after a reload: each row's form as the server drew it", { reloaded, boxWas });
  // (her untick again, as she meant it)
  await ann.eval(`(${stopForm}.querySelector('input[name="dismiss_sent"]').checked = false, true)`);
  await submitAndWait(ann, `${stopForm}.querySelector("button").click()`, "Cy's reporting off");
  await ann.goto(`${BASE}/admin/reports`);
  const marks = await ann.eval(`[...document.querySelectorAll("ul.admin-reports > li")].filter((li) => li.textContent.includes("BT-RepCy")).map((li) => li.textContent.includes("Reporter can't report"))`);
  check(marks.length === 1 && marks.every(Boolean), "Reports: hers kept, marked", marks);
  await server(`reports_on ${cyId}`);
  await server(`reports_on ${danId}`);
  await ann.goto(peopleCy);
  check((await ann.eval(offer)).stop?.checked === true, "on again: offered, ticked");
  await submitAndWait(ann, `${stopForm}.querySelector("button").click()`, "Cy's reporting off, hers dismissed");
  await ann.goto(`${BASE}/admin/reports`);
  check((await text(ann)).includes("No reports waiting"), "Reports: none left", await text(ann));

  check([ann, bo, cy, dan, eli, fin, gus].every((p) => p.errors.length === 0), "no page errors", [ann.errors, bo.errors, cy.errors, dan.errors, eli.errors, fin.errors, gus.errors]);

  await server("admin_reset");
});
