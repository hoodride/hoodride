defmodule HoodrideWeb.AdminStandInNameTest do
  # (owner, 2027-01-01 — "make sure not missing anywhere") a sign-in with no
  # name is kept as "Neighbor" (Accounts.first_name): the app says it in the
  # reader's language, the admin panel showed the kept English word
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Moderation, Reports, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    on_exit(&Hoodride.Admin.forget_settings/0)
    on_exit(&Hoodride.Reports.forget_off/0)
    Hoodride.TestHelpers.scrub_live_state()
    for t <- ~w(admins admin_actions appeals bans reports), do: Repo.delete_all(t)
    Repo.delete_all(Hoodride.Accounts.User)

    # the admin has no name either: who decided, Admins, Activity
    me = nameless("me")
    :ok = Accounts.agree_to_terms(me.id)
    Repo.insert_all("admins", [%{identity: "google:me", inserted_at: System.os_time(:second)}])
    %{me: Accounts.get_user(me.id)}
  end

  defp nameless(sub) do
    {:ok, u} =
      Accounts.upsert_oauth_user(%{
        provider: "google",
        provider_id: sub,
        name: Accounts.first_name(nil, nil)
      })

    assert u.name == "Neighbor"
    u
  end

  defp page(me, path, lang) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(me.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:me", now, now))

    build_conn()
    |> init_test_session(session)
    |> put_req_header("accept-language", lang)
    |> get(path)
    |> html_response(200)
  end

  test "every admin page says it in the admin's language, never the kept English", %{me: me} do
    [a, b, c, d, e] = Enum.map(~w(a b c d e), &nameless/1)
    :ok = Reports.report(a.id, b.id, "scam", nil)
    :ok = Reports.report(a.id, c.id, "other", nil)
    :ok = Reports.dismiss(c.id, "google:me")

    for u <- [d, e] do
      :ok = Moderation.ban(u.id, "spam", "google:me")
      :ok = Moderation.appeal(u.id, "sorry")
    end

    import Ecto.Query
    kept = Repo.one(from(x in "appeals", where: x.user_id == ^d.id, select: x.id))
    _ = Moderation.decide(kept, :keep, "google:me")

    :ok = Hoodride.Approvals.apply(a.id)

    for {lang, word} <- [{"es", "Vecino"}, {"ar", "جار"}, {"ja", "ご近所さん"}, {"en", "Neighbor"}],
        path <-
          ~w(/admin/people /admin/approvals /admin/reports /admin/reports?view=resolved
             /admin/appeals /admin/appeals?view=decided /admin/admins /admin/activity) do
      html = page(me, path, lang)
      assert html =~ "<bdi>#{word}</bdi>", "#{lang} #{path}: no #{word}"
      if lang != "en", do: refute(html =~ "Neighbor", "#{lang} #{path}: the kept English word")
      # the letter for a missing photo: the shown name's
      if lang == "es", do: refute(html =~ ~r{aria-hidden="true">N</span>}, "#{path}: N, not V")
    end
  end

  test "found by the name shown: the stand-in's word in the admin's language", %{me: me} do
    {:ok, _} = Accounts.upsert_oauth_user(%{provider: "google", provider_id: "z", name: "Zed"})

    for {lang, q} <- [{"es", "vecino"}, {"es", "Vec"}, {"ja", "ご近所"}, {"en", "neigh"}] do
      html = page(me, "/admin/people?" <> URI.encode_query(%{"q" => q}), lang)
      assert html =~ "<bdi>#{Hoodride.I18n.t(lang, "Neighbor")}</bdi>", "#{lang} #{q}"
      refute html =~ "<bdi>Zed</bdi>"
    end

    # another word: not them
    refute page(me, "/admin/people?q=Zed", "es") =~ "<bdi>Vecino</bdi>"
  end

  test "a real name is shown as it is, in any language", %{me: me} do
    {:ok, _} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "n", name: "Neighborly"})

    assert page(me, "/admin/people", "es") =~ "<bdi>Neighborly</bdi>"
  end
end
