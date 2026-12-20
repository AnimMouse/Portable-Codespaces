#!/usr/bin/env bash
# tests/repos.sh — customizations.codespaces.repositories with the GitHub
# App (docs/GITHUB-APP.md §4.7): how a request is normalised and clamped,
# what is approved without a terminal, and the entitlement it makes. No
# Docker and no broker: the functions are sourced from the CLI.
#
#   tests/repos.sh        exits non-zero on the first failure

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=codespace
. "$HERE/../codespace"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
STATE="$T/state" BROKER="$T/broker" WORKSPACES="$T/ws"
mkdir -p "$STATE/demo" "$BROKER/entitlements" "$WORKSPACES"
sput demo source https://github.com/Octo/app.git
# The broker is not needed to write an entitlement.
start_broker() { :; }

pass=0
fail() { echo "FAIL: $*" >&2; exit 1; }
# config <repositories JSON>: what read-configuration would have given `up`.
config() { CONFIG_JSON=$(jq -cn --argjson r "$1" '{configuration: {customizations: {codespaces: {repositories: $r}}}}'); }
req() { requested_repositories Octo/app 2>"$T/notes"; }
# is <json> <jq filter that must be true>
is() { jq -e "$2" <<< "$1" >/dev/null || fail "$2 on: $1"; }

# --- Normalising, as Codespaces reads the block -----------------------------------
config '{"octo/lib": {"permissions": "read-all"}}'
out=$(req)
is "$out" '.["octo/lib"].contents == "read" and .["octo/lib"].packages == "read" and .["octo/lib"].metadata == "read"'
is "$out" '[.["octo/lib"][] | select(. == "write")] | length == 0'
pass=$((pass + 1))

config '{"Octo/tools": {"permissions": "write-all"}}'
out=$(req)
is "$out" '.["Octo/tools"].contents == "write" and .["Octo/tools"].actions == "write"'
is "$out" '.["Octo/tools"].packages == "read"'
pass=$((pass + 1))

config '{"octo/*": {"permissions": {"contents": "read"}}}'
out=$(req)
is "$out" '.["octo/*"] == {"metadata": "read", "contents": "read"}'
pass=$((pass + 1))

# --- Dropped, each with a note --------------------------------------------------------
config '{"other/lib": {"permissions": "read-all"}, "not a repo": {"permissions": "read-all"},
         "octo/x": {"permissions": "everything"},
         "octo/y": {"permissions": {"contents": "write", "secrets": "write", "packages": "write"}}}'
out=$(req)
is "$out" 'has("other/lib") | not'
is "$out" 'has("not a repo") | not'
is "$out" 'has("octo/x") | not'
grep -q 'other/lib: not owned by Octo' "$T/notes" || fail "no note for another owner: $(cat "$T/notes")"
grep -q 'not a repo: not owner/name' "$T/notes" || fail "no note for a bad name"
grep -q 'octo/x: permissions must be' "$T/notes" || fail "no note for bad permissions"
pass=$((pass + 1))
# A permission the app lacks is dropped; one beyond its level is clamped.
is "$out" '.["octo/y"] == {"metadata": "read", "contents": "write", "packages": "read"}'
grep -q 'octo/y: secrets, which the app does not have' "$T/notes" || fail "no note for secrets"
pass=$((pass + 1))

# No configuration, or no block at all: nothing requested.
CONFIG_JSON='{"configuration": {}}'
[ "$(req)" = '{}' ] || fail "no block should request nothing"
CONFIG_JSON=""
[ "$(req)" = '{}' ] || fail "no configuration should request nothing"
pass=$((pass + 1))

# A codespace with no repository of its own cannot ask for others.
config '{"octo/lib": {"permissions": "read-all"}}'
[ "$(requested_repositories "" 2>/dev/null)" = '{}' ] || fail "no source repository should get nothing"
pass=$((pass + 1))

# --- Approval: never without a terminal -------------------------------------------------
config '{"octo/lib": {"permissions": "read-all"}}'
approve_repositories demo </dev/null 2>"$T/notes"
[ ! -e "$STATE/demo/repositories.approved" ] || fail "granted with no terminal"
grep -q 'no terminal to ask at' "$T/notes" || fail "did not say why: $(cat "$T/notes")"
pass=$((pass + 1))

# Approved before (as a terminal would have): kept without asking.
requested_repositories Octo/app 2>/dev/null > "$STATE/demo/repositories.approved"
approve_repositories demo </dev/null 2>"$T/notes"
is "$(cat "$STATE/demo/repositories.approved")" 'has("octo/lib")'
! grep -q 'asks for GitHub access' "$T/notes" || fail "asked again about an approved repository"
pass=$((pass + 1))

# Widened since: asked again, and only the unchanged part kept meanwhile.
config '{"octo/lib": {"permissions": "write-all"}, "octo/docs": {"permissions": "read-all"}}'
approve_repositories demo </dev/null 2>"$T/notes"
grep -q 'octo/lib: ' "$T/notes" || fail "a widened request was not shown"
[ ! -e "$STATE/demo/repositories.approved" ] || fail "kept a grant the request no longer matches: $(cat "$STATE/demo/repositories.approved")"
pass=$((pass + 1))

# --- The entitlement ------------------------------------------------------------------
# The source repository's own entry adds to its defaults; others as approved.
printf '%s\n' '{"Octo/App": {"metadata": "read", "actions": "write"}, "octo/lib": {"metadata": "read", "contents": "read"}}' \
  > "$STATE/demo/repositories.approved"
put_entitlement cid1 demo Octo/app
ent=$(cat "$BROKER/entitlements/cid1.json")
is "$ent" '.source == "Octo/app"'
is "$ent" '.repositories["Octo/app"].actions == "write" and .repositories["Octo/app"].contents == "write"'
is "$ent" '.repositories["Octo/app"].checks == "read"'
is "$ent" '.repositories | has("Octo/App") | not'
is "$ent" '.repositories["octo/lib"] == {"metadata": "read", "contents": "read"}'
pass=$((pass + 1))

# Nothing approved: the source repository with its defaults only.
rm "$STATE/demo/repositories.approved"
put_entitlement cid2 demo Octo/app
is "$(cat "$BROKER/entitlements/cid2.json")" ".repositories == {\"Octo/app\": $SOURCE_PERMISSIONS}"
pass=$((pass + 1))

echo "ok: $pass cases"
