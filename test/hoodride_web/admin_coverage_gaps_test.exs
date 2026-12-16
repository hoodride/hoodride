defmodule HoodrideWeb.AdminCoverageGapsTest do
  @moduledoc """
  The admin batch's branches the coverage report (`mix test --cover`, round
  63 — owner: "test everything to death") found no test reaching: each an
  answer someone can get, pinned here.
  """
  use HoodrideWeb.ConnCase, async: false

  alias Hoodride.{Accounts, Admin, Approvals, Legal, Moderation, Reports, Repo}
  alias HoodrideWeb.{AdminAuth, AdminPage}

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("admin_actions")

    {:ok, adm} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "cg-adm", name: "Adm"})

    :ok = Accounts.agree_to_terms(adm.id)

    Repo.insert_all("admins", [%{identity: "google:cg-adm", inserted_at: System.os_time(:second)}])

    %{adm: Accounts.get_user(adm.id)}
  end

  defp admin_conn(u) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:" <> u.provider_id, now, now))

    init_test_session(build_conn(), session)
  end

  defp token_from(html),
    do: Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html) |> List.last()

  defp page_then_post(conn, page, path, fields) do
    conn = get(conn, page)
    html = html_response(conn, 200)

    conn
    |> recycle()
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post(path, URI.encode_query(Map.put(fields, "_csrf_token", token_from(html))))
  end

  test "/brand/: a name that isn't one of the six — 404, nothing read" do
    for name <- ["nope.png", "icon-999.png", "..%2Fsecret", "preview.gif"] do
      assert (build_conn() |> get("/brand/" <> name)).status == 404, name
    end
  end

  test "an admin avatar: a picture only from the app's own /avatars/, escaped; else the name's letter" do
    assert AdminPage.avatar("/avatars/1.jpg?v=a\"b", "Bo") =~
             ~s(<img class="admin-avatar" src="/avatars/1.jpg?v=a&quot;b")

    for photo <- ["https://evil.example/x.png", "javascript:x", nil] do
      html = AdminPage.avatar(photo, "bo")
      refute html =~ "<img", inspect(photo)
      assert html =~ ">B</span>"
    end

    assert AdminPage.avatar(nil, "  ") =~ ">?</span>"
  end

  test "the admin link opened without its code: the sign-in page, said why" do
    conn = build_conn() |> get("/admin/claim")
    assert redirected_to(conn) == "/admin?signin=link"
  end

  test "Approvals' setting posted with no mode: back to Home, nothing changed", %{adm: adm} do
    before = Approvals.mode()
    conn = adm |> admin_conn() |> page_then_post("/admin", "/admin/approval", %{})
    assert redirected_to(conn) == "/admin"
    assert Approvals.mode() == before
  end

  test "Activity: an entry of a kind this version has no label for — shown as stored, escaped", %{
    adm: adm
  } do
    Repo.insert_all("admin_actions", [
      %{
        by: "google:cg-adm",
        action: "future<kind>",
        target: nil,
        note: nil,
        at: System.os_time(:second)
      }
    ])

    log = adm |> admin_conn() |> get("/admin/activity") |> html_response(200)
    assert log =~ "future&lt;kind&gt;"
    refute log =~ "future<kind>"
  end

  test "Allow reports again when they're already on (an old page): back, nothing said", %{
    adm: adm
  } do
    {:ok, bo} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "cg-bo", name: "Bo"})

    conn =
      adm
      |> admin_conn()
      |> page_then_post("/admin/people?q=Bo", "/admin/people/reports", %{
        "user_id" => "#{bo.id}",
        "what" => "on",
        "q" => "Bo"
      })

    assert redirected_to(conn) == "/admin/people?q=Bo"
    assert Admin.actions(10) == []
  end

  test "the dashboard's minute check: other messages pass through to the dashboard", %{adm: adm} do
    sess = adm |> admin_conn() |> get("/admin") |> get_session()
    socket = %Phoenix.LiveView.Socket{private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}}}
    {:cont, socket} = AdminAuth.on_mount(:default, %{}, sess, socket)
    [hook] = socket.private.lifecycle.handle_info
    assert {:cont, ^socket} = hook.function.(:something_else, socket)
  end

  test "every function's no-such-input answer: never a crash" do
    assert Reports.report("x", 1, "other", nil) == {:error, :none}
    assert Moderation.ban_marker(nil, "x") == nil
    assert Moderation.appeal_of(nil) == nil
    assert Legal.own_page("cookies") == nil
    assert Approvals.approved?(nil) == false
    assert Admin.admin?(nil) == false
    assert Admin.claim_pending?(nil) == false
    assert Admin.claim(nil, "google:x") == :invalid
  end

  # (round 63) the 32 px icon with no logo named a file the app hasn't got
  # (its tab icon is favicon.ico): the plain car instead, as a gone logo's
  test "the 32 px icon with no logo: a file the app has" do
    path = Hoodride.BrandFiles.icon(32)
    assert File.exists?(Application.app_dir(:hoodride, Path.join("priv/static", path))), path
  end

  # (round 65) text people write — a ban or turn-down reason, an appeal,
  # report details, a note — takes its own direction (W3C: dir="auto" on
  # markup holding run-time text; <bdi> inline): an English reason on a
  # Persian page put its full stop on the wrong side, and back
  test "people's own text: its own direction, in the app and the admin pages", %{adm: adm_user} do
    index = File.read!("priv/static/index.html")

    for id <- ~w(banned-reason drive-desc appeal-text report-details) do
      assert index =~ ~r/id="#{id}"[^>]*dir="auto"|dir="auto"[^>]*id="#{id}"/, id
    end

    {:ok, bo} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "cg-bo2", name: "Bo"})

    {:ok, cy} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "cg-cy2", name: "Cy"})

    :ok = Reports.report(cy.id, bo.id, "other", "Rude, twice.")
    reports = adm_user |> admin_conn() |> get("/admin/reports") |> html_response(200)
    assert reports =~ ~s(<p dir="auto">Rude, twice.</p>)

    :ok = Moderation.ban(bo.id, "Unsafe driving, 3 reports.", "google:cg-adm")
    people = adm_user |> admin_conn() |> get("/admin/people?q=Bo") |> html_response(200)
    assert people =~ "<bdi>Unsafe driving, 3 reports.</bdi>"
    log = adm_user |> admin_conn() |> get("/admin/activity") |> html_response(200)
    assert log =~ "<q><bdi>Unsafe driving, 3 reports.</bdi></q>"
  end
end
