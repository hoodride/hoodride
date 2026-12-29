#!/bin/bash
# deploy/socket_get.sh RUN against real listeners (the 80-item check, A38 —
# reproduced: with the app on TCP — SELF_HOSTING step 8's "If the socket
# link misbehaves" — every health check asked the missing socket, got 000:
# each update and deploy switched back from a healthy app). A health check
# reaches the app the way its traffic does (Google Cloud / Oracle load
# balancer health checks: the protocol and port the backend is served on):
# the socket when the app listens there, else the tunnel's TCP address.
# Each case prints "case NAME: what it said".
# Usage: socket_get_cases.sh PROJECT
set -u
PROJ="$1"
R="$(mktemp -d)"
pids=()
trap 'for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done; rm -rf "${R:?}"' EXIT
SG="$PROJ/deploy/socket_get.sh"

# a tiny server answering every path with CODE and BODY, on a Unix socket
# (unix:PATH) or on TCP (tcp:PORT — 0 picks a free one, written to PORTFILE)
cat > "$R/serve.py" <<'PY'
import http.server, os, socketserver, sys
where, code, body, portfile = sys.argv[1], int(sys.argv[2]), sys.argv[3].encode(), sys.argv[4]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(code); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def address_string(self): return "test"
    def log_message(self, *a): pass
if where.startswith("unix:"):
    class S(socketserver.UnixStreamServer):
        def get_request(self):
            req, _ = super().get_request(); return req, ("test", 0)
    s = S(where[5:], H)
else:
    s = http.server.HTTPServer(("127.0.0.1", int(where[4:])), H)
    open(portfile, "w").write(str(s.server_address[1]))
s.serve_forever()
PY
serve() { python3 "$R/serve.py" "$@" & pids+=($!); }
wait_for() { for _ in $(seq 1 50); do [ -e "$1" ] && return 0; sleep 0.1; done; echo "case setup: $1 never appeared"; exit 1; }

serve tcp:0 200 "by tcp" "$R/port"; wait_for "$R/port"; PORT="$(cat "$R/port")"
run() { HOODRIDE_SOCK="$R/app.sock" HOODRIDE_TCP="127.0.0.1:$PORT" timeout 20 bash "$SG" "$@" 2>&1; }

# 1. no socket (the app on TCP): asked on TCP
echo "case tcp_status: $(run --status /api/health)"
echo "case tcp_body: $(run /api/health)"

# 2. the socket there: asked on it, never TCP
serve "unix:$R/app.sock" 404 "by socket" -; wait_for "$R/app.sock"
echo "case socket_status: $(run --status /api/health)"
echo "case socket_body: $(run /api/health)"

# 3. neither answering: 000, as before
kill "${pids[@]}" 2>/dev/null; wait 2>/dev/null; pids=()
rm -f "$R/app.sock"
echo "case none_status: $(run --status /api/health)"
