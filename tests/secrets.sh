#!/usr/bin/env bash
# tests/secrets.sh — how `codespace` merges secrets and picks the GitHub
# token (CLAUDE.md §3), with no Docker: the functions are sourced from the
# CLI and run against a throwaway config directory. The values are dummies.
#
#   tests/secrets.sh        exits non-zero on the first failure

# Single-quoted $1 and $ODD are for the shells this starts, not this one.
# shellcheck disable=SC2016
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=codespace
. "$HERE/../codespace"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
CONF_DIR="$T/conf"
mkdir -p "$CONF_DIR/repos/Owner" "$T/bin"
# A `gh` that is logged in, for step 5 of the token order.
printf '#!/bin/sh\n[ "$1 $2" = "auth token" ] && echo gh-login-token\n' > "$T/bin/gh"
chmod +x "$T/bin/gh"
PATH="$T/bin:$PATH"

pass=0
fail() { echo "FAIL: $*" >&2; exit 1; }
# want <file> <KEY> <value|-absent>
want() {
  local got
  if [ "$3" = -absent ]; then
    ! grep -q "^$2=" "$1" || fail "$2 should be absent, got: $(grep "^$2=" "$1")"
  else
    got=$(secret_value "$2" "$1") || fail "$2 missing"
    [ "$got" = "$3" ] || fail "$2 is '$got', want '$3'"
  fi
}
secrets() { printf '%s\n' "$@" > "$CONF_DIR/$F"; chmod 600 "$CONF_DIR/$F"; }
reset() { rm -f "$CONF_DIR"/*.secrets "$CONF_DIR/secrets" "$CONF_DIR"/repos/*/*.secrets; }
stage() { stage_secrets demo "$T/out" "${1:-}" 2>/dev/null; }

# --- Scopes: broadest first, later keys win, the repo file case-insensitive.
reset
F=secrets secrets A=1 B=1
F=repos/Owner/Repo.secrets secrets B=2 C=2
F=demo.secrets secrets C=3
stage owner/repo
want "$T/out" A 1; want "$T/out" B 2; want "$T/out" C 3
pass=$((pass + 1))
stage other/repo
want "$T/out" B 1; want "$T/out" C 3
pass=$((pass + 1))

# --- The token table.
reset
F=secrets secrets GH_TOKEN=s-gh
GH_TOKEN=env-gh GITHUB_TOKEN=env-github stage
want "$T/out" GH_TOKEN s-gh; want "$T/out" GITHUB_TOKEN -absent
pass=$((pass + 1))

# A secrets GITHUB_TOKEN beats an environment GH_TOKEN, which would
# otherwise be read first inside.
reset
F=secrets secrets GITHUB_TOKEN=s-github
GH_TOKEN=env-gh stage
want "$T/out" GITHUB_TOKEN s-github; want "$T/out" GH_TOKEN -absent
pass=$((pass + 1))

reset
F=secrets secrets GH_TOKEN=s-gh GITHUB_TOKEN=s-github
stage
want "$T/out" GH_TOKEN s-gh; want "$T/out" GITHUB_TOKEN s-github
pass=$((pass + 1))

# Nothing in the secrets: the environment, both names as given.
reset
GH_TOKEN=env-gh GITHUB_TOKEN=env-github stage
want "$T/out" GH_TOKEN env-gh; want "$T/out" GITHUB_TOKEN env-github
pass=$((pass + 1))

# An empty value counts as unset, at every step.
reset
F=secrets secrets GH_TOKEN=
GH_TOKEN='' GITHUB_TOKEN=env-github stage
want "$T/out" GITHUB_TOKEN env-github; want "$T/out" GH_TOKEN -absent
pass=$((pass + 1))

# Nothing anywhere: this host's gh login, as GITHUB_TOKEN.
reset
GH_TOKEN='' GITHUB_TOKEN='' stage
want "$T/out" GITHUB_TOKEN gh-login-token; want "$T/out" GH_TOKEN -absent
pass=$((pass + 1))
[ "$(staged_token "$T/out")" = gh-login-token ] || fail "staged_token"
pass=$((pass + 1))

# --- What reaches the codespace: never DOTFILES_TOKEN; any value literal.
reset
# The odd value is the point: quotes, $, a backslash and spaces.
odd='it'\''s $HOME `x` \n "q" a b'
F=secrets secrets "ODD=$odd" DOTFILES_TOKEN=dot GH_TOKEN=s-gh
stage
secrets_sh "$T/out" > "$T/sh"
! grep -q DOTFILES_TOKEN "$T/sh" || fail "DOTFILES_TOKEN in ~/.codespace-secrets"
got=$(sh -c '. "$1"; printf %s "$ODD"' sh "$T/sh")
[ "$got" = "$odd" ] || fail "sh round trip: '$got'"
got=$(dash -c '. "$1"; printf %s "$ODD"' sh "$T/sh" 2>/dev/null || sh -c '. "$1"; printf %s "$ODD"' sh "$T/sh")
[ "$got" = "$odd" ] || fail "dash round trip: '$got'"
pass=$((pass + 1))
secrets_json "$T/out" > "$T/json"
jq -e 'has("DOTFILES_TOKEN") | not' "$T/json" >/dev/null || fail "DOTFILES_TOKEN in --secrets-file"
[ "$(jq -r .ODD "$T/json")" = "$odd" ] || fail "json round trip"
[ "$(jq -r .GH_TOKEN "$T/json")" = s-gh ] || fail "json token"
pass=$((pass + 1))
[ "$(secret_value DOTFILES_TOKEN "$T/out")" = dot ] || fail "DOTFILES_TOKEN not kept for the dotfiles fetch"
pass=$((pass + 1))

# --- repo_key: a file path, so only plain segments.
for c in "https://github.com/a/b.git a/b" "git@github.com:a/b a/b" "https://github.com/a/b/ a/b" \
         "https://x/../etc " "(new) "; do
  url=${c% *} k=${c##* }
  [ "$(repo_key "$url")" = "$k" ] || fail "repo_key $url: '$(repo_key "$url")', want '$k'"
done
pass=$((pass + 1))

echo "ok: $pass cases"
