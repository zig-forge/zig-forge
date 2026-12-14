#!/usr/bin/env bash
# Live (authorized, free-capacity) OpenCode/SubQ assignment through ZigForge.
# Creates a disposable host instance, seeds a repo, assigns an issue to a
# worker and waits for the worker's PR. Prints state transitions.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$ROOT/zig-out/bin:$PATH"
D="${ZF_LIVE_DATA:-$ROOT/var/live}"
PORT="${ZF_LIVE_PORT:-18170}"
BASE="http://127.0.0.1:$PORT"
cd "$ROOT"
"$ROOT/.zig/zig-x86_64-linux-0.17.1/zig" build >/dev/null

if [ ! -f "$D/kernel.sqlite" ]; then
  rm -rf "$D"
  zigforge init --data-dir "$D" >/dev/null
  zigforge user create --data-dir "$D" --login admin --admin --password adminpass >/dev/null
  zigforge worker create --data-dir "$D" --name atlas --model opencode/subq-savant-1.4-free --reasoning default --role "Backend Developer" >/dev/null
  zigforge repo create --data-dir "$D" --owner admin --name selfdev --public >/dev/null
fi
TOKEN=$(zigforge token create --data-dir "$D" --login admin --name live 2>/dev/null)
ADMIN_TOKEN=$TOKEN
export ADMIN_TOKEN

if ! curl -sf "$BASE/api/v1/version" >/dev/null 2>&1; then
  ZIGFORGE_ALLOW_LIVE_OPENCODE=1 setsid nohup zigforge serve --data-dir "$D" --port "$PORT" --worker-runtime opencode >"$D/server.log" 2>&1 </dev/null &
  for _ in $(seq 1 100); do curl -sf "$BASE/api/v1/version" >/dev/null && break; sleep 0.1; done
fi

api() { curl -sS -H "Authorization: Bearer $ADMIN_TOKEN" -H 'content-type: application/json' "$@"; }

# Seed the repository once.
if [ -z "$(git --git-dir="$(ls -d "$D"/repos/*.git | head -1)" for-each-ref refs/heads/main 2>/dev/null)" ]; then
  git -c http.extraHeader="Authorization: Bearer $ADMIN_TOKEN" clone -q "$BASE/admin/selfdev.git" "$D/seed"
  cd "$D/seed"
  git checkout -q -b main
  git config user.name admin; git config user.email admin@zigforge.local
  mkdir -p src
  cat > src/math.zig <<'Z'
pub fn add(a: i32, b: i32) i32 {
    return a + b;
}
Z
  cat > test.sh <<'T'
#!/bin/sh
set -e
grep -q "pub fn sub" src/math.zig
T
  chmod +x test.sh
  git add -A && git commit -qm "seed math module"
  git -c http.extraHeader="Authorization: Bearer $ADMIN_TOKEN" push -q origin main
  cd "$ROOT"
fi

ISSUE=$(api -X POST -d '{"title":"Add a subtract function","body":"Add `pub fn sub(a: i32, b: i32) i32` to src/math.zig returning a - b. Keep the existing style. Do not modify test.sh.","assignees":["atlas"]}' "$BASE/api/v1/repos/admin/selfdev/issues")
NUM=$(printf '%s' "$ISSUE" | python3 -c 'import sys,json;print(json.load(sys.stdin)["number"])' 2>/dev/null)
echo "issue #$NUM assigned to atlas"

last=""
for i in $(seq 1 240); do
  A=$(api "$BASE/api/zigforge/v1/assignments")
  line=$(printf '%s' "$A" | python3 -c 'import sys,json; a=json.load(sys.stdin); x=a[-1] if a else {}; print(x.get("state",""), x.get("pr_number"), x.get("reason") or "")' 2>/dev/null)
  if [ "$line" != "$last" ]; then echo "[$i] $line"; last=$line; fi
  state=$(printf '%s' "$line" | awk '{print $1}')
  case "$state" in
    waiting_review|blocked|failed|cancelled) break ;;
  esac
  sleep 2
done
api "$BASE/api/v1/repos/admin/selfdev/pulls" | python3 -c 'import sys,json; [print("PR",p["number"],p["head_ref"],p["head_sha"][:12]) for p in json.load(sys.stdin)]' 2>/dev/null
echo "server log: $D/server.log"
