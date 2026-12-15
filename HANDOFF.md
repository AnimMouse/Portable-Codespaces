# HANDOFF

Where things stand. CLAUDE.md is the design authority; this file is state.

## Done

- **Design** (CLAUDE.md), agreed with the user 2026-11-08.
- **Scaffold** (2026-11-19).
- **Phase 1** (2026-11-19), host mode, **verified on x86_64** (2026-12-04,
  below), not yet on arm64:
  - `setup`: checks commands, architecture, Docker access, the cgroup driver
    (`systemd 2` required), the port range and the disk floor. It records
    pre-existing images, installs the manifest's tools (sha256-verified,
    renamed into place, code-server made immutable) and writes the
    `bin/devcontainer` shim.
  - `up` (repo or existing name, `--name`), `new`, `rebuild`, `down`, `rm`
    (`--repo` asks first), `list`, `shell` (`-- cmd` too), `logs`, `status`,
    `tunnel`.
  - The slice `portablecodespaces.slice`: `systemctl set-property --runtime`
    with CPUQuota, CPUWeight, MemoryMax, MemorySwapMax=0, TasksMax and
    IOWeight, applied by every `up` before any container starts, then read
    back.
  - `lib/docker-wrapper`: adds the caps, the label, our network, the
    loopback-only editor port and the read-only code-server mount to the one
    `docker run`. It refuses whatever would reach the host (CLAUDE.md §5).
  - After `devcontainer up`, `up` checks the container (label, cgroup parent,
    OOM score, not privileged, only `127.0.0.1:<port>` published, and the
    kernel's `/proc/<pid>/cgroup`). A container that fails is stopped.
  - The editor is code-server from `/opt/code-server`, started with `docker
    exec -d` as the remote user and probed on `/healthz`.

## Verified here (dev container: Ubuntu 26.04 x86_64, no Docker, no systemd)

- shellcheck clean. `tests/wrapper.sh`: 43 cases. A deliberately broken
  wrapper fails it.
- Tool install for real: the three downloads verified and unpacked, the
  reinstall is a no-op, a wrong sha256 is refused with no leftovers, and
  `bin/devcontainer --version` prints 0.90.0.
- `chattr +i` fails here (no `CAP_LINUX_IMMUTABLE`), and setup stops with a
  clear error.
- With a stub docker, through the real devcontainer CLI: a generated config
  and a repo's own config are accepted, and a compose config is refused.
- Config validation, port allocation, URL to name, `list`, `tunnel`, and the
  caps math.

## Verified on a real host (2026-12-04)

A disposable DigitalOcean VM: x86_64, Ubuntu 26.04.1, docker.io 29.1.3, 2 vCPU,
4 GB. Measured, not inferred; the numbers are in CLAUDE.md §9.

- `setup` from nothing (Docker from apt), `up` of this repo in 1m37s.
- The caps in the kernel's own files; every process in the slice at OOM
  score 500, `docker exec` ones included; only `127.0.0.1:9001` listening,
  and the public IP refused.
- CPU cap and priority under load, memory cap with an OOM kill, reboot with
  nothing autostarting and `up` restoring the caps.
- Refusals through the real CLI: `--privileged`, `appPort`, the docker
  socket, `--network=host`, compose. No container left behind by any.
- `down`, `up`, `list`, `status`, `logs`, `shell`, `rm --repo`, `tunnel`, and
  the editor's `/healthz` through `ssh -L`.
- Fixed there: the wrapper's refusal reason was buried above the
  devcontainer CLI's stack trace; `up` now repeats it as its last line.

## This repo's dev container

`.devcontainer/` has docker-in-docker and sets `UNSAFE_NO_CAPS=1`, so the
whole flow except the caps runs here. The caps can only be tested on a real
host.

Run there on 2026-12-04 (Docker 29.10.1, cgroupfs): `setup` (chattr works,
the container is privileged), `new`, `down`, `up`, `rebuild`, `status`,
`logs`, `shell`. No cgroup parent, as intended; OOM score 500 on every
process, pids limit, only `127.0.0.1:<port>`, code-server read-only and
immutable, our network. Found there:

- `new` was refused for mounting the whole install: the CLI mounts the
  nearest git root. Fixed with `--mount-workspace-git-root false`.
- `up AnimMouse/Portable-Codespaces` is now refused, correctly: this repo's
  own `.devcontainer/` uses docker-in-docker, which needs `--privileged`.
  Test with `new` or another public repo.

## Verified on arm64 (2026-12-13)

A disposable Oracle Ampere VM: Ubuntu 26.04.1, docker.io 29.1.3, 1 vCPU, 4 GB,
the install copied with its `.git`. The x86_64 run repeated: `setup` with the
arm64 tools, `new` and `up octocat/Hello-World`, caps in the kernel files,
OOM score 500 everywhere, loopback-only ports, CPU (combined cap and
priority) and memory load tests, refusals, lifecycle, tunnel, reboot.
Numbers in CLAUDE.md §9. Fixed there: a foreign-architecture image's reason
is now repeated as `up`'s last line.

## Next: the Pi, then one production VPS

On the Pi (Ubuntu 24.04), check `cat /sys/fs/cgroup/cgroup.controllers`
includes `memory` first. On production, keep the default caps and run the
load tests inside them only (CLAUDE.md §10).

## Phase 2 (2026-12-14)

Written and run in the dev container: secrets scopes, the token table,
the credential helper, identity, dotfiles, `ssh-auth` (forwarded and
`SSH_KEY`) with signing, `sync`. Details in CLAUDE.md §9. Codespaces made
before Phase 2 need `codespace rebuild` for the `/opt/codespace-ssh` mount.

**Done (2026-12-15):** verified by the user on their DigitalOcean droplet:
secrets, a private repo, `git push` with a real PAT, dotfiles, and `ssh -A`
from Windows into `codespace ssh-auth`, with signed commits.

## `--config` and the template (2026-12-14)

Ported from the NixOS sibling and run in the dev container (CLAUDE.md §9).
To work on this repo itself in a codespace, which its own docker-in-docker
config cannot: `codespace up AnimMouse/Portable-Codespaces --config template`.

## apt mirror (2026-12-14)

`APT_MIRROR`, else the host's own mirror when it is Ubuntu, else `off`. Run
in the dev container: explicit, auto (this container's host mirror) and
`off`, with `apt-get update` through the mirror. Not yet seen on a real VPS
provider's mirror; DigitalOcean's and Oracle's layouts are in `tests/apt.sh`.

## Root and dotfiles fixes (2026-12-14)

From the user's DigitalOcean droplet, run as root: the dotfiles clone failed
with "dubious ownership", and the install command had a typo. Root is now
refused (README "If you log in as root"), a uid mismatch after `up` is
warned about, the dotfiles clone has `safe.directory`, and a missing install
command is warned about. All four reproduced and checked in the dev
container.

## Failed `up` and `ls` (2026-12-15)

A `postCreateCommand` failure left the container running, unchecked and
shown as `running`. It is now checked as after a good `up`, left up to
debug, and shown as `failed` until a successful `up` or `rebuild`. `ls` is
an alias of `list`. isak-platform's `post-create.sh` failed on the user's
server with `env: 'node'` but passed in the dev container; cause unknown,
waiting on the full log.

## Secrets folder and owner scope (2026-12-16)

All secrets under `.portable-codespaces/secrets/`: `all`, `owners/<owner>`
(new), `repos/<owner>/<repo>`, `<name>`; `all`, `owners` and `repos` are
reserved names; the old layout migrates once. `tests/secrets.sh` covers
the order, case-insensitive matching, a repo named `all`, the migration
and the reserved names; run live in the dev container.

## Then

- `install-docker` (2026-12-15): built, run in a fresh `ubuntu:26.04`
  container; try it on the next fresh VPS (README step 2).
- `uninstall` (2026-12-15): built, run in the dev container with a
  production stand-in; the slice revert needs a real host.
- `update` (2026-12-15): built, run in a throwaway clone (CLAUDE.md §9).
- Phase 3: `gc`, `backup`/`restore`
  (encrypted, for destroying a disposable VPS between sessions).
- Isolated mode: deferred until there is a use case (CLAUDE.md §9).
- `AUTOSTART=1`: needs the caps in place before Docker restarts anything at
  boot.
