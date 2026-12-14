#!/usr/bin/env bash
# Resilience tests: concurrent Git pushes, provider crash/restart, interrupted
# worker publication with lost response, reconciliation after restart, and
# unauthorized API access.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
ZIG="$ROOT/.zig/zig-x86_64-linux-0.17.1/zig"
WORK=$(mktemp -d /tmp/zf-resilience-XXXXXX)
PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')
BASE="http://127.0.0.1:$PORT"
DATA="$WORK/data"
cd "$ROOT"
"$ZIG" build >/dev/null
export PATH="$ROOT/zig-out/bin:$PATH"
pass=0; fail=0
check() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
api() { local t=$1; shift; curl -sS -H "Authorization: Bearer $t" -H 'content-type: application/json' "$@"; }
cleanup() {
  # Bash runs EXIT traps in subshells too; only the main shell may clean up.
  [ "$BASHPID" = "$$" ] || return 0
  [ -n "${SERVER_PID:-}" ] && kill "$SERVER_PID" 2>/dev/null
  pkill -f "$DATA/" 2>/dev/null
  rm -rf "$WORK"
}
trap 'cleanup; exit 130' INT TERM

zigforge init --data-dir "$DATA" >/dev/null
zigforge user create --data-dir "$DATA" --login alice --admin --password adminpass >/dev/null
zigforge user create --data-dir "$DATA" --login dev --password devpass >/dev/null
zigforge worker create --data-dir "$DATA" --name atlas --model fake-deterministic --reasoning none >/dev/null
ADMIN=$(zigforge token create --data-dir "$DATA" --login alice --name r)
DEV=$(zigforge token create --data-dir "$DATA" --login dev --name r)

start_server() {
  local extra_env=${1:-}
  env $extra_env zigforge serve --data-dir "$DATA" --port "$PORT" --worker-runtime fake >"$WORK/server.log" 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 1 200); do curl -sf "$BASE/api/v1/version" >/dev/null && return 0; sleep 0.05; done
  return 1
}
stop_server() {
  kill "$SERVER_PID" 2>/dev/null; wait "$SERVER_PID" 2>/dev/null
  pkill -f "$DATA/" 2>/dev/null; sleep 0.2
}
start_server || { echo "server failed to start"; cat "$WORK/server.log"; exit 1; }

echo "== concurrent Git pushes"
api "$ADMIN" -X POST -d '{"name":"race","private":true}' "$BASE/api/v1/user/repos" >/dev/null
git -c http.extraHeader="Authorization: Bearer $ADMIN" clone -q "$BASE/alice/race.git" "$WORK/seed"
cd "$WORK/seed" || { echo "FAIL: cannot cd to $WORK/seed"; exit 1; }; git checkout -q -b main; git config user.name alice; git config user.email a@example.invalid
echo base > base.txt; git add base.txt; git commit -qm base
git -c http.extraHeader="Authorization: Bearer $ADMIN" push -q origin main
for n in 1 2; do
  git clone -q "$WORK/seed" "$WORK/p$n"
  cd "$WORK/p$n" || { echo "FAIL: cannot cd to $WORK/p$n"; exit 1; }
  # The local clone's origin is a path; pushes must go through the forge.
  git remote set-url origin "$BASE/alice/race.git"
  git config user.name alice; git config user.email a@example.invalid
  echo "$n" > "file$n.txt"; git add "file$n.txt"; git commit -qm "push $n"
  ( git -c http.extraHeader="Authorization: Bearer $ADMIN" push -q origin main >"$WORK/push$n.out" 2>&1; echo $? > "$WORK/push$n.code" ) &
  eval "push_pid$n=$!"
done
# Wait only for the pushes; a bare `wait` would also wait for the server.
wait "$push_pid1" "$push_pid2"
ok=$(cat "$WORK/push1.code" "$WORK/push2.code" | grep -c '^0$')
check "exactly one concurrent push won (winners=$ok)" 'test "$ok" = 1'
cd "$WORK/seed" || { echo "FAIL: cannot cd to $WORK/seed"; exit 1; }; git -c http.extraHeader="Authorization: Bearer $ADMIN" fetch -q origin
check "bare repository is intact after the race" 'git --git-dir="$(ls -d "$DATA"/repos/*.git | head -1)" fsck --no-dangling >/dev/null 2>&1'

echo "== provider crash and supervised restart"
PROVIDER_PID=$(pgrep -P "$SERVER_PID" -f zigforge-issues | head -1)
[ -n "$PROVIDER_PID" ] && kill -9 "$PROVIDER_PID" && sleep 0.2
FIRST=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $ADMIN" "$BASE/api/v1/repos/alice/race/issues")
SECOND=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $ADMIN" "$BASE/api/v1/repos/alice/race/issues")
check "first call after provider crash fails explicitly ($FIRST)" 'test "$FIRST" = 503'
check "provider restarts on the next call ($SECOND)" 'test "$SECOND" = 200'

echo "== interrupted worker publication with lost response"
stop_server
start_server "ZIGFORGE_TEST_FAULTS=1 ZIGFORGE_FAULT_AFTER_PR_CREATE=1"
api "$ADMIN" -X POST -d '{"title":"Crash recovery","body":"small change","assignees":["atlas"]}' "$BASE/api/v1/repos/alice/race/issues" >/dev/null
for _ in $(seq 1 200); do
  N=$(api "$ADMIN" "$BASE/api/v1/repos/alice/race/pulls" | python3 -c 'import sys,json;print(len(json.load(sys.stdin)))')
  [ "$N" -ge 1 ] && break; sleep 0.1
done
check "pull request was created before the simulated crash" 'test "$N" -ge 1'
stop_server
start_server
sleep 1
N2=$(api "$ADMIN" "$BASE/api/v1/repos/alice/race/pulls" | python3 -c 'import sys,json;print(len(json.load(sys.stdin)))')
check "no duplicate pull request after restart (count=$N2)" 'test "$N2" = 1'
STATE=$(api "$ADMIN" "$BASE/api/zigforge/v1/assignments" | python3 -c 'import sys,json;print(json.load(sys.stdin)[0]["state"])')
check "reconciliation attached the assignment to the existing PR (state=$STATE)" 'test "$STATE" = waiting_review'

echo "== unauthorized API access"
ANON=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/v1/repos/alice/race/issues")
check "anonymous access to a private repo does not enumerate it ($ANON)" 'test "$ANON" = 404 || test "$ANON" = 401'
OTHER=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $DEV" "$BASE/api/v1/repos/alice/race/issues")
check "non-owner cannot read a private repository ($OTHER)" 'test "$OTHER" = 404'
FORBID=$(api "$DEV" -X POST -d '{"assignees":["atlas"]}' "$BASE/api/v1/repos/alice/race/issues/1/assignees" -o /dev/null -w '%{http_code}')
check "non-owner cannot mutate issues ($FORBID)" 'test "$FORBID" = 404'

echo "== PR provider outage does not disable issues or Git"
PRP=$(pgrep -P "$SERVER_PID" -f zigforge-pullrequests | head -1)
check "PR provider is a separate child process" 'test -n "$PRP"'
[ -n "$PRP" ] && kill -9 "$PRP" && sleep 0.2
PR_503=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $ADMIN" "$BASE/api/v1/repos/alice/race/pulls")
ISSUE_OK=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $ADMIN" "$BASE/api/v1/repos/alice/race/issues")
GIT_STILL=$(git -c http.extraHeader="Authorization: Bearer $ADMIN" ls-remote "$BASE/alice/race.git" refs/heads/main | wc -l)
PR_RESTART=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $ADMIN" "$BASE/api/v1/repos/alice/race/pulls")
check "PR endpoint fails explicitly during outage ($PR_503)" 'test "$PR_503" = 503'
check "issue domain stays available ($ISSUE_OK)" 'test "$ISSUE_OK" = 200'
check "Git transport stays available" 'test "$GIT_STILL" -ge 1'
check "PR provider restarts on the next call ($PR_RESTART)" 'test "$PR_RESTART" = 200'

if [ "$fail" -ne 0 ]; then
  echo "--- server log tail"
  tail -30 "$WORK/server.log" 2>/dev/null
fi
echo
echo "resilience: $pass passed, $fail failed"
cleanup
trap - INT TERM
[ "$fail" -eq 0 ]
