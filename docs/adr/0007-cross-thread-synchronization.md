# ADR-0007: Cross-thread synchronization uses pthread mutexes

Status: accepted for the investigation.

## Context

Kernel HTTP connections and worker turns run concurrently on plain
`std.Thread` threads. Zig 0.17's `std.Io.Mutex` locks through the process `Io`
instance's futex support. A worker turn deadlocked while holding a domain-store
mutex; inspection of `/proc` showed the futex owner was the waiting thread
itself inside the store operation. The Io mutex is intended for tasks managed
by the Io runtime, not arbitrary threads mixed with HTTP handlers.

## Decision

Domain stores and shared engine state use a tiny `infra/sync.zig` mutex backed
by `pthread_mutex_t` (the process already links libc). Critical sections are
short (SQLite operations, registry state). No lock is held across an RPC call,
child-process wait or network operation.

## Consequences

- Works reliably across raw threads and is independent of Io-runtime thread
  bookkeeping.
- Locks are not async-cancellation-aware; all critical sections are bounded.
- This is a workaround for a real 0.17.1 integration hazard and should be
  revisited when the std Io threading model is documented for foreign threads.
