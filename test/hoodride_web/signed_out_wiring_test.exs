defmodule HoodrideWeb.SignedOutWiringTest do
  @moduledoc """
  The app when its sign-in is gone (2026-11-08, sign-in tokens): every join
  refused "signed_out" (HoodrideWeb.SessionGate) stops reconnecting and asks
  the server — really signed out → the sign-in screen; still signed in (the
  pass came from an older sign-in) → a fresh pass, connect again. Never a
  reload loop. And only Hood Ride's OWN "not signed in" / "Terms first"
  answer reloads — never any 401/403 (a proxy's challenge page). app.js is
  glue the Node tests can't load, so this reads the file; the journey
  test_browser/signedout.mjs runs it for real.
  """
  use ExUnit.Case, async: true

  @app File.read!("priv/static/app.js")

  defp handler(start_regex) do
    [h] = Regex.run(start_regex, @app)
    h
  end

  test "the user, map and ride joins all handle signed_out FIRST" do
    user =
      handler(
        ~r/\.receive\("error", \(e\) => \{\n      if \(signedOutReply\(e\)\) onJoinSignedOut\(\);\n      else if \(sessionMovedReply\(e\)\) onSessionMoved\(\);\n(?:      \/\/.*\n)*      else if \(e && e\.reason === "not_yours"\) onSessionMoved\(\);\n(?:      else if \(HoodSync\.busyNotice\(e\)\) .*\n)?      else transientBanner/
      )

    world =
      handler(
        ~r/\}\)\.receive\("error", \(e\) => \{\n    if \(signedOutReply\(e\)\) onJoinSignedOut\(\);\n    else if \(sessionMovedReply\(e\)\) onSessionMoved\(\);\n(?:    else if \(HoodSync\.busyNotice\(e\)\) .*\n)?  \}\);/
      )

    ride =
      handler(
        ~r/\.receive\("error", \(e\) => \{\n      if \(signedOutReply\(e\)\) return onJoinSignedOut\(\);\n      if \(sessionMovedReply\(e\)\) return onSessionMoved\(\);/
      )

    assert user && world && ride
  end

  test "signed_out: stop, ask the server, reload only on its own refusal, else reconnect" do
    [f] = Regex.run(~r/function onJoinSignedOut\(\) \{.*?\n\}\n/s, @app)
    assert f =~ "if (signedOutCheck) return;"
    assert f =~ "socket.disconnect();"
    assert f =~ ~s[const res = await apiFetch("/api/socket_token");]
    assert f =~ "if (refusedReload(await ownRefusal(res))) return;"
    assert f =~ "socket.connect();"
  end

  # signed out on another device: this one's reconnect is refused — its
  # FIRST failure asks for a new pass at once (→ the sign-in screen in
  # seconds); after that at most once a minute (a server down a while)
  test "the first failed connect after being connected asks at once; later ones once a minute" do
    [connect] = Regex.run(~r/async function connectSocket\(\) \{.*?\n\}\n/s, @app)
    [on_open] = Regex.run(~r/socket\.onOpen\(\(\) => \{.*?\n  \}\);/s, connect)
    assert on_open =~ "failsSinceOpen = 0;"
    [on_error] = Regex.run(~r/socket\.onError\(\(\) => \{.*?\n  \}\);/s, connect)

    assert on_error =~
             "if ((failsSinceOpen++ === 0 && since > 5_000) || since > 60_000) refreshSocketToken();"
  end

  test "only Hood Ride's own answer counts as 'not signed in' (or 'Terms first')" do
    [f] = Regex.run(~r/async function ownRefusal\(res\) \{.*?\n\}\n/s, @app)
    assert f =~ "if (res.status !== 401 && res.status !== 403) return false;"
    # (…or "banned", or "approval" — waiting for an admin's OK: the reload
    # shows that screen — review round 1)
    assert f =~ "OWN_REFUSALS.includes(body.error) ? body.error : false;"

    assert @app =~
             ~s(const OWN_REFUSALS = ["unauthenticated", "terms", "banned", "approval"];)

    [refresh] = Regex.run(~r/async function refreshSocketToken\(\) \{.*?\n\}\n/s, @app)
    assert refresh =~ "if (refusedReload(await ownRefusal(res))) return;"
    refute refresh =~ "res.status === 401"
  end

  # new Terms with the car form open: the reload waits for the form to close
  # (saved or cancelled) — what's typed in it would go (owner, 2026-11-11;
  # test_browser/carformupdate.mjs). Signed out: at once
  test "refused: reload at once — new Terms with the car form open, once it closes" do
    [f] =
      Regex.run(
        ~r/function refusedReload\(why\) \{.*?
\}
/s,
        @app
      )

    assert f =~ "if (!why) return false;"
    # (the payment form too — 2026-12-02: its tags were lost)
    assert f =~ ~s[if (why === "terms" && termsReloadHeld()) reloadAfterCarForm = true;]

    # (what holds it: the car, payment and phone forms, a saved place being
    # typed or pinned — rounds AJ2/SB/SD)
    [h] =
      Regex.run(
        ~r/function termsReloadHeld\(\) \{.*?
\}
/s,
        @app
      )

    for part <- [
          "carSheetOpen()",
          "paySheetOpen()",
          "phoneSheetOpen()",
          "placeSheetOpen()",
          ~s[state.pickArmed === "place"]
        ],
        do: assert(h =~ part, part)

    assert f =~ ~s[else if (why === "terms") reloadKeepingTrip();]
    assert f =~ ~s[else location.reload();]

    # (her trip crosses a Terms reload — never a signed-out one — and the
    # car/payment form's held one: one helper, rounds AI4/AJ2, 2026-12-06;
    # test_browser/requestformupdate.mjs)
    # (car, payment and phone forms — the phone form too: round AJ2 — each
    # asking again as it closes: a place's pin may still be picked, round SD;
    # and the Drive switch, done and saved first: round SE; and a re-read
    # that made her a driver: round SF)
    assert length(
             String.split(
               @app,
               "if (reloadAfterCarForm && !termsReloadHeld()) reloadKeepingTrip();"
             )
           ) - 1 == 5

    refute @app =~ "if (reloadAfterCarForm) reloadKeepingTrip();"
    refute @app =~ "if (reloadAfterCarForm) location.reload();"

    [o] =
      Regex.run(
        ~r/async function ownRefusal\(res\) \{.*?
\}
/s,
        @app
      )

    assert o =~ "OWN_REFUSALS.includes(body.error) ? body.error : false;"

    [c] =
      Regex.run(
        ~r/function closeCarSheet\(e\) \{.*?
\}
/s,
        @app
      )

    assert c =~ "if (reloadAfterCarForm && !termsReloadHeld()) reloadKeepingTrip();"
    # every refusal goes through it: no reload straight off ownRefusal
    refute @app =~ "(await ownRefusal(res))) return location.reload()"
    refute @app =~ "if (await ownRefusal(res)) return location.reload()"
    # (…the 4th: the drive sheet's Apply; Drive's own ask has it as `r` —
    # round 19)
    assert length(String.split(@app, "refusedReload(await ownRefusal(res))")) - 1 == 4
    assert length(String.split(@app, "refusedReload(await ownRefusal(r))")) - 1 == 1
  end
end
