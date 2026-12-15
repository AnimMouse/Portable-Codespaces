# HANDOFF

Where things stand, as of 2026-12-16. CLAUDE.md is the design authority and
holds the measured numbers (§9); this file is state: what exists, where it
was verified, and what is open.

## Status

| Phase | State |
|---|---|
| 1 — Foundation (host mode, caps, wrapper, lifecycle) | **Done.** Verified on real x86_64 and arm64 VMs. Pi and a production VPS still to run |
| 2 — Identity (secrets, token, dotfiles, ssh-auth, sync) | **Done.** Verified by the user on their DigitalOcean droplet |
| 3 — Cleanup and disposable hosts | `install-docker`, `update`, `uninstall` built; **`backup`/`restore` and `gc` next** |
| Isolated mode | Deferred until there is a use case (CLAUDE.md §9) |

Checks before every commit (CLAUDE.md §10): `shellcheck -x codespace lib/*
tests/*.sh`, `tests/wrapper.sh` (50 cases), `tests/secrets.sh` (20),
`tests/apt.sh` (8). None needs Docker.

## What exists

**Commands:** `setup`, `install-docker`, `up` (repo, name, `--name`,
`--config`), `new`, `rebuild`, `down` (`--all`), `rm` (`--repo`), `list`/`ls`,
`shell` (`-- cmd`), `logs`, `status`, `tunnel`, `sync`, `ssh-auth`
(`--all`), `update`, `uninstall` (`--yes`). Stubbed: `gc`, `backup`,
`restore`.

**Production safety (CLAUDE.md §5):** one slice for all codespaces with CPU,
memory, pids and OOM caps, set with `systemctl set-property --runtime`
before any container starts and checked in the kernel after every `up`
(a failed `up` included). `lib/docker-wrapper` adds the caps, label,
network, loopback-only port and read-only code-server, and refuses what
would reach the host. Root is refused. Images we own are named positively
(`vsc-*`, plus base images `up` saw arrive), never "anything not there
before".

**Identity (CLAUDE.md §3):**
- Secrets in one folder, `.portable-codespaces/secrets/`: `all`,
  `owners/<owner>`, `repos/<owner>/<repo>`, `<name>`, merged broadest
  first. The older layout migrates once, automatically.
- Tokens keep the name they were given (the Sprites table).
- A credential helper answers for github.com only.
- Private clones run on the host with the token, never written into the
  checkout.
- `ssh-auth`: a forwarded agent, or `SSH_KEY` unlocked once into a shared
  agent, relayed per codespace. `--all` does every running one.
- `COMMIT_SIGNING=auto|require|off`, with a clear "run ssh-auth" error from
  `lib/git-sign-codespace`.
- The environment sets identity, signing, auth and `init.defaultBranch
  main` at system level. Dotfiles are optional and for preferences only.

**Other features:**
- `--config repo|template|plain|auto|<path>` and the NixOS template, with
  `.persist` and Claude Code volumes, recorded in `data/volumes/`.
- `/workspaces/refs`, shared by every codespace (`CONTAINER_REFS=0` turns
  it off).
- `APT_MIRROR`, else the host's own Ubuntu mirror.
- `list` shows `NAME PORT STATE IDLE URL`, as in the NixOS sibling.
- `update` pulls by fast-forward only, then hands over to the new
  `codespace` for the tools.
- `uninstall` is a dry run by default.

## Where each part was verified

| Where | What |
|---|---|
| DigitalOcean x86_64 VM (2026-12-04) | Phase 1 end to end; caps measured under load; reboot |
| Oracle arm64 VM (2026-12-13) | Phase 1 again with the arm64 tools; combined CPU cap across two codespaces |
| The user's DigitalOcean droplet (2026-12-15) | Phase 2: real PAT, private clone, `git push`, dotfiles, `ssh -A` signing |
| This dev container (`UNSAFE_NO_CAPS=1`, no systemd) | everything except the caps: `--config`, refs, apt mirror, failed `up`, `down --all`, `list`, `COMMIT_SIGNING`, `ssh-auth --all` in both modes, the secrets folder and migration, `uninstall` next to a production stand-in |
| Throwaway containers and clones | `install-docker` (fresh `ubuntu:26.04`), the Docker offer in `uninstall`, `update` (a clone with its own origin, a real manifest bump) |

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
- **`COMMIT_SIGNING`, `ssh-auth --all` and the secrets migration on the
  user's server.** They arrive with the next `codespace update` there.

## Open questions and issues

- **`backup` design, waiting on the user:**
  - encryption with `gpg --symmetric` (already on Ubuntu) or `age` (an extra
    apt package);
  - whether it stops every running codespace or only some.

  The rest of the design is agreed (CLAUDE.md §9).
- **`gc`, to decide when built:** whether removing an idle codespace also
  deletes its checkout, as Codespaces does, which loses uncommitted work.
- **isak-platform's `post-create.sh`** failed on the user's server with
  `env: 'node': No such file or directory`, but passed in full in this dev
  container. Cause unknown; waiting on the full log, which shows the step,
  and the server's `uname -m`, `id -u` and secret key names. The user works
  around it with `--config template`.
- **`AUTOSTART=1`** (for the Pi) needs the caps in place before Docker
  restarts anything at boot; refused until solved.

## Decisions made with the user, this stretch

- **2026-12-14:**
  - tokens follow the Sprites table;
  - `ssh-auth` supports both forwarding and a key file;
  - `--config` and the template are ported from the NixOS sibling;
  - `APT_MIRROR` falls back to the host's mirror.
- **2026-12-15:**
  - isolated mode deferred;
  - root refused, with the README showing how to make a user;
  - `COMMIT_SIGNING` added;
  - `ssh-auth --all` with one shared key agent;
  - `/workspaces/refs` with `CONTAINER_REFS`;
  - `list` in the NixOS format;
  - the environment owns git config, not dotfiles.
- **2026-12-16:** all secrets in one folder, with an owner scope
  (`owners/`, not `repos/<owner>/all`, as a repo may be named `all`).

## The user's dotfiles

`AnimMouse/dotfiles-codespaces` is now for **GitHub Codespaces only**
(commit a9460e8 there). Its README tells the sibling repos' sessions to
stop using it and what to set at system level instead. Still to do in the
siblings' own sessions: drop the dotfiles setting, and add
`init.defaultBranch main` to the NixOS VM and Sprites.

## On the user's server, after the next `codespace update`

- Secrets move into `.portable-codespaces/secrets/` on the first command.
- Remove `DOTFILES_REPOSITORY` and `DOTFILES_INSTALL_COMMAND` from the
  config.
- In existing codespaces, `rm ~/.config/git/local` (or `rebuild`), then
  `codespace sync <name>` for the default branch and signing settings.
- After a reboot: `up` the codespaces, then `ssh-auth --all` from an `ssh -A`
  session.
