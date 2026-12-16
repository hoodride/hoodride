defmodule HoodrideWeb.BodyGateTest do
  @moduledoc """
  Crash review 2026-11-13 (memory). Plug.Parsers reads only JSON, and only
  64 KB of it; any other body was left unread — and after the answer, on a
  kept-alive connection, Bandit READ IT ANYWAY to reach the next request
  (deps/bandit http1/socket.ex `ensure_completed`): up to 8 MB held in
  memory per request, from anyone, signed out, on any address.

  Bandit skips that read when the answer closes the connection
  (`ensure_completed(%{keepalive: false})`). So: a body declared over the
  limit is refused at once (413, closed, never read); any other body that
  isn't JSON is answered as usual, and the connection closed after it.
  Nothing Hood Ride's app sends is affected (it sends small JSON).
  """
  # (not async: one test turns the CSP reports on — the app's setting)
  use HoodrideWeb.ConnCase, async: false

  # pages only, no database: never holds its ONE connection (ConnCase) —
  # untagged, a page made slow by the whole suite held it seconds while
  # tests queued behind it were dropped (precommit, 2026-11-22)
  @moduletag db: false

  @limit Hoodride.Limits.http_body_bytes()

  test "a body declared over the limit: 413 at once, the connection closed" do
    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("content-length", Integer.to_string(@limit + 1))
      |> post("/api/client-error", "{}")

    assert conn.status == 413
    assert get_resp_header(conn, "connection") == ["close"]
  end

  test "a body that isn't JSON: answered, and the connection closed (its rest never read)" do
    for {path, type} <- [
          {"/api/client-error", "text/plain"},
          {"/api/nothing-here", "application/octet-stream"},
          {"/", "text/plain"}
        ] do
      conn =
        build_conn()
        |> put_req_header("content-type", type)
        |> put_req_header("content-length", "1")
        |> post(path, "x")

      assert get_resp_header(conn, "connection") == ["close"], "#{path} #{type}"
    end

    # (no declared size at all — chunked — the same)
    conn =
      build_conn()
      |> put_req_header("content-type", "text/plain")
      |> put_req_header("transfer-encoding", "chunked")
      |> post("/api/client-error", "x")

    assert get_resp_header(conn, "connection") == ["close"]
  end

  # (round 42) "JSON" isn't enough to be read: the parsers read it only on
  # POST, PUT, PATCH, DELETE — and the CSP report types only the reports'
  # own address reads. Any other body kept the connection open, and Bandit
  # read it after the answer — chunked (no length to refuse), up to 8 MB
  test "a body nothing will read, whatever its type: the connection closed after the answer" do
    for {method, path, type} <- [
          {:post, "/api/nothing-here", "application/csp-report"},
          # (its own address, but no size declared: chunked, unbounded)
          {:post, "/api/csp-report", "application/csp-report"},
          {:post, "/api/client-error", "application/reports+json"},
          {:get, "/", "application/json"},
          {:get, "/api/state", "application/json"},
          {:post, "/admin/look/logo", "application/json"},
          {:post, "/admin/look/preview", "multipart/form-data; boundary=x"}
        ] do
      conn =
        build_conn()
        |> put_req_header("content-type", type)
        |> put_req_header("transfer-encoding", "chunked")
        |> dispatch(@endpoint, method, path, "{}")

      assert get_resp_header(conn, "connection") == ["close"], "#{method} #{path} #{type}"
    end
  end

  # (round 43) two answers come before the endpoint's plugs: the sockets'
  # (Phoenix's socket_dispatch — a POST to /socket/websocket: 400) and the
  # static files (Plug.Static — GET /favicon.ico). Their bodies were read
  # after the answer, the size limit never checked: the gate runs first
  test "the sockets' and the static files' answers too: refused over the limit, closed after a body" do
    for {method, path} <- [
          {:post, "/socket/websocket"},
          {:post, "/live/websocket"},
          {:get, "/favicon.ico"},
          {:get, "/app.js"}
        ] do
      over =
        build_conn()
        |> put_req_header("content-type", "text/plain")
        |> put_req_header("content-length", Integer.to_string(@limit + 1))
        |> dispatch(@endpoint, method, path, "x")

      assert over.status == 413, "#{method} #{path}"

      chunked =
        build_conn()
        |> put_req_header("content-type", "text/plain")
        |> put_req_header("transfer-encoding", "chunked")
        |> dispatch(@endpoint, method, path, "x")

      assert get_resp_header(chunked, "connection") == ["close"], "#{method} #{path}"
    end
  end

  # (round 44) JSON kept open only when the parser will read it whole: its
  # size declared (chunked over 64 KB, the parser's refusal left Bandit
  # reading on), and never at the sockets' addresses (their 400 comes
  # before any parser)
  test "JSON with no declared size, or at the sockets' addresses: closed after" do
    for {method, path} <- [
          {:post, "/socket/websocket"},
          {:post, "/live/websocket"},
          {:put, "/socket/websocket"},
          {:post, "/api/client-error"}
        ] do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("transfer-encoding", "chunked")
        |> dispatch(@endpoint, method, path, "{}")

      assert get_resp_header(conn, "connection") == ["close"], "chunked #{method} #{path}"
    end

    # (round 45: the sockets' addresses as Phoenix reads them — path_info,
    # empty segments dropped: "//socket/websocket" is the socket too; the
    # bare "/socket"; and every method of the parser's)
    for {method, path} <- [
          {:post, "/socket/websocket"},
          {:post, "/live/websocket"},
          {:put, "/socket/websocket"},
          {:post, "/socket"},
          {:delete, "/live"}
        ] do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("content-length", "2")
        |> dispatch(@endpoint, method, path, "{}")

      assert get_resp_header(conn, "connection") == ["close"], "declared #{method} #{path}"
    end

    # (a doubled slash, as Bandit hands it over — the raw path, its
    # path_info without the empty parts; ConnTest would read "//socket" as a
    # host. Built by hand)
    for raw <- ["//socket/websocket", "//live//websocket"] do
      conn =
        build_conn(:post, "/socket/websocket", "{}")
        |> Map.merge(%{request_path: raw, path_info: String.split(raw, "/", trim: true)})
        |> put_req_header("content-type", "application/json")
        |> put_req_header("content-length", "2")
        |> @endpoint.call(@endpoint.init([]))

      assert get_resp_header(conn, "connection") == ["close"], "declared #{raw}"
    end
  end

  # (round 44) a size the way Bandit reads it: a repeated, agreeing list
  # ("8000000, 8000000") is 8000000 to it (RFC 9110 §8.6) — the gate read
  # 0 and let it through; anything it can't read: refused too
  test "a size written as a list, or unreadable: read as Bandit does — over the limit, refused" do
    for value <- [
          "#{@limit + 1}, #{@limit + 1}",
          "#{@limit + 1},#{@limit + 1}",
          "#{@limit + 1},",
          "12abc",
          "1, 2",
          "-5",
          "",
          ","
        ] do
      conn =
        build_conn()
        |> put_req_header("content-type", "text/plain")
        |> put_req_header("content-length", value)
        |> get("/")

      assert conn.status == 413, value
      assert get_resp_header(conn, "connection") == ["close"], value
    end

    # (an agreeing list under the limit: its size, read)
    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("content-length", "2, 2")
      |> post("/api/client-error", "{}")

    refute conn.status == 413
  end

  test "the app's own requests (small JSON, or none) keep their connection" do
    conn = build_conn() |> get("/")
    assert get_resp_header(conn, "connection") == []

    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("content-length", "15")
      |> post("/api/client-error", Jason.encode!(%{"message" => "x"}))

    assert get_resp_header(conn, "connection") == []

    # (round 43) PUT, PATCH, DELETE: the parser reads their JSON too
    for method <- [:put, :patch, :delete] do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("content-length", "2")
        |> dispatch(@endpoint, method, "/api/nothing-here", "{}")

      assert get_resp_header(conn, "connection") == [], "#{method}"
    end
  end

  # (round 43) the reports' own address reads them only while reporting is
  # on (CspReportController; off by default — CSP.reporting?): off, nothing
  # reads them — closed; on, read — kept
  test "the browser's CSP reports: kept only while reporting is on" do
    send = fn type ->
      build_conn()
      |> put_req_header("content-type", type)
      |> put_req_header("content-length", "2")
      |> post("/api/csp-report", "{}")
    end

    for type <- ["application/csp-report", "application/reports+json"],
        do: assert(get_resp_header(send.(type), "connection") == ["close"], "off: #{type}")

    Application.put_env(:hoodride, :csp_reporting, true)
    on_exit(fn -> Application.delete_env(:hoodride, :csp_reporting) end)

    for type <- ["application/csp-report", "application/reports+json"],
        do: assert(get_resp_header(send.(type), "connection") == [], "on: #{type}")

    # (round 44) on, but not the rule's own case: another address, no size
    # declared, another method — each closed
    for {method, path, len} <- [
          {:post, "/api/client-error", "2"},
          {:post, "/api/csp-report", nil},
          {:put, "/api/csp-report", "2"}
        ] do
      conn = build_conn() |> put_req_header("content-type", "application/csp-report")

      conn =
        if len,
          do: put_req_header(conn, "content-length", len),
          else: put_req_header(conn, "transfer-encoding", "chunked")

      conn = dispatch(conn, @endpoint, method, path, "{}")
      assert get_resp_header(conn, "connection") == ["close"], "on: #{method} #{path} #{len}"
    end
  end

  # (round 43) the rest of the rule: an upload with its size declared (under
  # its limit) still closed after; a body of no type at all, closed
  test "an upload with its size declared, a body with no type: closed after" do
    conn =
      build_conn()
      |> put_req_header("content-type", "multipart/form-data; boundary=x")
      |> put_req_header("content-length", "200000")
      |> post("/admin/look/logo", "x")

    # (round 47: its own limit — never the app's 64 KB 413 — and closed)
    refute conn.status == 413
    assert get_resp_header(conn, "connection") == ["close"]

    # (round 47) only a POST to exactly an upload's address gets its limit:
    # a GET there, an address past it — the app's 64 KB
    for {method, path} <- [
          {:get, "/admin/look/logo"},
          {:post, "/admin/look/logo/x"},
          {:put, "/admin/look/preview"}
        ] do
      conn =
        build_conn()
        |> put_req_header("content-type", "multipart/form-data; boundary=x")
        |> put_req_header("content-length", "200000")
        |> dispatch(@endpoint, method, path, "x")

      assert conn.status == 413, "#{method} #{path}"
    end

    # (built by hand: ConnTest's dispatch asks for a type with any body)
    conn =
      build_conn(:post, "/api/client-error", "x")
      |> put_req_header("content-length", "1")
      |> @endpoint.call(@endpoint.init([]))

    assert get_resp_header(conn, "connection") == ["close"]
  end

  # (round 46) the uploads' addresses as the router reads them (path_info,
  # empty segments dropped): "/admin/look/logo/" reaches the upload — the
  # gate held it to the app's 64 KB, a real logo refused; always closed
  test "the uploads' addresses as the router reads them: their own limit, closed after" do
    for raw <- ["/admin/look/logo/", "//admin/look/preview", "/admin//look/logo"] do
      conn =
        build_conn(:post, "/admin/look/logo", "x")
        |> Map.merge(%{request_path: raw, path_info: String.split(raw, "/", trim: true)})
        |> put_req_header("content-type", "multipart/form-data; boundary=x")
        |> put_req_header("content-length", "200000")
        |> @endpoint.call(@endpoint.init([]))

      refute conn.status == 413, raw
      assert get_resp_header(conn, "connection") == ["close"], raw
    end
  end

  # (round 46) "socket" not first, or no path at all: not the sockets —
  # declared JSON there kept, read by the parser; a trailing comma read as
  # Bandit reads it ("2," is 2): kept too
  test "not the sockets' addresses, a trailing comma under the limit: declared JSON kept" do
    for {path, len} <- [{"/x/socket", "2"}, {"/", "2"}, {"/api/client-error", "2,"}] do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("content-length", len)
        |> post(path, "{}")

      refute conn.status == 413, "#{path} #{len}"
      assert get_resp_header(conn, "connection") == [], "#{path} #{len}"
    end
  end
end
