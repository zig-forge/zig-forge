#!/usr/bin/env bash
# Release and operations helper for the ZigForge instances.
#
#   ./scripts/release.sh build-image [COMMIT] [TAG]
#   ./scripts/release.sh deploy-staging TAG
#   ./scripts/release.sh smoke [PORT]
#   ./scripts/release.sh backup
#   ./scripts/release.sh promote TAG --yes
#   ./scripts/release.sh rollback --yes
#
# Usable independently of ZigForge itself (plain shell + Podman + Git).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
ZIG="$ROOT/.zig/zig-x86_64-linux-0.17.1/zig"
IMAGE_REPO="${ZF_IMAGE_REPO:-localhost/zigforge}"
STABLE_DATA="${ZF_STABLE_DATA:-$ROOT/var/instance}"
STAGING_DATA="${ZF_STAGING_DATA:-$ROOT/var/staging}"
BACKUPS="${ZF_BACKUPS:-$ROOT/var/backups}"
STABLE_TAG_FILE="$ROOT/var/stable-tag.txt"
STAGING_PORT="${ZF_STAGING_PORT:-7879}"
STABLE_PORT="${ZF_STABLE_PORT:-7878}"
cmd=${1:-}
shift || true

backup() {
  mkdir -p "$BACKUPS"
  local stamp dir
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  dir="$BACKUPS/$stamp"
  mkdir -p "$dir"
  # Consistent SQLite copies (WAL-safe) with the Python backup API.
  python3 - "$STABLE_DATA" "$dir" <<'PY'
import os, sqlite3, sys
src, dst = sys.argv[1], sys.argv[2]
for root, _, files in os.walk(src):
    for f in files:
        if f.endswith(".sqlite"):
            s = os.path.join(root, f)
            rel = os.path.relpath(s, src)
            d = os.path.join(dst, "db", rel)
            os.makedirs(os.path.dirname(d), exist_ok=True)
            src_db, dst_db = sqlite3.connect(s), sqlite3.connect(d)
            with dst_db:
                src_db.backup(dst_db)
            src_db.close(); dst_db.close()
PY
  # Git repositories as self-contained bundles.
  mkdir -p "$dir/repos"
  for repo in "$STABLE_DATA"/repos/*.git; do
    [ -d "$repo" ] || continue
    if [ -z "$(git --git-dir="$repo" for-each-ref)" ]; then
      echo "skip empty repository $(basename "$repo")" >&2
      continue
    fi
    git --git-dir="$repo" bundle create "$dir/repos/$(basename "$repo").bundle" --all
  done
  cp "$STABLE_DATA/kernel.sqlite" "$dir/" 2>/dev/null || true
  echo "backup: $dir"
  echo "$dir" > "$ROOT/var/last-backup.txt"
}

build_image() {
  local commit=${1:-HEAD} tag=${2:-}
  local work="$ROOT/.build/release-$commit"
  rm -rf "$work"; mkdir -p "$work"
  git -C "$ROOT" archive "$commit" | tar -x -C "$work"
  ln -sfn "$ROOT/.zig" "$work/.zig"
  ( cd "$work" && ./build.sh build >/dev/null && ./build.sh image >/dev/null )
  [ -n "$tag" ] || tag=$(git -C "$ROOT" rev-parse --short "$commit")
  podman tag localhost/zigforge:dev "$IMAGE_REPO:$tag"
  echo "image: $IMAGE_REPO:$tag (commit $(git -C "$ROOT" rev-parse --short "$commit"))"
}

deploy_staging() {
  local tag=${1:?tag required}
  mkdir -p "$STAGING_DATA"
  podman rm -f zigforge-staging >/dev/null 2>&1 || true
  podman run -d --userns keep-id --user "$(id -u):$(id -g)" --name zigforge-staging -p "127.0.0.1:$STAGING_PORT:8080" \
    -v "$STAGING_DATA:/var/lib/zigforge" "$IMAGE_REPO:$tag" >/dev/null
  echo "staging: $IMAGE_REPO:$tag on 127.0.0.1:$STAGING_PORT"
}

smoke() {
  local port=${1:-$STAGING_PORT}
  for _ in $(seq 1 100); do
    curl -sf "http://127.0.0.1:$port/api/v1/version" >/dev/null 2>&1 && break
    sleep 0.1
  done
  curl -sf "http://127.0.0.1:$port/api/v1/version" | grep -q '"name":"Zig Forge"'
  [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/login")" = 200 ]
  echo "smoke: PASS (port $port)"
}

promote() {
  local tag=${1:?tag required}
  [ "${2:-}" = "--yes" ] || { echo "promotion requires explicit --yes" >&2; exit 2; }
  backup
  local previous=""
  [ -f "$STABLE_TAG_FILE" ] && previous=$(cat "$STABLE_TAG_FILE")
  echo "${previous:-none}" > "$ROOT/var/stable-previous-tag.txt"
  podman rm -f zigforge-stable >/dev/null 2>&1 || true
  podman run -d --userns keep-id --user "$(id -u):$(id -g)" --name zigforge-stable -p "0.0.0.0:$STABLE_PORT:8080" \
    -v "$STABLE_DATA:/var/lib/zigforge" "$IMAGE_REPO:$tag" >/dev/null
  if ! smoke "$STABLE_PORT"; then
    echo "promotion smoke test failed; rolling back" >&2
    rollback --yes
    exit 1
  fi
  echo "$tag" > "$STABLE_TAG_FILE"
  echo "promoted: $tag"
}

rollback() {
  [ "${1:-}" = "--yes" ] || { echo "rollback requires explicit --yes" >&2; exit 2; }
  local previous
  previous=$(cat "$ROOT/var/stable-previous-tag.txt" 2>/dev/null || true)
  [ -n "$previous" ] && [ "$previous" != "none" ] || { echo "no previous tag recorded" >&2; exit 1; }
  podman rm -f zigforge-stable >/dev/null 2>&1 || true
  podman run -d --userns keep-id --user "$(id -u):$(id -g)" --name zigforge-stable -p "0.0.0.0:$STABLE_PORT:8080" \
    -v "$STABLE_DATA:/var/lib/zigforge" "$IMAGE_REPO:$previous" >/dev/null
  echo "$previous" > "$STABLE_TAG_FILE"
  smoke "$STABLE_PORT"
  echo "rolled back to $previous (database recovery: restore a backup from $BACKUPS if the schema changed)"
}

case "$cmd" in
  build-image) build_image "$@" ;;
  deploy-staging) deploy_staging "$@" ;;
  smoke) smoke "$@" ;;
  backup) backup ;;
  promote) promote "$@" ;;
  rollback) rollback "$@" ;;
  *) echo "usage: $0 {build-image|deploy-staging|smoke|backup|promote|rollback}" >&2; exit 64 ;;
esac
