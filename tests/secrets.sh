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
SECRETS="$CONF_DIR/secrets"
# Computed from the real install's folder when the CLI was sourced: a login
# there must not change what this test sees.
GITHUB_APP_DIR="$CONF_DIR/github-app"
mkdir -p "$SECRETS" "$T/bin"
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
secrets() { mkdir -p "$(dirname "$SECRETS/$F")"; printf '%s\n' "$@" > "$SECRETS/$F"; chmod 600 "$SECRETS/$F"; }
reset() { rm -rf "$SECRETS"; mkdir -p "$SECRETS"; }
stage() { stage_secrets demo "$T/out" "${1:-}" 2>/dev/null; }

# --- Scopes: broadest first, later keys win, the repo file case-insensitive.
reset
F=all secrets A=1 B=1
F=repos/Owner/Repo secrets B=2 C=2
F=demo secrets C=3
stage owner/repo
want "$T/out" A 1; want "$T/out" B 2; want "$T/out" C 3
pass=$((pass + 1))
stage other/repo
want "$T/out" B 1; want "$T/out" C 3
pass=$((pass + 1))

# --- The owner level, between all and the repo, matched case-insensitively.
reset
F=all secrets A=all B=all C=all D=all
F=owners/octo-ORG secrets B=owner C=owner D=owner
F=repos/Octo-Org/thing secrets C=repo D=repo
F=demo secrets D=name
stage Octo-Org/Thing
want "$T/out" A all; want "$T/out" B owner; want "$T/out" C repo; want "$T/out" D name
pass=$((pass + 1))
stage octo-org/other
want "$T/out" B owner; want "$T/out" C owner
pass=$((pass + 1))
stage someone-else/thing
want "$T/out" B all; want "$T/out" C all
pass=$((pass + 1))
# A repo really named `all` is a repo, not the owner level.
reset
F=owners/o secrets X=owner
F=repos/o/all secrets X=repo-named-all
stage o/all; want "$T/out" X repo-named-all
stage o/other; want "$T/out" X owner
pass=$((pass + 1))

# --- The token table.
reset
F=all secrets GH_TOKEN=s-gh
GH_TOKEN=env-gh GITHUB_TOKEN=env-github stage
want "$T/out" GH_TOKEN s-gh; want "$T/out" GITHUB_TOKEN -absent
pass=$((pass + 1))

# A secrets GITHUB_TOKEN beats an environment GH_TOKEN, which would
# otherwise be read first inside.
reset
F=all secrets GITHUB_TOKEN=s-github
GH_TOKEN=env-gh stage
want "$T/out" GITHUB_TOKEN s-github; want "$T/out" GH_TOKEN -absent
pass=$((pass + 1))

reset
F=all secrets GH_TOKEN=s-gh GITHUB_TOKEN=s-github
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
F=all secrets GH_TOKEN=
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

# --- The GitHub App, step 3 (docs/GITHUB-APP.md §4.5), with the broker
# stubbed: it records each call and answers with a dummy token, or fails.
app_token() {
  echo "$1 $2" >> "$T/app-calls"
  [ -z "${APP_FAIL:-}" ] || return 1
  echo app-scoped-token
}
mkdir -p "$GITHUB_APP_DIR"; echo r0 > "$GITHUB_APP_DIR/refresh_token"

# Logged in, nothing in the secrets: the app's token as GITHUB_TOKEN, for
# the codespace's repository, never the host's environment or gh login.
reset; rm -f "$T/app-calls"
GH_TOKEN=env-gh GITHUB_TOKEN=env-github stage owner/repo
want "$T/out" GITHUB_TOKEN app-scoped-token; want "$T/out" GH_TOKEN -absent
[ "$GITHUB_AUTH" = app ] || fail "GITHUB_AUTH is $GITHUB_AUTH, want app"
[ "$(cat "$T/app-calls")" = "demo owner/repo" ] || fail "app_token called with: $(cat "$T/app-calls")"
pass=$((pass + 1))

# A token in the secrets keeps the codespace on it; the app is not asked.
for tok in GH_TOKEN GITHUB_TOKEN; do
  reset; rm -f "$T/app-calls"
  F=repos/owner/repo secrets "$tok=s-pat"
  stage owner/repo
  want "$T/out" "$tok" s-pat
  [ "$GITHUB_AUTH" = secrets ] || fail "$tok in secrets: GITHUB_AUTH is $GITHUB_AUTH"
  [ ! -e "$T/app-calls" ] || fail "$tok in secrets: the app was asked"
  pass=$((pass + 1))
done

# The app failing gives no token, rather than the unscoped ones below it.
reset; rm -f "$T/app-calls"
APP_FAIL=1 GH_TOKEN=env-gh GITHUB_TOKEN=env-github stage owner/repo
want "$T/out" GITHUB_TOKEN -absent; want "$T/out" GH_TOKEN -absent
[ "$GITHUB_AUTH" = none ] || fail "app failing: GITHUB_AUTH is $GITHUB_AUTH"
pass=$((pass + 1))

# No repository to scope to (a `new` codespace): no token either.
reset; rm -f "$T/app-calls"
GH_TOKEN=env-gh stage
want "$T/out" GITHUB_TOKEN -absent; want "$T/out" GH_TOKEN -absent
[ ! -e "$T/app-calls" ] || fail "no repository: the app was asked"
pass=$((pass + 1))

# Logged out again: the environment, as before.
rm -rf "$GITHUB_APP_DIR"
reset
GH_TOKEN=env-gh stage owner/repo
want "$T/out" GH_TOKEN env-gh
[ "$GITHUB_AUTH" = environment ] || fail "logged out: GITHUB_AUTH is $GITHUB_AUTH"
pass=$((pass + 1))

# --- What reaches the codespace: never DOTFILES_TOKEN; any value literal.
reset
# The odd value is the point: quotes, $, a backslash and spaces.
odd='it'\''s $HOME `x` \n "q" a b'
F=all secrets "ODD=$odd" DOTFILES_TOKEN=dot GH_TOKEN=s-gh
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

# --- The layout before 2026-12-16, moved once into secrets/.
rm -rf "$CONF_DIR"; mkdir -p "$CONF_DIR/repos/Owner"
printf 'OLD=all\n' > "$CONF_DIR/secrets"
printf 'OLD=repo\n' > "$CONF_DIR/repos/Owner/Repo.secrets"
printf 'OLD=name\n' > "$CONF_DIR/demo.secrets"
migrate_secrets 2>/dev/null
[ -d "$SECRETS" ] || fail "migration: no secrets/ folder"
[ "$(cat "$SECRETS/all")" = OLD=all ] || fail "migration: secrets/all"
[ "$(cat "$SECRETS/repos/Owner/Repo")" = OLD=repo ] || fail "migration: repos"
[ "$(cat "$SECRETS/demo")" = OLD=name ] || fail "migration: <name>"
[ ! -e "$CONF_DIR/repos" ] && [ ! -e "$CONF_DIR/demo.secrets" ] || fail "migration: old files left"
[ "$(stat -c %a "$SECRETS")" = 700 ] && [ "$(stat -c %a "$SECRETS/all")" = 600 ] || fail "migration: permissions"
migrate_secrets 2>/dev/null
[ "$(cat "$SECRETS/all")" = OLD=all ] || fail "migration: a second run changed something"
pass=$((pass + 1))
# Never over a file already there.
printf 'NEW=1\n' > "$CONF_DIR/demo.secrets"
migrate_secrets 2>/dev/null
[ "$(cat "$SECRETS/demo")" = OLD=name ] && [ -e "$CONF_DIR/demo.secrets" ] || fail "migration overwrote secrets/demo"
rm -f "$CONF_DIR/demo.secrets"
pass=$((pass + 1))

# --- Codespace names that would land on another scope's file.
for n in all owners repos refs; do
  if (validate_name "$n") 2>/dev/null; then fail "name $n accepted"; fi
done
(validate_name allowed-name) || fail "an ordinary name refused"
pass=$((pass + 1))

# --- repo_key: a file path, so only plain segments.
for c in "https://github.com/a/b.git a/b" "git@github.com:a/b a/b" "https://github.com/a/b/ a/b" \
         "https://x/../etc " "(new) "; do
  url=${c% *} k=${c##* }
  [ "$(repo_key "$url")" = "$k" ] || fail "repo_key $url: '$(repo_key "$url")', want '$k'"
done
pass=$((pass + 1))

echo "ok: $pass cases"
