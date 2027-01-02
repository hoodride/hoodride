# Running your own Hood Ride

**Never done this before?** Do these four, in order:
[your domain on Cloudflare](#your-domain-on-cloudflare) →
[your server](#your-server) → [the one-line install](#the-one-line-install)
→ your browser, for the rest. The first two cost money (a domain, about $10
a year; a server, about $5 a month, a little more in some places); Hood Ride, Cloudflare and Google
sign-in are free.

**Getting around:** a link that jumped to another part of this page? Your
browser's **Back** button returns you to where you were. To keep this page
open, hold Ctrl (on a Mac: Command) as you press a link: it opens in a new
tab.

**How it works** (the technical side: skip it if you just want to install,
and go to [your domain on Cloudflare](#your-domain-on-cloudflare)). One
server, behind a free **Cloudflare Tunnel**:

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
  hoodride.app runs on 1 CPU and 1 GB of memory; a released version is
  downloaded ready-built (building on the server yourself needs about
  2 GB). Pick a provider with basic DDoS protection.
  [How to rent one](#your-server), step by step.
- **An IPv4 address** on that server (most have one): GitHub, where Hood
  Ride is downloaded from, can't be reached with IPv6 alone.
- **A domain on Cloudflare** (the free plan is enough):
  [how to put it there](#your-domain-on-cloudflare).
- **Google sign-in keys**: [GOOGLE_SETUP.md](GOOGLE_SETUP.md), about 10
  minutes.

### Your domain on Cloudflare

Make a free account at [cloudflare.com](https://dash.cloudflare.com/sign-up),
and confirm your email address with the message Cloudflare sends you. Then
one of these:

- **You don't have a domain yet:** open **Register domains** there, search a
  name, press **Purchase** and pay for it. It's on Cloudflare already.
  Does an email ask you to confirm the owner's address? Do it (look in your
  spam folder too): otherwise the domain is put on hold, and your site stops
  working.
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

### Your server

A server is a computer you rent, always on. You steer it by typing commands
in a **terminal** on your own computer.

**1. Open a terminal.** Windows: press the Windows key, type `powershell`,
press Enter. Mac: press Command and Space, type `terminal`, press Return.

- **To copy** from it: select the text with the mouse, then right-click. On a
  Mac: Command and C. (On Windows, not Ctrl and C: that can stop what's
  running.)
- **To paste** into it: right-click. On a Mac: Command and V. Does your Mac
  say **Possible malware, Paste blocked**? It warns about commands copied
  from the web. Check that it's exactly the line from this guide, then press
  **Paste Anyway**.

**2. Make your key.** It's how the server knows you, instead of a password.
Type this and press Enter:

```
ssh-keygen -t ed25519
```

- It asks where to save it: press Enter.
- It says one **already exists** and asks to **overwrite**? Type `n` and
  press Enter: you have a key already, use that one.
- It asks for a **passphrase**, twice: a password for the key itself, in case
  someone gets into your computer. Nothing shows as you type. You'll be asked
  for it each time you log in.

Now show the half you give away:

```
cat ~/.ssh/id_ed25519.pub
```

It's one long line that starts with `ssh-ed25519`: select all of it and copy
it. The other half, the file without `.pub`, never leaves your computer:
don't send it to anyone.

**3. Rent the server.** Any provider works, if it has Ubuntu 24.04 and an
IPv4 address. These steps show [Linode](https://www.linode.com) (Akamai):
make an account there, then
**[open its new-server page](https://cloud.linode.com/linodes/create)**.

1. **Region:** the one closest to the people who'll use your site.
   **Linux Distribution:** **Ubuntu 24.04 LTS**.

   ![Region, then Ubuntu 24.04 LTS](docs/images/linode-region.png)
2. **Linode Plan:** press **Shared CPU**, then choose **Nanode 1 GB**.
   That's enough to start; you can move to a bigger one later.

   ![Shared CPU, then Nanode 1 GB](docs/images/linode-plan.png)
3. Under **SSH Keys**, press **Add An SSH Key** (1). In the panel that opens,
   type any name, paste the line you copied, and press **Add Key**.

   ![The panel: a name, your key, Add Key](docs/images/linode-key.png)

   Back on the page, tick the box beside your name (2), and make up a long
   **Root Password** (3). Keep it somewhere safe: it's for emergencies, you
   won't need it here.

   ![Add An SSH Key, tick the box, the root password](docs/images/linode-security.png)
4. Further down, under **Public Interface Firewall**, press **Create
   Firewall**.

   ![Create Firewall, under the list](docs/images/linode-firewall-link.png)

   Choose **From a Template**, type any name, and pick **Public Firewall
   Template** (not the VPC one). Press **Create Firewall**. Back on the page,
   check that it's now chosen in the list.

   ![From a Template, a name, Public Firewall Template](docs/images/linode-firewall.png)
5. Leave the rest as it is, and press **Create Linode** at the bottom.

   ![Create Linode](docs/images/linode-create.png)
6. Wait until it says **RUNNING**, a minute or two. Copy the first of its
   **Public IP Addresses**: four numbers with dots.

   ![The server's address](docs/images/linode-address.png)

With another provider: Ubuntu 24.04 (x86-64), 1 GB of memory or more, your
key pasted where it asks for an SSH key, and if it has a firewall, let in
SSH (TCP port 22) only.

**4. Log in.** In the terminal, type this with your server's address in
place of `192.0.2.10`:

```
ssh -o ServerAliveInterval=30 root@192.0.2.10
```

The first time, it says **"The authenticity of host … can't be
established"**, and asks if you're sure you want to connect. That's normal:
your computer hasn't met this server before. Type `yes` and press Enter. The
start of the line then changes to something like
`root@localhost:~#`: what you type now runs on your server. (The middle part
keeps the connection from being cut while you're busy in the browser. Some
providers use another name than `root`, like `ubuntu`: theirs says which.)
To leave the server, type `exit`. To come back, log in again the same way.

Doesn't it let you in?

- **Connection refused** or **timed out:** the server may still be starting.
  Wait a minute, check the address, and try again.
- **Permission denied:** it doesn't know your key. On a new, empty server the
  simplest fix is to delete it at your provider and make it again, with the
  box beside your SSH key ticked.

## The one-line install

On a new Ubuntu 24.04 server, [logged in](#your-server) as `root` or a user
with `sudo`, with your domain already on Cloudflare, paste this and press
Enter:

```
curl -fsSL https://github.com/hoodride/hoodride/releases/latest/download/install.sh | sudo bash
```

It checks the server, downloads the newest version and checks it's signed
with the project's key. Then, in the terminal:

1. **Open the Cloudflare link it shows**, and make a key there: the form is
   already filled in, you choose your domain and copy the key.
   [Each step, with pictures](#the-cloudflare-key).
2. **Type your web address** when it asks, and press Enter; press Enter again
   if it's spelled right. It can be your domain itself (`example.com`) or a
   part of it (`rides.example.com`). Is there already a website on your
   domain? Then use a part of it: one address can't hold both.
3. **Paste the Cloudflare key** when it asks, and press Enter. Nothing shows
   as you paste. It then connects your address and starts the site.
4. **Open the second link it shows, at the end:** your setup page.

**To open a link from the terminal**, copy it into your browser, or click
it: on Windows, hold Ctrl and click (in an older window that does nothing:
copy it); on a Mac, hold Command and double-click.

**If it stops part way**, run the same line again: it carries on.

**If it says the address is already in use**, but you have no website:
that's often the page a seller puts on a new domain. In Cloudflare, open your
domain's
[DNS records](https://dash.cloudflare.com/?to=/:account/:zone/dns/records),
delete the one it names, of type A, AAAA or CNAME, and try again. Leave the
others: MX and TXT are for email.

**Then, on your setup page** in the browser. Its link works for an hour, and only in
the first browser that opens it ([get a new one](#need-a-new-link)):

1. Pick your language and press **Continue**.
2. It takes you through making two Google keys, step by step
   ([the same with screenshots](GOOGLE_SETUP.md#1-create-the-keys)). Paste
   them there and press **Save**.
3. Sign in with Google. **The account you use becomes the admin.**
4. You're in the admin panel. Under **Legal pages**, put your own name and
   email: your privacy policy has to say who runs the site. Under **Look**,
   put your own name and logo: the license doesn't cover Hood Ride's
   ([more](#make-it-yours)).
5. The app itself is for phones: open your address on one, and try it.
6. Before you open your site to everyone,
   [publish the app at Google](GOOGLE_SETUP.md#going-public-publish-the-app):
   two short steps. And check the three
   [Cloudflare settings](#cloudflare-settings).
7. Is your address the domain itself (`example.com`)? Do the three `www`
   steps too, in [step 6 of the by-hand part](#setting-it-up-by-hand).

### Need a new link?

Is the hour over, or did you open the link in another browser first? You
don't start over. In the terminal where you're
[logged in to your server](#your-server) (its step 4, if you closed it),
paste the install line again and press Enter:

```
curl -fsSL https://github.com/hoodride/hoodride/releases/latest/download/install.sh | sudo bash
```

After about half a minute it prints a new link. It keeps your settings, and
the old link stops working. (Is there an admin already? Then the setup is
over: [make an admin link](#the-admin-panel) instead.)

### Can't find the site?

Your browser says it can't find the site (`DNS_PROBE_FINISHED_NXDOMAIN` in
Chrome and Edge), but the installer said it's running? The address was probably tried
before it existed: your network remembers "no such site" for a while,
usually 30 minutes at most. Any one of these:

- **Wait** half an hour, and open your link again.
- **Use a phone on mobile data**, with Wi-Fi off: it's another network.
- **Have your browser ask Cloudflare instead of your network.** Open its
  settings, find **Use secure DNS**, turn it on if it's off, and choose
  Cloudflare. You can change it back afterwards.

  | Browser | Where | Then |
  |---|---|---|
  | Chrome | Settings → Privacy and security → Security | **Use secure DNS** → **With**, if you see it → **Cloudflare (1.1.1.1)** |
  | Edge | Settings → Privacy, search, and services → Security | **Use secure DNS** → **Choose a service provider** → **Cloudflare (1.1.1.1)** |
  | Brave | Settings → Privacy and security → Security | **Use secure DNS** → **Cloudflare (1.1.1.1)** |
  | Firefox | Settings → Privacy & Security → **Enable secure DNS using** | **Max Protection**, with **Cloudflare** as the provider |
  | Safari | It has no such setting | Wait, use mobile data, or open the link in another browser |

Is the hour of your link over by then? [Get a new one](#need-a-new-link).

### The Cloudflare key

It lets the installer connect your address. Its DNS part works for your
domain only; its tunnel and Turnstile parts cover your whole Cloudflare
account. (Turnstile is Cloudflare's free check that people signing in aren't
bots; the installer turns it on for you.) The key is used
once and not kept on the server: delete it afterwards (step 5).

1. Log in to Cloudflare in your browser, then
   **[open Cloudflare's form, already filled in](https://dash.cloudflare.com/profile/api-tokens?permissionGroupKeys=%5B%7B%22key%22%3A%22argotunnel%22%2C%22type%22%3A%22edit%22%7D%2C%7B%22key%22%3A%22dns%22%2C%22type%22%3A%22edit%22%7D%2C%7B%22key%22%3A%22zone%22%2C%22type%22%3A%22read%22%7D%2C%7B%22key%22%3A%22challenge_widgets%22%2C%22type%22%3A%22edit%22%7D%5D&accountId=%2A&zoneId=all&name=Hood%20Ride%20setup)**.
   It should list four permissions: **DNS Write**, **Zone Read**,
   **Cloudflare Tunnel Write** and **Turnstile Sites Write**.
2. Next to **Zone policy**, press the pencil once (a red bin takes its place:
   don't press that). Change **All zones** to **Specific zone**, and pick your
   domain in the box beside it.

   ![Zone policy: the pencil on its right](docs/images/cloudflare-key-policy.png)

   ![Specific zone, then your domain](docs/images/cloudflare-key-domain.png)
3. Further down, at **Token expiration**, press **7 days**. Press
   **Continue to summary**, then **Create Token**. (The summary says
   **Edit** for **Write**: the same thing.)

   ![7 days, then Continue to summary](docs/images/cloudflare-key-expiry.png)

   ![The summary: your domain, then Create Token](docs/images/cloudflare-key-create.png)
4. Copy the key with the small button right beside it, not the **Copy**
   under the example further down. Cloudflare shows the key only once.

   ![The small button right beside the key](docs/images/cloudflare-key-copy.png)

   In the terminal, type your web address **first**, and press Enter;
   it asks if it's spelled right: press Enter again. When it says **The
   Cloudflare key:**, right-click once to paste it (on a Mac: Command and V),
   then press Enter. It's kept hidden, like a password: nothing shows as you
   paste.
5. When the installer is done, delete the key:
   [your API tokens](https://dash.cloudflare.com/profile/api-tokens), the
   three dots beside it, **Delete**.

[Back to the install steps](#the-one-line-install)

**If your address is the domain itself** (`example.com`), also do the three
`www` steps in [step 6 below](#setting-it-up-by-hand).

### Cloudflare settings

Three settings to check once, for your whole domain. The site works without
them; with them it's safer, and people get each update right away.

1. [Open Edge Certificates](https://dash.cloudflare.com/?to=/:account/:zone/ssl-tls/edge-certificates),
   scroll down to **Always Use HTTPS** and turn it on: an `http://` address
   goes to the secure one. (Cloudflare warns there about redirect loops:
   Hood Ride doesn't cause one.)

   ![Always Use HTTPS: the switch, on](docs/images/cloudflare-set-https.png)
2. On the same page, at **Minimum TLS Version**, choose **TLS 1.2**: old,
   unsafe connections are refused.

   ![Minimum TLS Version: TLS 1.2](docs/images/cloudflare-set-tls.png)
3. [Open the caching settings](https://dash.cloudflare.com/?to=/:account/:zone/caching/configuration)
   and, at **Browser Cache TTL**, choose **Respect Existing Headers**: Hood
   Ride itself says how long a phone may keep each file.

   ![Browser Cache TTL: Respect Existing Headers](docs/images/cloudflare-set-cache.png)

Do you have another website on this domain? These change it too: check that
it still opens. Leave Cloudflare's other settings as they are.

### Turning SSH passwords off later

Setup turns password logins off only once you've logged in with an SSH key.
If it left them on:

1. [Make a key](#your-server) (step 2 there), and copy the line it shows.
2. On your server, put that line between the quotes here, and run it:

   ```
   mkdir -p -m 700 ~/.ssh && echo 'YOUR LINE' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys
   ```
3. Log in from a new window: it no longer asks for the server's password.
   **Keep that window open**, and run this there:

```
printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin prohibit-password\n' | sudo tee /etc/ssh/sshd_config.d/00-hoodride.conf &&
sudo sshd -t && sudo systemctl reload ssh
```

Now log in from a second window. If that doesn't work, undo it in the first:

```
sudo rm /etc/ssh/sshd_config.d/00-hoodride.conf && sudo systemctl reload ssh
```

## Setting it up by hand

For people who want to do each step themselves. Everyone else: the
[one-line install](#the-one-line-install) does all of this for you.

First have [your domain on Cloudflare](#your-domain-on-cloudflare) and
[your server](#your-server). Then, in the steps below:

- **A word in CAPITALS in a command** (`VERSION`, `TUNNEL_ID`,
  `YOUR-DOMAIN`) stands for something of yours: change it before you press
  Enter. Easiest: paste the command into a note first, change it there, then
  copy it from the note.
- **`sudo` asks for a password:** the one you make in step 1. Nothing shows
  as you type it.
- **Logged in again, or in a new window?** Log in as `hood@`, not `root@`
  (step 4 turns root's login off). Then go back to the project's folder:
  ```
  cd ~/hoodride
  ```

1. **Log in with your SSH key** as a normal user with `sudo` (not root).
   Does your provider give you only `root` (Linode does)? Make that user
   first, [logged in](#your-server) as `root`:
   ```
   adduser hood
   ```
   It asks for a password, twice (nothing shows as you type): keep it, `sudo`
   asks for it later. For the other questions, press Enter. Then let it use
   `sudo`, and log in with the same key as `root`:
   ```
   usermod -aG sudo hood &&
   rsync --archive --chown=hood:hood ~/.ssh /home/hood
   ```
   Leave this window open. In a second terminal, with your server's address
   in place of `192.0.2.10`:
   ```
   ssh -o ServerAliveInterval=30 hood@192.0.2.10
   ```
   The line now starts with `hood@`: go on here. Close the first window only
   once this one works.
2. **Get the code**, at the newest version on the
   [releases page](https://github.com/hoodride/hoodride/releases) — VERSION
   below is that number, like `2026.12.0`:
   ```
   git clone https://github.com/hoodride/hoodride.git ~/hoodride &&
   cd ~/hoodride &&
   git checkout vVERSION
   ```
   (Git's long note about a "detached HEAD" is normal.)
   The copy now sits at that version, not on a branch: to update, check
   out the next version (see Update below) — never `git pull`.
3. **Skip this step**, unless you want to build the app from its code on the
   server yourself (step 7 without a version): a released version comes
   ready built. Building it needs Erlang and Elixir; this installs the same
   versions Hood Ride is tested on, with their checksums verified.
   ```
   deploy/install_beam.sh
   ```
4. **Server setup:**
   ```
   sudo deploy/setup.sh --harden
   ```

   It asks for your password, then takes a few minutes. It's finished when the
   last line is just `== done` and you can type again. (A line further up
   starts with `== done. Check:`. That isn't the end, and there's nothing to
   do for it.) What it does:

   - creates the app's user, folders and settings file, and installs
     `cloudflared` from Cloudflare's own package source;
   - installs `minisign` (Ubuntu's own package) and the project's release
     key (`deploy/release.pub`), which every version you install must be
     signed with. It prints `release key: C5154E483301C36F` — the project's
     key. If it prints another, stop: that copy isn't the project's — delete
     `~/hoodride`, clone it again from https://github.com/hoodride/hoodride
     (step 2), and run this:
     ```
     sudo bash deploy/setup.sh --new-release-key
     ```
     Another key again? Stop there, and report it (SECURITY.md);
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
5. **Settings.** First get your four keys, and keep them in a note for a
   moment: two from Google ([steps 1 to 7](GOOGLE_SETUP.md#1-create-the-keys)),
   and two for the bot check
   ([step 1](GOOGLE_SETUP.md#turnstile-the-bot-check-on-sign-in)). Then come
   back here and open the settings file:
   ```
   sudo nano /etc/hoodride/env
   ```

   `nano` is a small text editor: the mouse doesn't move the cursor, the
   arrow keys do. Put each value right after the `=` of its line (right-click
   pastes; on a Mac, Command and V). To save, press Ctrl and O, then Enter;
   to leave, Ctrl and X. Delete the note afterwards: two of the keys are
   secrets.

   - `PHX_HOST`: delete the example, and put your address, `example.com` or
     `rides.example.com`, without `https://`
   - `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`: Google's Client ID and
     Client secret
   - `TURNSTILE_SITE_KEY` and `TURNSTILE_SECRET_KEY`: the bot check's Site Key
     and Secret Key, free from Cloudflare. Empty: it's off

   `SECRET_KEY_BASE` and `RELEASE_COOKIE` were made for you by setup, and
   `SOCKET_PATH` is already set. Every setting is explained in
   `deploy/env.example`.
6. **The tunnel**: your server's own connection to Cloudflare. Visitors reach
   your site through it, so the server's address stays hidden. (It's a named
   tunnel with a settings file; quick tunnels can't reach a socket.)
   ```
   cloudflared tunnel login
   ```
   It gives a link. Open it in your browser
   ([how](#the-one-line-install)), press your domain there, then
   **Authorize**. The terminal then says you have successfully logged in. (It
   waits about 9 minutes. Does it say `Failed to write the certificate`? Run
   it again and open the new link. Does it say you have an existing
   certificate? You're logged in already: go on.) Then make the tunnel:
   ```
   cloudflared tunnel create hoodride
   ```
   Its last line ends with the tunnel's id, a long code like `1a2b3c4d-…`:
   that's the TUNNEL_ID below, so copy it. (It says that name already exists?
   Use another name, here and in `route dns` below: the other tunnel may
   belong to a site of yours.)
   Give the tunnel its key file:
   ```
   sudo install -o root -g cloudflared -m 0640 ~/.cloudflared/TUNNEL_ID.json /etc/cloudflared/
   ```
   In its settings, replace the word TUNNEL_ID with that id (2 places:
   `tunnel:` and `credentials-file:`), and `hood.example.com` with your
   address, the same as `PHX_HOST`:
   ```
   sudo nano /etc/cloudflared/config.yml
   ```
   (Save and leave as in step 5: Ctrl and O, Enter, Ctrl and X.)
   Point your address at the tunnel (YOUR-DOMAIN is that same address):
   ```
   cloudflared tunnel route dns hoodride YOUR-DOMAIN
   ```
   It should say `Added CNAME`. Does it say a record with that name already
   exists? If no website of yours uses it, delete it in your
   [DNS records](https://dash.cloudflare.com/?to=/:account/:zone/dns/records)
   (of type A, AAAA or CNAME; leave MX and TXT, they're for email), and run
   the line again. Only then, delete the two files left in your home folder:
   ```
   rm -f ~/.cloudflared/cert.pem ~/.cloudflared/TUNNEL_ID.json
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
     (a `www` record there already, and no website of yours uses it? Delete
     it first) and press **Add record**: Type **A**, Name `www`, Proxy status
     **Proxied**, and this as the IPv4 address (a stand-in: nothing is there,
     Cloudflare answers before it), then **Save**:
     ```
     192.0.2.1
     ```

     ![Add record: A, www, 192.0.2.1, Proxied, Save](docs/images/cloudflare-www-record.png)
   - [Open the ready-made www rule](https://dash.cloudflare.com/?to=/:account/:zone/rules/redirect-rules/new%3Ftemplate%3Dredirect-www-to-root)
     (**Redirect from WWW to root**), change nothing, and press **Deploy**
     at the bottom.

     ![Deploy, at the bottom right](docs/images/cloudflare-www-rule.png)
   - That rule only sees `https://` addresses. For `http://` ones, open
     [Edge Certificates](https://dash.cloudflare.com/?to=/:account/:zone/ssl-tls/edge-certificates)
     and turn on **Always Use HTTPS**.
7. **Start it**, VERSION being the one you checked out in step 2, like
   `2026.12.0`:
   ```
   deploy/deploy.sh VERSION &&
   sudo systemctl enable --now cloudflared
   ```

   It takes a minute or two, and prints pages of text. It worked if you see a
   line that starts with `live:`. Does it end with `the app is left STOPPED`
   instead? [Look at the log](#logs) for what's wrong (often a setting in
   step 5), fix it, and run the same lines again.

   `deploy.sh` downloads that version and checks it's signed with the
   project's key (`deploy/release.pub`, installed by `setup.sh`): anything
   else — another key, a changed or cut-off file, another version's file —
   is refused before anything changes. It also stops, saying how, when the
   project here isn't exactly that version (its scripts install it). Then it switches to the new version,
   restarts it and checks it answers the way `cloudflared` reaches it. If it
   doesn't, it switches back to the previous version, if there is one. (The
   first time, it also says `cloudflare check: couldn't open / (530)`: the tunnel starts only
   after it.) (`deploy/deploy.sh`
   with no version builds the app here instead: step 3 first. It too
   refuses code older than the running release's, unless you add
   `--downgrade`.)
8. **Check it:**
   - on your computer, your address shows a page that says to open it on your
     phone: that's right, the app is for phones;
   - on your phone, sign in with Google: the map appears.

   **It doesn't open?** The browser can't find the site:
   [see here](#cant-find-the-site). An error page from Cloudflare: look at the
   tunnel's log (press `q` to leave it), and check the id and the address in
   `/etc/cloudflared/config.yml`:
   ```
   journalctl -u cloudflared -n 50
   ```

   **If the socket link misbehaves:** remove `SOCKET_PATH` from
   `/etc/hoodride/env`, and add this (the app then listens on
   `127.0.0.1:4000`):
   ```
   TRUSTED_PROXIES=127.0.0.1
   ```
   In `/etc/cloudflared/config.yml`, put this in place of
   `unix:/run/hoodride/app.sock`:
   ```
   http://127.0.0.1:4000
   ```
   Then restart both:
   ```
   sudo systemctl restart hoodride cloudflared
   ```
9. **Become the admin**, before you tell anyone about your site:
   [make your admin link](#the-admin-panel). Then, in the admin panel, put
   your own name and contact details under **Legal pages**, and
   [publish the app at Google](GOOGLE_SETUP.md#going-public-publish-the-app).
   Last, check the three [Cloudflare settings](#cloudflare-settings).

## Day to day

Some commands below use `~/hoodride`, the copy of the project made in
[Setting it up by hand](#setting-it-up-by-hand). **Installed with the one
line? You don't have that folder, and don't need it to update:** use the admin
panel's button or the command below. (For a new release key, or to change the
code itself, get it first: step 2 there.) Does an update stop and name
`~/hoodride`? Fix what it says went wrong, then run the update again.

### Update

In the admin panel: **Admins → Updates → Check for updates**, then **Update to
VERSION** (a recent "Continue with Google" is asked first) — or on the server:

```
sudo hoodride-update
```

Either installs the newest release, step by step: downloaded, its signature
checked, the system settings put in place, the database copied, its changes,
the start, the check that it answers — each step shown live to every admin who
opens Updates (the page carries on by itself while the app restarts). The new
version not answering: switched back to the one before, once, and said — or,
when that can't be done, what was left (the app that couldn't be stopped, or
the app stopped). It updates only a version installed from a release: one
built on the server (code of your own) is updated as you installed it — by
hand, below. GitHub (api.github.com) is asked for the newest release when an
admin taps Check for updates or Update, and when an update runs — never
otherwise: GitHub sees the server's address, nothing about the people using
it. A shutdown during an update (the 10:00 UTC restart, when a security fix
needs one) — unless it had already gone live — leaves the version before to
run after the restart — the database put back first if its changes had begun;
the panel says how far the update got. One update runs at a time (the same
command while one runs follows that one). A settings step that fails says how
to finish it by hand from your git copy. While an update runs,
`deploy/deploy.sh` refuses to start (it says so): run it again once the update
is done. A deploy by hand that says the Update button "isn't heard": run the
`setup.sh` it names, then the same deploy again. If **Update** says it didn't
start: wait a minute, then run the running version's own `setup.sh`, VERSION
the one the Updates page shows running:

```
cd ~/hoodride && git fetch --tags && git checkout vVERSION && sudo bash deploy/setup.sh
```

(the panel's updates never move `~/hoodride`: its `setup.sh` may be an older
version's). Installed with the one line? This instead:

```
sudo SUDO_USER="$(stat -c %U /opt/hoodride/current/)" bash /opt/hoodride/current/deploy/setup.sh
```

That starts it listening again; then press **Update** again (never
while an update runs: `setup.sh` puts its own version's helpers in place).

**If an update was stopped part way:** see the part with that name below. An
update that stops before its system settings are put in place changes nothing
(one refused because a deploy by hand is running stops at that step, nothing
changed); one that fails during or after them leaves the version before under
the new version's system settings — all of them, or as far as `setup.sh` got
(as a deploy by hand that failed after `setup.sh`). The update restarts the
app; admins stay signed in to the panel through it (admin sessions are kept in
the database), and Updates carries on by itself. Signed out meanwhile (an
hour without using the panel, 8 hours at most): open Updates and sign in
again: you're back on Updates, with how it ended.

**The first update on a server installed before updates existed** is done once
by hand ([Update by hand](#update-by-hand), below): from then on, the panel's
Update works.

What happened:

```
journalctl -u hoodride-update
```

### Update by hand

VERSION is the newest on the [releases
page](https://github.com/hoodride/hoodride/releases), like `2026.12.1`:

```
cd ~/hoodride && git fetch --tags && git checkout vVERSION && deploy/deploy.sh VERSION
```

It keeps the newest 3 deploys' folders in `/opt/hoodride/releases` (a redeploy
or a deploy that switched back counts as one); a folder you put there yourself
under another name than a deploy's (YYYYMMDD-HHMMSS) is left alone, and a
leftover `….part` from a stopped download or build is only reported, with the
command to remove it. Changed files of your own: see "Changing the code
itself" under Make it yours. **An install from before releases:** see the part
with that name below.

It stops, saying how, when the project here isn't exactly that version. It
stops when VERSION is older than the running one, or the running one was built
from code this version doesn't contain (built here from newer code, say). To go
back anyway:

```
deploy/deploy.sh VERSION --downgrade
```

And it stops when `setup.sh` or `sudo_rules.sh` must run first: run that, then
the same command again. If a version is signed with another key than the one
installed, it stops and says so: that happens only when the project announces
a new key on the [releases
page](https://github.com/hoodride/hoodride/releases). No new key announced
there? Don't install it: report it (SECURITY.md). **Only if one is announced**,
run:

```
sudo bash deploy/setup.sh --new-release-key
```

Database changes run as their own step of the update — after the database
copy, before the new version starts, with no time limit — so a large database
only makes the update take longer. If one fails (short of space, say), the
copy is put back and the running version starts again: free some space and run
the update again. An update that changes the database needs free disk of about
3× its size on the disk of `/var/lib/hoodride` (most change nothing, and need
none).

### Logs

The app's own (add `-f` to follow it):

```
journalctl -u hoodride
```

Press the End key for the newest lines, and `q` to leave. Only its warnings
and errors:

```
journalctl -u hoodride --no-pager | grep -E '\[(warning|error)\]'
```

(One `without a usable X-Forwarded-For` after each start is normal: it's the
server checking the app itself.)

The tunnel's:

```
journalctl -u cloudflared
```

### Is it running? Restart it

```
systemctl status hoodride
```

```
sudo systemctl restart hoodride
```

The tunnel:

```
systemctl status cloudflared
```

### When an update goes wrong

**If an update was stopped part way** (the run cut off — killed, a power
cut, a reset; the panel says "The update was stopped part way"): the app
may be left stopped, its database partly changed. Go forward, not back:
update again until it goes live. A database copy is put back only when
nothing else brings the app back — anything written after it would be lost.

1. Run the update again, and let it end:
   ```
   sudo hoodride-update
   ```
   It says
   first where the stopped update got to; and, while a copy from before is
   still to be put back if nothing answers, it says so last: "update: if
   the app doesn't answer, the database from before: copy COPY, of version
   FROM". (Cut off again: run it again. It says "another began": run it
   again — it follows that one — and never do steps 3–4 while an update
   runs.)
2. Check it answers:
   ```
   sudo -u cloudflared /usr/local/sbin/hoodride-socket-get --status /api/health
   ```
   It prints `200` when the app answers (the update's own check; just started,
   it may take up to a minute: run it again until then). `200`: done —
   never put a copy back now (each time the app starts and answers, every
   copy the update status still names is settled — `hoodride-verify`'s log
   says which, below; an update that finds the app answering, or
   goes live, settles the one it carried). If step 1
   ended "not updated" or with what was switched back, fix what it named,
   then update again.
3. Anything else: stop database changes still running.
   ```
   sudo hoodride-migrate --stop
   ```
   **It printed something?** Stop here: don't start the app. See why:
   ```
   journalctl -u hoodride-migrate
   ```
   **It printed nothing?** Start the app, then check again. `200`: done, as
   in step 2.
   ```
   sudo systemctl start hoodride
   ```
4. Still not answering, and step 1's last line named a copy: put it back
   — the database as it was at COPY's time (YYYYMMDD-HHMMSS, UTC); what was
   written after it is lost:
   1. Stop the app. It prints nothing; anything it prints: stop here
      (restore refuses while the app runs).
      ```
      sudo systemctl stop hoodride
      ```
   2. See which version is in place:
      ```
      cat /opt/hoodride/current/RELEASE
      ```
      It's FROM: go on to 3. Not FROM: note which folder is in place (NOW),
      ```
      readlink -f /opt/hoodride/current
      ```
      find one of version FROM (PREVIOUS),
      ```
      grep . /opt/hoodride/releases/*/RELEASE
      ```
      and put that one in place (first, before the copy goes back: the app
      starts at boot — a reboot from here starts only version FROM):
      ```
      ln -sfn /opt/hoodride/releases/PREVIOUS /opt/hoodride/current
      ```
   3. Put the copy back:
      ```
      sudo hoodride-db-copy restore COPY
      ```
      It prints "database put back
      as it was before COPY", or, already put back (step 4 begun again),
      "database already as it was before COPY": go on to 4. Anything else:
      stop here (it says what it did). It says "No space left on device":
      free space on that disk, then this step again. How full it is:
      ```
      df -h /var/lib/hoodride
      ```
      It says the copy is
      settled (the database changed since — the app answered, or started,
      after it), or there's no finished copy: if you changed the folder in
      2, put NOW back first (the database is still that version's),
      ```
      ln -sfn NOW /opt/hoodride/current
      ```
      then start the app again, and see why it doesn't answer:
      ```
      sudo systemctl start hoodride; journalctl -u hoodride -n 50
      ```
   4. Start the app, then check it answers (step 2).
      ```
      sudo systemctl start hoodride
      ```

   It named none: there's nothing to put back. Why the app doesn't answer:
   ```
   journalctl -u hoodride -n 50
   ```

   Starting the app says "Assertion failed on job for
   hoodride.service" (its unit's `AssertPathExists=!/var/lib/hoodride/.putting-back`),
   or an update says "putting back copy COPY was cut off": a put-back was
   cut off half way — the app never starts on a database half put back.
   This names COPY: do step 4 from 4.2 with it (restore finishes the job
   and removes the mark).
   ```
   sudo cat /var/lib/hoodride/.putting-back
   ```

**Afterwards:** a copy you didn't put back stays in
`/var/lib/hoodride-copies/` (named YYYYMMDD-HHMMSS, in UTC, for when its
update began installing). While unsettled, it's never rotated out by later
updates — only by age, within 14 days. Once settled — by the app answering
after a start, while the update status still names it, by an update that finds the app
answering or goes live, or by you (the second command here) — later
updates rotate it out like any other copy. Each kept copy takes the database's size on disk. A copy
put back (step 4) or settled is never named again as the copy to put back. (An update
stops at the database copy — after its system-settings step — when the disk
can't hold another copy.)

Which copies a start settled, and settling one yourself:

```
journalctl -u hoodride-verify
```

```
sudo hoodride-db-copy settle COPY
```

**Updating an install from before releases** (once; after that, the
[Update](#update) above). Files you changed yourself: first commit them on a
branch of yours, as in "Changing the code itself" below (from a copy that
isn't a git clone: bring them over from `~/hoodride.old`).
- a git clone (updated with `git pull`) — this version's `setup.sh` installs
  minisign and the project's key:
  ```
  cd ~/hoodride && git fetch --tags && git checkout vVERSION &&
  sudo bash deploy/setup.sh &&
  deploy/deploy.sh VERSION
  ```
- a copy that isn't a git clone (your settings live in `/etc/hoodride/env`,
  not in that folder; delete `~/hoodride.old` once it runs):
  ```
  cd && mv ~/hoodride ~/hoodride.old && git clone https://github.com/hoodride/hoodride.git ~/hoodride && cd ~/hoodride && git checkout vVERSION &&
  sudo bash deploy/setup.sh &&
  deploy/deploy.sh VERSION
  ```

**What the signature covers:** a version is installed only if it was
signed with the project's key, for that version, file and commit, and the
scripts installing it are that same commit's. It protects against a
changed or swapped download, and it stops anyone who can push to the
project but isn't its owner from publishing a release on their own (only
the owner — the repository's only admin — can create version tags and
approve a signing; a change pushed to the project is in the owner's next
release, so only the owner pushes). It can't protect against someone who takes over the
owner's GitHub account — that account's two-factor login is what guards
it. With the updater (the panel's Update, or its command) the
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
command (this gets it first, if it isn't there), never a plain file copy while the
app runs:

```
sudo apt install -y sqlite3 &&
sudo sqlite3 /var/lib/hoodride/hoodride.db ".backup '/path/to/backup.db'"
```

Delete such a backup within 14 days:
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

The MIT license covers the code, **not the Hood Ride name and logo: use your
own**. And the privacy policy and terms were written for hoodride.app. Before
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
  your address a computer shows only "Go to {your address} on your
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
  hides that one. A new install starts with none.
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
cd ~/hoodride && git switch -c mine &&
git config user.name "Your name" && git config user.email "you@example.com"
```
That's once, from the version you run. Then make your changes, and build this
copy here:
```
git add -A && git commit -m "our terms"
```
```
deploy/deploy.sh
```
To update, on your branch (fix any clash):
```
git fetch --tags && git merge --no-edit vVERSION
```
Did that change the file `install_beam.sh`? Run it first (a newer Erlang or
Elixir):
```
deploy/install_beam.sh
```
Then build it:
```
deploy/deploy.sh
```
It refuses older code than the running release's, as an update does (to go
back anyway, add `--downgrade`). To return to released versions (your
changes left behind: your branch's commit isn't in the release's history):
```
git checkout vVERSION && deploy/deploy.sh VERSION --downgrade
```

**Your contact email:** a free way to have an address at your own domain:
Cloudflare **Email Routing** (Email → Email Routing) forwards it to an
inbox you already have.

**Optional — stop fake emails from your domain:** if you never *send* email
from an address at your domain (receiving and forwarding is fine), add one
record in Cloudflare (**DNS → Records → Add record**): type `TXT`, with this
name:
```
_dmarc
```
and this content:
```
v=DMARC1; p=reject
```
It asks mail services to refuse
anything pretending to come from you. If you do send from it, don't add that
one — your own mail could be refused: follow
[Google's steps](https://knowledge.workspace.google.com/admin/security/recommended-dmarc-rollout)
instead.

## The admin panel

Your address, with `/admin` after it. **Home:** today's numbers (rides are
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

**Becoming the admin** (the one-line install has done this already): on the
server, run:

```
sudo /usr/local/sbin/hoodride-admin-link
```

It asks for your account's password (not if you're `root`) and prints a
one-time link. Open it in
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
account is taken over, or you're locked out, do it on the server. This lists
the admins, each with a code:

```
sudo /usr/local/sbin/hoodride-admin-remove
```

And this removes the one whose code you put in place of `1a2b3c4d`:

```
sudo /usr/local/sbin/hoodride-admin-remove 1a2b3c4d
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
your registrar. Make a new bot check there too, and put its two keys on the
server ([how](GOOGLE_SETUP.md#turnstile-the-bot-check-on-sign-in)): without
the old account, the old keys stop working and nobody can sign in. Afterwards, delete the old tunnel and its API token in the
old account.

## Growing

One server goes a long way: everything live is in memory, and the socket
link has no connection ceiling. If you ever outgrow it, the design notes in
[ARCHITECTURE.md](ARCHITECTURE.md) are the place to start. A second server
needs a redesign first (see "Run exactly one app server").
