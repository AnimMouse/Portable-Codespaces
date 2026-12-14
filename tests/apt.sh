#!/usr/bin/env bash
# tests/apt.sh — which apt mirror a codespace is pointed at: APT_MIRROR, or
# the host's own when it is Ubuntu. No Docker: host_apt_uris reads sample
# /etc trees, and resolve_apt_mirror is run with explicit settings.
#
#   tests/apt.sh        exits non-zero on the first failure

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=codespace
. "$HERE/../codespace"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
pass=0
fail() { echo "FAIL: $*" >&2; exit 1; }

# host <name> <os-release ID> <codename>: a sample root; sources written after.
host() {
  mkdir -p "$T/$1/etc/apt/sources.list.d"
  printf 'ID=%s\nVERSION_CODENAME=%s\n' "$2" "$3" > "$T/$1/etc/os-release"
}
# uris <name> <main> <security>
uris() {
  local got; got=$(host_apt_uris "$T/$1")
  [ "$got" = "$(printf '%s\n%s' "$2" "$3")" ] || fail "$1: got '$(tr '\n' '|' <<< "$got")', want '$2|$3'"
  pass=$((pass + 1))
}

# DigitalOcean, deb822 (24.04 onward): its own mirror, Ubuntu's security.
host digitalocean ubuntu noble
cat > "$T/digitalocean/etc/apt/sources.list.d/ubuntu.sources" <<'EOF'
## Comments inside the stanza, as Ubuntu ships them
Types: deb
URIs: http://mirrors.digitalocean.com/ubuntu/
Suites: noble noble-updates noble-backports
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: http://security.ubuntu.com/ubuntu/
Suites: noble-security
Components: main restricted universe multiverse
EOF
uris digitalocean http://mirrors.digitalocean.com/ubuntu/ http://security.ubuntu.com/ubuntu/

# Oracle on arm64: a ports mirror for both; a disabled stanza first.
host oracle ubuntu resolute
cat > "$T/oracle/etc/apt/sources.list.d/ubuntu.sources" <<'EOF'
Types: deb
URIs: http://old.example/ubuntu-ports/
Suites: resolute
Enabled: no

Types: deb deb-src
URIs: http://ap-singapore-1-ad-1.clouds.ports.ubuntu.com/ubuntu-ports/
Suites: resolute	resolute-updates resolute-security
Components: main universe
EOF
uris oracle http://ap-singapore-1-ad-1.clouds.ports.ubuntu.com/ubuntu-ports/ \
            http://ap-singapore-1-ad-1.clouds.ports.ubuntu.com/ubuntu-ports/

# A legacy sources.list, with options and a deb-src line.
host legacy ubuntu jammy
cat > "$T/legacy/etc/apt/sources.list" <<'EOF'
# deb http://commented.example/ubuntu jammy main
deb-src http://src.example/ubuntu jammy main
deb [arch=amd64 signed-by=/k.gpg] http://mirror.example/ubuntu jammy main restricted
deb http://mirror.example/ubuntu jammy-security main
EOF
uris legacy http://mirror.example/ubuntu http://mirror.example/ubuntu

# Not Ubuntu: nothing, whatever its sources say.
host debian debian trixie
echo 'deb http://deb.debian.org/debian trixie main' > "$T/debian/etc/apt/sources.list"
[ -z "$(host_apt_uris "$T/debian")" ] || fail "debian: should be empty"
pass=$((pass + 1))

# --- resolve_apt_mirror: what reaches container-setup.
APT_MIRROR=http://mirror.rise.ph/ubuntu/ resolve_apt_mirror
[ "$APT_MAIN|$APT_SECURITY" = "http://mirror.rise.ph/ubuntu|http://mirror.rise.ph/ubuntu" ] || fail "explicit: $APT_MAIN|$APT_SECURITY"
pass=$((pass + 1))
APT_MIRROR=off resolve_apt_mirror
[ -z "$APT_MAIN$APT_SECURITY" ] || fail "off: $APT_MAIN|$APT_SECURITY"
pass=$((pass + 1))
APT_MIRROR=http://archive.ubuntu.com/ubuntu resolve_apt_mirror
[ -z "$APT_MAIN$APT_SECURITY" ] || fail "Ubuntu's default should rewrite nothing: $APT_MAIN"
pass=$((pass + 1))
for bad in 'ftp://x/ubuntu' 'http://x/ubuntu#y' "http://x/u'b" 'http://x/u b'; do
  if (APT_MIRROR=$bad resolve_apt_mirror) 2>/dev/null; then fail "accepted APT_MIRROR=$bad"; fi
done
pass=$((pass + 1))

echo "ok: $pass cases"
