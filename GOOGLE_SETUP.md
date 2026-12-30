# Google sign-in setup

About 10 minutes, free, done once. Hood Ride signs people in with Google;
your copy needs its own keys, because only you can own the Google Cloud
project behind them. (Hood Ride never asks Google for anyone's email
address: only their name and photo.)

Below, `YOUR-DOMAIN` is your site's address, like `rides.example.com`.

**Installed with the one-line install?** Your setup page walks you through
this and saves the keys itself: use that instead of step 8 below (the steps
before it are the same, here with screenshots). Then come back for
[Going public](#going-public-publish-the-app).

## 1. Create the keys

Google's button names are in **bold**, as Google writes them (checked on
Google's pages 2026-12-30).

1. Open **[2-Step Verification](https://myaccount.google.com/signinoptions/twosv)**
   and turn it on, if it's off: Google asks for it first.
2. Open **[New Project](https://console.cloud.google.com/projectcreate)**,
   type any name, and press **Create**.

   ![Project name, then Create](docs/images/google-project.png)
3. Wait for the message that it's made (under the bell, top right) and press
   **Select Project** beside your project. Its name must now be at the top of
   the page.

   ![Notifications: Create Project, then Select Project](docs/images/google-select-project.png)
4. Open **[Google Auth Platform](https://console.cloud.google.com/auth/overview)**
   and press **Get started**:
   - your app's name, and your email address from the list (people see it on
     Google's sign-in screen) → **Next**;

     ![App name, User support email, Next](docs/images/google-app-info.png)
   - **External** → **Next**. (Google talks about "test users" here and in
     step 7: publishing, below, ends that);

     ![External, then Next](docs/images/google-external.png)
   - your email address, then Enter → **Next**;

     ![Your email address, then Next](docs/images/google-contact.png)
   - tick the box to agree → **Continue** → **Create**.

     ![The box ticked, Continue, then Create](docs/images/google-agree.png)
5. Press **Create OAuth client** (or open
   **[Create OAuth client ID](https://console.cloud.google.com/auth/clients/create)**).
   Under **Application type** choose **Web application**.

   ![Application type: Web application](docs/images/google-client-type.png)
6. Scroll down to **Authorized redirect URIs** (not "Authorized JavaScript
   origins", which stays empty), press **Add URI** there, and paste exactly:
   ```
   https://YOUR-DOMAIN/auth/google/callback
   ```
   then press **Create**.

   ![Two Add URI buttons: the lower one, under Authorized redirect URIs](docs/images/google-redirect.png)

   ![The address pasted under URIs 1, then Create](docs/images/google-redirect-address.png)
7. Copy the **Client ID** and the **Client secret** before you close that
   window: Google never shows the secret again. (Lost it? Open
   **[Clients](https://console.cloud.google.com/auth/clients)**, choose
   yours, and press **Add secret** for a new one.)

   ![The copy buttons beside Client ID and Client secret](docs/images/google-keys.png)
8. Put them in your server's settings, `/etc/hoodride/env`:
   ```
   GOOGLE_CLIENT_ID=…
   GOOGLE_CLIENT_SECRET=…
   ```
   then `sudo systemctl restart hoodride`. Keep the secret private: never
   put it in the code or in git.

Under **Data Access** there's nothing to add: Hood Ride only uses the basic
sign-in scopes (`openid` and `profile`).

## 2. If sign-in fails

**"Error 400: redirect_uri_mismatch"** (or "Invalid redirect_uri") is the
most common problem. The address Hood Ride sends must match the one in
step 6 **exactly**:

- `https`, not `http`;
- the same domain as `PHX_HOST` in `/etc/hoodride/env`, with nothing extra
  (no `www.` unless you use it, no `/` at the end);
- the path is exactly `/auth/google/callback`.

Changes in Google's console can take a few minutes to apply.

## 3. Who can sign in

**Anyone with a Google account, from the start.** Google calls a new project
"Testing" and keeps a list of test users, but that list doesn't apply here:
Hood Ride asks only for the basic name and photo, and for those
[Google lets everyone in](https://support.google.com/cloud/answer/15549945).
To choose who gets in, turn on approvals in the admin panel.

### Going public: publish the app

Before you open your site to people:

1. Open **[Branding](https://console.cloud.google.com/auth/branding)**. Your
   project's name must be at the top of the page: if it's another one, press
   it and choose yours. Then fill in, under **App domain**:
   - **Application home page**: `https://YOUR-DOMAIN`
   - **Application privacy policy link**: `https://YOUR-DOMAIN/privacy`
   - **Application terms of service link**: `https://YOUR-DOMAIN/terms`

   Leave the logo empty for now, and press **Save**.

   ![App domain: home page, privacy policy and terms of service links](docs/images/google-branding.png)
2. Open **[Audience](https://console.cloud.google.com/auth/audience)**, press
   **Publish app**, then **Confirm**. (Is the button grey? Step 1 isn't
   finished.)

   ![Under Publishing status, Publish app](docs/images/google-publish.png)

   ![Push to production? Confirm](docs/images/google-publish-confirm.png)

It now says **In production**: anyone with a Google account can sign in.
That's all Google needs (done from start to finish on 2026-12-30, with no
logo and no verification).

### Optional: your name and logo on Google's screen

Without this, sign-in works the same, but Google's screen shows only your web
address. With it, people see your app's name and logo. Google first checks
that they're really yours ("brand verification"). Once you add a logo, this
check is required.

1. **Prove the domain is yours.** Open
   **[Google Search Console](https://search.google.com/search-console)** with
   the same Google account and press **Add a website** (or, if you already
   have one there, the list at the top left, then **Add property**). Under
   **Domain**, type your main domain only: `example.com`, not
   `rides.example.com`. Press **Continue**.

   ![On the left, Domain: your domain, then Continue](docs/images/search-console-domain.png)
2. Google shows a text that starts with `google-site-verification=`. Copy it.
3. In Cloudflare,
   **[open your DNS records](https://dash.cloudflare.com/?to=/:account/:zone/dns/records)**
   and press **Add record**: Type `TXT`, Name `@`, and paste the text as the
   Content. Press **Save**.
4. Back in Search Console, press **Verify**. Not found yet? It can take from a
   few minutes to a few days: try again later. Keep the record in Cloudflare
   for good, or Google stops counting the domain as yours.
5. Open **[Branding](https://console.cloud.google.com/auth/branding)** again.
   Add your logo (square, 120 by 120 pixels, JPG, PNG or BMP, under 1 MB) and
   press **Save**.
6. Press **Verify Branding**. It usually takes a few minutes; if a person at
   Google has to look, it can take days. If it says there are issues, press
   **View issues** to see what to fix.
7. When it says **Ready to publish**, press **Publish branding** within 7
   days, or Google asks you to verify again.

Changing the name, logo or these addresses later may need steps 6 and 7 again.

## 4. Real Google on your own computer (optional)

On `localhost`, the **Continue with Google** button signs you in as a test
user instead, so you don't need keys to try Hood Ride. To try real Google
there:

1. Add `http://localhost:4000/auth/google/callback` to the redirect URIs
   (step 6 above).
2. Start the app with the keys:
   - PowerShell: `$env:GOOGLE_CLIENT_ID = "…"; $env:GOOGLE_CLIENT_SECRET = "…"; mix phx.server`
   - macOS/Linux: `GOOGLE_CLIENT_ID=… GOOGLE_CLIENT_SECRET=… mix phx.server`
3. Open **http://localhost:4000/auth/google** directly.

## Facebook sign-in (optional)

Hood Ride can also offer Facebook sign-in; its button appears only once its
keys are set. (hoodride.app doesn't use it.)

1. A free Meta developer account → **developers.facebook.com → My Apps →
   Create app** → use case "Authenticate and request data from users with
   Facebook Login".
2. **Facebook Login → Settings** → Valid OAuth Redirect URIs:
   `https://YOUR-DOMAIN/auth/facebook/callback`
3. **App settings → Basic:** Privacy Policy URL `https://YOUR-DOMAIN/privacy`;
   **User data deletion → Data deletion instructions URL**
   `https://YOUR-DOMAIN/privacy#delete-account`; an app icon and category.
   Copy the **App ID** and **App Secret**.
4. Permissions: only `public_profile` (no App Review needed). Never `email`.
5. In `/etc/hoodride/env`: `FACEBOOK_APP_ID=…` and `FACEBOOK_APP_SECRET=…`,
   then `sudo systemctl restart hoodride`.
6. Switch the app from **Development** to **Live** (until then, only people
   with a role on the app can sign in).

Built to Facebook's documentation but not yet tried against real Facebook:
sign in once yourself before inviting anyone.

## Turnstile: a bot check on sign-in (optional, recommended)

Cloudflare Turnstile tells a person from a script when someone taps
**Continue with Google** (or Facebook). For nearly everyone it's invisible;
now and then it shows one "Verify you are human" checkbox. Scripts can't
start sign-ins in bulk, so they can't make your server send Google made-up
codes, or crowd out real people on a shared network (a café, a campus). It's
free, with no limit on checks (Cloudflare's plans page).

It's **off until both keys are set**, so you can deploy first and add the
keys whenever you like. Signing in works exactly as before until then.

**Before you switch it on:** add a line to your privacy policy, for example:
"The sign-in screen uses Cloudflare Turnstile to tell people from automated
programs. Cloudflare processes technical information about your browser
and connection for this check, under its own privacy policy." (Have your
own wording reviewed; the privacy page exists in every language you offer.)

1. **Cloudflare dashboard → Turnstile → Add widget.**
   - Widget name: anything, e.g. `Hood Ride sign-in`.
   - Hostnames: your domain (e.g. `hoodride.app`).
   - Widget mode: **Managed** (invisible unless Cloudflare wants a click).
   - Pre-clearance: **No**.
   - Create. Copy the **Site Key** and the **Secret Key**.
2. **On the server**, add both to the settings file (it's root's alone, so
   edit it with sudo):

   ```bash
   sudoedit /etc/hoodride/env
   ```

   ```
   TURNSTILE_SITE_KEY=0x4AAAA…   # public: it's put on the page
   TURNSTILE_SECRET_KEY=0x4AAAA… # the server's only: never share it
   ```

3. **Restart:** `sudo systemctl restart hoodride` (or deploy).
4. **Check it's on:** open your site signed out. The page's source has
   `<meta name="hoodride-turnstile" …>`, and tapping **Continue with Google**
   still takes you to Google (after a second's check). Typing
   `https://YOUR-DOMAIN/auth/google` straight into the address bar now
   lands back on the sign-in screen: a start needs a passed check.

**Turning it off:** remove the two lines and restart.

**If something's wrong:**

- *"Couldn't check your browser — allow challenges.cloudflare.com…"*: that
  browser blocks Cloudflare's check (an ad blocker, a strict privacy
  setting). Allowing `challenges.cloudflare.com`, or another browser, fixes it.
- *Sign-in goes back to the sign-in screen every time*: the hostname in the
  widget doesn't match your site (step 1), or the secret key is wrong. Check
  both keys. Many failed checks bring one warning, `turnstile: N checks
  failed` (`deploy/errors.sh` shows it) — scripts trying to sign in, or
  keys that don't match.
- *Cloudflare's check itself is down*: the server asks once more (never
  when Cloudflare says "too many" — a 429, or a 503 with a Retry-After),
  then refuses the sign-in ("Couldn't check right now — try again in a
  moment"). From then on every sign-in is refused at once, without asking
  Cloudflare, for a short pause — Cloudflare's own Retry-After if it gave
  one (at most 10 minutes), else 1 s doubling up to 32 s (plus up to 1 s
  at random) — then ONE
  sign-in tries again: answered, everything is back; not, paused again
  (its Retry-After, else a longer step).
  The log (`deploy/errors.sh` shows it) says
  `turnstile: Cloudflare's check paused …` as it starts and
  `turnstile: Cloudflare's check answered again …` as it ends (how long it
  lasted under "the details"), and `turnstile: Cloudflare's check unavailable …`
  as it starts, then at most once a minute when a sign-in tries again. A restart or deploy during it ends the
  pause with no "answered again" line. People already signed in aren't
  affected.

**For tests:** Cloudflare publishes test keys: site key
`1x00000000000000000000AA` with secret `1x0000000000000000000000000000000AA`
always pass; `2x00000000000000000000AB` always fails. The app's own tests
(`test/hoodride_web/turnstile_test.exs`, `test_browser/turnstile.mjs`) use
them with Cloudflare's answer stood in, so they never leave the machine.

**Where it lives:** `lib/hoodride_web/turnstile.ex` (the server's check),
`priv/static/turnstile.js` (the page's), ARCHITECTURE.md "Sign-in".
