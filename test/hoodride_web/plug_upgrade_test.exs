defmodule HoodrideWeb.PlugUpgradeTest do
  # what plug 1.21.0 changed around the app (2026-12-31), each as the app
  # meets it: a new request type it reads, an unchanged file recognised
  # through Cloudflare, and the one folder uploads are written to
  use HoodrideWeb.ConnCase, async: false

  @moduletag db: false
  @moduletag :capture_log

  defp query(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> dispatch(@endpoint, "QUERY", path, body)
  end

  # (plug now reads a QUERY's body, and its forgery check lets one pass, as
  # "only reading": nothing that changes anything may answer to it)
  test "a QUERY request: no address that changes anything answers to it, never held open" do
    changing =
      for %{verb: verb, path: path} <- Phoenix.Router.routes(HoodrideWeb.Router),
          verb in [:post, :put, :patch, :delete],
          do: path

    assert "/admin/look/logo" in changing and "/api/account/delete" in changing

    # (no address answers to it at all: from another site or this one)
    for path <- changing, site <- ["cross-site", "same-origin"] do
      conn =
        build_conn()
        |> put_req_header("sec-fetch-site", site)
        |> put_req_header("content-length", "2")
        |> query(path, "{}")

      assert {path, conn.status} == {path, 404}
      assert {path, get_resp_header(conn, "connection")} == {path, ["close"]}
    end

    # (the app's own limit, whatever the type)
    over = Integer.to_string(Hoodride.Limits.http_body_bytes() + 1)
    conn = build_conn() |> put_req_header("content-length", over) |> query("/api/me", "{}")
    assert conn.status == 413

    assert_error_sent(413, fn ->
      query(build_conn(), "/api/me", ~s({"a":"#{String.duplicate("a", 70_000)}"}))
    end)
  end

  # (Cloudflare marks a file it compressed as "weak", W/…: the whole file was
  # sent again each time)
  test "an unchanged file asked for with its mark made weak: 304, nothing sent again" do
    for path <- ["/app.js", "/styles.css"] do
      [mark] = build_conn() |> get(path) |> get_resp_header("etag")

      for same <- [mark, "W/" <> mark, ~s("other", W/) <> mark] do
        conn = build_conn() |> put_req_header("if-none-match", same) |> get(path)
        assert {conn.status, conn.resp_body} == {304, ""}, "#{path} #{same}"
      end

      changed = build_conn() |> put_req_header("if-none-match", ~s(W/"other")) |> get(path)
      assert changed.status == 200
      assert changed.resp_body != ""
    end
  end

  # (made once, as the app starts — a server's cleaner removes old folders)
  test "the uploads' folder: one of its own; gone while running, made again" do
    write = fn ->
      Task.await(
        Task.async(fn ->
          path = Plug.Upload.random_file!("t")
          File.write!(path, "x")
          {path, File.read!(path)}
        end)
      )
    end

    {path, "x"} = write.()
    folder = path |> Path.dirname() |> Path.dirname()
    assert Path.basename(folder) =~ ~r/^plug-[\w-]{8}$/
    File.rm_rf!(folder)
    {again, "x"} = write.()
    assert Path.dirname(Path.dirname(again)) == folder
  end
end
