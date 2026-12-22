defmodule HoodrideWeb.BrandIconsWebTest do
  @moduledoc """
  The admin's own car and raised-hand pictures on the web (next batch,
  owner OK 2026-12-20): the Look card's pickers and what they show, the
  upload (admins only; checked by its bytes — Hoodride.BrandFiles), back
  to the app's own, the pictures served, and the app's page naming them
  wherever it shows its car or ✋ — never the logo, which stays the app's
  own car.
  """
  use HoodrideWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Hoodride.{Accounts, Admin, BrandFiles, Repo}
  alias HoodrideWeb.AdminAuth

  setup do
    Hoodride.TestHelpers.scrub_live_state()
    Repo.delete_all("admins")
    Repo.delete_all("settings")
    Admin.forget_settings()
    File.rm_rf!(BrandFiles.dir())

    on_exit(fn ->
      Admin.forget_settings()
      File.rm_rf!(BrandFiles.dir())
    end)

    {:ok, ann} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "bi-ann", name: "Ann"})

    :ok = Accounts.agree_to_terms(ann.id)

    Repo.insert_all("admins", [%{identity: "google:bi-ann", inserted_at: System.os_time(:second)}])

    {:ok, bo} =
      Accounts.upsert_oauth_user(%{provider: "google", provider_id: "bi-bo", name: "Bo"})

    :ok = Accounts.agree_to_terms(bo.id)
    %{ann: Accounts.get_user(ann.id), bo: Accounts.get_user(bo.id)}
  end

  defp admin_conn(u) do
    now = System.os_time(:second)

    session =
      Hoodride.TestHelpers.session_for(u.id)
      |> Map.put("admin_token", AdminAuth.new_session("google:" <> u.provider_id, now, now))

    init_test_session(build_conn(), session)
  end

  defp upload(bytes) do
    path = Path.join(System.tmp_dir!(), "hr-#{System.unique_integer([:positive])}.png")
    File.write!(path, bytes)
    # (no file left behind: review round N2)
    ExUnit.Callbacks.on_exit(fn -> File.rm(path) end)
    %Plug.Upload{path: path, filename: "icon.png", content_type: "image/png"}
  end

  defp png(w, h),
    do:
      <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, "IHDR", w::32, h::32, 8, 6, 0, 0, 0>> <>
        :binary.copy(<<0>>, 100)

  test "the Look card: a picker each for the car and the raised hand, the server's size on it", %{
    ann: ann
  } do
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)

    for kind <- ~w(car hand) do
      assert body =~ ~s(id="#{kind}-file")
      assert body =~ ~s(id="#{kind}-error")
      assert body =~ ~s(data-kind="#{kind}")
    end

    assert body =~ ~s(data-px="#{Hoodride.Limits.brand_icon_px()}")
    # (what they look like: a button and a map marker — the app's own now)
    assert body =~ ~r/class="admin-icon-sample[^"]*"[^>]*>\s*<img[^>]*src="\/car\.png/
    assert body =~ ~r/<img[^>]*src="\/hand\.svg/
  end

  test "upload: kept, its picture on the Look card; refused when not the size; recorded", %{
    ann: ann
  } do
    conn =
      ann
      |> admin_conn()
      |> post("/admin/look/icon", %{"kind" => "car", "image" => upload(png(192, 120))})

    assert json_response(conn, 200) == %{"ok" => true}
    assert "/brand/car.png?v=" <> _ = src = BrandFiles.app_icon("car")
    body = ann |> admin_conn() |> get("/admin") |> html_response(200)
    assert body =~ src

    conn =
      ann
      |> admin_conn()
      |> post("/admin/look/icon", %{"kind" => "hand", "image" => upload(png(512, 512))})

    assert json_response(conn, 422) == %{"error" => "icon"}

    conn =
      ann
      |> admin_conn()
      |> post("/admin/look/icon", %{"kind" => "logo", "image" => upload(png(192, 192))})

    assert json_response(conn, 422) == %{"error" => "icon"}
    assert BrandFiles.app_icon("hand") == nil

    # (Activity: said as a change to the Look)
    activity = ann |> admin_conn() |> get("/admin/activity") |> html_response(200)
    assert activity =~ "Look"
    refute activity =~ "car_icon"
  end

  test "admins only", %{bo: bo} do
    conn =
      build_conn()
      |> init_test_session(Hoodride.TestHelpers.session_for(bo.id))
      |> post("/admin/look/icon", %{"kind" => "car", "image" => upload(png(192, 192))})

    # (refused as every admin address refuses a non-admin — sent to the
    # panel's own page — never a crash: review round N1)
    assert conn.status in [302, 403, 404]
    refute conn.status == 200
    assert BrandFiles.app_icon("car") == nil
  end

  test "back to the app's own", %{ann: ann} do
    :ok = BrandFiles.save_icon("hand", png(192, 192), "google:bi-ann")
    conn = ann |> admin_conn() |> post("/admin/look/reset", %{"what" => "hand"})
    assert redirected_to(conn) == "/admin?saved=look"
    assert BrandFiles.app_icon("hand") == nil
  end

  test "served: the admin's by its version, a year; none set — the app's own, fresh" do
    :ok = BrandFiles.save_icon("car", png(192, 96), "google:bi-ann")
    "/brand/car.png?v=" <> v = BrandFiles.app_icon("car")
    conn = get(build_conn(), "/brand/car.png?v=" <> v)
    assert conn.resp_body == png(192, 96)
    assert get_resp_header(conn, "content-type") == ["image/png"]
    assert get_resp_header(conn, "cache-control") == ["public, max-age=31536000, immutable"]

    conn = get(build_conn(), "/brand/hand.png")
    assert conn.status == 200
    assert get_resp_header(conn, "content-type") == ["image/svg+xml"]
    assert get_resp_header(conn, "cache-control") == ["no-cache"]
    assert conn.resp_body =~ "<svg"
  end

  # (review round N5) the offline copy's stand-ins for her car and hand: a
  # pattern the server's stamping leaves alone — quoted names in sw.js are
  # rewritten with their versions ("/car.png" became "/car.png?vsn=…" and
  # matched nothing)
  test "the served offline worker keeps the app's own pictures' pattern as written" do
    sw = build_conn() |> get("/sw.js") |> response(200)

    assert sw =~
             ~S"const OWN_PICTURES = /^\/(car\.png|hand\.svg|car-avatar\.png|hand-avatar\.svg)$/;"
  end

  test "the app's page: none set — its own pictures, no meta" do
    page = build_conn() |> get("/") |> html_response(200)
    assert page =~ ~r/<img class="car-icon" src="car\.png\?vsn=/
    assert page =~ ~r/<img class="emoji-icon" src="hand\.svg\?vsn=/
    refute page =~ "hoodride-icon-car"
    refute page =~ "hoodride-icon-hand"
  end

  test "the app's page: the admin's car and hand wherever they show — the logo still the app's car" do
    :ok = BrandFiles.save_icon("car", png(192, 96), "google:bi-ann")
    :ok = BrandFiles.save_icon("hand", png(192, 192), "google:bi-ann")
    car = BrandFiles.app_icon("car")
    hand = BrandFiles.app_icon("hand")
    page = build_conn() |> get("/") |> html_response(200)

    refute page =~ ~r/src="car\.png\?vsn=[^"]*" alt="" \/>(Drive|I'm here|Your car)/
    assert page =~ ~s(<img class="car-icon" src="#{car}" alt="" />Drive)
    assert page =~ ~s(<img class="car-icon" src="#{car}" alt="" />I'm here)
    assert page =~ ~s(<img class="emoji-icon" src="#{hand}")
    assert page =~ ~s(<meta name="hoodride-icon-car" content="#{car}">)
    assert page =~ ~s(<meta name="hoodride-icon-hand" content="#{hand}">)
    # (the logo: the app's own car — a car picture never becomes the logo)
    assert page =~ ~r/<img class="brand-car" src="car\.png\?vsn=/
    assert page =~ ~r/<span class="topbar-title"><img class="car-icon" src="car\.png\?vsn=/
  end
end
