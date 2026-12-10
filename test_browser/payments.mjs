// "Payment I accept" (owner, 2026-12-02 — HoodPayments, Hoodride.Payments):
// a driver's payment methods as tags (type, Enter or comma: a bubble with ✕;
// Backspace in the empty box takes the last off), 1 to 5, names only;
// offered just "Free" and "Cash". Needed to go online, as the car is —
// asked right after it. Riders see them on the driver's card.
import { journey, step, check, server, BASE } from "./cdp.mjs";
import { sees } from "./app.mjs";

const chips = (p) => p.eval(`[...document.querySelectorAll("#pay-chips .pay-tag > span")].map((e) => e.textContent)`);
const offered = (p) => p.eval(`[...document.querySelectorAll("#pay-suggest .pay-suggest-chip")].map((e) => e.textContent)`);
const err = (p) => p.eval(`(() => { const e = document.getElementById("pay-error"); return e.classList.contains("hidden") ? "" : e.textContent; })()`);
const type = (p, text, key = "Enter") =>
  p.eval(`(() => {
    const i = document.getElementById("pay-input");
    i.value = ${JSON.stringify(text)};
    i.dispatchEvent(new KeyboardEvent("keydown", { key: ${JSON.stringify(key)}, bubbles: true }));
    return true;
  })()`);

await journey("payments: a driver's payment methods — tags, needed to go online, on the card riders see", async (browser) => {
  step("Dan has a car but no payment methods: Go online asks how riders can pay");
  const dan = await browser.person("BT-PayDan");
  const rita = await browser.person("BT-PayRita");
  const danId = await dan.id();
  const saved = await dan.eval(
    `fetch("/api/car", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({color: "Blue", make: "Toyota", model: "Prius"})}).then(r => r.ok)`
  );
  check(saved, "his car saved");
  await dan.open();
  if ((await dan.eval("state.mode")) !== "driver") await dan.click("btn-mode");
  await dan.waitFor(`state.mode === "driver"`, "driver mode");
  // (not asked for a number yet — the harness marks everyone asked)
  await dan.askPhoneAgain();
  await dan.click("btn-online");
  await dan.waitFor(`paySheetOpen()`, "the payment form (the car's already there)");
  check(await dan.eval(`!carSheetOpen() && !state.online`), "not the car form, not online");
  check((await dan.eval(`document.getElementById("pay-title").textContent`)) === "How riders can pay", "titled for going online");
  check((await dan.eval(`document.getElementById("pay-save").textContent`)) === "Save & go online", "Save & go online");
  check((await dan.eval(`document.getElementById("pay-count").textContent`)) === "0/5", "0/5");
  check(JSON.stringify(await offered(dan)) === JSON.stringify(["+ Free", "+ Cash"]), "offered: Free and Cash only", await offered(dan));

  step("+ Cash: a bubble, no longer offered");
  await dan.eval(`[...document.querySelectorAll("#pay-suggest .pay-suggest-chip")].find((b) => b.textContent === "+ Cash").click(), true`);
  check(JSON.stringify(await chips(dan)) === JSON.stringify(["Cash"]), "Cash as a bubble", await chips(dan));
  check(JSON.stringify(await offered(dan)) === JSON.stringify(["+ Free"]), "only Free still offered", await offered(dan));
  check((await dan.eval(`document.getElementById("pay-count").textContent`)) === "1/5", "1/5");

  step("a link: refused, said, the text kept in the box");
  await type(dan, "venmo.com/jake");
  check((await err(dan)) === "Just the name — share links, handles and numbers in chat", "names only", await err(dan));
  check((await dan.eval(`document.getElementById("pay-input").value`)) === "venmo.com/jake", "the text stays to fix");
  check(JSON.stringify(await chips(dan)) === JSON.stringify(["Cash"]), "nothing added");

  step("a comma makes a bubble; the same again: 'Already added'");
  await type(dan, "Venmo", ",");
  check(JSON.stringify(await chips(dan)) === JSON.stringify(["Cash", "Venmo"]), "Venmo by a comma", await chips(dan));
  check((await err(dan)) === "", "the error gone");
  await type(dan, "cash");
  check((await err(dan)) === "Already added", "capitals ignored: already there", await err(dan));

  step("Backspace in the empty box takes the last off; ✕ takes one off");
  await dan.eval(`document.getElementById("pay-input").value = "", true`);
  await type(dan, "", "Backspace");
  check(JSON.stringify(await chips(dan)) === JSON.stringify(["Cash"]), "Venmo gone", await chips(dan));
  await type(dan, "Venmo");
  await type(dan, "Zelle");
  await dan.eval(`document.querySelectorAll("#pay-chips .pay-tag-x")[2].click(), true`);
  check(JSON.stringify(await chips(dan)) === JSON.stringify(["Cash", "Venmo"]), "✕ took Zelle off", await chips(dan));

  step("Save & go online: saved, online — the server has them");
  await dan.eval(`document.getElementById("pay-sheet").requestSubmit(), true`);
  await dan.waitFor(`!paySheetOpen()`, "the form closed");
  await dan.waitFor(`state.online`, "online", 15000);
  const kept = await dan.eval(`fetch("/api/car").then((r) => r.json()).then((b) => b.payments)`);
  check(JSON.stringify(kept) === JSON.stringify(["Cash", "Venmo"]), "on the server", kept);
  // (round TF review) his first time online: asked for a number riders can
  // call — the payment form's fade (0.2 s) once counted as covering the
  // map, and the question waits for the map: never asked
  await dan.waitFor(`phoneAskOpen()`, "asked for a number riders can call", 5000);
  await dan.click("phoneask-skip");
  await dan.waitFor(`!phoneAskOpen()`, "the question skipped");

  step("Rita taps his car: the card shows how she can pay");
  await sees(rita, danId);
  await rita.eval(`openMarkerCard(realPeersById.get(${danId}), "driver"), true`);
  await rita.waitFor(`document.getElementById("peer-card").textContent.includes("BT-PayDan")`, "the card, named");
  await rita.waitFor(`!document.getElementById("peer-pay").classList.contains("hidden")`, "payment methods on the card");
  const onCard = await rita.eval(`[...document.querySelectorAll("#peer-pay .pay-tag")].map((e) => e.textContent)`);
  check(JSON.stringify(onCard) === JSON.stringify(["Cash", "Venmo"]), "as he typed them", onCard);

  step("Settings: the row shows them; at 5 the box goes; none at all can't be saved");
  await dan.click("btn-account");
  await dan.waitFor(`document.getElementById("pay-note").textContent === "Cash · Venmo"`, "Cash · Venmo");
  await dan.click("btn-pay");
  await dan.waitFor(`paySheetOpen()`, "the form, from Settings");
  check((await dan.eval(`document.getElementById("pay-title").textContent`)) === "Payment I accept", "titled from Settings");
  for (const tag of ["Free", "Zelle", "Pix"]) await type(dan, tag);
  check((await dan.eval(`document.getElementById("pay-count").textContent`)) === "5/5", "5/5");
  check(await dan.eval(`document.getElementById("pay-input").classList.contains("hidden")`), "no box for a 6th");
  check((await offered(dan)).length === 0, "nothing offered at 5");
  for (let i = 0; i < 5; i++) await dan.eval(`document.querySelector("#pay-chips .pay-tag-x").click(), true`);
  await dan.eval(`document.getElementById("pay-sheet").requestSubmit(), true`);
  await dan.waitFor(`document.getElementById("pay-error").textContent === "Add at least one"`, "none: refused");
  check(await dan.eval(`paySheetOpen()`), "the form stays open");

  // (review 2026-12-02) a paste with a bad piece in the middle: the good
  // ones kept AND drawn, the rest left in the box with the reason
  step("a paste 'Cash, V, Zelle': Cash a bubble, 'too short' said, 'V, Zelle' left to fix");
  await dan.eval(`(() => { const i = document.getElementById("pay-input"); i.value = "Cash, V, Zelle"; i.dispatchEvent(new InputEvent("input", { inputType: "insertFromPaste", bubbles: true })); return true; })()`);
  check(JSON.stringify(await chips(dan)) === JSON.stringify(["Cash"]), "Cash drawn", await chips(dan));
  check((await dan.eval(`document.getElementById("pay-count").textContent`)) === "1/5", "1/5");
  check((await err(dan)) === "At least 2 characters", "the reason", await err(dan));
  check((await dan.eval(`document.getElementById("pay-input").value`)) === "V, Zelle", "the rest left in the box", await dan.eval(`document.getElementById("pay-input").value`));

  // (review round 2, 2026-12-02) fixing the leftover by typing: only a comma
  // just typed or pasted splits — not one already in the box
  step("typing a letter into the leftover 'V, Zelle': nothing saved early");
  await dan.eval(`(() => { const i = document.getElementById("pay-input"); i.value = "Ve, Zelle"; i.dispatchEvent(new InputEvent("input", { inputType: "insertText", data: "e", bubbles: true })); return true; })()`);
  check(JSON.stringify(await chips(dan)) === JSON.stringify(["Cash"]), "still only Cash", await chips(dan));
  check((await dan.eval(`document.getElementById("pay-input").value`)) === "Ve, Zelle", "the box as typed");

  // …and a paste past five: the leftover dropped, said — never a hidden box
  // that Save keeps refusing
  step("4 tags, a paste 'Zelle, Pix': Zelle the 5th, Pix dropped, said — and Save works");
  await dan.eval(`document.getElementById("pay-input").value = "", true`);
  for (const tag of ["Venmo", "Free", "UPI"]) await type(dan, tag);
  check((await chips(dan)).length === 4, "4 tags", await chips(dan));
  await dan.eval(`(() => { const i = document.getElementById("pay-input"); i.value = "Zelle, Pix"; i.dispatchEvent(new InputEvent("input", { inputType: "insertFromPaste", bubbles: true })); return true; })()`);
  check(JSON.stringify(await chips(dan)) === JSON.stringify(["Cash", "Venmo", "Free", "UPI", "Zelle"]), "Zelle the 5th", await chips(dan));
  check((await err(dan)) === "5 at most", "said", await err(dan));
  check((await dan.eval(`document.getElementById("pay-input").value`)) === "", "nothing hidden left in the box");
  await dan.eval(`document.getElementById("pay-sheet").requestSubmit(), true`);
  await dan.waitFor(`!paySheetOpen()`, "saved");
  await dan.click("btn-pay");
  await dan.waitFor(`paySheetOpen()`, "the form again");

  // (review 2026-12-02) Safari sends the Enter that confirms a Japanese or
  // Chinese conversion with isComposing false — keyCode 229: never a tag
  step("the Enter that confirms a conversion (keyCode 229): no tag");
  // (room for one more first: a full list would refuse it anyway)
  await dan.eval(`[...document.querySelectorAll("#pay-chips .pay-tag-x")].pop().click(), true`);
  const before4 = await chips(dan);
  check(before4.length === 4, "4 tags", before4);
  await dan.eval(`(() => { const i = document.getElementById("pay-input"); i.value = "現金"; i.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", keyCode: 229, bubbles: true })); return true; })()`);
  check(JSON.stringify(await chips(dan)) === JSON.stringify(before4), "nothing added mid-conversion", await chips(dan));
  await dan.eval(`closePaySheet(), true`);
  await dan.eval(`closeSettings(), true`);

  // (review 2026-12-02) the server says "no_payment" though the app thought
  // it had some: offline, and asked — never "online" with no car on the map
  step("the server has none though the app thinks it has: offline, the payment form open");
  await dan.click("btn-online");
  await dan.waitFor(`!state.online`, "offline");
  await server(`clear_payments ${danId}`);
  await dan.open();
  if ((await dan.eval("state.mode")) !== "driver") await dan.click("btn-mode");
  await dan.waitFor(`state.mode === "driver" && state.myPayments !== undefined`, "driver mode, read");
  await dan.eval(`(state.myPayments = ["Cash"], true)`);
  await dan.click("btn-online");
  await dan.waitFor(`paySheetOpen()`, "asked how riders can pay", 15000);
  await dan.waitFor(`!state.online`, "not online");

  // (owner, 2026-12-03) the demo's pretend drivers take payment as real ones
  // would write it — someone trying the demo sees the feature on a card
  step("the demo: a pretend driver's card shows how riders can pay");
  const dee = await browser.visitor("BT-PayDemo");
  await dee.goto(`${BASE}/?demo`);
  await dee.waitFor(`typeof DEMO !== "undefined" && DEMO && !!map && drivers.length === 4`, "the demo's pretend drivers", 15000);
  const demoPays = await dee.eval(`drivers.map((d) => d.name + ": " + d.payments.join(", "))`);
  check(
    JSON.stringify(demoPays) ===
      JSON.stringify(["DeShawn: Cash, Venmo", "Maria: Cash, Cash App, Zelle", "Tony: Cash", "Keisha: Cash, Venmo, Cash App"]),
    "each with their own",
    demoPays
  );
  await dee.eval(`(openPeerCard(drivers[1]), true)`);
  await dee.waitFor(`!document.getElementById("peer-pay").classList.contains("hidden")`, "payment methods on Maria's card");
  const demoCard = await dee.eval(`[...document.querySelectorAll("#peer-pay .pay-tag")].map((e) => e.textContent)`);
  check(JSON.stringify(demoCard) === JSON.stringify(["Cash", "Cash App", "Zelle"]), "as on her card", demoCard);

  // (owner, 2026-12-03) the box for the next one sits beside the last
  // bubble when it fits — it went to a line of its own once the bubbles
  // wrapped (they were one block: #pay-chips), so the 5th went a line lower
  step("the form: once the bubbles wrap, the box for the next one stays on the last bubble's line when there's room");
  await dee.eval(`(openPaySheet(), true)`);
  await dee.waitFor(`paySheetOpen()`, "the form");
  const rows = (p) =>
    p.eval(`(() => {
      const box = document.getElementById("pay-box"), input = document.getElementById("pay-input");
      const chips = [...document.querySelectorAll("#pay-chips .pay-tag")];
      const last = chips[chips.length - 1].getBoundingClientRect();
      const cs = getComputedStyle(box), b = box.getBoundingClientRect();
      const right = b.right - parseFloat(cs.paddingRight) - parseFloat(cs.borderRightWidth);
      return {
        lines: new Set(chips.map((c) => Math.round(c.getBoundingClientRect().top))).size,
        room: right - last.right - parseFloat(cs.columnGap || cs.gap) >= parseFloat(getComputedStyle(input).minWidth),
        beside: Math.abs(input.getBoundingClientRect().top - last.top) < last.height,
      };
    })()`);
  let shape = null;
  for (const tag of ["Bank transfer", "Apple Pay", "Cash", "Pix"]) {
    await type(dee, tag);
    shape = await rows(dee);
    if (shape.lines >= 2 && shape.room) break;
  }
  check(shape.lines >= 2 && shape.room, "(the bubbles wrapped, with room after the last)", shape);
  check(shape.beside, "the box beside the last bubble, not a line lower", shape);
  await dee.eval(`(closePaySheet(), true)`);

  // (owner, 2026-12-03) the hint in the box ran past its edge — cut off
  // beside a bubble (an input's placeholder never wraps)
  step("the hint in the box is never cut off: empty, and beside a bubble");
  const hintFits = (p) =>
    p.eval(`(() => {
      const i = document.getElementById("pay-input");
      if (i.classList.contains("hidden") || i.value || !i.placeholder) return { shown: false, fits: true };
      const cs = getComputedStyle(i);
      const ctx = document.createElement("canvas").getContext("2d");
      ctx.font = cs.font;
      const need = ctx.measureText(i.placeholder).width;
      const room = i.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight);
      return { shown: true, fits: need <= room, need: Math.round(need), room: Math.round(room), hint: i.placeholder };
    })()`);
  await dee.phone(360, 740); // a common phone's width (the desktop's was wide enough)
  await dee.eval(`(state.myPayments = [], openPaySheet(), true)`);
  await dee.waitFor(`paySheetOpen()`, "the form, empty");
  const empty = await hintFits(dee);
  check(empty.fits, "empty: the hint fits", empty);
  check(empty.hint === "e.g. Cash", "empty: a short example", empty);
  check((await dee.eval(`document.getElementById("pay-how").textContent`)) === "Type one, then tap + Add", "how to add one: above the box");
  // after each tag the box sits wherever the last line leaves room — down
  // to its narrowest (8em): the hint must fit every time
  for (const tag of ["Cash", "Venmo", "Cash App", "Zelle"]) {
    await type(dee, tag);
    const beside = await hintFits(dee);
    check(beside.fits, `after ${tag}: the hint fits (or isn't there)`, beside);
  }
  check((await dee.eval(`document.getElementById("pay-input").placeholder`)) === "", "with bubbles: no hint in the box");
  await dee.eval(`(closePaySheet(), true)`);

  // (owner, 2026-12-03) Enter isn't obvious on a phone: + Add, once
  // something's typed — the bubble, the box emptied, the keyboard kept
  step("+ Add: shown once something's typed; tapped, the bubble — no Enter needed");
  await dee.eval(`(state.myPayments = [], openPaySheet(), true)`);
  await dee.waitFor(`paySheetOpen()`, "the form, empty");
  const addShown = () => dee.eval(`!document.getElementById("pay-add").classList.contains("hidden")`);
  check(!(await addShown()), "nothing typed: no + Add");
  await dee.eval(`(() => { const i = document.getElementById("pay-input"); i.focus(); i.value = "Venmo"; i.dispatchEvent(new InputEvent("input", { inputType: "insertText", data: "o", bubbles: true })); return true; })()`);
  check(await addShown(), "typed: + Add");
  await dee.eval(`(document.getElementById("pay-add").click(), true)`);
  check(JSON.stringify(await chips(dee)) === JSON.stringify(["Venmo"]), "the bubble", await chips(dee));
  check((await dee.eval(`document.getElementById("pay-input").value`)) === "", "the box emptied");
  check(!(await addShown()), "+ Add gone again");
  check(await dee.eval(`document.activeElement === document.getElementById("pay-input")`), "still typing in the box (the keyboard stays)");
  // a refused one: + Add stays with the text, to fix
  await dee.eval(`(() => { const i = document.getElementById("pay-input"); i.value = "V"; i.dispatchEvent(new InputEvent("input", { inputType: "insertText", data: "V", bubbles: true })); return true; })()`);
  await dee.eval(`(document.getElementById("pay-add").click(), true)`);
  check((await err(dee)) === "At least 2 characters", "refused, said", await err(dee));
  check(await addShown(), "+ Add still there, the text to fix");
  await dee.eval(`(closePaySheet(), true)`);

  // (review 2026-12-03) a Korean keyboard is always mid-syllable; Japanese
  // or Chinese before converting: + Add then changed the box while the
  // keyboard was still composing — iOS Safari's keyboard stuck (WebKit bug
  // 255857). The word is first finished (the box let go), then added, and
  // the box taken back
  step("+ Add mid-composition (Korean, Japanese, Chinese): the keyboard finishes the word first, then the bubble");
  await dee.eval(`(state.myPayments = [], openPaySheet(), true)`);
  await dee.waitFor(`paySheetOpen()`, "the form, empty");
  await dee.eval(`(() => {
    const i = document.getElementById("pay-input");
    i.focus();
    window.__payLog = [];
    i.addEventListener("blur", () => window.__payLog.push("let go:" + payDraft.length), { once: true });
    i.dispatchEvent(new CompositionEvent("compositionstart", { data: "" }));
    i.value = "카드";
    i.dispatchEvent(new InputEvent("input", { inputType: "insertCompositionText", data: "카드", isComposing: true, bubbles: true }));
    return true;
  })()`);
  check(await addShown(), "+ Add shown while composing");
  await dee.eval(`(document.getElementById("pay-add").click(), true)`);
  const imeLog = await dee.eval(`window.__payLog`);
  check(JSON.stringify(imeLog) === JSON.stringify(["let go:0"]), "the box let go BEFORE anything changed (the word finished)", imeLog);
  check(JSON.stringify(await chips(dee)) === JSON.stringify(["카드"]), "then the bubble", await chips(dee));
  check(await dee.eval(`document.activeElement === document.getElementById("pay-input")`), "and the box taken back, to type the next");
  await dee.eval(`(closePaySheet(), true)`);

  check(dan.errors.length === 0 && rita.errors.length === 0 && dee.errors.length === 0, "no page errors", [...dan.errors, ...rita.errors, ...dee.errors]);
});
