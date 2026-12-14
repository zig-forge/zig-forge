#!/usr/bin/env bash
# Reproducible worker execution image for self-development.
#
# Contains the pinned Zig toolchain, Git, SQLite runtime and the pinned Codex
# CLI. Built from local artifacts only (no network pull); the base image
# supplies Git/SQLite/bash. Credentials are NOT baked in: model auth is mounted
# or injected at run time by the executor.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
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
