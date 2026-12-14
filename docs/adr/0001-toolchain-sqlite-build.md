# ADR-0001: Zig 0.17.1, SQLite via a hand-written dynamic binding, containerised builds

Status: accepted for the investigation.

## Context

- Zig 0.17.1 is the pinned stable compiler provided in `.zig/`.
- The host has `libsqlite3.so.0` but no `sqlite3.h`, no `libsqlite3.so` linker
  symlink and no `sqlite3` CLI. There is no network access to fetch the
  amalgamation.
- Zig 0.17 uses the new `std.Io` interface (`std.process.Init` in `main`,
  `std.Io.Reader/Writer`).

## Decision

1. Pin Zig 0.17.1.
2. Bind SQLite at runtime with `std.DynLib` (`libsqlite3.so.0`) and hand-written
   `extern`-style function pointer signatures. No C header is required and no
   link-time dependency is introduced. Statements use `SQLITE_TRANSIENT` copies
   for bound text.
3. Build natively and in a container. `build.sh` generates the build
   container from a locally available base image, mounts the Zig toolchain and
   the source tree read-write, and installs the resulting binaries into a
   runtime Podman image. Container builds target `x86_64-linux-musl` when the
   runtime image is Alpine-based; native builds use the host target.

## Consequences

- The binding is small and auditable but must be kept in sync with the SQLite
  C API subset used. Statements are typed manually; mistakes are C-ABI mistakes.
- A database connection is not thread-safe by default; every connection is
  owned by one thread or protected by a mutex (documented at each use).
- The build is reproducible offline from local images.
