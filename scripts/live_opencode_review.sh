#!/usr/bin/env bash
# Review round for the live OpenCode assignment: request changes, wait for the
# worker to resume the same session and update the same PR, then approve and
# merge as the human.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$ROOT/zig-out/bin:$PATH"
D="${ZF_LIVE_DATA:-$ROOT/var/live}"
PORT="${ZF_LIVE_PORT:-18170}"
BASE="http://127.0.0.1:$PORT"
TOKEN=$(zigforge token create --data-dir "$D" --login admin --name review 2>/dev/null)
api() { curl -sS -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' "$@"; }
asg() { api "$BASE/api/zigforge/v1/assignments"; }

PR=$(asg | python3 -c 'import sys,json;a=json.load(sys.stdin);print(a[-1].get("pr_number"))')
[ -n "$PR" ] && [ "$PR" != "None" ] || { echo "no PR yet"; exit 1; }
HEAD1=$(api "$BASE/api/v1/repos/admin/selfdev/pulls/$PR" | python3 -c 'import sys,json;print(json.load(sys.stdin)["head_sha"])')
echo "PR #$PR head ${HEAD1:0:12}"

api -X POST -d '{"state":"changes_requested","body":"Please also add a short doc comment above `sub` explaining the parameters.","path":"src/math.zig","line":1}' \
  "$BASE/api/v1/repos/admin/selfdev/pulls/$PR/reviews" >/dev/null
echo "changes requested"

last=""
for i in $(seq 1 240); do
  A=$(asg | python3 -c 'import sys,json;a=json.load(sys.stdin);x=a[-1];print(x["state"],x["review_round"],x["last_published_sha"])')
  if [ "$A" != "$last" ]; then echo "[$i] $A"; last=$A; fi
  set -- $A
  if [ "$1" = "waiting_review" ] && [ "$2" -ge 1 ] && [ "$3" != "$HEAD1" ]; then break; fi
  case "$1" in blocked|failed|cancelled) echo "worker did not resume"; exit 1;; esac
  sleep 2
done
HEAD2=$(api "$BASE/api/v1/repos/admin/selfdev/pulls/$PR" | python3 -c 'import sys,json;print(json.load(sys.stdin)["head_sha"])')
echo "same PR updated: ${HEAD1:0:12} -> ${HEAD2:0:12}"
api -X POST -d '{"state":"approved","body":"Approved after the review round"}' "$BASE/api/v1/repos/admin/selfdev/pulls/$PR/reviews" >/dev/null
api -X POST -d '{}' "$BASE/api/v1/repos/admin/selfdev/pulls/$PR/merge" | python3 -c 'import sys,json;d=json.load(sys.stdin);print("merged:",d.get("state"),(d.get("merge_sha") or "")[:12])'
