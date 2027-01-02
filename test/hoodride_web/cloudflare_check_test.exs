defmodule HoodrideWeb.CloudflareCheckTest do
  @moduledoc """
  CSP violation reports are off (HoodrideWeb.CSP); their one real catch —
  Cloudflare adding a script to our pages on the way out — is checked after
  every deploy instead (deploy/cloudflare_check.sh, tried against the live
  site 2026-10-29: the three known additions recognised, each one warned
  about with an empty list). These keep it wired in and its list honest.
  """
  use ExUnit.Case, async: true

  # (live = switch.sh succeeded: if not, deploy.sh removes the release that
  # never went live and stops there — the 80-item check, A1)
  test "deploy.sh runs the check once the new release answers" do
    deploy = File.read!("deploy/deploy.sh")
    [_, rest] = String.split(deploy, ~s(if [ "$switched" != 0 ]; then\n), parts: 2)
    [not_live, after_live] = String.split(rest, "\nfi\n", parts: 2)
    assert not_live =~ ~r/\n\s*exit 1\z/
    assert after_live =~ ~r/\A\s*#.*\n\s*"\$HERE\/cloudflare_check\.sh"/
    assert deploy =~ "set -euo pipefail"
  end

  # (2026-12-31, the spare-server test) a new server's first start: its
  # address isn't up yet, Cloudflare answers with its own error page — whose
  # styles were reported as "NEW" things added to ours. The script run here,
  # its two ways to a page stood in for (curl as curl does: the page, then
  # -w's status on a line of its own)
  @stand_ins """
  sudo() {
    case "$*" in
      *hoodride-host*) echo rides.example.com ;;
      *hoodride-socket-get*) [ "$OURS" = down ] || echo '<script src="/app.js"></script>' ;;
    esac
  }
  curl() {
    local status=200
    case "$THEIRS" in
      same) printf '<script src="/app.js"></script>' ;;
      added) printf '<script src="/app.js"></script><script src="https://ads.example/x.js"></script>' ;;
      error_page) status=530; printf '<style>body{}</style><script src="/cdn-cgi/error.js"></script>' ;;
      challenge) status=403; printf '<script src="/cdn-cgi/challenge.js"></script>' ;;
      nothing) status=000 ;;
      moved) status=302; printf '<html><body>You are being redirected.</body></html>' ;;
    esac
    case " $* " in *'%{http_code}'*) printf '\\n%s' "$status" ;; esac
    [ "$status" != 000 ]
  }
  export -f sudo curl
  bash deploy/cloudflare_check.sh
  """
  defp check(ours, theirs) do
    Hoodride.TestHelpers.bash_capture(["-c", @stand_ins],
      env: [{"OURS", ours}, {"THEIRS", theirs}]
    )
  end

  test "a page that doesn't answer isn't compared: said, never a warning" do
    for {ours, theirs, why} <- [
          {"up", "error_page", "530"},
          {"up", "challenge", "403"},
          {"up", "nothing", "000"},
          {"down", "same", "the app itself didn't answer"}
        ] do
      {out, code} = check(ours, theirs)
      assert code == 0, out
      refute out =~ "WARNING", out
      refute out =~ "nothing new", out
      assert out =~ "cloudflare check: couldn't open / (#{why}) — not checked", out
      assert out =~ "cloudflare check: couldn't open /privacy (#{why}) — not checked", out
    end
  end

  test "both pages answering: what Cloudflare added warned about, nothing added said" do
    {out, 0} = check("up", "added")
    assert out =~ "WARNING — / + ads.example/x.js is NEW", out
    refute out =~ "not checked", out

    {out, 0} = check("up", "same")
    assert out =~ "cloudflare check: nothing new added by Cloudflare", out
    refute out =~ "WARNING", out

    # (the admin's own Privacy Policy page: /privacy sends people there —
    # an answer like any other)
    {out, 0} = check("up", "moved")
    refute out =~ "not checked", out
  end

  test "every known addition is one the CSP allows (else the list hides a blocked script)" do
    csp = HoodrideWeb.CSP.policy()

    for line <- File.read!("deploy/cloudflare_expected.txt") |> String.split("\n", trim: true) do
      [_page, item] = String.split(line, " ", parts: 2)

      allowed =
        cond do
          String.starts_with?(item, "/cdn-cgi/") -> csp =~ "script-src 'self'"
          true -> csp =~ "https://" <> (item |> String.split("/") |> hd())
        end

      assert allowed, "#{item} is expected from Cloudflare but the CSP blocks it"
    end
  end
end
