#!/usr/bin/env bash
# Isolation evidence for the rootless Podman worker executor.
# Requires Podman and a locally available image with `sh` and `python3`.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$ROOT/zig-out/bin:$PATH"
IMAGE="${ZF_SANDBOX_IMAGE:-docker.io/library/python:3.12-slim}"
WS=$(mktemp -d /tmp/zf-isolation-XXXXXX)
trap 'rm -rf "$WS"' EXIT
[ -d "$ROOT/var" ] || mkdir -p "$ROOT/var"
export ZF_TEST_SECRET="host-only-secret"
pass=0; fail=0
check() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }

echo "== image: $IMAGE (network none, 1 cpu, 512 MiB, 64 pids)"
echo "== workspace mount and identity"
zigforge sandbox-run --image "$IMAGE" --workspace "$WS" -- sh -c 'echo inside > /workspace/out.txt; id -u' >"$WS/stdout.txt" 2>"$WS/stderr.txt"
check "container wrote to mounted workspace" 'test "$(cat "$WS/out.txt" 2>/dev/null)" = inside'
check "runs as the invoking uid (keep-id)" 'test "$(cat "$WS/stdout.txt")" = "$(id -u)"'

echo "== network policy: none"
zigforge sandbox-run --image "$IMAGE" --network none --timeout 20 -- python3 -c "import socket; socket.create_connection(('1.1.1.1', 80), 2)" >/dev/null 2>&1
check "outbound connection denied" 'test $? -ne 0'

echo "== wall-clock timeout is enforced"
start=$(date +%s)
zigforge sandbox-run --image "$IMAGE" --timeout 3 -- sleep 30 >/dev/null 2>&1
code=$?
elapsed=$(( $(date +%s) - start ))
check "timeout returns 124" 'test "$code" = 124'
check "timeout killed the container in under 15s (took ${elapsed}s)" 'test "$elapsed" -lt 15'

echo "== credential and host isolation"
zigforge sandbox-run --image "$IMAGE" --workspace "$WS" -- sh -c 'env; test -e /home/beorn && echo HOST_HOME || true; test -S /run/podman/podman.sock && echo PODMAN_SOCKET || true' >"$WS/env.txt" 2>&1
check "host secret is not in container env" '! grep -q host-only-secret "$WS/env.txt"'
check "host home is not mounted" '! grep -q HOST_HOME "$WS/env.txt"'
check "podman socket is not mounted" '! grep -q PODMAN_SOCKET "$WS/env.txt"'

echo "== read-only root filesystem"
zigforge sandbox-run --image "$IMAGE" -- sh -c 'touch /evil && exit 0; exit 1' >/dev/null 2>&1
check "rootfs is read-only" 'test $? -ne 0'

echo
echo "isolation: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
