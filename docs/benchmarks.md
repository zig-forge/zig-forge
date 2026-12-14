# Benchmarks (observed)

Host: Debian 13, x86_64, release-safe builds, local loopback, single host,
2026-12-14. Reproduce with `bash scripts/bench.sh` (50 samples per operation by
default). These are prototype measurements, not a comparison with Forgejo.

## Binaries

| Binary | Size |
|---|---|
| `zigforge` (kernel) | 6,819,216 bytes |
| `zigforge-issues` (default provider) | 4,697,248 bytes |
| `zigforge-issues-alt` (alternate provider) | 4,706,824 bytes |

## Startup

Time to the first successful API response including provider startup:
**61 ms**.

## API latency (loopback, 50 samples)

| Operation | p50 | p95 |
|---|---|---|
| `GET /api/v1/version` | 0.34 ms | 0.52 ms |
| `POST` issue (kernel + provider RPC + SQLite) | 1.03 ms | 1.12 ms |
| `GET` issue list (provider RPC) | 3.05 ms | 3.34 ms |
| `GET` issue #1 (locator + provider) | 0.68 ms | 0.81 ms |

## Git throughput (real client)

| Operation | Time |
|---|---|
| push 200 files × 4 KiB | 78 ms |
| clone of that repository | 39 ms |

## Idle RSS

| Process | RSS |
|---|---|
| kernel `zigforge` | 7,412 KiB |
| `zigforge-issues` | 3,936 KiB |
| `zigforge-issues-alt` | 3,784 KiB |

Notes: the provider RPC cost is visible in issue operations (one connection
and one request per call, no pooling yet). No LLM inference is included. No
claim of performance superiority over Forgejo is made from these numbers.
