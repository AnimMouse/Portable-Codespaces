#!/usr/bin/env python3
"""Sign a git commit or tag for a codespace, with the key on this host.

Ported from the NixOS sibling's scripts/git-sign-service. One request per
connection on data/signing/sign.sock: `codespace` runs this under

    socat UNIX-LISTEN:<sock>,fork EXEC:'python3 -I git-sign-service.py',nofork

so each connection gets its own process with the socket itself as stdin and
stdout (nofork: no socketpair in between, so the kernel's peer credentials
name the real caller), the way systemd's Accept=yes does on NixOS. The
client is lib/git-sign-codespace, which git runs as gpg.ssh.program inside
the container and which speaks to this with `curl --unix-socket`.

Why this exists: an ssh-agent cannot tell signing from authenticating, so a
container holding the forwarded agent can push anywhere the key can. This
signs on the host instead and returns only the signature. It always uses
namespace "git" and always the key `codespace ssh-auth` chose, whatever the
client asks for: an SSHSIG in that namespace is a different format from an
SSH authentication signature, so a codespace that can get commits signed
still cannot log in as you.

The agent and the key are read per request from the directory in
CODESPACE_SIGN_STATE (data/ssh-agent/, never mounted into a container):
  source.sock   a symlink to the agent ssh-auth chose: your forwarded one,
                or the shared one holding SSH_KEY
  signing.pub   the key that signs
so a later ssh-auth (a new `ssh -A` session) takes effect with no restart.
"""

import os
import re
import socket
import struct
import subprocess
import sys
import tempfile

STATE = os.environ.get("CODESPACE_SIGN_STATE", "")
AGENT = os.path.join(STATE, "source.sock")
PUBKEY = os.path.join(STATE, "signing.pub")
MAX_BODY = 10 * 1024 * 1024
LOCKED = (
    "no agent on the server holds your signing key, so nothing can sign\n"
    "(the server rebooted, or the `ssh -A` session ssh-auth used has closed).\n"
    "On the server, from an `ssh -A` session: ./codespace ssh-auth\n"
)


def respond(status, body):
    reason = {200: "OK", 400: "Bad Request", 404: "Not Found",
              413: "Too Large", 500: "Error", 503: "Unavailable"}[status]
    if isinstance(body, str):
        body = body.encode()
    out = sys.stdout.buffer
    out.write(f"HTTP/1.0 {status} {reason}\r\n".encode())
    out.write(b"Content-Type: text/plain\r\n")
    out.write(f"Content-Length: {len(body)}\r\n\r\n".encode())
    out.write(body)
    out.flush()


def log(msg):
    print(msg, file=sys.stderr, flush=True)


def caller():
    """Which container is asking, read from the kernel, not the request.

    SO_PEERCRED gives the connecting process's PID as this side sees it, and
    its cgroup names the Docker container (docker-<id>.scope under our
    slice, or docker/<id> with the cgroupfs driver of the dev container).
    Neither can be forged from inside a container. Only used for the log
    here; the token broker will depend on it, with a pidfd.
    """
    try:
        s = socket.socket(fileno=0)
        try:
            cred = s.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED,
                                struct.calcsize("3i"))
        finally:
            s.detach()
        pid = struct.unpack("3i", cred)[0]
        with open(f"/proc/{pid}/cgroup") as f:
            m = re.search(r"docker[-/]([0-9a-f]{64})", f.read())
        return f"container {m.group(1)[:12]}" if m else f"pid {pid}"
    except (OSError, ValueError):
        return "unknown caller"


def read_request():
    inp = sys.stdin.buffer
    line = inp.readline(8192).decode("latin-1").rstrip("\r\n")
    length = None
    while True:
        h = inp.readline(8192)
        if not h or h in (b"\r\n", b"\n"):
            break
        name, _, value = h.decode("latin-1").partition(":")
        if name.strip().lower() == "content-length":
            try:
                length = int(value.strip())
            except ValueError:
                length = -1
    parts = line.split()
    if len(parts) < 2:
        return None, None, None, None
    method, path = parts[0], parts[1]
    if length is None or length < 0 or length > MAX_BODY:
        return method, path, length, None
    return method, path, length, inp.read(length)


def agent_env():
    env = dict(os.environ)
    env["SSH_AUTH_SOCK"] = AGENT
    return env


def agent_holds_key():
    """True when the agent has our key: compared by type and key, not comment."""
    try:
        with open(PUBKEY) as f:
            want = f.read().split()[:2]
        r = subprocess.run(["ssh-add", "-L"], capture_output=True, text=True,
                           env=agent_env(), stdin=subprocess.DEVNULL, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return bool(want) and any(l.split()[:2] == want for l in r.stdout.splitlines())


def subject(buf):
    """The first line of the commit or tag message, for the log."""
    _, _, message = buf.partition(b"\n\n")
    return message.split(b"\n", 1)[0][:80].decode("utf-8", "replace")


def main():
    if not STATE:
        respond(500, "the signing service was started without CODESPACE_SIGN_STATE\n")
        return
    method, path, length, body = read_request()
    if method != "POST" or path != "/sign":
        respond(404, "only POST /sign\n")
        return
    if length is None or length < 0:
        respond(400, "a Content-Length is required\n")
        return
    if length > MAX_BODY:
        respond(413, f"more than {MAX_BODY} bytes to sign\n")
        return
    if not body:
        respond(400, "nothing to sign\n")
        return

    # Only through the agent: a passphrase-protected key works no other way,
    # and an unencrypted SSH_KEY is loaded into the shared agent by ssh-auth
    # too, so there is no key-file path to get wrong.
    if not agent_holds_key():
        log(f"refused {caller()}: no agent holding the signing key")
        respond(503, LOCKED)
        return

    with tempfile.TemporaryDirectory() as d:
        buf = os.path.join(d, "buffer")
        with open(buf, "wb") as f:
            f.write(body)
        # -n git always: the namespace is the whole safety argument.
        r = subprocess.run(
            ["ssh-keygen", "-Y", "sign", "-n", "git", "-f", PUBKEY, buf],
            capture_output=True, stdin=subprocess.DEVNULL, env=agent_env(),
            timeout=30)
        if r.returncode != 0 or not os.path.exists(buf + ".sig"):
            err = r.stderr.decode("utf-8", "replace").strip()
            log(f"signing failed for {caller()}: {err}")
            respond(500, f"ssh-keygen could not sign: {err}\n")
            return
        with open(buf + ".sig", "rb") as f:
            sig = f.read()

    log(f"signed {len(body)} bytes for {caller()}: {subject(body)}")
    respond(200, sig)


main()
