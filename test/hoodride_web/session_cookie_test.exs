defmodule HoodrideWeb.SessionCookieTest do
  @moduledoc """
  The session cookie (round 5 of the sign-in review, 2026-12-06 — cookie
  tossing): its name comes from config — `__Host-hoodride` in production
  (config/prod.exs; LoginLockdownTest checks it there), the plain name on
  http://localhost in dev and the tests (they run without Secure, which a
  `__Host-` cookie requires). A `__Host-` cookie must be Secure, Path=/
  and have no Domain, or browsers drop it.
  """
  use ExUnit.Case, async: true
  import Plug.Test

  # (round 9 — mutation testing: compared with the same default the endpoint
  # falls back to, this passed with the config lookup replaced by a fixed
  # name. The tests have their OWN name in config/test.exs, so only a real
  # lookup gives it)
  test "the endpoint uses the configured name, and its rules hold for a __Host- one" do
    opts = HoodrideWeb.Endpoint.session_options()
    assert opts[:key] == "_hoodride_test"
    refute Keyword.has_key?(opts, :domain)
    assert Keyword.get(opts, :path, "/") == "/"

    if String.starts_with?(opts[:key], "__Host-"), do: assert(opts[:secure] == true)
  end

  # (round 6) the header itself, as production sends it: the endpoint's
  # options with production's name and Secure — what a browser checks
  test "with production's name: the Set-Cookie a browser accepts as __Host-" do
    prod = Config.Reader.read!("config/prod.exs", env: :prod)[:hoodride]

    opts =
      HoodrideWeb.Endpoint.session_options()
      |> Keyword.put(:key, prod[:session_cookie])
      |> Keyword.put(:secure, prod[:secure_cookie])

    secret = Application.fetch_env!(:hoodride, HoodrideWeb.Endpoint)[:secret_key_base]

    conn =
      conn(:get, "/")
      |> Map.put(:secret_key_base, secret)
      |> Plug.Session.call(Plug.Session.init(opts))
      |> Plug.Conn.fetch_session()
      |> Plug.Conn.put_session(:user_token, "x")
      |> Plug.Conn.send_resp(200, "")

    [header] = Plug.Conn.get_resp_header(conn, "set-cookie")

    attrs =
      header |> String.split(";") |> Enum.map(&String.trim/1) |> Enum.map(&String.downcase/1)

    assert String.starts_with?(header, "__Host-hoodride="), header
    assert "secure" in attrs, header
    assert "path=/" in attrs, header
    refute Enum.any?(attrs, &String.starts_with?(&1, "domain=")), header
  end

  # (the deploy check of the live cookie: DeployCookieCheckTest)
end
