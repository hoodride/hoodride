# Third-party code

Hood Ride itself is MIT-licensed (see `LICENSE`). It also ships these
files written by others, each under its own license:

| File in `priv/static/` | Project | License | License file |
|---|---|---|---|
| `maplibre-gl.js`, `maplibre-gl.css` | [MapLibre GL JS](https://github.com/maplibre/maplibre-gl-js) 4.7.1 | BSD-3-Clause | `maplibre-gl.LICENSE.txt` |
| `h3-js.umd.js` | [h3-js](https://github.com/uber/h3-js) 4.5.0 (Uber) | Apache-2.0 | `h3-js.LICENSE.txt` |
| `bowser.js` (its `es5.js`, unchanged; npm's sha512 checked) | [Bowser](https://github.com/bowser-js/bowser) 2.15.0 — which kind of device (phones and tablets only, `device.js`) | MIT | `bowser.LICENSE.txt` |
| `phoenix.min.js` | [Phoenix](https://github.com/phoenixframework/phoenix) 1.8 | MIT | `phoenix.LICENSE.txt` |
| `idiomorph.min.js` (its `dist/idiomorph.min.js`, npm's sha512 checked; rebuilt by esbuild at deploy for older browsers) | [idiomorph](https://github.com/bigskysoftware/idiomorph) 0.8.0 — the admin panel's in-place updates | 0BSD | `idiomorph.LICENSE.txt` |
| `hand.svg`, `pin.svg`, `compass.svg`, `chat.svg`, `person.svg`, `hand-avatar.svg`, `memo.svg`, `requests.svg` (from `icons.js`; `flag.svg`, the 🏁 destination, is Hood Ride's own drawing) | [Microsoft Fluent Emoji](https://github.com/microsoft/fluentui-emoji) | MIT | `fluent-emoji.LICENSE.txt` |
| `fonts/NotoSansEthiopic-Regular.ttf`, `fonts/NotoSansEthiopic-Bold.ttf` (Amharic's script, unchanged; fetched only for Ethiopic letters a phone lacks) | [Noto Sans Ethiopic](https://github.com/notofonts/ethiopic) (Google's Noto project) | SIL Open Font License 1.1 | `fonts/noto-sans-ethiopic.OFL.txt` |
| `translate.svg` (the language switch's 文A, unchanged) | [Material Symbols](https://github.com/google/material-design-icons) (Google), "translate", outlined, 24 px | Apache-2.0 | `material-symbols.LICENSE.txt` |
| `social-whatsapp.svg`, `social-telegram.svg`, `social-facebook.svg`, `social-instagram.svg`, `social-x.svg`, `social-tiktok.svg`, `social-youtube.svg`, `social-reddit.svg` (the community links' marks, drawn white) | [Simple Icons](https://simpleicons.org) 13.21.0 | CC0 1.0 | `social-icons.LICENSE.txt` |
| `social-globe.svg` (the "Website" link) | [Fluent UI System Icons](https://github.com/microsoft/fluentui-system-icons) (Microsoft), globe_24_regular | MIT | `social-icons.LICENSE.txt` |

`priv/countries.json` (the admin's country lists, the legal pages' country
names: every country's name in each language, and each language's
alphabetical order) is data from the [Unicode CLDR](https://cldr.unicode.org),
read through Node's built-in `Intl` (`assets/countries/make.mjs`) — Unicode
License v3, its notice in `priv/countries.LICENSE.txt`. The brands of the
community links' marks are their owners' trademarks, used only to link to
the community's own page on each.

`github-invertocat-white.svg` is GitHub's own logo, unchanged, linking to
this project's code as [GitHub's brand rules](https://brand.github.com/foundations/logo)
allow. It isn't covered by the MIT license; GitHub owns it.
`discord-symbol-white.svg` is Discord's own symbol, unchanged, linking to the
Hood Ride Discord server as [Discord's brand rules](https://discord.com/branding)
allow. It isn't covered by the MIT license either; Discord owns it.

The tests' `test/fixtures/msgcount.json` holds some of
[twitter-text](https://github.com/twitter/twitter-text)'s conformance cases
(`conformance/validate.yml`, the weighted-length ones without links;
Apache-2.0, X Corp.) as test data only: the message counter is checked
against them. None of twitter-text's code is used.

The server's libraries (Phoenix, Ecto, Bandit and others, listed in
`mix.lock`) are downloaded when you build. They're MIT or
Apache-2.0 licensed, and their licenses come with them.

The map's tiles and data come live from
[OpenFreeMap](https://openfreemap.org) and
[OpenStreetMap](https://www.openstreetmap.org/copyright) contributors, and the
map shows their credit.

Google and Google Cloud are trademarks of Google LLC. Cloudflare is a
trademark of Cloudflare, Inc. The setup guides use the names, and the names
of their buttons, and screenshots of their pages (`docs/images/`), only to
say what to press. Hood Ride isn't affiliated with or endorsed by either.

"Hood Ride", its name and logo, are not covered by the MIT license: please
use your own name and logo for your copy.
