defmodule HoodrideWeb.BodyGate do
  @moduledoc """
  Request bodies, before anything reads them (crash review 2026-11-13).

  Plug.Parsers reads only JSON, and only `Hoodride.Limits.http_body_bytes`
  of it; any other body is left unread. But on a kept-alive connection
  Bandit then reads the rest itself after the answer, to reach the next
  request (deps/bandit/lib/bandit/http1/socket.ex `ensure_completed/1`) —
  up to 8 MB held in memory per request, from anyone, signed out. It skips
  that read when the answer closes the connection (`keepalive: false`), so:

    * a body DECLARED over the limit — its Content-Length read as Bandit
      reads it (an agreeing list is its number), one it can't read counted
      over — 413 at once, connection closed — never read;
    * any other body: answered as usual, then the connection closed — its
      rest never read. Kept open only for a body known to be read whole,
      its size bounded (`read?/1`: JSON on the parsers' methods, its size
      declared, never at the sockets' addresses — they answer before any
      parser; CSP reports at their own address, size declared, while
      reporting is on). Some others are
      read too, and closed all the same — harmless, a new connection: the
      admin panel's forms (its own parser, Limits.admin_form_bytes), and
      `+json` types the JSON parser also reads (`reports+json` elsewhere).

  It runs before everything in the endpoint, the sockets' and the static
  files' answers included (round 43 — see `__before_compile__/1`).

  Closing costs only the next request a new local connection from
  cloudflared (a Unix socket). HoodrideWeb.BodyGateTest.

  The admin's two picture uploads (the logo's sizes, the link preview's
  picture) are far over 64 KB: their own limit there,
  `Limits.brand_upload_bytes` — read only after the admin check, by the
  router's :admin_upload parsers (round 41: refused here, a real photo
  never saved). Always closed after the answer, whatever its type (round
  42): a refusal before the upload — the budget's 429, a busy 503 — never
  has Bandit read 3 MB after it. (Before the admin check, only the
  earlier parsers read a body there, each up to its own small limit.)
  """
  @behaviour Plug
  import Plug.Conn

  # Run FIRST in the endpoint (`@before_compile HoodrideWeb.BodyGate`, after
  # `use Phoenix.Endpoint`): before what Phoenix puts ahead of the plugs —
  # the sockets' answers (socket_dispatch: a POST to /socket/websocket,
  # 400) and the static files' (Plug.Static) came first, their bodies read
  # after them, the limit never checked (round 43). Phoenix's call/2 is
  # overridable (its own `defoverridable call: 2`).
  defmacro __before_compile__(_env) do
    quote do
      defoverridable call: 2

      def call(conn, opts) do
        case HoodrideWeb.BodyGate.call(conn, []) do
          %Plug.Conn{halted: true} = refused -> refused
          conn -> super(conn, opts)
        end
      end
    end
  end

  @limit Hoodride.Limits.http_body_bytes()
  # (as the router reads an address: its segments, empty ones dropped —
  # "/admin/look/logo/" is the upload too: round 46)
  @uploads [["admin", "look", "logo"], ["admin", "look", "preview"], ["admin", "look", "icon"]]

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    cond do
      declared_length(conn) > limit(conn) ->
        conn
        |> put_resp_header("connection", "close")
        |> put_resp_content_type("application/json")
        |> send_resp(413, ~s({"error":"too_large"}))
        |> halt()

      has_body?(conn) and not read?(conn) ->
        register_before_send(conn, &put_resp_header(&1, "connection", "close"))

      true ->
        conn
    end
  end

  defp limit(%{method: "POST"} = conn),
    do: if(upload?(conn), do: Hoodride.Limits.brand_upload_bytes(), else: @limit)

  defp limit(_conn), do: @limit

  defp upload?(conn), do: segments(conn) in @uploads

  # an address's segments, as Plug's path_info (empty ones dropped) — read
  # from the raw path, so no adapter differs
  defp segments(conn), do: String.split(conn.request_path, "/", trim: true)

  # the declared size (0 if none), read as Bandit reads it (Bandit.Headers.parse_content_length): one
  # number, or a list of the same number ("64001, 64001" — RFC 9110 §8.6)
  # is that number. Anything else Bandit would refuse — counted as over the
  # limit here, refused unread (round 44: the gate read a list as 0, no
  # body, and Bandit read all 8 MB after the answer)
  defp declared_length(conn) do
    case get_req_header(conn, "content-length") do
      [] ->
        0

      values ->
        # (Plug.Conn.Utils.list: Bandit's own split — "5," is 5, as there)
        sizes =
          for v <- values, part <- Plug.Conn.Utils.list(v), do: Integer.parse(part)

        case Enum.uniq(sizes) do
          [{n, ""}] when n >= 0 -> n
          _ -> :infinity
        end
    end
  end

  defp has_body?(conn),
    do: declared_length(conn) > 0 or get_req_header(conn, "transfer-encoding") != []

  # A body that WILL be read, its size bounded — the only one the
  # connection is kept for (round 42: "JSON" wasn't enough — the parsers
  # read it only for these methods, and nothing reads a CSP report anywhere
  # but its own address; any other body was read by Bandit after the
  # answer, chunked up to 8 MB):
  #   * the app's JSON on POST/PUT/PATCH/DELETE (Plug.Parsers' methods, and
  #     QUERY, which the app never sends: closed after — read up to the
  #     limit, past it refused, the connection closed);
  #   * the browser's CSP reports at POST /api/csp-report, their size
  #     declared (so at most the limit above), while reporting is on —
  #     off, CspReportController answers 404 unread (round 43).
  @parsed ~w(POST PUT PATCH DELETE)
  @reports ["csp-report", "reports+json"]

  # (the admin's uploads: always closed after — up to 3 MB declared there,
  # and an answer before the upload reads it, a refusal, never drains it)
  defp read?(conn) do
    if upload?(conn), do: false, else: read_type?(conn)
  end

  defp read_type?(conn) do
    case subtype(conn) do
      # (its size declared — chunked, past the limit the parser's refusal
      # left Bandit reading on — and never at the sockets' addresses, whose
      # answer comes before any parser: round 44)
      "json" ->
        conn.method in @parsed and get_req_header(conn, "content-length") != [] and
          not socket_path?(conn)

      # (read only while reporting is on — off, the controller answers 404
      # unread: round 43)
      sub when sub in @reports ->
        conn.method == "POST" and conn.request_path == "/api/csp-report" and
          get_req_header(conn, "content-length") != [] and HoodrideWeb.CSP.reporting?()

      _ ->
        false
    end
  end

  # the sockets' addresses (Endpoint: "/socket", "/live") as Phoenix reads
  # them — its path, empty segments dropped (Plug's path_info, read here
  # from the raw path so no adapter differs): "//socket/websocket" is
  # the socket too (round 45) — its socket_dispatch answers them itself,
  # reading no body
  defp socket_path?(conn) do
    case segments(conn) do
      [first | _] -> first in ["socket", "live"]
      [] -> false
    end
  end

  defp subtype(conn) do
    with [type] <- get_req_header(conn, "content-type"),
         {:ok, "application", sub, _} <- Plug.Conn.Utils.media_type(type) do
      sub
    else
      _ -> nil
    end
  end
end
