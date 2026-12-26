# HANDOFF

Where things stand, as of 2026-12-26. CLAUDE.md is the design authority and
holds the measured numbers (§9); `docs/GITHUB-APP.md` holds the GitHub App
design and its checks. This file is state: what exists, where it was
verified, and what is open.

## Status

| Part | State |
|---|---|
| Phase 1 — Foundation (host mode, caps, wrapper, lifecycle) | **Done.** Verified on real x86_64 and arm64 VMs. The Pi and a production VPS still to run |
| Phase 2 — Identity (secrets, token, dotfiles, sync) | **Done.** Verified by the user on their DigitalOcean droplet |
| Commit signing on the host (`ssh-auth`, the signing service) | **Done.** Verified by the user on their server in both modes, forwarded agent and `SSH_KEY` (2026-12-26) |
| GitHub App (`docs/GITHUB-APP.md`) | Phases 2 to 4 **built**. The user checked `github-login`, the broker, `gh auth status` and `git pull` on their server; `git push`, extra repositories and the rest of §7 there still to do |
| Phase 3 — Cleanup and disposable hosts | `install-docker`, `update`, `uninstall` built; `backup`/`restore` and `gc` still to do |
| Isolated mode | Deferred until there is a use case (CLAUDE.md §9) |

Checks before every commit (CLAUDE.md §10): `shellcheck -x codespace
$(ls lib/* | grep -v '\.py$') tests/*.sh`, `PYTHONPYCACHEPREFIX=$(mktemp -d)
python3 -m py_compile lib/*.py tests/*.py`, `tests/wrapper.sh` (51 cases),
`tests/secrets.sh` (26), `tests/apt.sh` (8), `tests/broker.sh` (27),
`tests/repos.sh` (12). None needs Docker.

## What exists

**Commands:** `setup`, `install-docker`, `up` (repo, name, `--name`,
`--config`), `new`, `rebuild`, `down` (`--all`), `rm` (`--repo`),
`list`/`ls` (marks codespaces that need a rebuild), `shell` (`-- cmd`),
`logs`, `status`, `tunnel`, `sync`, `ssh-auth`, `github-login` (`--status`,
`--logout`), `update`, `uninstall` (`--yes`). Stubbed: `gc`, `backup`,
`restore`.

**Production safety (CLAUDE.md §5):** one slice for all codespaces with CPU,
memory, pids and OOM caps, set with `systemctl set-property --runtime`
before any container starts and checked in the kernel after every `up`
(a failed `up` included). `lib/docker-wrapper` adds the caps, label,
network, loopback-only port and the read-only mounts, and refuses what
would reach the host. Root is refused. Images we own are named positively
(`vsc-*`, plus base images `up` saw arrive), never "anything not there
before".

**Container plumbing under `/mnt`** (the NixOS sibling's rule):
`/mnt/code-server`, `/mnt/dotfiles`, and `/mnt/github`, the one read-only
folder for the host's services (the signing and token sockets, the signing
key's `.pub`, `allowed_signers`). `up` recreates any missing mount source
before starting a container.

**Identity (CLAUDE.md §3):**
- Secrets in one folder, `.portable-codespaces/secrets/`: `all`,
  `owners/<owner>`, `repos/<owner>/<repo>`, `<name>`, merged broadest
  first.
- The token table: the secrets' `GH_TOKEN`/`GITHUB_TOKEN`, then the GitHub
  App on a logged-in host, then the host's environment and `gh` login.
  `status <name>` says which.
- With the app: a token per codespace scoped to its repository, minted by
  the broker on the host; git (`useHttpPath`) and a `gh` shim ask per
  operation, every login shell gets a fresh `GITHUB_TOKEN`, and a token
  exists before the container does, for the clone and the lifecycle
  commands. Extra repositories through `customizations.codespaces.repositories`,
  approved at `up`. Tokens revoked on `rm`, `rebuild`, `uninstall`.
- Commits signed on the host; no codespace holds an agent. `ssh-auth` (no
  name) points the service at a forwarded agent or at `SSH_KEY` unlocked
  once into a shared agent. `git@github.com:` remotes go over https inside.
  Signatures verify inside through `allowed_signers` (needs `GIT_EMAIL`).
- `COMMIT_SIGNING=auto|require|off`.
- The environment sets identity, signing, auth and `init.defaultBranch
  main` at system level. Dotfiles are optional and for preferences only.

**Other features:** `--config repo|template|plain|auto|<path>` and the
NixOS template with `.persist` and Claude Code volumes; `/workspaces/refs`;
`APT_MIRROR`, else the host's own Ubuntu mirror; `update` by fast-forward
only; `uninstall` a dry run by default.

## Where each part was verified

| Where | What |
|---|---|
| DigitalOcean x86_64 VM (2026-12-04) | Phase 1 end to end; caps measured under load; reboot |
| Oracle arm64 VM (2026-12-13) | Phase 1 again with the arm64 tools; combined CPU cap across two codespaces |
| The user's DigitalOcean droplet | Phase 2 (2026-12-15): real PAT, private clone, `git push`, dotfiles. Signing on the host in both modes (2026-12-26). The GitHub App: `github-login`, a scoped token from the broker, `gh auth status`, `git pull` (2026-12-20). The `/mnt` start failure, found there and fixed |
| This dev container (`UNSAFE_NO_CAPS=1`, no systemd) | everything except the caps, and the GitHub App against `tests/mock-github.py` with real codespaces (docs/GITHUB-APP.md §6 lists each run) |
| Throwaway containers and clones | `install-docker` (fresh `ubuntu:26.04`), the Docker offer in `uninstall`, `update` (a real manifest bump), a codespace made by older code (the `/mnt` fix, the rebuild marker) |

## Not yet verified

- **The Pi** (Ubuntu 24.04): check `memory` is in
  `/sys/fs/cgroup/cgroup.controllers` first.
- **A production VPS:** default caps, load tests inside them only (CLAUDE.md
  §10).
- **`install-docker` on a real fresh VPS** (README step 2).
- **`uninstall --yes` on a real host:** the slice revert (`systemctl
  revert`) has never run with systemd.
- **`APT_MIRROR` auto-detection on a real provider's mirror**
  (DigitalOcean, Oracle). Their layouts are only in `tests/apt.sh`.
- **The GitHub App on a real host, the rest** (docs/GITHUB-APP.md §7):
  `git push` on the app, a private clone with the pre-create token,
  private dotfiles, a codespace past 8 hours, an extra repository approved
  and pushed to, a read-only one refused a push, two hosts logged in at
  once.

## Compatibility code, to remove later

Kept for codespaces made before a layout change, and for servers not yet
updated. `codespace list` marks a codespace that still needs a rebuild.
Remove all of it in one commit once **no codespace on any server shows
"needs rebuild"**, and each server has run `ssh-auth` and one command on
the new version (the user's call):

- `/mnt` (2026-12-20): the editor's `/opt/code-server` fallback in
  `start_editor` and `report_old_editors`; the "made before /mnt/github"
  messages (`up`, `ssh-auth`, `apply_entitlement`, `lib/git-sign-codespace`);
  `OLD_SIGNING_DIR`; `needs_rebuild` itself, or keep it for the next change.
- Signing on the host (2026-12-16): `ssh_dir`, `stop_agent`,
  `stop_old_relays` and their calls in `ssh-auth`, `rm` and `uninstall`;
  `ssh-auth` accepting a name or `--all`.
- The secrets folder (2026-12-16): `migrate_secrets` and its call.
- On disk, by hand: the empty `data/signing/` and `data/state/<name>/ssh/`.

`restore_mount_sources` stays: it guards any future layout change.

## Open questions and issues

- **`backup` design, waiting on the user:**
  - encryption with `gpg --symmetric` (already on Ubuntu) or `age` (an extra
    apt package);
  - whether it stops every running codespace or only some.

  The rest of the design is agreed (CLAUDE.md §9), and it carries the
  GitHub App's refresh token (docs/GITHUB-APP.md §5).
- **`gc`, to decide when built:** whether removing an idle codespace also
  deletes its checkout, as Codespaces does, which loses uncommitted work.
  It must drop entitlements and revoke tokens as `rm` does.
- **How many logins GitHub keeps alive per user per app** (docs/GITHUB-APP.md
  §4.2), which matters with several hosts logged in.
- **isak-platform's `post-create.sh`** failed on the user's server with
  `env: 'node': No such file or directory`, but passed in full in this dev
  container. Cause unknown; waiting on the full log, which shows the step,
  and the server's `uname -m`, `id -u` and secret key names. The user works
  around it with `--config template`.
- **`AUTOSTART=1`** (for the Pi) needs the caps in place before Docker
  restarts anything at boot; refused until solved.

## Decisions made with the user, this stretch

- **2026-12-14:** tokens follow the Sprites table; `ssh-auth` supports both
  forwarding and a key file; `--config` and the template are ported from
  the NixOS sibling; `APT_MIRROR` falls back to the host's mirror.
- **2026-12-15:** isolated mode deferred; root refused; `COMMIT_SIGNING`;
  `/workspaces/refs`; `list` in the NixOS format; the environment owns git
  config, not dotfiles.
- **2026-12-16:** all secrets in one folder, with an owner scope; the
  GitHub App is in scope after all, signing service first; forwarding goes
  to the host's signing service, never into codespaces (a Cloudflare Worker
  signer was considered and dropped).
- **2026-12-20:** stay on Ubuntu (Debian and a NixOS cloud host left for
  later); container plumbing under `/mnt`, with one `/mnt/github` folder;
  the GitHub App: a new app, opt-in per host (production on PATs), the
  token-table placement, `backup` carries the refresh token.
- **2026-12-26:** signing on the host marked done after the user's checks
  in both modes.

## The user's dotfiles

`AnimMouse/dotfiles-codespaces` is now for **GitHub Codespaces only**
(commit a9460e8 there). Still to do in the siblings' own sessions: drop the
dotfiles setting, and add `init.defaultBranch main` to the NixOS VM and
Sprites.

## Day to day on the user's server

- After a reboot or a new `ssh -A` session: `codespace up <name>`, then
  `codespace ssh-auth` (no name).
- A codespace that `list` marks "needs rebuild": `codespace rebuild
  <name>` once (the checkout is kept).
- With the app, `codespace github-login --status` shows the login; a PAT
  in a codespace's secrets keeps it off the app.
