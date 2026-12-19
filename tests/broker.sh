#!/usr/bin/env bash
# tests/broker.sh — the token broker (lib/github-token-service.py) against a
# strict mock GitHub (tests/mock-github.py), as the NixOS sibling tested its
# own. No Docker, no network, no real token.
#
#   tests/broker.sh        exits non-zero on the first failure
#
# A codespace's side (a caller in a container, refused without an
# entitlement) needs a real container, so it is checked by hand
# (docs/GITHUB-APP.md §7).

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
BROKER_PY="$ROOT/lib/github-token-service.py"
T=$(mktemp -d)
pids=()
cleanup() {
  local p
  for p in "${pids[@]+"${pids[@]}"}"; do kill "$p" 2>/dev/null || true; done
  rm -rf "$T"
}
trap cleanup EXIT

for c in python3 socat curl jq; do
  command -v "$c" >/dev/null || { echo "tests/broker.sh: needs $c" >&2; exit 1; }
done

python3 -I "$HERE/mock-github.py" "$T/port" & pids+=($!)
for _ in $(seq 1 50); do [ -s "$T/port" ] && break; sleep 0.1; done
[ -s "$T/port" ] || { echo "FAIL: the mock GitHub did not start" >&2; exit 1; }

CODESPACE_TEST_GITHUB="http://127.0.0.1:$(cat "$T/port")"
export CODESPACE_TEST_GITHUB
export CODESPACE_GITHUB_APP_DIR="$T/app" CODESPACE_BROKER_STATE="$T/broker"
mkdir -m 700 "$T/app" "$T/broker" "$T/broker/entitlements"
printf 'Iv1.test\n' > "$T/app/client_id"
printf 'test-secret\n' > "$T/app/client_secret"
printf 'r0\n' > "$T/app/refresh_token"

pass=0
fail() { echo "FAIL: $*" >&2; exit 1; }
stats() { curl -fsS "$CODESPACE_TEST_GITHUB/_stats" | jq -r "$1"; }

# --- Its parts, called directly ------------------------------------------------
n=$(python3 -B - "$BROKER_PY" 2>"$T/parts.log" <<'PY'
import importlib.util, json, os, sys, time, urllib.request

spec = importlib.util.spec_from_file_location("broker", sys.argv[1])
b = importlib.util.module_from_spec(spec)
spec.loader.exec_module(b)
app, state = os.environ["CODESPACE_GITHUB_APP_DIR"], os.environ["CODESPACE_BROKER_STATE"]
n = 0

def stats():
    return json.load(urllib.request.urlopen(b.API + "/_stats"))

def check(cond, what):
    global n
    if not cond:
        sys.exit(f"FAIL: {what}")
    n += 1

def refused(fn, status, text=""):
    try:
        fn()
    except b.Refusal as r:
        return r.status == status and text in r.message
    return False

# The refresh token rotates, and the new one is on disk before use.
tok, _ = b.account_token("Iv1.test")
s = stats()
check(s["refreshes"] == 1, "one refresh for the first account token")
check(open(os.path.join(app, "refresh_token")).read().strip() == s["refresh"],
      "the rotated refresh token persisted")
b.account_token("Iv1.test")
check(stats()["refreshes"] == 1, "a cached account token makes no refresh")

W = {"contents": "write", "metadata": "read"}
cid = "a" * 64
ent = {"codespace": "demo", "source": "tester/app",
       "repositories": {"tester/app": W, "tester/readonly": dict(W),
                        "tester/gone": {"contents": "read"}}}
t_app = b.scoped_token(cid, ent, 0, "")
t_ro = b.scoped_token(cid, ent, 0, "tester/readonly")
s = stats()
check(s["scoped"][t_app] == {"target": "tester", "repositories": ["app"], "permissions": W},
      "the codespace's own repository, with what it asked for")
check(s["scoped"][t_ro]["permissions"] == {"contents": "read", "metadata": "read"},
      "read-only where you cannot push")
check(t_app != t_ro, "one token per permission set")
b.scoped_token(cid, ent, 0, "")
b.scoped_token(cid, ent, 0, "tester/readonly")
check(stats()["scopes"] == 2, "cache hits make no calls")
check(refused(lambda: b.scoped_token(cid, ent, 0, "tester/other"), 403, "not entitled"),
      "a repository it is not entitled to is refused")
check(refused(lambda: b.scoped_token(cid, ent, 0, "tester/gone"), 403),
      "a repository GitHub will not show (404) is dropped")

# A rewritten entitlement replans: unchanged groups keep their token, a
# removed group's token is revoked, not just forgotten.
ent2 = {"codespace": "demo", "source": "tester/app", "repositories": {"tester/app": W}}
check(b.scoped_token(cid, ent2, time.time() + 1, "") == t_app,
      "a replan keeps an unchanged group's token")
check(t_ro in stats()["revoked"], "a replan revokes a removed group's token")

# owner/* covers the owner's other repositories; a named entry wins.
cid2 = "b" * 64
R = {"contents": "read", "metadata": "read"}
ent3 = {"codespace": "wide", "source": "tester/app",
        "repositories": {"tester/app": W, "tester/*": R}}
t_wild = b.scoped_token(cid2, ent3, 0, "tester/anything")
t_named = b.scoped_token(cid2, ent3, 0, "tester/app")
s = stats()
check(s["scoped"][t_wild]["repositories"] is None and s["scoped"][t_wild]["permissions"] == R,
      "owner/* asks for no repository list")
check(s["scoped"][t_named]["permissions"] == W, "a named entry before owner/*")

# Revocation when a container goes.
check(b.revoke_container(cid2) == 2, "both of a container's tokens revoked")
check({t_wild, t_named} <= set(stats()["revoked"]), "GitHub saw both revocations")
check(not os.path.exists(os.path.join(state, f"{cid2}.json")), "its cache is gone")

# A lapsed login names the fix.
good = open(os.path.join(app, "refresh_token")).read()
open(os.path.join(app, "refresh_token"), "w").write("bogus\n")
os.unlink(os.path.join(state, "account.json"))
check(refused(lambda: b.account_token("Iv1.test"), 503, "github-login"),
      "a lapsed refresh token says to run codespace github-login")
open(os.path.join(app, "refresh_token"), "w").write(good)
print(n)
PY
) || { cat "$T/parts.log" >&2; exit 1; }
pass=$((pass + n))

# --- Through socat, as `codespace` runs it, from the host --------------------------
SOCK="$T/token.sock"
socat "UNIX-LISTEN:$SOCK,fork,mode=600,unlink-early" \
  "EXEC:python3 -I $BROKER_PY,nofork" 2>"$T/broker.log" & pids+=($!)
for _ in $(seq 1 50); do [ -S "$SOCK" ] && break; sleep 0.1; done
ask() { curl -sS --unix-socket "$SOCK" -o "$T/body" -w '%{http_code}' "$@"; }

if [ "$(ask http://host/token)" != 200 ] || ! grep -q '^ghu_account_' "$T/body"; then
  fail "the host gets the account token: $(cat "$T/body")"
fi
pass=$((pass + 1))
if [ "$(ask http://host/whoami)" != 200 ] || [ "$(jq -r .caller "$T/body")" != "this host" ] \
   || grep -q ghu_ "$T/body"; then
  fail "whoami names the host, and no token: $(cat "$T/body")"
fi
pass=$((pass + 1))
[ "$(ask -X POST http://host/revoke)" = 400 ] || fail "revoke without a container: $(cat "$T/body")"
pass=$((pass + 1))
[ "$(ask http://host/nope)" = 404 ] || fail "an unknown route"
pass=$((pass + 1))

# Before a container exists, the host asks for a codespace's token by the
# name entitlement `up` wrote, and revokes it by that name.
printf '{"codespace":"demo","source":"tester/app","repositories":{"tester/app":{"contents":"write","metadata":"read"}}}' \
  > "$T/broker/entitlements/name-demo.json"
if [ "$(ask 'http://host/token?for=name-demo')" != 200 ] || ! grep -q '^ghu_scoped_' "$T/body"; then
  fail "the host gets a name entitlement's token: $(cat "$T/body")"
fi
named=$(cat "$T/body")
[ "$(stats ".scoped[\"$named\"].repositories[0]")" = app ] || fail "the name entitlement's token covers its repository"
pass=$((pass + 1))
[ "$(ask 'http://host/token?for=name-nobody')" = 404 ] || fail "an unknown name entitlement: $(cat "$T/body")"
[ "$(ask 'http://host/token?for=../etc')" = 400 ] || fail "a bad key: $(cat "$T/body")"
pass=$((pass + 1))
[ "$(ask -X POST 'http://host/revoke?container=name-demo')" = 200 ] \
  && [ "$(stats "[.revoked[] | select(. == \"$named\")] | length")" = 1 ] \
  || fail "revoking by name: $(cat "$T/body")"
pass=$((pass + 1))

# Eight requests at once with no cached account token: exactly one refresh,
# or the others' refresh tokens would be dead (the lock, sibling §4.3).
rm -f "$T/broker/account.json"
before=$(stats .refreshes)
for i in 1 2 3 4 5 6 7 8; do
  curl -sS --unix-socket "$SOCK" -o "$T/c$i" http://host/token &
done
wait_for=8
for _ in $(seq 1 100); do
  done_n=0
  for i in 1 2 3 4 5 6 7 8; do [ -s "$T/c$i" ] && done_n=$((done_n + 1)); done
  [ "$done_n" = "$wait_for" ] && break
  sleep 0.1
done
for i in 1 2 3 4 5 6 7 8; do grep -q '^ghu_account_' "$T/c$i" || fail "concurrent request $i: $(cat "$T/c$i")"; done
[ "$(stats .refreshes)" = $((before + 1)) ] || fail "concurrent requests made $(( $(stats .refreshes) - before )) refreshes"
pass=$((pass + 1))

# The log says who asked for what, never a token.
! grep -q 'ghu_' "$T/broker.log" || fail "a token in the broker's log"
pass=$((pass + 1))

# --- Never a token to anywhere but GitHub or a loopback mock -----------------------
if out=$(CODESPACE_TEST_GITHUB=https://example.com python3 -I "$BROKER_PY" </dev/null 2>&1); then
  fail "a non-loopback CODESPACE_TEST_GITHUB was accepted"
fi
[[ "$out" == *"must be http://127.0.0.1"* ]] || fail "non-loopback override: $out"
pass=$((pass + 1))

echo "ok: $pass cases"
