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

- **A server** running **Ubuntu 24.04**, that you reach with an SSH key.
  hoodride.app runs on 2 CPUs and 4 GB of memory; it builds the app on the
  server, so we'd suggest at least 2 GB. Pick a provider with basic DDoS
  protection.
- **A domain on Cloudflare** (the free plan is enough).
- **Google sign-in keys**: [GOOGLE_SETUP.md](GOOGLE_SETUP.md), about 10
  minutes.

## Setting it up

1. **Log in with your SSH key** as a normal user with `sudo` (not root).
2. **Get the code:**
   ```
   git clone https://github.com/hoodride/hoodride.git ~/hoodride
   cd ~/hoodride
   ```
3. **Erlang and Elixir**, the same versions Hood Ride is tested on, with
   their checksums verified: `deploy/install_beam.sh`
4. **Server setup:** `sudo deploy/setup.sh --harden`
   - creates the app's user, folders and settings file, and installs
     `cloudflared` from Cloudflare's own package source;
   - `--harden` also turns on the firewall (SSH only, rate-limited), turns
     off root and password logins over SSH, installs security fixes
     automatically (restarting at 10:00 UTC only when one needs it), keeps
     the clock in sync and adds swap;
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
7. **Start it:** `deploy/deploy.sh`, then
   `sudo systemctl enable --now cloudflared`

   `deploy.sh` builds the app, switches to the new version, restarts it and
   checks it answers the way `cloudflared` reaches it. If it doesn't, it
   switches back to the previous version.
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
| Update | `cd ~/hoodride && git pull && deploy/deploy.sh` (keeps the last 3 versions). If it stops and says to run `setup.sh` or `sudo_rules.sh` first, run that, then `deploy/deploy.sh` again. The update that brings this version cleans the database once (SQLite's VACUUM — what was deleted before is wiped from the file): it needs free disk of about 3× the database's size on the disk of `/var/lib/hoodride` (its temporary copy is kept there too). Database changes run as their own step of the update — after the database copy, before the new version starts, with no time limit — so a large database only makes the update take longer. If one fails (short of space, say), the copy is put back and the running version starts again: free some space and run the update again. This version's update also needs `sudo bash deploy/setup.sh` once first — it installs the new helper (hoodride-migrate) and the tunnel's new settings, and restarts the tunnel: the site is unreachable for about 30 s or a little more, so run it at a quiet time; the update stops and says so. Each later update that changes the database needs free disk of about 3× its size (most change nothing, and need none) |
| Logs | `journalctl -u hoodride` (`-f` to follow, `-p warning` for warnings and errors) |
| Status / restart | `systemctl status hoodride`, `sudo systemctl restart hoodride` |
| Tunnel | `journalctl -u cloudflared`, `systemctl status cloudflared` |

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

**Your contact email:** a free way to have an address at your own domain:
Cloudflare **Email Routing** (Email → Email Routing) forwards it to an
inbox you already have.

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
to the admin panel for 15 minutes without using it, 8 hours at most;
"Sign out of admin" ends it at once. A restart of the app signs the admin
out too.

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
