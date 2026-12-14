#!/usr/bin/env bash
# Live self-development issue on the disposable host instance (var/live):
# a real OpenCode/SubQ worker implements a genuine ZigForge change, a human
# requests changes, the worker resumes the same session/PR, then a human merges.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$ROOT/zig-out/bin:$PATH"
D="${ZF_LIVE_DATA:-$ROOT/var/live}"
PORT="${ZF_LIVE_PORT:-18170}"
BASE="http://127.0.0.1:$PORT"
ZIG="$ROOT/.zig/zig-x86_64-linux-0.17.1/zig"
TOKEN=$(zigforge token create --data-dir "$D" --login admin --name selfdev 2>/dev/null)
api() { curl -sS -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' "$@"; }

curl -sf "$BASE/api/v1/version" >/dev/null || { echo "live instance not running on $PORT"; exit 1; }

echo "== create development repository from the current implementation"
api -X POST -d '{"name":"zigforge-dev","private":true}' "$BASE/api/v1/user/repos" >/dev/null
if ! git -c http.extraHeader="Authorization: Bearer $TOKEN" ls-remote "$BASE/admin/zigforge-dev.git" refs/heads/main | grep -q .; then
  cd "$ROOT"
  git -c http.extraHeader="Authorization: Bearer $TOKEN" push -q "$BASE/admin/zigforge-dev.git" main
  rm -rf "$D/devseed"
  git -c http.extraHeader="Authorization: Bearer $TOKEN" clone -q "$BASE/admin/zigforge-dev.git" "$D/devseed"
  cd "$D/devseed"
  git config user.name admin; git config user.email admin@zigforge.local
  cat > test.sh <<T
#!/bin/sh
set -e
$ZIG test src/kernel/manifest.zig
T
  chmod +x test.sh
  git add test.sh && git commit -qm "add focused manifest test command"
  git -c http.extraHeader="Authorization: Bearer $TOKEN" push -q origin main
fi
cd "$ROOT"

echo "== create a genuine, bounded development issue"
ISSUE=$(api -X POST -d '{"title":"Reject duplicate capabilities in component manifests","body":"In `src/kernel/manifest.zig`, `Manifest.validate` accepts a manifest whose `provides` list contains the same capability twice. That is ambiguous for binding and negotiation.\n\nRequired change (only this file):\n- In `validate`, reject duplicate capability names in `provides` with `error.DuplicateCapability`.\n- Extend the existing `test \"manifest validation rejects unsafe input\"` with a case asserting that error for a manifest listing `{\"capability\":\"workitems\",\"major\":1}` twice.\n- Keep all existing checks passing. Do not modify `test.sh` or any other file.","assignees":["atlas"]}' "$BASE/api/v1/repos/admin/zigforge-dev/issues")
ISSUE_NUM=$(printf '%s' "$ISSUE" | python3 -c 'import sys,json;print(json.load(sys.stdin)["number"])')
echo "issue #$ISSUE_NUM assigned to atlas"

wait_state() { # $1 = python predicate over assignment x, $2 = description
  local last=""
  for i in $(seq 1 300); do
    local A line
    A=$(api "$BASE/api/zigforge/v1/assignments")
    line=$(printf '%s' "$A" | python3 -c 'import sys,json;a=[x for x in json.load(sys.stdin) if x["issue_number"]=='"$ISSUE_NUM"'];x=a[-1] if a else {};print(x.get("state",""),x.get("review_round",0),x.get("last_published_sha") or "",x.get("pr_number") or "",x.get("reason") or "")' 2>/dev/null)
    if [ "$line" != "$last" ]; then echo "[$i] $line"; last=$line; fi
    read -r st rr hd pr reason <<< "$line" || true
    if ZF_STATE="${st:-}" ZF_RR="${rr:-0}" ZF_HEAD="${hd:-}" ZF_PR="${pr:-}" python3 -c "import os,sys; state=os.environ['ZF_STATE']; review_round=int(os.environ['ZF_RR']); head=os.environ['ZF_HEAD']; pr=os.environ['ZF_PR']; sys.exit(0 if ($1) else 1)" 2>/dev/null; then return 0; fi
    case "${st:-}" in blocked|failed|cancelled) echo "worker stopped: ${st:-}"; return 1;; esac
    sleep 2
  done
  echo "timeout waiting for $2"; return 1
}

wait_state 'state=="waiting_review" and pr!=""' "initial PR" || exit 1
PR=$(api "$BASE/api/zigforge/v1/assignments" | python3 -c 'import sys,json;a=[x for x in json.load(sys.stdin) if x["issue_number"]=='"$ISSUE_NUM"'];print(a[-1]["pr_number"])')
HEAD1=$(api "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR" | python3 -c 'import sys,json;print(json.load(sys.stdin)["head_sha"])')
echo "PR #$PR head ${HEAD1:0:12}"
api "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR/diff" | head -30

echo "== human requests changes"
api -X POST -d '{"state":"changes_requested","body":"Please also add a short comment above the duplicate check explaining why ambiguity matters.","path":"src/kernel/manifest.zig","line":1}' "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR/reviews" >/dev/null
wait_state "state==\"waiting_review\" and review_round>=1 and head!=\"$HEAD1\"" "review resume" || exit 1
HEAD2=$(api "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR" | python3 -c 'import sys,json;print(json.load(sys.stdin)["head_sha"])')
echo "same PR updated: ${HEAD1:0:12} -> ${HEAD2:0:12}"
api "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR/diff" | head -40

echo "== human approves and merges"
api -X POST -d '{"state":"approved","body":"Approved"}' "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR/reviews" >/dev/null
api -X POST -d '{}' "$BASE/api/v1/repos/admin/zigforge-dev/pulls/$PR/merge" | python3 -c 'import sys,json;d=json.load(sys.stdin);print("merged:",d.get("state"),(d.get("merge_sha") or "")[:12])'
