#!/usr/bin/env python3
"""MCP tools/call regression using the exact argument shapes shipped to clients.

Starts a disposable ZigForge instance, seeds a repository, then calls the MCP
gateway exactly as external clients (ChatGPT/Dot) do. Any tool that reports
isError or a JSON-RPC error fails the test.
"""

import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request

BIN = os.environ.get("ZIGFORGE_BIN", "zigforge")


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def call(url, token, method, params=None):
    body = {"jsonrpc": "2.0", "id": 1, "method": method}
    if params is not None:
        body["params"] = params
    req = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST",
                                 headers={"Authorization": "Bearer " + token,
                                          "content-type": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read())


def main():
    work = tempfile.mkdtemp(prefix="zf-mcp-regression-")
    port = free_port()
    base = f"http://127.0.0.1:{port}"
    data = os.path.join(work, "data")
    server = None
    try:
        subprocess.run([BIN, "init", "--data-dir", data], check=True, stdout=subprocess.DEVNULL)
        subprocess.run([BIN, "user", "create", "--data-dir", data, "--login", "admin",
                        "--admin", "--password", "adminpass"], check=True, stdout=subprocess.DEVNULL)
        token = subprocess.run([BIN, "token", "create", "--data-dir", data, "--login", "admin",
                                "--name", "mcp-regression"], check=True, capture_output=True, text=True).stdout.strip()
        server = subprocess.Popen([BIN, "serve", "--data-dir", data, "--port", str(port),
                                   "--worker-runtime", "fake"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(200):
            try:
                urllib.request.urlopen(base + "/api/v1/version", timeout=1)
                break
            except Exception:
                time.sleep(0.05)

        def api(method, path, payload=None):
            req = urllib.request.Request(base + path, method=method,
                                         data=json.dumps(payload).encode() if payload is not None else None,
                                         headers={"Authorization": "Bearer " + token,
                                                  "content-type": "application/json"})
            with urllib.request.urlopen(req, timeout=30) as resp:
                return json.loads(resp.read() or b"null")

        api("POST", "/api/v1/user/repos", {"name": "demo", "private": True})
        seed = os.path.join(work, "seed")
        env = dict(os.environ, GIT_TERMINAL_PROMPT="0")
        hdr = ["-c", f"http.extraHeader=Authorization: Bearer {token}"]
        subprocess.run(["git", *hdr, "clone", "-q", base + "/admin/demo.git", seed], check=True, env=env)
        subprocess.run(["git", "-C", seed, "checkout", "-q", "-b", "main"], check=True)
        with open(os.path.join(seed, "AGENTS.md"), "w") as f:
            f.write("# Agents\nMCP regression fixture.\n")
        subprocess.run(["git", "-C", seed, "add", "AGENTS.md"], check=True)
        subprocess.run(["git", "-C", seed, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "seed"], check=True)
        subprocess.run(["git", "-C", seed, *hdr, "push", "-q", "origin", "main"], check=True, env=env)

        mcp = base + "/mcp"
        issue = call(mcp, token, "tools/call", {"name": "issue_create",
                                               "arguments": {"owner": "admin", "repo": "demo",
                                                             "title": "MCP regression", "body": "created through MCP"}})
        issue_number = json.loads(issue["result"]["content"][0]["text"])["number"]

        cases = [
            ("repo_list", {}),
            ("worker_list", {}),
            ("assignment_list", {}),
            ("repo_get", {"owner": "admin", "name": "demo"}),
            ("repo_get", {"owner": "admin", "repo": "demo"}),
            ("issue_list", {"owner": "admin", "repo": "demo"}),
            ("issue_list", {"owner": "admin", "repo": "demo", "state": "open"}),
            ("issue_get", {"owner": "admin", "repo": "demo", "number": issue_number}),
            ("pull_list", {"owner": "admin", "repo": "demo"}),
            ("repo_file", {"owner": "admin", "repo": "demo", "path": "AGENTS.md"}),
            ("repo_file", {"owner": "admin", "repo": "demo", "path": "AGENTS.md", "ref": "main"}),
            ("repo_tree", {"owner": "admin", "repo": "demo"}),
            ("repo_branches", {"owner": "admin", "repo": "demo"}),
            ("issue_edit", {"owner": "admin", "repo": "demo", "number": issue_number,
                            "title": "MCP regression edited"}),
        ]
        failures = 0
        for name, arguments in cases:
            response = call(mcp, token, "tools/call", {"name": name, "arguments": arguments})
            if "error" in response:
                print(f"FAIL {name} {arguments}: rpc error {response['error']}")
                failures += 1
                continue
            result = response["result"]
            if result.get("isError"):
                print(f"FAIL {name} {arguments}: {result['content'][0]['text']}")
                failures += 1
                continue
            text = result["content"][0]["text"]
            if name == "repo_file" and "MCP regression fixture" not in text:
                print(f"FAIL {name}: unexpected file content {text[:80]}")
                failures += 1
                continue
            print(f"PASS {name} {arguments}")
        print(f"{len(cases) - failures} passed, {failures} failed")
        return 1 if failures else 0
    finally:
        if server is not None:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
