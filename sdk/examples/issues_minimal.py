#!/usr/bin/env python3
"""Minimal WorkItems v1 provider in Python (SDK example).

Demonstrates that the provider contract is language-independent: this process
is a real component with its own SQLite database, installed by manifest and
bound by the kernel like any Zig provider.

Wire format (ADR-0002): 4-byte unsigned big-endian length + UTF-8 JSON,
JSON-RPC 2.0 style envelope, one request per connection.
"""

import argparse
import json
import os
import socket
import sqlite3
import struct
import sys
import uuid
from datetime import datetime, timezone

MAX_FRAME = 1024 * 1024
PROVIDER_ID = "example.issues-python"


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def read_frame(conn):
    header = b""
    while len(header) < 4:
        chunk = conn.recv(4 - len(header))
        if not chunk:
            return None
        header += chunk
    (length,) = struct.unpack(">I", header)
    if length == 0 or length > MAX_FRAME:
        raise ValueError("invalid frame length")
    payload = b""
    while len(payload) < length:
        chunk = conn.recv(length - len(payload))
        if not chunk:
            raise ValueError("truncated frame")
        payload += chunk
    return json.loads(payload)


def write_frame(conn, message):
    payload = json.dumps(message).encode("utf-8")
    conn.sendall(struct.pack(">I", len(payload)) + payload)


class Store:
    """Single JSON-document table; deliberately different from both Zig providers."""

    def __init__(self, path):
        if "/" in path:
            os.makedirs(os.path.dirname(path), exist_ok=True)
        self.db = sqlite3.connect(path, isolation_level=None)
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.executescript(
            """
            CREATE TABLE IF NOT EXISTS records (
              id TEXT PRIMARY KEY, repo TEXT NOT NULL, number INTEGER NOT NULL,
              kind TEXT NOT NULL, doc TEXT NOT NULL, UNIQUE(repo, number, kind));
            CREATE TABLE IF NOT EXISTS idempotency (key TEXT PRIMARY KEY, result TEXT NOT NULL);
            """
        )

    def remember(self, key):
        row = self.db.execute("SELECT result FROM idempotency WHERE key=?", (key,)).fetchone()
        return json.loads(row[0]) if row else None

    def save_result(self, key, value):
        self.db.execute("INSERT OR REPLACE INTO idempotency VALUES (?,?)", (key, json.dumps(value)))

    def put(self, record, kind):
        self.db.execute(
            "INSERT OR REPLACE INTO records (id, repo, number, kind, doc) VALUES (?,?,?,?,?)",
            (record["id"], record["repository_id"], record["number"], kind, json.dumps(record)),
        )

    def get(self, record_id, kind):
        row = self.db.execute("SELECT doc FROM records WHERE id=? AND kind=?", (record_id, kind)).fetchone()
        return json.loads(row[0]) if row else None

    def by_number(self, repo, number, kind):
        row = self.db.execute(
            "SELECT doc FROM records WHERE repo=? AND number=? AND kind=?", (repo, number, kind)
        ).fetchone()
        return json.loads(row[0]) if row else None

    def list(self, repo, kind):
        rows = self.db.execute(
            "SELECT doc FROM records WHERE repo=? AND kind=? ORDER BY number", (repo, kind)
        ).fetchall()
        return [json.loads(r[0]) for r in rows]


def issue_view(store, issue):
    comments = store.list(issue["repository_id"], "comment")
    issue = dict(issue)
    issue["comment_count"] = sum(1 for c in comments if c["issue_id"] == issue["id"])
    return issue


def require(params, field):
    if field not in params:
        raise KeyError(field)
    return params[field]


def dispatch(store, method, params):
    ctx = params.get("context", {})
    repo = ctx.get("repository_id", "")
    actor = ctx.get("actor_id", "")
    key = ctx.get("idempotency_key", "")

    if method == "workitems.create":
        cached = store.remember(key)
        if cached:
            return cached
        issue = {
            "id": str(uuid.uuid4()),
            "repository_id": repo,
            "number": require(params, "number"),
            "author_id": require(params, "author_id"),
            "title": require(params, "title"),
            "body": params.get("body", ""),
            "state": "open",
            "assignee_ids": [],
            "labels": [],
            "milestone": None,
            "revision": 1,
            "created_at": now(),
            "updated_at": now(),
            "closed_at": None,
            "comment_count": 0,
            "extensions": {"example.issues-python": {"origin": "python-sdk-example"}},
        }
        store.put(issue, "issue")
        store.save_result(key, issue)
        return issue

    if method == "workitems.get":
        issue = store.get(require(params, "issue_id"), "issue")
        if not issue or issue["repository_id"] != repo:
            raise LookupError("not found")
        return issue_view(store, issue)

    if method == "workitems.list":
        state = params.get("state")
        out = []
        for issue in store.list(repo, "issue"):
            if state and issue["state"] != state:
                continue
            if params.get("assignee_id") and params["assignee_id"] not in issue["assignee_ids"]:
                continue
            out.append(issue_view(store, issue))
        return {"items": out, "next_cursor": None}

    if method in ("workitems.update", "workitems.assign", "workitems.close", "workitems.reopen"):
        cached = store.remember(key)
        if cached:
            return cached
        issue = store.get(require(params, "issue_id"), "issue")
        if not issue:
            raise LookupError("not found")
        if issue["revision"] != params.get("expected_revision"):
            raise RuntimeError("conflict")
        if method == "workitems.update":
            issue["title"] = params.get("title") or issue["title"]
            issue["body"] = params.get("body") or issue["body"]
        elif method == "workitems.assign":
            issue["assignee_ids"] = params.get("assignee_ids", [])
        elif method == "workitems.close":
            issue["state"] = "closed"
            issue["closed_at"] = now()
        else:
            issue["state"] = "open"
            issue["closed_at"] = None
        issue["revision"] += 1
        issue["updated_at"] = now()
        store.put(issue, "issue")
        store.save_result(key, issue)
        return issue

    if method == "workitems.comment.create":
        cached = store.remember(key)
        if cached:
            return cached
        issue = store.get(require(params, "issue_id"), "issue")
        if not issue:
            raise LookupError("not found")
        comment = {
            "id": str(uuid.uuid4()),
            "issue_id": issue["id"],
            "author_id": params.get("author_id", actor),
            "body": require(params, "body"),
            "created_at": now(),
            "updated_at": now(),
            "revision": 1,
        }
        store.db.execute(
            "INSERT INTO records (id, repo, number, kind, doc) VALUES (?,?,?,?,?)",
            (comment["id"], repo, issue["number"], "comment", json.dumps(comment)),
        )
        store.save_result(key, comment)
        return comment

    if method == "workitems.comment.list":
        issue = store.get(params["issue_id"], "issue")
        if not issue:
            raise LookupError("not found")
        items = [c for c in store.list(repo, "comment") if c["issue_id"] == issue["id"]]
        return {"items": items}

    if method == "workitems.export":
        issues = [issue_view(store, i) for i in store.list(repo, "issue")]
        comments = [c for c in store.list(repo, "comment")]
        return {
            "schema_version": 1,
            "provider": PROVIDER_ID,
            "repository_id": repo,
            "exported_at": now(),
            "issues": issues,
            "comments": [c for c in comments if any(i["id"] == c["issue_id"] for i in issues)],
        }

    if method == "workitems.import":
        document = require(params, "document")
        count_i = count_c = 0
        for issue in document.get("issues", []):
            store.put(issue, "issue")
            count_i += 1
        for comment in document.get("comments", []):
            store.db.execute(
                "INSERT OR REPLACE INTO records (id, repo, number, kind, doc) VALUES (?,?,?,?,?)",
                (comment["id"], repo, 0, "comment", json.dumps(comment)),
            )
            count_c += 1
        return {"imported_issues": count_i, "imported_comments": count_c}

    raise NotImplementedError(method)


def serve(socket_path, db_path, name):
    if os.path.exists(socket_path):
        os.unlink(socket_path)
    os.makedirs(os.path.dirname(socket_path) or ".", exist_ok=True)
    store = Store(db_path)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(socket_path)
    server.listen(64)
    sys.stderr.write(f"python issues provider {name} listening on {socket_path}\n")
    sys.stderr.flush()
    while True:
        conn, _ = server.accept()
        with conn:
            try:
                request = read_frame(conn)
            except Exception:
                continue
            if request is None:
                continue
            response = {"jsonrpc": "2.0", "id": request.get("id")}
            method = request.get("method", "")
            params = request.get("params") or {}
            try:
                if method == "provider.hello":
                    response["result"] = {
                        "name": name,
                        "version": "0.1.0",
                        "protocol": {"major": 1, "minor": 0},
                        "capabilities": ["workitems@1", "export", "import"],
                    }
                elif method == "provider.describe":
                    response["result"] = {
                        "provider_id": name,
                        "contract": "workitems@1",
                        "operations": [
                            "workitems.create", "workitems.get", "workitems.list",
                            "workitems.update", "workitems.assign", "workitems.comment.create",
                            "workitems.comment.list", "workitems.close", "workitems.reopen",
                            "workitems.export", "workitems.import",
                        ],
                        "features": ["python-sdk-example"],
                    }
                elif method == "provider.health":
                    response["result"] = {"ready": True, "provider": name}
                elif method == "provider.shutdown":
                    response["result"] = {"bye": True}
                    write_frame(conn, response)
                    return
                else:
                    response["result"] = dispatch(store, method, params)
            except NotImplementedError:
                response["error"] = {"code": 1005, "message": "unsupported"}
            except LookupError:
                response["error"] = {"code": 1003, "message": "not found"}
            except RuntimeError as exc:
                response["error"] = {"code": 1004, "message": str(exc)}
            except KeyError as exc:
                response["error"] = {"code": -32602, "message": f"missing field {exc}"}
            except Exception as exc:  # never leak a traceback to the client
                response["error"] = {"code": -32603, "message": type(exc).__name__}
            write_frame(conn, response)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--socket", required=True)
    parser.add_argument("--db", required=True)
    parser.add_argument("--name", default=PROVIDER_ID)
    args = parser.parse_args()
    serve(args.socket, args.db, args.name)


if __name__ == "__main__":
    main()
