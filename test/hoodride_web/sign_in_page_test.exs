defmodule HoodrideWeb.SignInPageTest do
  # (owner, 2027-01-01) a sign-in that didn't work, signed out: a bare page
  # of English text ("go back and try again" — the installed app has no
  # Back), and raw JSON past the sign-in budget. Now one small page in the
  # reader's language with a way back (Auth0's and Google's OAuth guides: the
  # app's own error page)
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.I18n

  setup do
    put = [
      google_client_id: "test-client",
      google_client_secret: "test-secret",
      google_req: [plug: {Req.Test, HoodrideWeb.Google}]
    ]

    was = for {k, _} <- put, do: {k, Application.get_env(:hoodride, k)}
    for {k, v} <- put, do: Application.put_env(:hoodride, k, v)
    on_exit(fn -> for {k, v} <- was, do: Application.put_env(:hoodride, k, v) end)
  end

  @failed "Sign-in didn't work — try again."
  @busy "Sign-in is busy right now — try again in a moment."

  # the page: its words, its language and direction, the way back
  defp assert_page(conn, status, msg, lang, back \\ "/") do
    html = html_response(conn, status)
    assert html =~ Plug.HTML.html_escape(I18n.t(lang, msg)), "#{lang}: #{html}"
    assert html =~ ~s(<html lang="#{lang}")
    assert html =~ ~s( dir="rtl") == I18n.rtl?(lang)

    assert html =~
             ~r{<a [^>]*href="#{back}"[^>]*>#{Regex.escape(Plug.HTML.html_escape(I18n.t(lang, "Try again")))}</a>}

    assert ["no-store"] = get_resp_header(conn, "cache-control")
    refute html =~ "go back and try again"
    # nothing from the address in the page
    refute html =~ "crafted"
  end

  defp in_lang(lang), do: build_conn() |> put_req_header("accept-language", lang)

  test "a state that doesn't match, in all 50 languages" do
    langs = Enum.reject(I18n.on(), &(&1 == I18n.pseudo()))
    assert length(langs) >= 50

    for lang <- langs do
      conn = get(in_lang(lang), "/auth/google/callback?state=crafted&code=crafted")
      assert_page(conn, 403, @failed, lang)
    end
  end

  test "Google refusing the code: the same page" do
    Req.Test.stub(HoodrideWeb.Google, fn c ->
      c |> Plug.Conn.put_status(400) |> Req.Test.json(%{"error" => "invalid_grant"})
    end)

    started = get(in_lang("es"), "/auth/google")
    %{"state" => state} = URI.decode_query(URI.parse(redirected_to(started)).query)

    started
    |> recycle(["accept-language"])
    |> get("/auth/google/callback", %{"code" => "c", "state" => state})
    |> assert_page(403, @failed, "es")
  end

  # Cloudflare puts its own English page in place of an origin's 502 or 504
  # (its "Error 502 and 504" page; letting ours through is Enterprise only)
  test "Google down: 503, never a 502 or 504 — no answer of ours is one" do
    Req.Test.stub(HoodrideWeb.Google, fn c ->
      c |> Plug.Conn.put_status(500) |> Req.Test.json(%{})
    end)

    started = get(in_lang("es"), "/auth/google")
    %{"state" => state} = URI.decode_query(URI.parse(redirected_to(started)).query)

    started
    |> recycle(["accept-language"])
    |> get("/auth/google/callback", %{"code" => "c", "state" => state})
    |> assert_page(503, @failed, "es")

    for f <- Path.wildcard("lib/hoodride_web/**/*.ex") do
      refute File.read!(f) =~ ~r/\b(?:502|504)\)|:bad_gateway|:gateway_timeout/, f
    end
  end

  describe "someone signed in whose sign-ins the database can't give" do
    setup do
      {:ok, u} =
        Hoodride.Accounts.upsert_oauth_user(%{
          provider: "google",
          provider_id: "sp-1",
          name: "Sp"
        })

      session = Hoodride.TestHelpers.session_for(u.id)
      :ok = Hoodride.SessionTokens.reset_memory()
      Application.put_env(:hoodride, :session_tokens_hook, &down/1)
      on_exit(fn -> Application.delete_env(:hoodride, :session_tokens_hook) end)
      %{session: session}
    end

    defp down(step) when step in [:read, :owner], do: raise(DBConnection.ConnectionError, "down")
    defp down(_), do: :ok

    defp page_conn(session, lang),
      do:
        in_lang(lang)
        |> init_test_session(session)
        |> put_req_header("accept", "text/html,*/*;q=0.8")

    test "the silent refresh, a whole page: the page — never raw JSON", %{session: session} do
      conn = session |> page_conn("es") |> get("/auth/google?refresh=silent")
      assert_page(conn, 503, @busy, "es")
      assert [_] = get_resp_header(conn, "retry-after")
      assert conn.halted
    end

    test "the app's own call: the JSON as before", %{session: session} do
      conn = build_conn() |> init_test_session(session) |> get("/api/me")
      assert json_response(conn, 503) == %{"error" => "unavailable"}
    end
  end

  describe "past the sign-in budget" do
    setup do
      Application.put_env(:hoodride, :sign_in_budget, per_minute: 1, burst: 1)
      on_exit(fn -> Application.put_env(:hoodride, :sign_in_budget, nil) end)
      ip = {198, 51, 100, 77}
      for _ <- 1..4, do: get(%{build_conn() | remote_ip: ip}, "/auth/google")
      %{ip: ip}
    end

    test "a browser opening the address: the page, when to try again", %{ip: ip} do
      for lang <- ["es", "ar", "en"] do
        conn =
          %{in_lang(lang) | remote_ip: ip}
          |> put_req_header("accept", "text/html,application/xhtml+xml,*/*;q=0.8")
          |> get("/auth/google")

        assert_page(conn, 429, @busy, lang)
        assert [secs] = get_resp_header(conn, "retry-after")
        assert String.to_integer(secs) >= 1
        assert conn.halted
      end
    end

    test "an admin's sign-in: back to /admin, never the phone app", %{ip: ip} do
      conn =
        %{in_lang("es") | remote_ip: ip}
        |> put_req_header("accept", "text/html")
        |> get("/auth/google?admin=1")

      assert_page(conn, 429, @busy, "es", "/admin")
    end

    test "the app's own call (no page asked for): the JSON as before", %{ip: ip} do
      conn = get(%{build_conn() | remote_ip: ip}, "/auth/google")
      assert %{"error" => "rate_limited", "retry_ms" => ms} = json_response(conn, 429)
      assert ms > 0
    end
  end
end
