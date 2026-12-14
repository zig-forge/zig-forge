#!/usr/bin/env bash
# Repeatable performance/resource measurements on this host.
# Records startup, API latency, provider mutation overhead, Git throughput and
# idle RSS. Results are host-specific; no cross-forge superiority is implied.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
ZIG="$ROOT/.zig/zig-x86_64-linux-0.17.1/zig"
WORK=$(mktemp -d /tmp/zf-bench-XXXXXX)
PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')
BASE="http://127.0.0.1:$PORT"
DATA="$WORK/data"
SAMPLES="${ZF_BENCH_SAMPLES:-50}"
cd "$ROOT"
"$ZIG" build -Doptimize=ReleaseSafe >/dev/null
export PATH="$ROOT/zig-out/bin:$PATH"
cleanup() { [ -n "${SERVER_PID:-}" ] && kill "$SERVER_PID" 2>/dev/null; pkill -f "$DATA/" 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT

zigforge init --data-dir "$DATA" >/dev/null
zigforge user create --data-dir "$DATA" --login alice --admin --password adminpass >/dev/null
zigforge worker create --data-dir "$DATA" --name atlas --model fake-deterministic --reasoning none >/dev/null
TOKEN=$(zigforge token create --data-dir "$DATA" --login alice --name b)
api() { curl -sS -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' "$@"; }

echo "== binaries"
ls -l zig-out/bin/zigforge zig-out/bin/zigforge-issues zig-out/bin/zigforge-issues-alt | awk '{printf "%-28s %s bytes\n", $9, $5}'

echo "== cold start"
START=$(date +%s%N)
zigforge serve --data-dir "$DATA" --port "$PORT" --worker-runtime fake >"$WORK/server.log" 2>&1 &
SERVER_PID=$!
until curl -sf "$BASE/api/v1/version" >/dev/null 2>&1; do sleep 0.01; done
STARTUP_MS=$(( ($(date +%s%N) - START) / 1000000 ))
echo "time to first successful API response: ${STARTUP_MS} ms"

api -X POST -d '{"name":"bench","private":true}' "$BASE/api/v1/user/repos" >/dev/null

python3 - "$BASE" "$TOKEN" "$SAMPLES" <<'PY'
import json, statistics, sys, time, urllib.request
base, token, samples = sys.argv[1], sys.argv[2], int(sys.argv[3])
def call(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(base + path, data=data, method=method,
        headers={"Authorization": "Bearer " + token, "content-type": "application/json"})
    t0 = time.perf_counter()
    with urllib.request.urlopen(req) as resp:
        resp.read()
    return (time.perf_counter() - t0) * 1000
def report(name, values):
    values.sort()
    p50 = statistics.median(values)
    p95 = values[max(0, int(len(values) * 0.95) - 1)]
    print(f"{name:<38} p50 {p50:7.2f} ms  p95 {p95:7.2f} ms  n={len(values)}")
for _ in range(5): call("GET", "/api/v1/version")
report("GET /api/v1/version", [call("GET", "/api/v1/version") for _ in range(samples)])
repo = "/api/v1/repos/alice/bench"
for _ in range(3): call("POST", repo + "/issues", {"title": "warm"})
report("POST issue (provider RPC + SQLite)", [call("POST", repo + "/issues", {"title": "bench"}) for _ in range(samples)])
report("GET issue list (provider RPC)", [call("GET", repo + "/issues") for _ in range(samples)])
report("GET issue #1 (locator + provider)", [call("GET", repo + "/issues/1") for _ in range(samples)])
PY

echo "== Git throughput (real client)"
git -c http.extraHeader="Authorization: Bearer $TOKEN" clone -q "$BASE/alice/bench.git" "$WORK/client"
cd "$WORK/client"; git checkout -q -b main; git config user.name bench; git config user.email b@example.invalid
mkdir -p many; for i in $(seq 1 200); do head -c 4096 /dev/urandom > "many/f$i.bin"; done
git add -A; git commit -qm "200 files of 4 KiB"
T0=$(date +%s%N); git -c http.extraHeader="Authorization: Bearer $TOKEN" push -q origin main; T1=$(date +%s%N)
echo "push 200 files (real receive-pack)     $(( (T1-T0)/1000000 )) ms"
rm -rf "$WORK/client2"
T0=$(date +%s%N); git -c http.extraHeader="Authorization: Bearer $TOKEN" clone -q "$BASE/alice/bench.git" "$WORK/client2"; T1=$(date +%s%N)
echo "clone (real upload-pack)               $(( (T1-T0)/1000000 )) ms"

echo "== idle RSS"
for p in "$SERVER_PID" $(pgrep -P "$SERVER_PID" 2>/dev/null); do
  printf '%-8s %-22s %s KiB\n' "$p" "$(cat /proc/$p/comm 2>/dev/null)" "$(awk '/VmRSS/{print $2}' /proc/$p/status 2>/dev/null)"
done
