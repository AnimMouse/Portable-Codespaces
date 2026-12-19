#!/usr/bin/env python3
"""A strict stand-in for the parts of GitHub the token broker and
`codespace github-login` talk to, for tests/broker.sh. Loopback only.

    mock-github.py <port-file>

Strict where the real one is: each refresh token works exactly once (a
second use answers bad_refresh_token, as GitHub does), the client secret is
checked on the app endpoints, and a scoped token covers only what was asked
for. GET /_stats (not a GitHub endpoint) tells the test what happened.

Accounts and repositories:
  tester/app        you can push
  tester/readonly   you can only read
  anything else     404, as for a repository you or the app cannot see
"""

import base64
import datetime
import json
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

CLIENT_ID = "Iv1.test"
SECRET = "test-secret"
REPOS = {"tester/app": True, "tester/readonly": False}

lock = threading.Lock()
state = {
    "refresh": "r0",           # the one refresh token that works now
    "account": set(),          # live account tokens
    "scoped": {},              # token -> what it was scoped to
    "revoked": [],
    "refreshes": 0,
    "scopes": 0,
    "device_polls": 0,
    "n": 0,
}


def fresh(prefix):
    state["n"] += 1
    return f"{prefix}{state['n']}"


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, obj=None):
        body = b"" if obj is None else json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        if self.headers.get("Content-Type", "").startswith("application/json"):
            return json.loads(raw or b"{}")
        return {k: v[0] for k, v in parse_qs(raw.decode()).items()}

    def basic_ok(self):
        h = self.headers.get("Authorization", "")
        return h == "Basic " + base64.b64encode(f"{CLIENT_ID}:{SECRET}".encode()).decode()

    def bearer(self):
        h = self.headers.get("Authorization", "")
        return h[7:] if h.startswith("Bearer ") else ""

    def do_GET(self):
        path = urlsplit(self.path).path
        with lock:
            if path == "/_stats":
                return self.reply(200, {k: (sorted(v) if isinstance(v, set) else v)
                                        for k, v in state.items() if k != "scoped"}
                                  | {"scoped": state["scoped"]})
            tok = self.bearer()
            if path == "/user":
                if tok in state["account"]:
                    return self.reply(200, {"login": "tester", "type": "User"})
                return self.reply(401, {"message": "Bad credentials"})
            if path == "/user/installations":
                return self.reply(200, {"total_count": 1})
            if path.startswith("/repos/"):
                repo = path[len("/repos/"):]
                if tok not in state["account"]:
                    return self.reply(401, {"message": "Bad credentials"})
                if repo not in REPOS:
                    return self.reply(404, {"message": "Not Found"})
                return self.reply(200, {"full_name": repo,
                                        "permissions": {"pull": True, "push": REPOS[repo]}})
        self.reply(404, {"message": "Not Found"})

    def do_POST(self):
        path = urlsplit(self.path).path
        b = self.body()
        with lock:
            if path == "/login/device/code":
                if b.get("client_id") != CLIENT_ID:
                    return self.reply(200, {"error": "incorrect_client_credentials"})
                return self.reply(200, {"device_code": "dc", "user_code": "ABCD-1234",
                                        "verification_uri": "https://github.com/login/device",
                                        "interval": 1, "expires_in": 60})
            if path == "/login/oauth/access_token":
                if b.get("client_id") != CLIENT_ID:
                    return self.reply(200, {"error": "incorrect_client_credentials"})
                grant = b.get("grant_type", "")
                if grant.endswith("device_code"):
                    state["device_polls"] += 1
                    if state["device_polls"] == 1:
                        return self.reply(200, {"error": "authorization_pending"})
                elif grant == "refresh_token":
                    if b.get("refresh_token") != state["refresh"]:
                        return self.reply(200, {"error": "bad_refresh_token",
                                                "error_description": "used or unknown"})
                    state["refreshes"] += 1
                else:
                    return self.reply(200, {"error": "unsupported_grant_type"})
                access = fresh("ghu_account_")
                state["account"].add(access)
                state["refresh"] = fresh("r")
                return self.reply(200, {"access_token": access, "expires_in": 28800,
                                        "refresh_token": state["refresh"],
                                        "refresh_token_expires_in": 15811200,
                                        "token_type": "bearer"})
            if path == f"/applications/{CLIENT_ID}/token/scoped":
                if not self.basic_ok():
                    return self.reply(401, {"message": "Bad credentials"})
                if b.get("access_token") not in state["account"]:
                    return self.reply(404, {"message": "Not Found"})
                state["scopes"] += 1
                tok = fresh("ghu_scoped_")
                state["scoped"][tok] = {"target": b.get("target"),
                                        "repositories": b.get("repositories"),
                                        "permissions": b.get("permissions")}
                exp = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(hours=8)
                return self.reply(200, {"token": tok,
                                        "expires_at": exp.strftime("%Y-%m-%dT%H:%M:%SZ")})
        self.reply(404, {"message": "Not Found"})

    def do_DELETE(self):
        path = urlsplit(self.path).path
        b = self.body()
        with lock:
            if path == f"/applications/{CLIENT_ID}/token":
                if not self.basic_ok():
                    return self.reply(401, {"message": "Bad credentials"})
                tok = b.get("access_token")
                if tok in state["scoped"] and tok not in state["revoked"]:
                    state["revoked"].append(tok)
                    return self.reply(204)
                return self.reply(404, {"message": "Not Found"})
        self.reply(404, {"message": "Not Found"})


srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(sys.argv[1], "w") as f:
    f.write(str(srv.server_address[1]))
srv.serve_forever()
