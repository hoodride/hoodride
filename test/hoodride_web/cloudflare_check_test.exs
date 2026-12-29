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
