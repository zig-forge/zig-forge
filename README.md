# Zig Forge (working name)

Feasibility prototype of a modular Git forge written in Zig, derived from
Forgejo's observed behavior (not a Go fork or a Go sidecar). It has:

- a Zig kernel: HTTP, auth, repository registry, shared issue/PR numbering,
  provider registry/supervision, durable event log, policy-checked Git refs;
- replaceable, separately executing issue provider processes speaking a
  framed JSON contract over Unix sockets, each owning its own database;
- a native pull-request domain with real Git diffs, reviews and human merge;
- virtual worker principals that are ordinary assignees, with a deterministic
  runtime first and a Codex CLI adapter (offline-tested, no live call).

This is **not production-ready** and makes no Forgejo feature-parity claim.

## Quick start (native)

```sh
export PATH="$PWD/zig-out/bin:$PATH"
./.zig/zig-x86_64-linux-0.17.1/zig build
zigforge init --data-dir ./var/dev
zigforge user create --data-dir ./var/dev --login admin --admin --password adminpass
zigforge worker create --data-dir ./var/dev --name atlas --model fake-deterministic --reasoning none
zigforge serve --data-dir ./var/dev --port 8080
```

Then open <http://127.0.0.1:8080/>.

```sh
zigforge token create --data-dir ./var/dev --login admin --name cli
zigforge repo create --data-dir ./var/dev --owner admin --name demo
git clone http://127.0.0.1:8080/admin/demo.git
```

## Container build

`build.sh` generates the build container, mounts the pinned Zig toolchain and
the source tree, builds a dynamically linked musl binary, and packages it into
a Podman image:

```sh
./build.sh build     # compile in container
./build.sh test      # unit tests in container
./build.sh image     # produce localhost/zigforge:dev
./build.sh run       # run it (127.0.0.1:8080, named volume)
```

The runtime base is a locally available image that supplies Git and SQLite.
No network pull is attempted. `ZF_BUILD_BASE`, `ZF_RUNTIME_BASE`,
`ZF_TARGET` and the image names can be overridden.

## Demo

`scripts/demo.sh` exercises the whole slice with real Git clients, real
provider processes and temporary data roots:

```sh
bash scripts/demo.sh
```

It proves private-repo read/write denial, clone/push, issue assignment to a
virtual worker, worker branch + PR creation, review-driven update of the same
PR, human merge with worker merge denied, issue closure, provider replacement
with preserved IDs/numbers/comments, unchanged kernel binary digest, and Git
availability during an issue-provider outage.

## Architecture

See `docs/adr/`, `docs/upstream-map.md`, `docs/compatibility.md` and
`docs/progress.md`. The pinned Forgejo reference checkout lives in
`temp/forgejo` (separate from build targets).

## Security status

Experimental, loopback/private deployment only. It has not passed the
specification's production security gates. See `docs/compatibility.md`.
