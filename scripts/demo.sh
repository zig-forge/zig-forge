#!/usr/bin/env bash
# Reproducible end-to-end demo for the Zig Forge feasibility slice.
# Creates temporary data roots, real Git repositories and a real provider
# process pair. Prints evidence; exits non-zero on the first failed assertion.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
ZIG="$ROOT/.zig/zig-x86_64-linux-0.17.1/zig"
WORK="${ZF_DEMO_DIR:-/tmp/opencode/zf-demo}"
PORT="${ZF_DEMO_PORT:-$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')}"
BASE="http://127.0.0.1:$PORT"

rm -rf "$WORK"
mkdir -p "$WORK"
cd "$ROOT"
echo "== build"
"$ZIG" build
export PATH="$ROOT/zig-out/bin:$PATH"

DATA="$WORK/data"
echo "== bootstrap"
zigforge init --data-dir "$DATA"
zigforge user create --data-dir "$DATA" --login alice --admin --password adminpass
zigforge user create --data-dir "$DATA" --login bob --password bobpass
ADMIN_TOKEN=$(zigforge token create --data-dir "$DATA" --login alice --name demo)
BOB_TOKEN=$(zigforge token create --data-dir "$DATA" --login bob --name demo)
zigforge worker create --data-dir "$DATA" --name atlas --model fake-deterministic --reasoning none --role "Senior Developer"

echo "== start kernel (providers are separate child processes)"
zigforge serve --data-dir "$DATA" --port "$PORT" --worker-runtime fake >"$WORK/server.log" 2>&1 &
SERVER_PID=$!
cleanup() {
  kill "$SERVER_PID" 2>/dev/null || true
  # Providers may be reparented once the kernel exits; match this run's
  # data-root path instead of the process tree.
  pkill -f "$DATA/" 2>/dev/null || true
}
trap cleanup EXIT
for _ in $(seq 1 200); do curl -sf "$BASE/api/v1/version" >/dev/null 2>&1 && break; sleep 0.05; done
curl -sf "$BASE/api/v1/version" >/dev/null || { echo "server did not start"; cat "$WORK/server.log"; exit 1; }

api() { local token=$1; shift; curl -sS -H "Authorization: Bearer $token" -H 'content-type: application/json' "$@"; }

echo "== create private repository via API"
api "$ADMIN_TOKEN" -X POST -d '{"name":"demo","private":true}' "$BASE/api/v1/user/repos" >/dev/null

echo "== real git clone / seed / push"
git -c http.extraHeader="Authorization: Bearer $ADMIN_TOKEN" clone -q "$BASE/alice/demo.git" "$WORK/client"
cd "$WORK/client"
git checkout -q -b main
git config user.name alice
git config user.email alice@example.invalid
printf 'hello\n' > README.md
cat > test.sh <<'TEST'
#!/bin/sh
set -e
test -f greeting.txt
grep -q "hello from atlas" greeting.txt
TEST
chmod +x test.sh
git add README.md test.sh
git commit -qm "seed repository"
git -c http.extraHeader="Authorization: Bearer $ADMIN_TOKEN" push -q origin main
echo "clone of main: $(git rev-parse --short HEAD)"

echo "== unauthorized read and push are denied"
if git -c http.extraHeader="Authorization: Bearer $BOB_TOKEN" clone -q "$BASE/alice/demo.git" "$WORK/bob-clone" 2>"$WORK/bob-clone.err"; then
  echo "FAIL: bob could clone a private repository"; exit 1
else
  echo "PASS: bob cannot read private repository"
fi
git clone -q "$WORK/client" "$WORK/bob-client"
cd "$WORK/bob-client"
git remote set-url origin "$BASE/alice/demo.git"
git config user.name bob
git config user.email bob@example.invalid
echo nope > nope.txt
git add nope.txt
git commit -qm "bob attempts push"
if git -c http.extraHeader="Authorization: Bearer $BOB_TOKEN" push -q origin main 2>"$WORK/bob-push.err"; then
  echo "FAIL: bob push succeeded"; exit 1
else
  echo "PASS: bob push denied"
fi

echo "== native issue assigned to virtual worker atlas"
ISSUE=$(api "$ADMIN_TOKEN" -X POST -d '{"title":"Add greeting file","body":"FAKE_FILE:greeting.txt\nFAKE_CONTENT:hello from atlas\n","assignees":["atlas"]}' "$BASE/api/v1/repos/alice/demo/issues")
ISSUE_NUMBER=$(printf '%s' "$ISSUE" | python3 -c 'import sys,json;print(json.load(sys.stdin)["number"])')
echo "issue #$ISSUE_NUMBER created"

wait_assignment() { # $1 = python expression evaluated over the first assignment
  local expr=$1
  for _ in $(seq 1 400); do
    local body
    body=$(api "$ADMIN_TOKEN" "$BASE/api/zigforge/v1/assignments")
    if printf '%s' "$body" | python3 -c "import sys,json; A=json.load(sys.stdin); sys.exit(0 if A and ($expr) else 1)"; then
      printf '%s' "$body" > "$WORK/assignment.json"
      return 0
    fi
    sleep 0.1
  done
  echo "FAIL: assignment condition not reached: $expr"
  cat "$WORK/server.log" | tail -40
  return 1
}

wait_assignment 'A[0]["state"]=="waiting_review" and A[0]["pr_number"] is not None'
PR_NUMBER=$(python3 -c 'import json;print(json.load(open("'"$WORK"'/assignment.json"))[0]["pr_number"])')
HEAD1=$(python3 -c 'import json;print(json.load(open("'"$WORK"'/assignment.json"))[0]["last_published_sha"])')
echo "PASS: worker opened PR #$PR_NUMBER (head ${HEAD1:0:12})"

echo "== human requests changes with inline feedback"
api "$ADMIN_TOKEN" -X POST -d '{"state":"changes_requested","body":"Please record the review round in the notes","path":"worker-notes/issue-'"$ISSUE_NUMBER"'.md","line":1}' "$BASE/api/v1/repos/alice/demo/pulls/$PR_NUMBER/reviews" >/dev/null

wait_assignment "A[0][\"state\"]==\"waiting_review\" and A[0][\"review_round\"]>=1 and A[0][\"last_published_sha\"]!=\"$HEAD1\""
HEAD2=$(python3 -c 'import json;print(json.load(open("'"$WORK"'/assignment.json"))[0]["last_published_sha"])')
echo "PASS: same PR updated by worker (new head ${HEAD2:0:12})"

echo "== human approves and merges; worker cannot merge"
PR_JSON=$(api "$ADMIN_TOKEN" "$BASE/api/v1/repos/alice/demo/pulls/$PR_NUMBER")
PR_HEAD=$(printf '%s' "$PR_JSON" | python3 -c 'import sys,json;print(json.load(sys.stdin)["head_sha"])')
api "$ADMIN_TOKEN" -X POST -d '{"state":"approved","body":"Approved after review"}' "$BASE/api/v1/repos/alice/demo/pulls/$PR_NUMBER/reviews" >/dev/null
MERGE=$(api "$ADMIN_TOKEN" -X POST -d '{}' "$BASE/api/v1/repos/alice/demo/pulls/$PR_NUMBER/merge")
printf '%s' "$MERGE" | python3 -c 'import sys,json; d=json.load(sys.stdin); assert d["state"]=="merged", d; print("PASS: merged", d["merge_sha"][:12])'

# The worker principal has no merge authority at the API layer.
if WORKER_TOKEN=$(zigforge token create --data-dir "$DATA" --login atlas --name demo 2>/dev/null); then
  if api "$WORKER_TOKEN" -X POST -d '{}' "$BASE/api/v1/repos/alice/demo/pulls/$PR_NUMBER/merge" 2>/dev/null | grep -q '"state"'; then
    echo "FAIL: worker merge unexpectedly succeeded"; exit 1
  else
    echo "PASS: worker merge denied"
  fi
fi

echo "== verify actual Git content and issue completion"
cd "$WORK/client"
git -c http.extraHeader="Authorization: Bearer $ADMIN_TOKEN" fetch -q origin
git show origin/main:greeting.txt
test "$(git show origin/main:greeting.txt)" = "hello from atlas"
ISSUE_AFTER=$(api "$ADMIN_TOKEN" "$BASE/api/v1/repos/alice/demo/issues/$ISSUE_NUMBER")
printf '%s' "$ISSUE_AFTER" | python3 -c 'import sys,json; d=json.load(sys.stdin); assert d["state"]=="closed", d["state"]; print("PASS: issue closed after merge")'
wait_assignment 'A[0]["state"]=="completed"'

echo "== replace the issue provider without rebuilding the kernel"
ISSUE2=$(api "$ADMIN_TOKEN" -X POST -d '{"title":"Keep me across provider switch","body":"AC: survives export/import","assignees":["alice"]}' "$BASE/api/v1/repos/alice/demo/issues")
ISSUE2_NUMBER=$(printf '%s' "$ISSUE2" | python3 -c 'import sys,json;print(json.load(sys.stdin)["number"])')
api "$ADMIN_TOKEN" -X POST -d '{"body":"comment before switch"}' "$BASE/api/v1/repos/alice/demo/issues/$ISSUE2_NUMBER/comments" >/dev/null
EXPORT=$(api "$ADMIN_TOKEN" "$BASE/api/zigforge/v1/repos/alice/demo/providers/workitems/export")
printf '%s' "$EXPORT" > "$WORK/export.json"
KERNEL_DIGEST_BEFORE=$(sha256sum "$ROOT/zig-out/bin/zigforge" | cut -d' ' -f1)

api "$ADMIN_TOKEN" -X POST -d '{"provider":"example.issues-alt"}' "$BASE/api/zigforge/v1/repos/alice/demo/providers/workitems/bind" >/dev/null
api "$ADMIN_TOKEN" -X POST --data-binary @<(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps({"document":d}))' "$WORK/export.json") "$BASE/api/zigforge/v1/repos/alice/demo/providers/workitems/import" >/dev/null

AFTER=$(api "$ADMIN_TOKEN" "$BASE/api/v1/repos/alice/demo/issues/$ISSUE2_NUMBER")
printf '%s' "$AFTER" | python3 -c 'import sys,json; d=json.load(sys.stdin); assert d["title"]=="Keep me across provider switch", d; assert d["assignee_ids"], d; print("PASS: same number/URL, title and assignee after switch")'
COMMENTS=$(api "$ADMIN_TOKEN" "$BASE/api/v1/repos/alice/demo/issues/$ISSUE2_NUMBER/comments")
printf '%s' "$COMMENTS" | python3 -c 'import sys,json; d=json.load(sys.stdin); assert any(c["body"]=="comment before switch" for c in d), d; print("PASS: comment preserved across switch")'
KERNEL_DIGEST_AFTER=$(sha256sum "$ROOT/zig-out/bin/zigforge" | cut -d' ' -f1)
test "$KERNEL_DIGEST_BEFORE" = "$KERNEL_DIGEST_AFTER"
echo "PASS: kernel binary digest unchanged ($KERNEL_DIGEST_AFTER)"

echo "== provider outage does not break Git; affected issue endpoint fails explicitly"
api "$ADMIN_TOKEN" -X POST -d '{"provider":"missing.provider"}' "$BASE/api/zigforge/v1/repos/alice/demo/providers/workitems/bind" >/dev/null
CODE=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $ADMIN_TOKEN" "$BASE/api/v1/repos/alice/demo/issues/$ISSUE2_NUMBER")
echo "issue endpoint status during outage: $CODE"
test "$CODE" = "503"
echo "PASS: affected issue endpoint fails explicitly with 503"
GIT_OK=$(git -c http.extraHeader="Authorization: Bearer $ADMIN_TOKEN" ls-remote "$BASE/alice/demo.git" refs/heads/main | wc -l)
test "$GIT_OK" -ge 1
echo "PASS: git fetch still works during issue-provider outage"
api "$ADMIN_TOKEN" -X POST -d '{"provider":"example.issues-alt"}' "$BASE/api/zigforge/v1/repos/alice/demo/providers/workitems/bind" >/dev/null

echo
echo "DEMO PASSED"
echo "data root: $DATA"
echo "server log: $WORK/server.log"
