#!/usr/bin/env bash
# Reproducible worker execution image for self-development.
#
# Contains the pinned Zig toolchain, Git, SQLite runtime and the pinned Codex
# CLI. Built from local artifacts only (no network pull); the base image
# supplies Git/SQLite/bash. Credentials are NOT baked in: model auth is mounted
# or injected at run time by the executor.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
RUNTIME=${1:-codex}
if [ "$RUNTIME" = "opencode" ]; then
  ZIG_DIR="$ROOT/.zig/zig-x86_64-linux-0.17.1"
  OPENCODE_BIN=$(readlink -f "$(command -v opencode)")
  OPENCODE_VERSION=$("$OPENCODE_BIN" --version | awk '{print $2}')
  BASE_IMAGE="${ZF_OPENCODE_BASE:-localhost/htdev-runner:opencode-2.3.2-worker-main}"
  IMAGE="${ZF_OPENCODE_WORKER_IMAGE:-localhost/zigforge-worker:opencode-$OPENCODE_VERSION-zig-0.17.1}"
  CTX="$ROOT/.build/worker-image-opencode"
  rm -rf "$CTX"; mkdir -p "$CTX/opencode" "$CTX/zig"
  cp "$OPENCODE_BIN" "$CTX/opencode/opencode"
  cp -a "$ZIG_DIR/." "$CTX/zig/"
  NODE_IMAGE="${ZF_NODE_IMAGE:-docker.io/library/node:22.23.5-bookworm-slim}"
  cat > "$CTX/Containerfile" <<EOC
FROM $BASE_IMAGE
# Node/npm are needed to develop ZigForge's frontend (web/). Copied from a
# pinned local image; both are Debian/glibc.
COPY --from=$NODE_IMAGE /usr/local/bin/node /usr/local/bin/node
COPY --from=$NODE_IMAGE /usr/local/bin/npm /usr/local/bin/npm
COPY --from=$NODE_IMAGE /usr/local/bin/npx /usr/local/bin/npx
COPY --from=$NODE_IMAGE /usr/local/lib/node_modules /usr/local/lib/node_modules
# glibc base with Git; the pinned OpenCode binary replaces any bundled one.
COPY zig /opt/zig
COPY opencode /opt/opencode
# The base image runs unprivileged, so no build-time writes outside COPY.
ENV PATH=/opt/zig:/opt/opencode:\$PATH \
    HOME=/tmp \
    XDG_CONFIG_HOME=/tmp/.config \
    XDG_DATA_HOME=/tmp/.local/share
WORKDIR /opt
EOC
  podman build -t "$IMAGE" "$CTX"
  echo "worker image: $IMAGE"
  echo "contains: zig $("$ZIG_DIR/zig" version), opencode $OPENCODE_VERSION, git from $BASE_IMAGE"
  exit 0
fi
CODEX_BIN=$(readlink -f "$(command -v codex)")
CODEX_DIR=$(dirname "$CODEX_BIN")
CODEX_VERSION=$("$CODEX_BIN" --version | awk '{print $2}')
ZIG_DIR="$ROOT/.zig/zig-x86_64-linux-0.17.1"
BASE_IMAGE="${ZF_WORKER_BASE:-codeberg.org/forgejo/forgejo:14}"
IMAGE="${ZF_WORKER_IMAGE:-localhost/zigforge-worker:codex-$CODEX_VERSION-zig-0.17.1}"
CTX="$ROOT/.build/worker-image"

rm -rf "$CTX"
mkdir -p "$CTX/codex" "$CTX/zig"
cp "$CODEX_DIR"/codex* "$CTX/codex/"
cp -a "$ZIG_DIR/." "$CTX/zig/"

cat > "$CTX/Containerfile" <<EOF
FROM $BASE_IMAGE
# Git and libsqlite3 come from the base; add the pinned toolchains.
COPY zig /opt/zig
COPY codex /opt/codex
RUN ln -sf /opt/zig/zig /usr/local/bin/zig \\
 && ln -sf /opt/codex/codex /usr/local/bin/codex \\
 && addgroup -S dev 2>/dev/null || true \\
 && adduser -S -G dev dev 2>/dev/null || true \\
 && mkdir -p /workspace /home/dev/.codex /home/dev/.cache \\
 && chown -R dev /workspace /home/dev
ENV PATH=/opt/zig:/opt/codex:/usr/local/bin:\$PATH \\
    ZIG_GLOBAL_CACHE_DIR=/home/dev/.cache/zig
USER dev
WORKDIR /workspace
# The assignment workspace is mounted here; no host home or forge data.
EOF

podman build -t "$IMAGE" "$CTX"
echo "worker image: $IMAGE"
echo "contains: zig $("$ZIG_DIR/zig" version), codex $CODEX_VERSION, git from $BASE_IMAGE"
