// Makes priv/countries.json — every country's name in each of the app's
// languages, for the legal pages' operator lines (Hoodride.Legal — admin
// batch 2): the browser-standard names (Unicode CLDR, through Node's own
// Intl.DisplayNames), the same the admin's country list shows. Made once;
// run again for a new language: node assets/countries/make.mjs
// (`hmn` and the `en-XA` test language have no names of their own: English.)
import { writeFileSync } from "node:fs";

const LANGS = "en es pt-BR fr it ca de nl sv da nb fi zh-Hans zh-Hant ja ko vi th id ms fil tr ru uk pl cs sk hr sl ro hu el sw hi bn mr te ta gu kn ml or pa ar he ur ht so am fa hmn en-XA".split(" ");

// ISO 3166-1 alpha-2, every officially assigned code
const CODES = `AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT BV BW BY BZ
CA CC CD CF CG CH CI CK CL CM CN CO CR CU CV CW CX CY CZ DE DJ DK DM DO DZ EC EE EG EH ER ES ET FI FJ FK FM FO FR GA GB
GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO JP KE KG KH
KI KM KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX
MY MZ NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY QA RE RO RS RU RW SA SB SC SD SE
SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US UY UZ VA VC
VE VG VI VN VU WF WS YE YT ZA ZM ZW`.split(/\s+/);

// `order`: each language's codes in its own alphabetical order of the names
// — the CLDR collation (Intl.Collator), which the server can't do itself:
// sorted by code point, German's Ägypten came after Zypern (round 41)
const out = { codes: CODES, names: {}, order: {} };
for (const lang of LANGS) {
  const loc = lang === "en-XA" || lang === "hmn" ? "en" : lang;
  const dn = new Intl.DisplayNames([loc], { type: "region" });
  out.names[lang] = Object.fromEntries(CODES.map((c) => [c, dn.of(c)]));
  const by = new Intl.Collator([loc]).compare;
  out.order[lang] = [...CODES].sort((a, b) => by(out.names[lang][a], out.names[lang][b]));
}
writeFileSync(new URL("../../priv/countries.json", import.meta.url), JSON.stringify(out) + "\n");
console.log(`${LANGS.length} languages × ${CODES.length} countries`);
