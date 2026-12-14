#!/usr/bin/env bash
# Continue the live self-development issue on admin/zigforge-dev: wait for the
# worker PR, request changes, wait for the resumed session to update it, merge.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$ROOT/zig-out/bin:$PATH"
D="${ZF_LIVE_DATA:-$ROOT/var/live}"
BASE="http://127.0.0.1:${ZF_LIVE_PORT:-18170}"
TOKEN=$(zigforge token create --data-dir "$D" --login admin --name cont 2>/dev/null)
api() { curl -sS -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' "$@"; }
REPO_ID=$(api "$BASE/api/v1/repos/admin/zigforge-dev" | python3 -c 'import sys,json;print(json.load(sys.stdin)["id"])')

asg_line() {
  api "$BASE/api/zigforge/v1/assignments" | ZF_REPO="$REPO_ID" python3 -c 'import sys,json,os
a=[x for x in json.load(sys.stdin) if x["repo_id"]==os.environ["ZF_REPO"] and x["issue_number"]==1]
x=a[-1] if a else {}
print(x.get("state",""),x.get("review_round",0),x.get("last_published_sha") or "",x.get("pr_number") or "",x.get("reason") or "")'
}

wait_for() { # $1 predicate, $2 description
  local last="" st rr hd pr reason
  for i in $(seq 1 300); do
    local line; line=$(asg_line)
    [ "$line" != "$last" ] && { echo "[$i] $line"; last=$line; }
    read -r st rr hd pr reason <<< "$line" || true
    if ZF_STATE="${st:-}" ZF_RR="${rr:-0}" ZF_HEAD="${hd:-}" ZF_PR="${pr:-}" python3 -c "import os,sys; state=os.environ['ZF_STATE']; review_round=int(os.environ['ZF_RR']); head=os.environ['ZF_HEAD']; pr=os.environ['ZF_PR']; sys.exit(0 if ($1) else 1)" 2>/dev/null; then return 0; fi
    case "${st:-}" in blocked|failed|cancelled) echo "worker stopped: $st $reason"; return 1;; esac
    sleep 2
  done
  echo "timeout: $2"; return 1
}

wait_for 'state=="waiting_review" and pr!=""' "initial PR" || exit 1
PR=$(asg_line | awk '{print $4}')
HEAD1=$(api "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR" | python3 -c 'import sys,json;print(json.load(sys.stdin)["head_sha"])')
echo "PR #$PR head ${HEAD1:0:12}"
api "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR/diff" | head -30

echo "== request changes"
api -X POST -d '{"state":"changes_requested","body":"Please add a short comment above the duplicate check explaining why ambiguity matters.","path":"src/kernel/manifest.zig","line":1}' "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR/reviews" >/dev/null
wait_for "state==\"waiting_review\" and review_round>=1 and head!=\"$HEAD1\"" "review resume" || exit 1
HEAD2=$(api "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR" | python3 -c 'import sys,json;print(json.load(sys.stdin)["head_sha"])')
echo "same PR updated: ${HEAD1:0:12} -> ${HEAD2:0:12}"
api "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR/diff" | head -40

echo "== approve and merge"
api -X POST -d '{"state":"approved","body":"Approved"}' "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR/reviews" >/dev/null
api -X POST -d '{}' "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR/merge" | python3 -c 'import sys,json;d=json.load(sys.stdin);print("merged:",d.get("state"),(d.get("merge_sha") or "")[:12])'
