// "Free" and "Cash", the two payment methods offered, in each person's own
// language (owner, 2027-01-01): "Cash" picked in English stayed "Cash" in
// Spanish, "+ Efectivo" offered beside it — and a rider read whatever the
// driver's language was. Kept as themselves (HoodPayments.keep), shown in
// the reader's: Settings, the form, the card. Every language, and past trips:
// paymentlangs.mjs, trips.mjs.
import { journey, step, check } from "./cdp.mjs";
import { sees } from "./app.mjs";

const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const pick = (p, lang) => p.eval(`(document.cookie = "hoodride_lang=${lang}; path=/; SameSite=Lax", true)`);
const note = (p) => p.eval(`document.getElementById("pay-note").textContent`);
const chips = (p) => p.eval(`[...document.querySelectorAll("#pay-chips .pay-tag > span")].map((e) => e.textContent)`);
const offered = (p) => p.eval(`[...document.querySelectorAll("#pay-suggest .pay-suggest-chip")].map((e) => e.textContent)`);
const onCard = (p) => p.eval(`[...document.querySelectorAll("#peer-pay .pay-tag")].map((e) => e.textContent)`);
const tap = (p, text) => p.eval(`(([...document.querySelectorAll("#pay-suggest .pay-suggest-chip")].find((b) => b.textContent === ${JSON.stringify(text)})).click(), true)`);
const type = (p, text) =>
  p.eval(`(() => { const i = document.getElementById("pay-input"); i.value = ${JSON.stringify(text)}; i.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true })); return true; })()`);
const onServer = (p) => p.eval(`fetch("/api/car").then((r) => r.json()).then((b) => b.payments)`);
const save = async (p) => {
  await p.eval(`(document.getElementById("pay-sheet").requestSubmit(), true)`);
  await p.waitFor(`!paySheetOpen()`, "saved");
};
const form = async (p) => {
  await p.eval(`(openPaySheet(), true)`);
  await p.waitFor(`paySheetOpen()`, "the form");
};
// the page again in a language, the driver's payments read
const open = async (p, lang) => {
  await pick(p, lang);
  await p.open();
  await p.waitFor(`document.documentElement.lang === "${lang}"`, lang, 15000);
  // (read at the first need: Settings, or going online)
  await p.eval(`loadMyCar().then(() => (renderPayNote(), true))`);
};

await journey("paymentwords: Free and Cash in each person's own language", async (browser) => {
  step("Dan picks + Cash in English");
  const dan = await browser.person("BT-PwDan");
  const rita = await browser.person("BT-PwRita");
  const danId = await dan.id();
  check(
    await dan.eval(`fetch("/api/car", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({color: "Blue", make: "Toyota", model: "Prius"})}).then(r => r.ok)`),
    "his car saved"
  );
  await open(dan, "en");
  await form(dan);
  await tap(dan, "+ Cash");
  check(same(await chips(dan), ["Cash"]) && same(await offered(dan), ["+ Free"]), "Cash picked, + Free left", [await chips(dan), await offered(dan)]);
  await save(dan);
  check((await note(dan)) === "Cash", "Settings: Cash", await note(dan));

  step("…changes to Spanish: Efectivo, and no + Efectivo below");
  await open(dan, "es");
  check((await note(dan)) === "Efectivo", "Settings: Efectivo", await note(dan));
  await form(dan);
  check(same(await chips(dan), ["Efectivo"]), "the bubble: Efectivo", await chips(dan));
  check(same(await offered(dan), ["+ Gratis"]), "below: only + Gratis", await offered(dan));

  step("…typed by hand, in either language: already there");
  for (const w of ["efectivo", "Cash"]) {
    await type(dan, w);
    check(await dan.eval(`!document.getElementById("pay-error").classList.contains("hidden")`), `${w}: refused`);
    check(same(await chips(dan), ["Efectivo"]), `${w}: not twice`, await chips(dan));
  }
  await dan.eval(`(document.getElementById("pay-input").value = "", true)`);

  step("…taken off: + Efectivo offered again; picked in Spanish, with Gratis typed and Venmo");
  await dan.eval(`(document.querySelector("#pay-chips .pay-tag-x").click(), true)`);
  check(same(await offered(dan), ["+ Gratis", "+ Efectivo"]), "both offered", await offered(dan));
  await tap(dan, "+ Efectivo");
  await type(dan, "gratis");
  await type(dan, "Venmo");
  check(same(await chips(dan), ["Efectivo", "Gratis", "Venmo"]) && (await offered(dan)).length === 0, "all three, nothing offered", await chips(dan));
  await save(dan);
  check((await note(dan)) === "Efectivo · Gratis · Venmo", "Settings", await note(dan));
  check(same(await onServer(dan), ["Cash", "Free", "Venmo"]), "kept as themselves on the server", await onServer(dan));

  step("…back to English: Cash, Free — Venmo as typed");
  await open(dan, "en");
  check((await note(dan)) === "Cash · Free · Venmo", "Settings", await note(dan));
  await form(dan);
  check(same(await chips(dan), ["Cash", "Free", "Venmo"]) && (await offered(dan)).length === 0, "the form", await chips(dan));
  await dan.eval(`(closePaySheet(), true)`);

  step("Rita's card of him: in HER language, whatever his is");
  await open(dan, "es");
  if ((await dan.eval("state.mode")) !== "driver") await dan.click("btn-mode");
  await dan.waitFor(`state.mode === "driver"`, "driver mode");
  await dan.click("btn-online");
  await dan.waitFor(`state.online`, "online", 15000);
  for (const [lang, want] of [["en", ["Cash", "Free", "Venmo"]], ["ja", ["現金", "無料", "Venmo"]], ["ar", ["نقدًا", "مجانًا", "Venmo"]]]) {
    await pick(rita, lang);
    await rita.open();
    await sees(rita, danId);
    await rita.eval(`(openMarkerCard(realPeersById.get(${danId}), "driver"), true)`);
    await rita.waitFor(`document.querySelectorAll("#peer-pay .pay-tag").length === 3`, "his payment methods");
    check(same(await onCard(rita), want), `in ${lang}`, await onCard(rita));
  }

  step("a save from before, the word itself (Efectivo): in Spanish the same choice, kept as Cash at the next Save");
  await dan.eval(`fetch("/api/payments", {method: "POST", headers: {"content-type": "application/json"}, body: JSON.stringify({payments: ["Efectivo", "Venmo"]})}).then(r => r.ok)`);
  await open(dan, "es");
  await form(dan);
  check(same(await chips(dan), ["Efectivo", "Venmo"]) && same(await offered(dan), ["+ Gratis"]), "Efectivo, not offered again", [await chips(dan), await offered(dan)]);
  await save(dan);
  check(same(await onServer(dan), ["Cash", "Venmo"]), "now Cash", await onServer(dan));

  const errors = [...dan.errors, ...rita.errors];
  check(errors.length === 0, "no page errors", errors);
});
