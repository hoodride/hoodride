defmodule HoodrideWeb.DeployCookieCheckTest do
  @moduledoc """
  deploy/cookie_check.sh — run by deploy/check.sh after every deploy on the
  headers of one GET /auth/google: the session cookie arrives as built
  (`__Host-hoodride`; Secure; Path=/; no Domain — else browsers drop it and
  everyone looks signed out). With Turnstile on, a plain visitor is sent
  back to "/" before anything is written: then it can only skip, and says
  so. Any OTHER reply without the cookie fails, with its status — it used to
  say "Turnstile on" for a 503 too (sign-in not configured, busy…): a reason
  never checked (round 7 review, 2026-12-06).
  """
  use ExUnit.Case, async: true

  @script "deploy/cookie_check.sh"
  @good "set-cookie: __Host-hoodride=SFMyNTY.g2gD; path=/; expires=Sun, 05 Jan 2027 10:00:00 GMT; max-age=2592000; secure; HttpOnly; SameSite=Lax"

  defp check(lines) do
    path = Path.join(System.tmp_dir!(), "hdr_#{System.unique_integer([:positive])}.txt")
    File.write!(path, Enum.join(lines, "\r\n") <> "\r\n\r\n")

    try do
      System.cmd("bash", [@script, path], stderr_to_stdout: true)
    after
      File.rm(path)
    end
  end

  test "a good __Host- cookie: ok" do
    {out, 0} =
      check(["HTTP/2 302", "location: https://accounts.google.com/o/oauth2/v2/auth?x=1", @good])

    assert out =~ "ok   session cookie"
  end

  test "Turnstile on — sent back to / with nothing written: skip, saying so" do
    {out, 0} = check(["HTTP/2 302", "location: /", "cache-control: max-age=0"])
    assert out =~ "skip session cookie"
    assert out =~ "Turnstile on"
  end

  test "any other reply with no cookie fails, naming its status — never blamed on Turnstile" do
    for status <- ["503", "429", "500", "403"] do
      {out, 1} = check(["HTTP/2 #{status}", "content-type: text/plain"])
      # (the whole output on a failure: once, in a full run, the line was
      # missing — the output itself unseen: 2026-12-06)
      assert out =~ "FAIL session cookie", "#{status}: #{inspect(out)}"
      assert out =~ status, "#{status}: #{inspect(out)}"
      refute out =~ "Turnstile", "#{status}: #{inspect(out)}"
    end

    # a redirect somewhere else, no cookie: not the Turnstile answer either
    {out, 1} = check(["HTTP/2 302", "location: https://example.com/"])
    assert out =~ "FAIL session cookie"
  end

  test "the old name (a build without MIX_ENV=prod): fails" do
    {out, 1} =
      check([
        "HTTP/2 302",
        "location: https://accounts.google.com/x",
        "set-cookie: _hoodride_key=abc; path=/; HttpOnly"
      ])

    assert out =~ "_hoodride_key"
  end

  test "a __Host- cookie breaking its rules: fails" do
    for bad <- [
          String.replace(@good, "; secure", ""),
          String.replace(@good, "path=/;", "path=/api;"),
          @good <> "; domain=example.com"
        ] do
      {out, 1} = check(["HTTP/2 302", "location: https://accounts.google.com/x", bad])
      # (the whole output on a failure: once, in a full run, the line was
      # missing — the output unseen: 2026-12-06, seed 602891)
      assert out =~ "FAIL session cookie", "#{bad}
#{inspect(out)}"
    end
  end

  test "another cookie in the same reply (the language one, Cloudflare's) doesn't confuse it" do
    {out, 0} =
      check([
        "HTTP/2 302",
        "location: https://accounts.google.com/x",
        "set-cookie: __cf_bm=zz; path=/; domain=.example.com; secure",
        "set-cookie: hoodride_lang=de; path=/; max-age=31536000",
        @good
      ])

    assert out =~ "ok   session cookie"
  end

  test "deploy/check.sh fetches once and hands the headers to it" do
    check = File.read!("deploy/check.sh")
    assert check =~ "cookie_check.sh"
    assert length(String.split(check, "/auth/google")) == 2, "one request to /auth/google"
  end
end
