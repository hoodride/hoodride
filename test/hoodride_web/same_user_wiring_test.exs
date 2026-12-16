defmodule HoodrideWeb.SameUserWiringTest do
  @moduledoc """
  One account per tab (owner, 2026-11-08) — the app side. app.js is glue the
  Node tests can't load, so this reads the file; the journey
  test_browser/accountswitch.mjs runs it for real, and HoodrideWeb.SameUserTest
  the server's refusal.

    * every /api request goes through apiFetch, which says which account the
      tab shows (`x-hood-user`);
    * the refusal is recognised by its HEADER (logout's own 409s carry a body
      their caller reads), and the tab steps aside IN PLACE under the "Use
      here" cover — no reload — with an answer that never comes;
    * "not_yours" on the user channel does the same (it used to loop on
      "retrying"); the ride channel's own "not_yours" (the ride is over) is
      left alone;
    * while the cover is up nothing reloads or navigates on its own: an update
      reload (checked again just before it reloads), the back-from-Settings
      reload, the Google refresh.
  """
  use ExUnit.Case, async: true

  @static "priv/static"
  @app File.read!("priv/static/app.js")

  defp body(fun) do
    [b] = Regex.run(~r/function #{fun}\(.*?\n}\n/s, @app)
    b
  end

  test "no request to /api leaves the app without apiFetch" do
    for f <- Path.wildcard(Path.join(@static, "*.js")),
        Path.basename(f) not in ["sw.js", "maplibre-gl.js", "phoenix.min.js", "h3-js.umd.js"] do
      # ONE exception, on purpose: the error report (app.js reportError) —
      # it never says who (no account header: "what broke, never who"), and
      # it must work while the app is starting, before there's an account or
      # apiFetch to call; a mismatch must never sign the view out over it
      src = File.read!(f) |> String.replace(~s[fetch("/api/client-error"], "")
      # a bare fetch("/api…"), fetch('/api…') or fetch(`/api…`)
      refute src =~ ~r/(?<![A-Za-z_.])fetch\(\s*["'`]\/api/, "#{f} calls /api without apiFetch"
      refute src =~ ~r/window\.fetch\(\s*["'`]\/api/, "#{f} calls /api without apiFetch"
    end

    # (12: + the chat list's older pages, /api/chats — owner, 2026-11-14;
    # 14: + the Blocked people list and its count, /api/blocks — 2026-11-17;
    # 13: the count gone, the link always there — 2026-11-18;
    # 14: + "Payment I accept", /api/payments — 2026-12-02;
    # 20: + the ban and approval screens (admin batch 2): its check
    # (/api/state), the appeal, asking to drive and to use the app
    # (/api/apply ×2), and deleting or signing out from that screen)
    assert length(Regex.scan(~r/apiFetch\("\/api\//, @app)) == 20
    # (the one exception, and only once: the error report, with no account)
    assert length(Regex.scan(~r/fetch\("\/api\/client-error"/, @app)) == 1
    refute @app =~ ~r/x-hood-user[^
]*client-error|client-error[^
]*x-hood-user/
  end

  test "apiFetch: the account shown, the header checked (never the body), the cover, no answer" do
    b = body("apiFetch")
    assert b =~ ~s[if (state.realUser) headers.set("x-hood-user", String(state.realUser.id));]
    # looked up at each call (the journeys wrap window.fetch); with a time
    # limit unless the caller brings its own (owner, 2026-11-13:
    # test_browser/hungrequest.mjs)
    assert b =~ "window.fetch(url, { ...opts, headers, signal })"
    assert b =~ "setTimeout(() => stop.abort(), API_TIMEOUT_MS);"
    assert b =~ ~s[res.headers.get("x-hood-other-account") !== "1"]
    refute b =~ ".json()"
    refute b =~ "location.reload"
    assert b =~ "onSessionMoved();"
    assert b =~ "return new Promise(() => {});"
  end

  test "the cover works before a socket exists (the Terms screen)" do
    assert body("onSessionMoved") =~ "if (socket) socket.disconnect();"
  end

  test "not_yours: the user channel steps aside; the ride channel's is left alone" do
    assert @app =~
             ~s[else if (e && e.reason === "not_yours") onSessionMoved();\n      else if (HoodSync.busyNotice(e)) onServerBusy(HoodSync.busyNotice(e));\n      else transientBanner(t("Connection problem — retrying"));]

    assert length(Regex.scan(~r/"not_yours"\) onSessionMoved/, @app)) == 1
  end

  test "under the cover nothing reloads or navigates on its own" do
    assert @app =~ ~s[const steppedAside = () => !!document.getElementById("session-moved");]

    update = body("reloadForUpdate")
    assert update =~ ~r/\A[^\n]*\n(?:\s*\/\/[^\n]*\n)*\s*if \(steppedAside\(\)\) return;/
    # and again when the worker update is done, leaving no stamp behind —
    # and only if the quiet reload is STILL right then: the update can
    # finish once the person is back and using the page (a hidden phone
    # freezes the page mid-update): decided again, else the offer (review
    # 2026-11-14 — it reloaded under them, what they'd typed lost)
    [_, done] = String.split(update, ".finally(() => {", parts: 2)

    assert done =~
             ~s[if (!steppedAside() && updateDecision() === "reload") return location.reload();]

    assert done =~ "HoodSession.takeQuietReload(tabStorage());"
    assert done =~ ~s[if (!steppedAside() && updateDecision() === "offer") showUpdateAvailable();]
    refute update =~ ".finally(() => location.reload())"

    # back from Settings: the reload goes through locationReload, guarded
    # first (her kept trip crosses it — owner "C", 2026-12-06)
    assert @app =~ "    reload: () => locationReload(),"

    assert body("locationReload") =~
             ~r/\A[^\n]*\n(?:\s*\/\/[^\n]*\n)*\s*if \(steppedAside\(\)\) return;/

    google = body("tryGoogleRefresh")
    assert google =~ "if (steppedAside()) return;"
    [before_nav, _] = String.split(google, "location.href", parts: 2)
    assert before_nav =~ "if (steppedAside()) return;"
  end
end
