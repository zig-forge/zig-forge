#!/usr/bin/env python3
"""Language-independent WorkItems v1 conformance harness.

Starts each provider executable, speaks the framed JSON-RPC protocol over its
Unix socket, and runs the same behavioral suite against every implementation.

Usage:
  python3 sdk/conformance.py \
    --provider zig-out/bin/zigforge-issues \
    --provider zig-out/bin/zigforge-issues-alt \
    --provider sdk/examples/issues_minimal.py
"""

import argparse
import json
import os
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import uuid

MAX_FRAME = 1024 * 1024


class RpcError(Exception):
    def __init__(self, code, message):
        super().__init__(f"{code}: {message}")
        self.code = code


class Provider:
    def __init__(self, exe):
        self.exe = exe
        self.dir = tempfile.mkdtemp(prefix="zf-conformance-")
        self.socket = os.path.join(self.dir, "provider.sock")
        self.db = os.path.join(self.dir, "provider.sqlite")
        self.name = "conformance." + os.path.basename(exe).replace(".", "-")
        self.proc = subprocess.Popen(
            [exe, "--socket", self.socket, "--db", self.db, "--name", self.name],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        self.next_id = 1
        for _ in range(200):
            if os.path.exists(self.socket):
                probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                try:
                    probe.connect(self.socket)
                    return
                except OSError:
                    pass
                finally:
                    probe.close()
            if self.proc.poll() is not None:
                raise RuntimeError(f"{exe} exited during startup")
            time.sleep(0.02)
        raise RuntimeError(f"{exe} did not create {self.socket}")

    def close(self):
        try:
            self.call("provider.shutdown", {})
        except Exception:
            pass
        self.proc.terminate()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        shutil.rmtree(self.dir, ignore_errors=True)

    def raw(self, payload, expect_reply=True):
        conn = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        conn.settimeout(10)
        conn.connect(self.socket)
        try:
            conn.sendall(struct.pack(">I", len(payload)) + payload)
            if not expect_reply:
                return None
            header = b""
            while len(header) < 4:
                chunk = conn.recv(4 - len(header))
                if not chunk:
                    raise ConnectionError("provider closed the connection")
                header += chunk
            (length,) = struct.unpack(">I", header)
            if length == 0 or length > MAX_FRAME:
                raise ConnectionError("invalid response frame")
            data = b""
            while len(data) < length:
                chunk = conn.recv(length - len(data))
                if not chunk:
                    raise ConnectionError("truncated response")
                data += chunk
            return json.loads(data)
        finally:
            conn.close()

    def call(self, method, params):
        request = {"jsonrpc": "2.0", "id": self.next_id, "method": method, "params": params}
        self.next_id += 1
        reply = self.raw(json.dumps(request).encode())
        if reply.get("error"):
            raise RpcError(reply["error"].get("code"), reply["error"].get("message"))
        return reply.get("result")


class Suite:
    def __init__(self, provider):
        self.p = provider
        self.repo = "repo-" + str(uuid.uuid4())
        self.other_repo = "repo-" + str(uuid.uuid4())
        self.actor = "principal-" + str(uuid.uuid4())
        self.passed = 0
        self.failures = []

    def check(self, name, fn):
        try:
            fn()
            self.passed += 1
            print(f"  PASS {name}")
        except Exception as exc:  # noqa: BLE001 - harness reports any failure
            self.failures.append((name, repr(exc)))
            print(f"  FAIL {name}: {exc!r}")

    def ctx(self, repo=None, key=None):
        return {
            "contract": "workitems@1",
            "actor_id": self.actor,
            "repository_id": repo or self.repo,
            "correlation_id": key or str(uuid.uuid4()),
            "idempotency_key": key or str(uuid.uuid4()),
        }

    def expect_error(self, fn, allowed=("not found", "conflict")):
        try:
            fn()
        except RpcError as exc:
            assert any(word in str(exc).lower() for word in allowed), str(exc)
            return
        raise AssertionError("expected an RPC error")

    def run(self):
        issue_holder = {}

        def hello():
            h = self.p.call("provider.hello", {})
            # Identity is the manifest ID the provider reports, not the
            # operator-supplied log label passed on the command line.
            assert h["name"], h
            assert h["protocol"]["major"] == 1, h
            assert any(c.startswith("workitems") for c in h["capabilities"]), h

        def describe():
            d = self.p.call("provider.describe", {})
            assert d["contract"] == "workitems@1", d
            assert "workitems.create" in d["operations"], d

        def create():
            issue = self.p.call("workitems.create", {
                "context": self.ctx(key="conf-create-1"),
                "number": 1, "title": "Conformance issue", "body": "AC: behaves",
                "author_id": self.actor,
            })
            issue_holder["issue"] = issue
            assert issue["number"] == 1, issue
            assert issue["repository_id"] == self.repo, issue
            assert issue["revision"] == 1, issue
            assert issue["state"] == "open", issue

        def create_idempotent():
            again = self.p.call("workitems.create", {
                "context": self.ctx(key="conf-create-1"),
                "number": 99, "title": "duplicate", "body": "", "author_id": self.actor,
            })
            assert again["id"] == issue_holder["issue"]["id"], again
            assert again["number"] == 1, again

        def get():
            got = self.p.call("workitems.get", {"context": self.ctx(), "issue_id": issue_holder["issue"]["id"]})
            assert got["id"] == issue_holder["issue"]["id"], got

        def get_wrong_scope():
            self.expect_error(
                lambda: self.p.call("workitems.get", {"context": self.ctx(repo=self.other_repo), "issue_id": issue_holder["issue"]["id"]}),
                ("not found",),
            )

        def list_contains():
            listed = self.p.call("workitems.list", {"context": self.ctx(), "limit": 10})
            assert any(i["id"] == issue_holder["issue"]["id"] for i in listed["items"]), listed

        def update():
            updated = self.p.call("workitems.update", {
                "context": self.ctx(), "issue_id": issue_holder["issue"]["id"],
                "expected_revision": 1, "title": "Renamed",
            })
            assert updated["title"] == "Renamed", updated
            assert updated["revision"] == 2, updated
            issue_holder["issue"] = updated

        def update_stale():
            self.expect_error(lambda: self.p.call("workitems.update", {
                "context": self.ctx(), "issue_id": issue_holder["issue"]["id"],
                "expected_revision": 1, "title": "stale",
            }), ("conflict",))

        def assign():
            assigned = self.p.call("workitems.assign", {
                "context": self.ctx(), "issue_id": issue_holder["issue"]["id"],
                "expected_revision": 2, "assignee_ids": [self.actor],
            })
            assert assigned["assignee_ids"] == [self.actor], assigned
            issue_holder["issue"] = assigned

        def comment():
            c = self.p.call("workitems.comment.create", {
                "context": self.ctx(key="conf-comment-1"), "issue_id": issue_holder["issue"]["id"],
                "author_id": self.actor, "body": "hello from conformance",
            })
            issue_holder["comment"] = c
            listed = self.p.call("workitems.comment.list", {"context": self.ctx(), "issue_id": issue_holder["issue"]["id"]})
            assert any(x["id"] == c["id"] for x in listed["items"]), listed

        def close_reopen():
            closed = self.p.call("workitems.close", {
                "context": self.ctx(), "issue_id": issue_holder["issue"]["id"],
                "expected_revision": issue_holder["issue"]["revision"],
            })
            assert closed["state"] == "closed" and closed["closed_at"], closed
            reopened = self.p.call("workitems.reopen", {
                "context": self.ctx(), "issue_id": issue_holder["issue"]["id"],
                "expected_revision": closed["revision"],
            })
            assert reopened["state"] == "open", reopened
            issue_holder["issue"] = reopened

        def export_doc():
            doc = self.p.call("workitems.export", {"context": self.ctx()})
            assert doc["schema_version"] == 1, doc
            assert any(i["id"] == issue_holder["issue"]["id"] for i in doc["issues"]), doc
            issue_holder["document"] = doc

        def import_fresh_instance():
            # A second, independent process and database: proves the canonical
            # document is sufficient to reconstruct state elsewhere.
            other = Provider(self.p.exe)
            try:
                result = other.call("workitems.import", {
                    "context": {
                        "contract": "workitems@1", "actor_id": self.actor,
                        "repository_id": self.repo, "correlation_id": "conf-import",
                        "idempotency_key": "conf-import",
                    },
                    "document": issue_holder["document"],
                })
                assert result["imported_issues"] >= 1, result
                got = other.call("workitems.get", {
                    "context": {
                        "contract": "workitems@1", "actor_id": self.actor,
                        "repository_id": self.repo, "correlation_id": "conf-get",
                        "idempotency_key": "conf-get",
                    },
                    "issue_id": issue_holder["issue"]["id"],
                })
                assert got["title"] == issue_holder["issue"]["title"], got
            finally:
                other.close()

        def unknown_method():
            self.expect_error(lambda: self.p.call("workitems.nonexistent", {}), ("unsupported", "method"))

        def malformed_frame():
            conn = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            conn.connect(self.p.socket)
            conn.sendall(struct.pack(">I", 5) + b"{bad}")
            conn.close()
            # The provider must survive a malformed request.
            assert self.p.call("provider.health", {})["ready"] is True

        def oversized_frame():
            conn = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            conn.connect(self.p.socket)
            conn.sendall(struct.pack(">I", MAX_FRAME + 1))
            conn.close()
            assert self.p.call("provider.health", {})["ready"] is True

        for name, fn in [
            ("hello", hello), ("describe", describe), ("create", create),
            ("create idempotent", create_idempotent), ("get", get),
            ("get wrong repo scope", get_wrong_scope), ("list", list_contains),
            ("update", update), ("update stale revision", update_stale),
            ("assign", assign), ("comment", comment), ("close/reopen", close_reopen),
            ("export", export_doc), ("import into fresh instance", import_fresh_instance),
            ("unknown method", unknown_method), ("malformed frame", malformed_frame),
            ("oversized frame", oversized_frame),
        ]:
            self.check(name, fn)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--provider", action="append", required=True)
    args = parser.parse_args()
    total_failures = 0
    for exe in args.provider:
        print(f"== {exe}")
        provider = Provider(exe)
        try:
            suite = Suite(provider)
            suite.run()
            print(f"   {suite.passed} passed, {len(suite.failures)} failed")
            total_failures += len(suite.failures)
        finally:
            provider.close()
    if total_failures:
        print(f"CONFORMANCE FAILED ({total_failures} failures)")
        sys.exit(1)
    print("CONFORMANCE PASSED")


if __name__ == "__main__":
    main()
