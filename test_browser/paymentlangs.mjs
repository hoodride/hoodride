// Ready-made words kept as themselves, shown in the reader's language
// (owner, 2027-01-01) — in all 50: "Free" and "Cash" in Settings, the form,
// a driver's card and a past trip, the trip's car, the stand-in name
// "Neighbor". The story, with real accounts: paymentwords.mjs, trips.mjs.
import { readFileSync, readdirSync } from "node:fs";
import { journey, step, check, BASE } from "./cdp.mjs";

const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const pick = (p, lang) => p.eval(`(document.cookie = "hoodride_lang=${lang}; path=/; SameSite=Lax", true)`);

await journey("paymentlangs: ready-made words in each of the 50 languages", async (browser) => {
  step("all 50 languages: Settings, the form, a driver's card, a past trip");
  const dir = new URL("../priv/static/", import.meta.url);
  const langs = readdirSync(dir)
    .filter((f) => /^i18n-.+\.js$/.test(f))
    .map((f) => readFileSync(new URL(f, dir), "utf8"))
    .map((x) => JSON.parse(x.slice(x.indexOf("HoodI18n.load(") + 14, x.lastIndexOf("}") + 1)))
    .filter((c) => c.messages.Cash && c.lang !== "en-XA")
    .map((c) => ({ lang: c.lang, cash: c.messages.Cash, free: c.messages.Free, neighbor: c.messages.Neighbor, gray: Object.entries(c.messages).filter(([k]) => /car color, describing a car/.test(k) && /Gray$/.test(k)).map(([, v]) => v)[0] }));
  check(langs.every((l) => l.neighbor && l.gray), "each one's words for Neighbor and gray", langs.filter((l) => !l.neighbor || !l.gray));
  check(langs.length === 50, "50 languages", langs.length);
  const wrong = [];
  const walk = async (p, mine) => {
    await p.goto(`${BASE}/?demo`);
    for (const { lang, cash, free, gray, neighbor } of mine) {
      await pick(p, lang);
      await p.goto(`${BASE}/?demo`);
      await p.waitFor(`typeof DEMO !== "undefined" && DEMO && !!map && drivers.length === 4 && document.documentElement.lang === "${lang}"`, `the demo in ${lang}`, 20000);
      const got = await p.eval(`(() => {
        const texts = (q) => [...document.querySelectorAll(q)].map((e) => e.textContent);
        const out = {};
        state.myPayments = ["Cash", "Venmo"];
        renderPayNote();
        out.note = document.getElementById("pay-note").textContent;
        openPaySheet();
        out.chips = texts("#pay-chips .pay-tag > span");
        out.offered = texts("#pay-suggest .pay-suggest-chip");
        closePaySheet();
        openPeerCard(drivers[1]);
        out.card = texts("#peer-pay .pay-tag");
        out.trip = tripRow({ role: "rider", name: "Maria", at: Date.now(), payments: ["Free", "Cash", "Zelle"] }).querySelector(".trip-pay").textContent;
        // the trip's car: its words in this language now, not the day's
        out.car = tripRow({ role: "rider", name: "Maria", at: Date.now(), payments: [], car: "Gray Honda Civic", car_parts: { color: "Gray", make: "Honda", model: "Civic" } }).querySelector(".trip-car").textContent;
        out.carAsNow = HoodCar.describe({ color: "Gray", make: "Honda", model: "Civic" });
        out.oldCar = tripRow({ role: "rider", name: "Maria", at: Date.now(), payments: [], car: "Gray Honda Civic", car_parts: null }).querySelector(".trip-car").textContent;
        // the server's stand-in for a name it hasn't
        const nn = ensurePeer({ id: 987654, name: "Neighbor" });
        out.neighbor = nn.name;
        out.named = tripFields(nn, "rider").name || null;
        realPeersById.delete(987654);
        out.ended = endedRow(987654, "k", "Neighbor").name;
        endedRows.delete("987654_k");
        out.blocked = blockedRow({ id: 987654, name: "Neighbor", photo: null }).querySelector("strong").textContent;
        state.realUser = { id: 1, name: "Neighbor", photo: null };
        out.mine = myName();
        state.realUser = null;
        return out;
      })()`);
      const want = { note: `${cash} · Venmo`, chips: [cash, "Venmo"], offered: [`+ ${free}`], card: [cash, "Cash App", "Zelle"], trip: `${free} · ${cash} · Zelle`, car: got.carAsNow, oldCar: "Gray Honda Civic", neighbor, named: null, ended: neighbor, blocked: neighbor, mine: neighbor };
      if (!got.car.includes(gray) || !got.car.includes("Honda") || !got.car.includes("Civic")) wrong.push([lang, "car", got.car, gray]);
      for (const k of Object.keys(want)) if (!same(got[k], want[k])) wrong.push([lang, k, got[k], want[k]]);
    }
  };
  const [v1, v2] = [await browser.visitor("BT-PwOne"), await browser.visitor("BT-PwTwo")];
  await Promise.all([walk(v1, langs.slice(0, 25)), walk(v2, langs.slice(25))]);
  check(wrong.length === 0, "each language's own words everywhere", wrong.slice(0, 6));

  const errors = [...v1.errors, ...v2.errors];
  check(errors.length === 0, "no page errors", errors);
});
