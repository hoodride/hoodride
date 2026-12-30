# Running your own Hood Ride

One server, behind a free **Cloudflare Tunnel**:

Visitors → Cloudflare (HTTPS) → tunnel → `cloudflared` on your server → the
app's **Unix socket** `/run/hoodride/app.sock`.

- No certificates to manage: Cloudflare handles HTTPS.
- No open web ports: nothing on the server listens on the network (Erlang's
  own ports stay on `127.0.0.1`), and the server's address is never public.
- No ~28,000-connection ceiling: a socket connection uses no port number.
- Cloudflare does see the traffic decrypted, so name it in your privacy
  policy (Hood Ride's does).
- Request size limits live in the app, not at Cloudflare: only JSON is read,
  at most 64 KB per request and per live-connection message
  (`lib/hoodride_web/endpoint.ex`); anything bigger is refused with 413 at
  once. Nothing to set in Cloudflare — its free plan can't add a smaller
  edge limit (the "request body size" rule field needs an Enterprise plan;
  the free plan's own cap is a fixed 100 MB).

This is exactly how [hoodride.app](https://hoodride.app) runs. The files are
in `deploy/`, tested under systemd on Ubuntu 24.04.

## What you need

- **A server** running **Ubuntu 24.04** on an **x86-64 (amd64)** processor —
  releases are built for it (not ARM) — that you reach with an SSH key.
  hoodride.app runs on 2 CPUs and 4 GB of memory; a released version is
  downloaded ready-built (building on the server yourself needs about 2 GB). Pick a provider with basic DDoS
  protection.
- **An IPv4 address** on that server (most have one): GitHub, where Hood
  Ride is downloaded from, can't be reached with IPv6 alone.
- **A domain on Cloudflare** (the free plan is enough):
  [how to put it there](#your-domain-on-cloudflare).
- **Google sign-in keys**: [GOOGLE_SETUP.md](GOOGLE_SETUP.md), about 10
  minutes.

### Your domain on Cloudflare

Make a free account at [cloudflare.com](https://dash.cloudflare.com/sign-up).
Then one of these:

- **You don't have a domain yet:** open **Register domains** there, search a
  name, press **Purchase** and pay for it. It's on Cloudflare already.
- **You bought one somewhere else:**
  1. In Cloudflare, open **Domains** and press **Onboard a domain**. Type it
     (`example.com`), press **Continue**, and choose the free plan.
  2. Cloudflare lists the records it found. Do you already use the domain for
     email or a website? Check that nothing is missing. Then **Continue**.
  3. It shows two **nameservers**. On the site where you bought the domain,
     turn **DNSSEC** off if it's on, and put these two in place of the
     nameservers there.
  4. Wait for Cloudflare's email, up to 24 hours. **Domains** then says
     **Active**: go on.

## The one-line install

On a new Ubuntu 24.04 server, logged in as a user with `sudo`, with your
domain already on Cloudflare:

```
curl -fsSL https://github.com/hoodride/hoodride/releases/latest/download/install.sh | sudo bash
```

It checks the server, downloads the newest version and checks it's signed
with the project's key, then asks two things: the web address people will
open, and a Cloudflare key (below). At the end it prints a link: open it in
your browser for the rest (Google sign-in, with pictures). If it
stops part way, run the same line again: it carries on.

### The Cloudflare key

It lets the installer connect your address. Its DNS part works for your
domain only; its tunnel part covers your whole Cloudflare account. It's used
once and not kept on the server: delete it afterwards (step 5).

1. Log in to Cloudflare in your browser, then
   **[open Cloudflare's form, already filled in](https://dash.cloudflare.com/profile/api-tokens?permissionGroupKeys=%5B%7B%22key%22%3A%22argotunnel%22%2C%22type%22%3A%22edit%22%7D%2C%7B%22key%22%3A%22dns%22%2C%22type%22%3A%22edit%22%7D%2C%7B%22key%22%3A%22zone%22%2C%22type%22%3A%22read%22%7D%5D&accountId=%2A&zoneId=all&name=Hood%20Ride%20setup)**.
   It should list three permissions: **DNS Write**, **Zone Read** and
   **Cloudflare Tunnel Write**.
2. Next to **Zone policy**, press the pencil once (a red bin takes its place:
   don't press that). Change **All zones** to **Specific zone**, and pick your
   domain in the box beside it.

   ![Zone policy: the pencil on its right](docs/images/cloudflare-key-policy.png)

   ![Specific zone, then your domain](docs/images/cloudflare-key-domain.png)
3. Further down, at **Token expiration**, press **7 days**. Press
   **Continue to summary**, then **Create Token**.

   ![7 days, then Continue to summary](docs/images/cloudflare-key-expiry.png)

   ![The summary: your domain, then Create Token](docs/images/cloudflare-key-create.png)
4. Copy the key with the small button beside it, and paste it in the
   terminal (it doesn't show as you paste it). Cloudflare shows it only once.
5. When the installer is done, delete the key:
   [your API tokens](https://dash.cloudflare.com/profile/api-tokens), the
   three dots beside it, **Delete**.

**If your address is the domain itself** (`example.com`), also do the three
`www` steps in [step 6 below](#setting-it-up-by-hand).

**Before you open your site to everyone,**
[publish the app at Google](GOOGLE_SETUP.md#going-public-publish-the-app):
two short steps.

### Turning SSH passwords off later

Setup turns password logins off only once you've logged in with an SSH key.
If it left them on, make a key and log in with it, **keep that window open**,
and run this there:

```
printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin prohibit-password\n' | sudo tee /etc/ssh/sshd_config.d/00-hoodride.conf
sudo sshd -t && sudo systemctl reload ssh
```

Now log in from a second window. If that doesn't work, undo it in the first:
`sudo rm /etc/ssh/sshd_config.d/00-hoodride.conf && sudo systemctl reload ssh`

## Setting it up by hand

The same, one step at a time.

1. **Log in with your SSH key** as a normal user with `sudo` (not root).
2. **Get the code**, at the newest version on the
   [releases page](https://github.com/hoodride/hoodride/releases) — VERSION
   below is that number, like `2026.12.0`:
   ```
   git clone https://github.com/hoodride/hoodride.git ~/hoodride
   cd ~/hoodride
   git checkout vVERSION
   ```
   The copy now sits at that version, not on a branch: to update, check
   out the next version (see Update below) — never `git pull`.
3. **Erlang and Elixir**, only to build the app on the server yourself
   (step 7 without a version): the same versions Hood Ride is tested on,
   with their checksums verified: `deploy/install_beam.sh`. A released
   version carries its own Erlang and needs neither.
4. **Server setup:** `sudo deploy/setup.sh --harden`
   - creates the app's user, folders and settings file, and installs
     `cloudflared` from Cloudflare's own package source;
   - installs `minisign` (Ubuntu's own package) and the project's release
     key (`deploy/release.pub`), which every version you install must be
     signed with. It prints `release key: C5154E483301C36F` — the project's
     key. If it prints another, stop: that copy isn't the project's — delete
     `~/hoodride`, clone it again from https://github.com/hoodride/hoodride
     (step 2), and run `sudo bash deploy/setup.sh --new-release-key`; if it
     prints another again, report it (SECURITY.md);
   - `--harden` also turns on the firewall (SSH only, rate-limited), turns
     off root and password logins over SSH (only once you've logged in with
     your key: until then it says so and leaves passwords on), installs
     security fixes automatically (restarting at 10:00 UTC only when one
     needs it), keeps the clock in sync and adds swap;
   - keeps the server's logs for 14 days (Hood Ride's privacy policy
     promises this); the app writes only warnings and errors, never a line
     per visit.

   It's safe to run again: your settings (`/etc/hoodride/env`) and the
   tunnel's settings are kept; Hood Ride's own system files (its services
   and timers, the sudo, log and update settings) are put back as they are
   in the project (a change you made to them by hand is lost). It needs the
   internet: it updates the package lists first.
5. **Settings:** `sudo nano /etc/hoodride/env`
   - `PHX_HOST`: your domain, like `rides.example.com`
   - `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`: from
     [GOOGLE_SETUP.md](GOOGLE_SETUP.md)

   `SECRET_KEY_BASE` and `RELEASE_COOKIE` were made for you by setup, and
   `SOCKET_PATH` is already set. Every setting is explained in
   `deploy/env.example`.
6. **The tunnel** (a named tunnel with a settings file; quick tunnels can't
   reach a socket):
   ```
   cloudflared tunnel login                  # opens Cloudflare: pick your domain
   cloudflared tunnel create hoodride        # prints the TUNNEL_ID
   sudo install -o root -g cloudflared -m 0640 ~/.cloudflared/TUNNEL_ID.json /etc/cloudflared/
   sudo nano /etc/cloudflared/config.yml     # TUNNEL_ID (2 places) + your domain
   cloudflared tunnel route dns hoodride YOUR-DOMAIN
   rm ~/.cloudflared/cert.pem ~/.cloudflared/TUNNEL_ID.json
   ```
   The last line matters: `cert.pem` can create and delete **every** tunnel
   in your Cloudflare account, and the server only needs its own tunnel's
   file in `/etc/cloudflared/`. `tunnel login` makes a new one whenever you
   need it again. (`tunnel login` also adds a "Cloudflare Tunnel" API token
   to your Cloudflare account; you can delete it there once the tunnel is
   set up.)
   **If your address is the domain itself** (`example.com`, not
   `rides.example.com`), also make `www.` lead to it, or people who type it
   get an error page. Log in to Cloudflare in your browser first; each link
   opens the right page for your own domain:
   - [Open your DNS records](https://dash.cloudflare.com/?to=/:account/:zone/dns/records)
     and press **Add record**: Type **A**, Name `www`, IPv4 address
     `192.0.2.1` (a stand-in: nothing is there, Cloudflare answers before
     it), Proxy status **Proxied**, then **Save**;

     ![Add record: A, www, 192.0.2.1, Proxied, Save](docs/images/cloudflare-www-record.png)
   - [Open the ready-made www rule](https://dash.cloudflare.com/?to=/:account/:zone/rules/redirect-rules/new%3Ftemplate%3Dredirect-www-to-root)
     (**Redirect from WWW to root**), change nothing, and press **Deploy**
     at the bottom.

     ![Deploy, at the bottom right](docs/images/cloudflare-www-rule.png)
   - That rule only sees `https://` addresses. For `http://` ones, open
     **SSL/TLS → Edge Certificates** and turn on **Always Use HTTPS**.
7. **Start it:** `deploy/deploy.sh VERSION` — the version you checked out
   in step 2, like `2026.12.0` — then `sudo systemctl enable --now cloudflared`

   `deploy.sh` downloads that version and checks it's signed with the
   project's key (`deploy/release.pub`, installed by `setup.sh`): anything
   else — another key, a changed or cut-off file, another version's file —
   is refused before anything changes. It also stops, saying how, when the
   project here isn't exactly that version (its scripts install it). Then it switches to the new version,
   restarts it and checks it answers the way `cloudflared` reaches it. If it
   doesn't, it switches back to the previous version. (`deploy/deploy.sh`
   with no version builds the app here instead: step 3 first. It too
   refuses code older than the running release's, unless
   `deploy/deploy.sh --downgrade`.)
8. **Check it:**
   - `https://YOUR-DOMAIN` opens, with no redirect loop;
   - Google sign-in works, and the map connects;
   - no `without a usable X-Forwarded-For` warning in
     `journalctl -u hoodride -p warning` (that would mean the app can't see
     visitors' addresses, which its rate limits need).

   **If the socket link misbehaves:** remove `SOCKET_PATH` from
   `/etc/hoodride/env`, add `TRUSTED_PROXIES=127.0.0.1` (the app then
   listens on `127.0.0.1:4000`), set the tunnel's service to
   `http://127.0.0.1:4000`, and restart both.

## Day to day

| | |
|---|---|
| Update | In the admin panel: **Admins → Updates → Check for updates**, then **Update to VERSION** (a recent "Continue with Google" is asked first) — or on the server, `sudo hoodride-update`. Either installs the newest release, step by step: downloaded, its signature checked, the system settings put in place, the database copied, its changes, the start, the check that it answers — each step shown live to every admin who opens Updates (the page carries on by itself while the app restarts). The new version not answering: switched back to the one before, once, and said — or, when that can't be done, what was left (the app that couldn't be stopped, or the app stopped). It updates only a version installed from a release: one built on the server (code of your own) is updated as you installed it — the row below. GitHub (api.github.com) is asked for the newest release when an admin taps Check for updates or Update, and when an update runs — never otherwise: GitHub sees the server's address, nothing about the people using it. A shutdown during an update (the 10:00 UTC restart, when a security fix needs one) — unless it had already gone live — leaves the version before to run after the restart — the database put back first if its changes had begun; the panel says how far the update got. One update runs at a time (`sudo hoodride-update` while one runs follows that one). A settings step that fails says how to finish it by hand from your git copy. While an update runs, `deploy/deploy.sh` refuses to start (it says so): run it again once the update is done. A deploy by hand that says the Update button "isn't heard": run the `setup.sh` it names, then the same deploy again. If **Update** says it didn't start: wait a minute, then run the running version's own `setup.sh` — `cd ~/hoodride && git fetch --tags && git checkout vVERSION && sudo bash deploy/setup.sh`, VERSION the one the Updates page shows running (the panel's updates never move `~/hoodride`: its `setup.sh` may be an older version's) — which starts it listening again; then press **Update** again (never while an update runs: `setup.sh` puts its own version's helpers in place). **If an update was stopped part way:** see "If an update was stopped part way" below the table. An update that stops before its system settings are put in place changes nothing (one refused because a deploy by hand is running stops at that step, nothing changed); one that fails during or after them leaves the version before under the new version's system settings — all of them, or as far as `setup.sh` got (as a deploy by hand that failed after `setup.sh`). The update restarts the app; admins stay signed in to the panel through it (admin sessions are kept in the database), and Updates carries on by itself. Signed out meanwhile (15 minutes without using the panel, 8 hours at most): open Updates and sign in again: you're back on Updates, with how it ended. **The first update on a server installed before updates existed** is done once by hand (the Update by hand row below): from then on, the panel's Update works. What happened: `journalctl -u hoodride-update` |
| Update by hand | `cd ~/hoodride && git fetch --tags && git checkout vVERSION && deploy/deploy.sh VERSION`, VERSION the newest on the [releases page](https://github.com/hoodride/hoodride/releases), like `2026.12.1`. It keeps the newest 3 deploys' folders in `/opt/hoodride/releases` (a redeploy or a deploy that switched back counts as one); a folder you put there yourself under another name than a deploy's (YYYYMMDD-HHMMSS) is left alone, and a leftover `….part` from a stopped download or build is only reported, with the command to remove it. Changed files of your own: see "Changing the code itself" under Make it yours. **An install from before releases:** see "Updating an install from before releases" below the table. It stops, saying how, when the project here isn't exactly that version. It stops when VERSION is older than the running one, or the running one was built from code this version doesn't contain (built here from newer code, say): to go back anyway, `deploy/deploy.sh VERSION --downgrade`. And it stops when `setup.sh` or `sudo_rules.sh` must run first: run that, then the same command again. If a version is signed with another key than the one installed, it stops and says so: that happens only when the project announces a new key on the [releases page](https://github.com/hoodride/hoodride/releases) — then `sudo bash deploy/setup.sh --new-release-key`; with no such announcement, don't install it: report it (SECURITY.md). Database changes run as their own step of the update — after the database copy, before the new version starts, with no time limit — so a large database only makes the update take longer. If one fails (short of space, say), the copy is put back and the running version starts again: free some space and run the update again. An update that changes the database needs free disk of about 3× its size on the disk of `/var/lib/hoodride` (most change nothing, and need none) |
| Logs | `journalctl -u hoodride` (`-f` to follow, `-p warning` for warnings and errors) |
| Status / restart | `systemctl status hoodride`, `sudo systemctl restart hoodride` |
| Tunnel | `journalctl -u cloudflared`, `systemctl status cloudflared` |

**If an update was stopped part way** (the run cut off — killed, a power
cut, a reset; the panel says "The update was stopped part way"): the app
may be left stopped, its database partly changed. Go forward, not back:
update again until it goes live. A database copy is put back only when
nothing else brings the app back — anything written after it would be lost.

1. Run the update again: `sudo hoodride-update`, and let it end. It says
   first where the stopped update got to; and, while a copy from before is
   still to be put back if nothing answers, it says so last: "update: if
   the app doesn't answer, the database from before: copy COPY, of version
   FROM". (Cut off again: run it again. It says "another began": run it
   again — it follows that one — and never do steps 3–4 while an update
   runs.)
2. Check it answers:
   `sudo -u cloudflared /usr/local/sbin/hoodride-socket-get --status /api/health`
   prints `200` when the app answers (the update's own check; just started,
   it may take up to a minute: run it again until then). `200`: done —
   never put a copy back now (each time the app starts and answers, every
   copy the update status still names is settled — `journalctl -u
   hoodride-verify` says which; an update that finds the app answering, or
   goes live, settles the one it carried). If step 1
   ended "not updated" or with what was switched back, fix what it named,
   then update again.
3. Anything else: `sudo hoodride-migrate --stop` (database changes still
   running stopped; it prints nothing then — anything it prints: stop
   here, `journalctl -u hoodride-migrate`), `sudo systemctl start hoodride`, and
   check again. `200`: done, as in step 2.
4. Still not answering, and step 1's last line named a copy: put it back
   — the database as it was at COPY's time (YYYYMMDD-HHMMSS, UTC); what was
   written after it is lost:
   1. `sudo systemctl stop hoodride` — it prints nothing. Anything it
      prints: stop here (restore refuses while the app runs).
   2. `cat /opt/hoodride/current/RELEASE` — not FROM: note which folder is
      in place, `readlink -f /opt/hoodride/current` (NOW), and find one of
      version FROM (PREVIOUS) with `grep . /opt/hoodride/releases/*/RELEASE`,
      then `ln -sfn /opt/hoodride/releases/PREVIOUS /opt/hoodride/current`
      (first, before the copy goes back: the app starts at boot — a
      reboot from here starts only version FROM)
   3. `sudo hoodride-db-copy restore COPY` — it prints "database put back
      as it was before COPY", or, already put back (step 4 begun again),
      "database already as it was before COPY": go on to 4. Anything else:
      stop here (it says what it did). It says "No space left on device":
      free space on the disk of `/var/lib/hoodride` (`df -h
      /var/lib/hoodride`), then this step again. It says the copy is
      settled (the database changed since — the app answered, or started,
      after it), or there's no finished copy: if you changed it in 2, put
      the release back first (`ln -sfn NOW /opt/hoodride/current` — the
      database is still that version's), then start the app again (`sudo
      systemctl start hoodride`) and see why it doesn't answer in
      `journalctl -u hoodride -n 50`
   4. `sudo systemctl start hoodride`, then check it answers (step 2).

   It named none: there's nothing to put back — why the app doesn't
   answer is in `journalctl -u hoodride -n 50`.

   `sudo systemctl start hoodride` says "Assertion failed on job for
   hoodride.service" (its unit's `AssertPathExists=!/var/lib/hoodride/.putting-back`),
   or an update says "putting back copy COPY was cut off": a put-back was
   cut off half way — the app never starts on a database half put back.
   `sudo cat /var/lib/hoodride/.putting-back` names COPY: do step 4 from
   4.2 with it (restore finishes the job and removes the mark).

**Afterwards:** a copy you didn't put back stays in
`/var/lib/hoodride-copies/` (named YYYYMMDD-HHMMSS, in UTC, for when its
update began installing). While unsettled, it's never rotated out by later
updates — only by age, within 14 days. Once settled — by the app answering
after a start, while the update status still names it (`journalctl -u
hoodride-verify` says which it settled), by an update that finds the app
answering or goes live, or by `sudo hoodride-db-copy settle COPY` — later
updates rotate it out like any other copy. Each kept copy takes the database's size on disk. A copy
put back (step 4) or settled is never named again as the copy to put back. (An update
stops at the database copy — after its system-settings step — when the disk
can't hold another copy.)

**Updating an install from before releases** (once; after that, the
Update row above). Files you changed yourself: first commit them on a
branch of yours, as in "Changing the code itself" below (from a copy that
isn't a git clone: bring them over from `~/hoodride.old`).
- a git clone (updated with `git pull`): `cd ~/hoodride && git fetch --tags && git checkout vVERSION`,
  then `sudo bash deploy/setup.sh` (this version's: it installs minisign
  and the project's key), then `deploy/deploy.sh VERSION`;
- a copy that isn't a git clone: `cd && mv ~/hoodride ~/hoodride.old && git clone https://github.com/hoodride/hoodride.git ~/hoodride && cd ~/hoodride && git checkout vVERSION`,
  then `sudo bash deploy/setup.sh` and `deploy/deploy.sh VERSION` (your
  settings live in `/etc/hoodride/env`, not in that folder; delete
  `~/hoodride.old` once it runs).

**What the signature covers:** a version is installed only if it was
signed with the project's key, for that version, file and commit, and the
scripts installing it are that same commit's. It protects against a
changed or swapped download, and it stops anyone who can push to the
project but isn't its owner from publishing a release on their own (only
the owner — the repository's only admin — can create version tags and
approve a signing; a change pushed to the project is in the owner's next
release, so only the owner pushes). It can't protect against someone who takes over the
owner's GitHub account — that account's two-factor login is what guards
it. With the updater (the panel's Update, or `sudo hoodride-update`) the
checks are root's own — its copy of the download and signature check,
installed by `setup.sh` — and each version is installed by its own
scripts, inside the signed download, never by files on the server that
your account could have changed. With `deploy/deploy.sh` by hand they come
from your git copy, as GitHub serves it. The first install trusts the key it
gets from GitHub, as SSH does, and as apt does for a third-party source.
`minisign` comes from Ubuntu's "universe" section: its security fixes come
with Ubuntu Pro (free for personal use).

**Backups:** accounts live in one SQLite file, `/var/lib/hoodride/hoodride.db`,
with profile photos beside it in `avatars/` and the admin's logo and
link-preview picture in `brand/` (copy that folder with the database: it
doesn't come back by itself). Back up with SQLite's own backup
command, never a plain file copy while the app runs:
`sudo sqlite3 /var/lib/hoodride/hoodride.db ".backup '/path/to/backup.db'"`
(`sudo apt install sqlite3` first). Delete such a backup within 14 days:
the privacy page tells people a copy of the database (it names the ones
each update makes) is kept up to 14 days, deleted accounts included; a
backup kept longer would hold them longer (each deploy's own copy is removed
by itself — `hoodride-copies-prune.timer`). Keep `SECRET_KEY_BASE`
(in `/etc/hoodride/env`) safe and backed up too, and never change it: a
banned account is recognized again, after being deleted and made anew, by
a code made with it — a new one and old bans stop matching.
Photos come back by themselves the next
time each person signs in. Everything else (who's on the map, rides,
messages) lives in memory and is never written down, by design.

**Run exactly one app server.** Everything live is in one server's memory: a
second server would be a separate world, where riders and drivers on
different servers never see each other.

## Make it yours

The code is yours to use (MIT), but the **Hood Ride name and logo are not**,
and the privacy policy and terms were written for hoodride.app. Before
inviting anyone, set these in the admin panel (below), on its Home page:

- **Look:** the app's name (everywhere it shows: the app's texts in all
  50 languages, the page title, the home-screen name, the link preview),
  its color (the buttons and highlights; one too dark to read on the
  app's dark cards is refused), its logo (one square picture, made into
  the app icons in your browser before it's sent), and the link preview
  (the line of text and the 1200 × 630 picture shown when someone shares
  your link — without one, your logo is shared, or the car alone on a
  renamed app without a logo). "Back to the default" puts Hood Ride's
  back — on a renamed app, the car without the "Hood Ride" lettering. The
  car and ✋ on the map, and the car on the app's buttons, stay as they
  are. The admin panel uses your color too (on a
  light-mode computer, its buttons; its links stay a readable dark gold).
  Hood Ride's QR code for computers is a picture of hoodride.app, so on
  your address a computer shows only "or go to {your address} on your
  phone".
- **Legal pages:** who runs it (a person or a company), your contact
  email, your country, and where the servers are. The privacy policy and
  terms then name you instead of Hood Ride, in every language. They are a
  template written for a small US-run neighborhood app: **you are
  responsible for them — have a lawyer in your country check them.** Or
  give the addresses of your own Privacy Policy and Terms of Use pages, and
  `/privacy` and `/terms` send people there. (Changing the terms
  themselves: also change the version in `lib/hoodride/terms.ex`, so
  everyone is asked to agree again. Editing `priv/static/privacy.html` or
  `terms.html`: each `privacy.<lang>.html` / `terms.<lang>.html` names the
  English page it was translated from, so `test_js/legal.test.mjs` fails
  until each is translated again — or deleted, so that language shows the
  English.)
- **Community links:** your Discord, Facebook, Instagram and other pages,
  shown under the sign-in buttons and in the app's menu. A box left empty
  hides that one. (Before you save any, the links in
  `config :hoodride, :community_links` in `config/config.exs` show:
  Hood Ride's Discord.)
- **Currency:** amounts on ride requests show in US dollars until you pick
  another. (Before the panel's choice, a `config :hoodride, currency: "EUR"`
  line in `config/config.exs` still sets the starting one.)

The settings are kept in the database; the logo and preview picture in a
`brand` folder beside it.

**Changing the code itself** (the terms version, the legal pages' text, a
`config/config.exs` line — anything above that's a file, not a panel
setting): a released version is installed only from a copy of the project
exactly as released, so keep your changes on a branch of your own and build
on the server — install Erlang and Elixir first (step 3):
```
cd ~/hoodride && git switch -c mine        # once, from the version you run
git config user.name "Your name" && git config user.email "you@example.com"   # once
# edit, then: git add -A && git commit -m "our terms"
deploy/deploy.sh                           # builds this copy here
```
To update: `git fetch --tags && git merge --no-edit vVERSION` (on your
branch; fix any clash) — if the merge changed `deploy/install_beam.sh`, run
it again first (a newer Erlang or Elixir) — then `deploy/deploy.sh` again. It refuses older code
than the running release's, as an update does (to go back anyway:
`deploy/deploy.sh --downgrade`). To return to released versions (your
changes left behind):
`git checkout vVERSION && deploy/deploy.sh VERSION --downgrade` — your
branch's commit isn't in the release's history.

**Your contact email:** a free way to have an address at your own domain:
Cloudflare **Email Routing** (Email → Email Routing) forwards it to an
inbox you already have.

**Optional — stop fake emails from your domain:** if you never *send* email
from an address at your domain (receiving and forwarding is fine), add one
record in Cloudflare (**DNS → Records → Add record**): type `TXT`, name
`_dmarc`, content `v=DMARC1; p=reject`. It asks mail services to refuse
anything pretending to come from you. If you do send from it, don't add that
one — your own mail could be refused: follow
[Google's steps](https://knowledge.workspace.google.com/admin/security/recommended-dmarc-rollout)
instead.

## The admin panel

`https://YOUR-DOMAIN/admin`. **Home:** today's numbers (rides are
counted by the day in the time zone you pick on that card — UTC until
you do), the server's
dashboard (Phoenix's LiveDashboard: memory, connections, what the server
is doing), and the settings above plus approvals and the error log.
**People:** find anyone by name and ban them, with a reason they see;
turn off someone's reporting if they misuse it (and back on); and, with
approvals on, the accounts waiting for one. **Reports:** who's been
reported, why, by whom, and whether each was riding or driving; and
banned people's appeals. **Admins:** who the
admins are, and the activity log (what each admin did, kept a year).

**Becoming the admin** (once): sign into your app with Google as usual,
then on the server, from your own account:

```
sudo bash ~/hoodride/deploy/sudo_rules.sh     # once: installs the helpers
sudo /usr/local/sbin/hoodride-admin-link
```

It asks for your account's password and prints a one-time link. Open it in
any browser — a computer is fine — tap **Sign in with Google**, and that
Google account is the admin. The link works once, for 15
minutes; run the command again for a new one (that's also how you add
another admin, or get back in if you lose access). Nobody can become
admin without a link from the server.

**Afterwards:** open `/admin` and confirm with Google. You stay signed in
to the admin panel for an hour without using it, 8 hours at most. (While
your browser is signed in to Google, confirming asks nothing: lock your
computer when you leave it.)
"Sign out of admin" ends it at once. A restart of the app (an update) keeps
you signed in: admin sessions are kept in the database — only a hash of
each, never the cookie's token itself.

**Removing an admin:** on the Admins page (if you last signed in with
Google more than 10 minutes ago, it asks you to confirm with Google first;
the last admin can't be removed there). If an admin's Google
account is taken over, or you're locked out, do it on the server:

```
sudo /usr/local/sbin/hoodride-admin-remove            # the admins, each with a code
sudo /usr/local/sbin/hoodride-admin-remove 1a2b3c4d   # remove the admin with that code
```

(The command can't reach the running app: an app of theirs already open
stays connected until it reconnects — every request and reconnect after
is checked again, so they can't do anything as an admin. With approvals
on, removing them on the Admins page also disconnects them at once if they
aren't approved otherwise — after their ride, if they're in one.)

**Approvals** (Home → Approvals): Off (anyone may ride and drive), Drivers
only (driving needs an admin's OK: people apply from the app), or
Everyone (each new account waits on a screen of its own until an admin
approves it). Turning it on applies to accounts that already exist too;
admins never need it. It never cuts a ride in progress (that person is
stopped when the ride ends); a ban does end it.

**Bans:** a banned person sees the reason, can send an appeal, sign out or
delete their account; nothing else. A one-way hash of their Google or
Facebook account is kept with the ban (even if they delete it), so the ban
holds if it signs up again. Appeals are
deleted 30 days after you decide, reports 90 days after you deal with
them (the daily cleanup).

## Moving to another Cloudflare account

A tunnel can't move, so make a new one. Export the DNS records from the old
account and import them in the new one (not the automatic scan: proxied
records copied that way can cause error 1000), leaving out the old tunnel's
record. Turn DNSSEC off at your registrar first. Recreate your Cloudflare
settings, keep any `google-site-verification` record, then run the tunnel
steps above (step 6) with the new account and switch the nameservers at
your registrar. Afterwards, delete the old tunnel and its API token in the
old account.

## Growing

One server goes a long way: everything live is in memory, and the socket
link has no connection ceiling. If you ever outgrow it, the design notes in
[ARCHITECTURE.md](ARCHITECTURE.md) are the place to start. A second server
needs a redesign first (see "Run exactly one app server").
