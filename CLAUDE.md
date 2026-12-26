# CLAUDE.md

Project context for Portable-Codespaces: a GitHub Codespaces-like system on any
Ubuntu VPS or Raspberry Pi, installed in a single folder in `~`.

This is the third sibling. Most of the design comes from the other two, so read
them before re-solving anything about devcontainers, dotfiles or secrets:

- [NixOS-Codespaces-VirtualBox](https://github.com/AnimMouse/NixOS-Codespaces-VirtualBox):
  read `CLAUDE.md` §3 and §8. It has the devcontainer CLI plumbing, the
  code-server install and the immutable code-server cache.
- [Sprites-Codespaces](https://github.com/AnimMouse/Sprites-Codespaces): read
  `CLAUDE.md` §3, §6 and §7. It has the PAT and secrets model, `ssh-auth`,
  dotfiles and `DOTFILES_TOKEN`.

---

## 1. Goal

`~/portable-codespaces/codespace up owner/repo` on any Ubuntu host gives a
code-server editor on that repo. You reach it from Firefox on Windows through
an SSH tunnel, with `git push`, `gh`, dotfiles and secrets working. Repos with
a `devcontainer.json` are built with the real devcontainer CLI, so
`devcontainer.json` files stay portable to GitHub Codespaces and to the NixOS
VM.

**Success criteria:**

1. `git clone` → `codespace setup` → `codespace up` works on a fresh host.
   Nothing outside the folder is needed except Docker (already there, or
   installed from apt) and sudo.
2. **On a production host, codespaces never take CPU, RAM, disk or network
   away from the jobs already running there.**
3. After `codespace uninstall` and removing the folder, the host is as it was.
   The one exception is the Docker packages, if `install-docker` added them,
   and those are removed only on request.

---

## 2. Environment facts — read before proposing anything

| Fact | Consequence |
|---|---|
| **The main use case is the user's company production VPSes**, to use their idle CPU | Disturbing production is the worst failure. §5 is not optional, and every design choice is judged against it first |
| Production VPSes run Ubuntu 26.04 and **already have Docker**, running real workloads | Never change the host Docker's global state: no `daemon.json`, no `dockerd` restart, no `system prune`, no unlabelled removals (§5) |
| Disposable VPSes (Ubuntu 24.04/26.04) **may have no Docker** | `install-docker` is opt-in and shows a warning first (§6) |
| VPSes are **both x86_64 and arm64** (ARM is cheaper) | Every downloaded tool is pinned for amd64 **and** arm64. No QEMU/binfmt fallback, because that is a global kernel change. An amd64-only image fails on ARM with a clear message |
| Raspberry Pi 4 Model B, **8 GB**, Ubuntu 24.04 arm64 (26.04 later) | Personal, not production. Caps can be looser through the config. Put `data/` on an SSD rather than the SD card |
| The user's PC is Windows with **WSL2 and Hyper-V deliberately disabled** (see the NixOS sibling's §2) | Never suggest WSL. The client side is the built-in Windows OpenSSH plus Firefox |
| The browser is Firefox, and the user dislikes Electron | The editor is code-server in the browser. Never propose VS Code Desktop or Remote-SSH as the primary interface |
| The NixOS VM already uses `localhost:8001-8020` on the PC | Each host needs its own `PORT_BASE` so tunnelled ports don't collide (§3) |
| sudo is available and acceptable | Use it for `chattr`, cgroup setup and uninstall. Keep each use narrow and say why |
| Some providers (DigitalOcean) log you in **as root** | `setup`, `up`, `new`, `rebuild`, `sync` and `ssh-auth` refuse root (§8); the README shows making a normal user. `list`, `rm` and the rest still work, to clean up a root install |
| Projects that need Docker inside the codespace stay on the NixOS VM | docker-in-docker inside codespaces is a non-goal (§4) |

---

## 3. Locked architectural decisions

These are settled. Do not re-open them unless the user explicitly asks.

### `@devcontainers/cli` + Docker, code-server inside each container
Same as both siblings. If a repo has `.devcontainer/devcontainer.json` or
`.devcontainer.json`, it is used. Otherwise `templates/devcontainer.json` is
generated outside the checkout and passed with `--override-config
--no-lockfile`. **Never write into the checkout.**

`--config repo|template|plain|auto|<path>` on `up`, `new` and `rebuild`
(ported from the NixOS sibling, 2026-12-14) picks another one, even over a
repo's own config. An explicit choice sticks to the codespace
(`data/state/<name>/config_source`). Anything but `repo` is copied to
`data/state/<name>/devcontainer.json`, which is the user's to edit; giving
`--config` again rewrites it, keeping a `.bak`. The template is the NixOS
sibling's: `gh`, Node, Claude Code with its state on a volume, and a
`/workspaces/.persist` volume that a rebuild keeps.

### Scoop-style install: everything not from apt lives in the folder
- Tools go in `apps/<tool>/<version>/`, with an `apps/<tool>/current` symlink
  and shims in `bin/`.
- `manifest` pins each tool's version, plus a URL and sha256 **per
  architecture** (amd64, arm64). Downloads are verified before unpacking.
- The tools:
  - **Node**: official tarball, used only to run the devcontainer CLI. The
    apt `nodejs` package is too old on some releases.
  - **devcontainer CLI**: the npm registry tarball, verified and unpacked
    as-is. The package has no dependencies, so no `npm install` runs and
    nothing is fetched unverified. If a release ever gains dependencies,
    stop and rethink rather than reaching for `npm install`.
  - **code-server**: standalone release tarball.
- `codespace update` moves tools to newer pinned versions. Old versions are
  kept until `gc` finds no codespace using them.
- Nothing is added to `~/.bashrc` or `PATH`. You call the CLI by its path, or
  symlink it yourself.

### code-server: unpacked once per version, immutable, mounted
Carried over from the NixOS sibling §8:
- Each version is unpacked under a lock into `apps/code-server/<v>/`, moved
  into place by rename from a staging directory, then locked with `sudo find
  ! -type l -exec chattr +i`. Do not use `chattr -R`, because it fails on
  symlinks.
- It is mounted into every container at `/mnt/code-server`. The devcontainer
  CLI's `--mount` cannot be read-only, but the docker wrapper adds the mount
  itself with `readonly` (Phase 1). The immutable bit stays as the second
  lock: it holds even against a container that can remount.
- `uninstall` clears the bit with `chattr -i` before deleting.

### Editors on `127.0.0.1:<PORT_BASE+n>`, reached only through an SSH tunnel
- code-server runs with `--auth none`. The SSH tunnel is the only lock, so
  **an editor must never bind to anything but loopback.**
- `http://localhost` on the PC side is a browser secure context, which the
  clipboard and parts of code-server need.
- `PORT_BASE` is set per host (for example a VPS at 9001, the Pi at 9101) so
  tunnelled ports don't collide with each other or with the NixOS VM.
- Each codespace keeps its port in `data/state/<name>/`, so a bookmark stays
  valid.
- `setup` and `up` refuse a port that something on the host already uses.
- `codespace tunnel` prints the `ssh -L` line, or a `LocalForward` block for
  `~/.ssh/config`.
- The devcontainer CLI cannot publish ports, so **the docker wrapper adds
  `--publish 127.0.0.1:<port>:13370` itself** (decided in Phase 1). code-server
  listens on 13370 inside the container. `up` checks afterwards that this is
  the container's only published port. No socat, no host-side process for
  the editor (the commit signing service is the one host-side process, §3
  below).

### GitHub auth: PAT and secrets files (the Sprites model)
- Secrets come in four scopes, all under one folder,
  `.portable-codespaces/secrets/` (the user's layout, 2026-12-16, so one
  permission rule covers every secret), merged broadest first, with the
  narrower scope winning key by key:
  1. `secrets/all`
  2. `secrets/owners/<owner>`: every repo of that org or user. Its own folder,
     not `repos/<owner>/all`, because a repo may really be named `all`
  3. `secrets/repos/<owner>/<repo>`
  4. `secrets/<name>`

  Owner and repo match case-insensitively. `all`, `owners` and `repos` are
  reserved codespace names, as `refs` is. The older layout (a `secrets`
  file, `repos/<o>/<r>.secrets`, `<name>.secrets`) is moved in once by
  `migrate_secrets`, never over an existing file.
- GitHub tokens keep the name they were given (the Sprites-Codespaces table,
  adopted by the user 2026-12-14, replacing "one token under both names"),
  with the GitHub App inserted as step 3 (2026-12-20):
  1. `GH_TOKEN` in the secrets → `GH_TOKEN`
  2. `GITHUB_TOKEN` in the secrets → `GITHUB_TOKEN`
  3. the GitHub App, on a host that ran `github-login` → `GITHUB_TOKEN`,
     scoped to the codespace's repository
  4. `GH_TOKEN` in the host's environment → `GH_TOKEN`
  5. `GITHUB_TOKEN` in the host's environment → `GITHUB_TOKEN`
  6. `gh auth token` on the host → `GITHUB_TOKEN`

  git's helper and `gh` read `GH_TOKEN` first, so a lower step must never
  place a `GH_TOKEN` over a higher `GITHUB_TOKEN`: the environment is used
  only when the secrets set neither name, and `gh` only when nothing above
  did. A logged-in host never falls through from step 3 to the unscoped
  ones: no repository, or the app failing, means no token. Empty counts as
  unset. `up` records which step gave the token
  (`data/state/<name>/github_auth`: app, secrets, environment, gh, none),
  `status <name>` shows it. `tests/secrets.sh` covers the table.
- A git credential helper (`lib/git-credential-codespace`), set at system
  level in the container for `https://github.com` only, with
  `useHttpPath`, gives git `GH_TOKEN`; else, in app mode, a fresh token from
  the broker for the repository git names; else `GITHUB_TOKEN`. It reads
  `~/.codespace-secrets` before the environment, so a process started
  before a `sync` gets the new token. In app mode a `gh` shim
  (`lib/gh-codespace`, linked at `/usr/local/bin/gh` over nothing but a
  link) fetches a fresh `GITHUB_TOKEN` per run, and every login shell
  fetches one too, as app tokens last 8 hours.
- `DOTFILES_TOKEN` is stored but never exported.
- **Commits are signed on the host; no codespace ever holds an agent**
  (the NixOS sibling's signing service, ported 2026-12-16 at the user's
  request). An ssh-agent cannot tell signing a commit from logging in to
  GitHub, so a codespace that could reach one could push anywhere the key
  can. `lib/git-sign-service.py` signs instead: one handler per connection
  on `data/github/sign.sock`, under `socat UNIX-LISTEN:…,fork
  EXEC:…,nofork` (`nofork` hands it the connection itself, so its peer
  credentials name the calling container, which the log records). It
  always signs in namespace `git` with the key `ssh-auth` chose, whatever
  the client asks, and returns only the signature, which cannot be used to
  log in. `data/github/` (the socket and the `.pub`) is mounted
  **read-only** into every codespace at `/mnt/github` by the wrapper, a
  directory so a restarted service is seen, and one folder for every
  host service (the token broker's socket will join it), as in the NixOS
  sibling, because mounts are fixed at create and a service added later
  then needs no rebuild (the user, 2026-12-20); the socket works
  because the container user has the host user's uid (§8). `up` and
  `ssh-auth` start the service (setsid, gone at reboot, as nothing of ours
  starts at boot); `uninstall` stops it. Verification inside works through
  `data/github/allowed_signers` (`GIT_EMAIL namespaces="git" <key>`, the
  NixOS sibling's), rewritten from the key by `ssh-auth`, `up` and `sync`,
  and set as `gpg.ssh.allowedSignersFile` with signing (2026-12-20). No
  `GIT_EMAIL`, no file: commits are signed but cannot be verified inside.
- `codespace ssh-auth` (no name: it serves every codespace, running or not
  yet made) chooses the agent the service signs with (both ways, the
  user's choice 2026-12-14), as the symlink `data/ssh-agent/source.sock`
  and `signing.pub`, read per request:
  - **forwarded**: with `ssh -A` and a key in the PC's agent. The key never
    touches the server; it works while that session is open. The one to use
    on a shared production host.
  - **`SSH_KEY`**: otherwise, a key on the server is unlocked into **one
    shared** `ssh-agent` on the host (`data/ssh-agent/`, never mounted,
    outside `data/state/` so `list` never sees it). The decrypted key lives
    only in its memory; a later `ssh-auth` reuses it without asking again.

  The price: no `ssh` with your key inside a codespace. git reaches GitHub
  over https with the token, and `git@github.com:` remotes are rewritten to
  https at system level in the container. The per-codespace relays and the
  `/opt/codespace-ssh` mount from before are gone; `ssh-auth` stops any
  relay still running, and a codespace made before needs `rebuild` to sign
  (`up`, `ssh-auth` and the client say so).
- `COMMIT_SIGNING` (the user, 2026-12-15): `auto` (default) signs once
  `ssh-auth` has chosen a key on the host, and `ssh-auth` turns it on in
  running codespaces that were set up before (`data/state/<name>/signing`);
  `require` sets signing at create, so a commit fails until `ssh-auth`
  rather than going unsigned (`--no-gpg-sign` still skips it once, and a
  user's own config could turn it off); `off` never signs and starts no
  service. Signing runs through `lib/git-sign-codespace` as
  `gpg.ssh.program`, which posts the buffer to the service, turns its 503
  into "run codespace ssh-auth", and otherwise execs `ssh-keygen`.
- Private repos are cloned on the host with the codespace's token, offered
  to github.com through `GIT_CONFIG_*` for that one command, never written
  into the checkout.
- **The GitHub App broker from the NixOS sibling is planned** (the user,
  2026-12-16, tired of a PAT per codespace; this lifts the old non-goal).
  **`docs/GITHUB-APP.md` is the design** (2026-12-20): a new app, opt-in per
  host through `codespace github-login` (production hosts stay on PATs);
  the broker on `/mnt/github/token.sock`, run like the signing service; the
  app between the secrets' tokens and the host's environment in the token
  table, so a token in the secrets keeps a codespace on its PAT; `backup`
  carries the refresh token. **Phase 2 built 2026-12-20**: `codespace
  github-login [--status|--logout]`, `lib/github-token-service.py` on
  `data/github/token.sock` (state in `data/broker/`, never mounted),
  entitlements written by `up` and dropped, with their tokens revoked, by
  `rm`, by `uninstall` and, for containers that are gone (`rebuild`), at
  the next `up`. **Phase 3 built 2026-12-20**: codespaces use the tokens
  (the token table above). Before the container exists, `up` writes a
  `name-<codespace>` entitlement and mints its token on the host (`GET
  /token?for=`, host only), so the clone and the lifecycle commands get a
  scoped token as they would a PAT; the sibling has no token there.
  `sync` switches a codespace between app and PAT mode and revokes what it
  no longer uses; `github-login` switches running codespaces over. **Phase
  4 built 2026-12-20**: `customizations.codespaces.repositories`, read from
  the configuration `up` already reads, normalised and clamped to the app's
  permissions, same owner only, and asked about at `up` before the build
  (no terminal, not granted); approvals in
  `data/state/<name>/repositories.approved`, out of the codespace's reach.
  `gc`, when built, must drop entitlements as `rm` does.
- **The environment owns git, not dotfiles** (the user, 2026-12-15): identity,
  signing, the credential helper and `init.defaultBranch main` are all set at
  system level by `lib/container-setup`, so a user's dotfiles can still
  override them and nothing here depends on any dotfiles repo. The user's
  `AnimMouse/dotfiles-codespaces` is now for GitHub Codespaces only (its
  README says so) and is not set as `DOTFILES_REPOSITORY` here: its signing
  setup wrote `commit.gpgsign = false` whenever it ran before `ssh-auth`,
  which overrode the system's `true`. `DOTFILES_REPOSITORY` stays for any
  dotfiles that carry only preferences.

### apt mirror: `APT_MIRROR`, else the host's own (2026-12-14)
- As in the NixOS sibling, `APT_MIRROR` rewrites a codespace's apt sources
  from Ubuntu's hosts to a nearer mirror, on `up` and `sync`, in both the
  deb822 and legacy layouts, without `apt-get update`.
- Left blank, the host's own mirror is used when the host is Ubuntu (the
  user's request): a VPS provider's mirror is usually the nearest. Its main
  and security URIs are read separately, so a host whose security pocket is
  still `security.ubuntu.com` keeps that for codespaces too. `off` disables
  it. Non-Ubuntu hosts and non-Ubuntu images are left alone.
- The host's architecture is the codespaces' (no emulation), so the host's
  mirror carries the right archive: `ubuntu` on amd64, `ubuntu-ports` on
  arm64, which the NixOS rewrite does not cover.
- Like there, it cannot speed up devcontainer features, which apt-install
  during the image build. `tests/apt.sh` covers the detection.

### Two containment modes, chosen per host (`MODE` in the config)

**Isolated mode is deferred** (the user, 2026-12-15) until there is a use
case; see §9. The design below stays as the plan for it. Only host mode
exists, and `MODE=isolated` is refused.

| | **host** (default) | **isolated** |
|---|---|---|
| Docker daemon | the host's own | `docker:dind`, one privileged container started with plain `docker run` (no compose) |
| Images, volumes, build cache | `/var/lib/docker`, labelled `portable-codespaces` | `data/docker/` in the folder |
| Caps on image builds | no, builds run in the host's `dockerd` | yes, builds run inside the capped dind container |
| A codespace escape reaches | the host only through a kernel exploit | the privileged dind container, so effectively root on the host |
| Uninstall | remove labelled resources and the base images we pulled, if nothing else uses them | stop dind, delete `data/docker`, remove the dind image |
| For | **production** | disposable VPSes, or when full containment matters more |

- In isolated mode, the CLI reaches dind through `DOCKER_HOST`, a unix socket
  under `data/`.
- `data/workspaces` is mounted into dind **at the same absolute path**,
  because the devcontainer CLI passes host paths to the daemon.

### Nothing of ours starts at boot (`AUTOSTART=0`)
- After a reboot, production comes up alone, and `codespace up <name>` brings
  a codespace back.
- No systemd units, cron entries or restart policies are written. Setting
  `AUTOSTART=1` gives containers `restart: unless-stopped`, and it's meant for
  the Pi.
- Without a boot hook, the `--runtime` cgroup limits from §5 are gone after a
  reboot. `up` reapplies them **before** starting any container, and
  autostarted containers must not start before the limits exist. Phase 1
  decides how to guarantee that.

### The local half is the only half
- The CLI runs on the host itself: over SSH, or `ssh host
  portable-codespaces/codespace …` from Windows.
- There is no PC-side component beyond `ssh`.
- Logic that runs inside containers lives in `lib/` and is copied in at
  create time.

---

## 4. Non-goals

- Docker inside codespaces (docker-in-docker or docker-outside-of-docker).
  Those projects use the NixOS VM.
- Public HTTPS, mTLS, Cloudflare Tunnel or Tailscale for now. The SSH tunnel
  is the design. If one is added later, it must keep code-server unreachable
  without authentication.
- Idle auto-stop and sleep.
- Coder, Kubernetes, envbuilder and Podman (same as both siblings).
- QEMU/binfmt emulation for foreign-architecture images.
- Anything written outside the folder, except:
  - Docker's own state in host mode (labelled);
  - the `--runtime` cgroup properties under `/run`;
  - the Docker packages, when `install-docker` was used.
- Changing the user's shell startup files.

---

## 5. Production safety — required, not nice-to-have

### One cgroup for everything we run
- All codespace containers (and, in isolated mode, the dind container) go into
  one parent cgroup, so **the limits apply to all codespaces combined**, not
  to each one.
- Defaults, set in the config per host:

  | Setting | Default | Effect |
  |---|---|---|
  | `CPU_MAX` | `50%` of cores | hard ceiling |
  | `CPU_WEIGHT` | low (well under the default 100) | production wins whenever both want the CPU |
  | `MEM_MAX` | `40%` of RAM | hard ceiling |
  | `PIDS_MAX` | finite | contains a fork bomb |
  | `OOM_SCORE_ADJ` | high, positive | when memory runs out across the host, the kernel kills codespaces before production |

- The limits are set with `systemctl set-property --runtime` on
  `portablecodespaces.slice`, so they live in `/run` and nothing goes in
  `/etc`. There's no dash in the name, because in systemd `a-b.slice` is a
  child of `a.slice`.
- Also `MemorySwapMax=0`: a codespace swapping under its cap would compete
  with production for disk I/O. Over the cap, it is OOM-killed inside the
  slice instead.
- Docker must report the `systemd` cgroup driver on cgroup v2, or `setup` and
  `up` refuse to run. The cgroupfs driver is not supported.
- **The one exception, `UNSAFE_NO_CAPS=1`**, is for developing this repo in
  its own dev container (`.devcontainer/`, docker-in-docker, no systemd). It
  skips the cgroup check, the slice and `--cgroup-parent`, and the slice part
  of the container check; everything else (OOM score, pids limit, loopback
  port, refusals) still applies. `codespace` refuses it unless `/.dockerenv`
  or `/run/.containerenv` exists, and the wrapper checks again, so it cannot
  take effect on a VPS or the Pi.
- On the Pi, raise them in its config (for example `CPU_MAX=100%`,
  `MEM_MAX=75%`).
- Disk-I/O weight is applied when the block device's scheduler honours it.
  Virtio disks often use `none`, so it is never promised.

### Caps without touching the repo's `devcontainer.json`
- The devcontainer CLI is run with `--docker-path lib/docker-wrapper`.
- The wrapper passes everything through to the real `docker` (or to dind's
  socket). On `run` and `create`, it first adds:
  - `--label portable-codespaces=<name>`
  - `--cgroup-parent=<our cgroup>`
  - `--oom-score-adj`
  - `--pids-limit`
  - the image's platform check
- The repo's config is never edited, and the generated config doesn't need
  `runArgs`.
- The wrapper also **refuses** anything in a repo's `devcontainer.json` that
  would hand the container the host (Phase 1, from reading the devcontainer
  CLI source):
  - `--privileged`, `--device`, `--gpus`;
  - dangerous capabilities (`SYS_ADMIN`, `ALL` and the like; `SYS_PTRACE`
    stays allowed for debuggers);
  - unconfined AppArmor/SELinux (`seccomp=unconfined` stays allowed, as it
    is common next to `SYS_PTRACE`);
  - host namespaces (`--pid/--ipc/--uts/--userns/--cgroupns host`) and any
    `--network` but ours;
  - bind mounts from outside the install's `data/`, above all
    `/var/run/docker.sock`, which the docker-outside-of-docker feature
    mounts;
  - published ports (`appPort`, `-p`, `-P`): `-p` and `-P` can listen on
    `0.0.0.0`, and any fixed host port can collide with production's. Use
    code-server's `/proxy/<port>/` instead;
  - flags that would override ours (`--cgroup-parent`, `--oom-score-adj`,
    `--pids-limit`, `--restart`);
  - any `docker run` that is not this codespace's main container, any
    `docker create`, and `docker compose` (compose-based configs are refused
    by `up` before that, with a clear reason).

  `ALLOW_HOST_ACCESS=1` (meant for the Pi) lets the privileged, device,
  capability and bind-mount cases through. Published ports and our own flags
  stay refused. `tests/wrapper.sh` has a case for every refusal.
- Codespaces run on our own bridge network, `portable-codespaces`, with
  inter-container traffic off. They don't share a network with production's
  containers and cannot reach each other's editors. **Known gap:** a
  codespace can still reach host services listening on `0.0.0.0`, through the
  bridge gateway. Closing that needs a host firewall rule, which is global
  state, so it is not done.
- Verified at the end of every `up`: the container is in the right cgroup and
  carries the label. A container that missed the wrapper is stopped and
  reported, never left running uncapped. That includes a failed `up`: the
  CLI starts the container before the lifecycle commands and leaves it
  running when one fails, so it is checked then too, and one that passes is
  left up for debugging, marked `failed` in `list` (found 2026-12-15).

### Hands off the host's Docker
- **Never:**
  - `docker system prune`, `image prune` or `volume prune` without our label
    filter;
  - editing `/etc/docker/daemon.json`;
  - restarting `dockerd`;
  - creating networks without our label;
  - publishing ports on anything but `127.0.0.1`.
- `setup` records the image IDs already present in `data/state/preexisting-images`.
- `uninstall` and `gc` remove only images that:
  - we pulled or built, **named positively** (`our_image_ids`): `vsc-*`
    images, which the devcontainer CLI builds, and the base images in
    `data/state/pulled-images`, which `up` records only when they were not
    on the host before it. "Not in preexisting-images" alone is not enough
    on production, which pulls images after our `setup` too;
  - are absent from that record;
  - no container uses, whatever its label.
- Docker's build cache is shared and has no owner to filter by, so it is
  never pruned; `uninstall` says how to on a host of your own.

### Disk floor
- `up`, `rebuild` and `update` refuse to run below `DISK_FLOOR`, default:
  whichever is larger of 10 GB free or 15% of the filesystem holding Docker's
  data.
- `gc` removes codespaces idle past `RETENTION_DAYS` (default 30, as in
  Codespaces).
- Last use is recorded by the CLI and never inferred from Docker timestamps
  (NixOS sibling §8).

---

## 6. `install-docker` — opt-in, for disposable hosts

`setup` detects that Docker is missing and points to `codespace
install-docker`. That command first prints a warning:

- Docker is a daemon running as root, and membership of the `docker` group is
  effectively root.
- It changes the firewall: iptables `FORWARD` policy goes to DROP and NAT
  rules are added, which can break VPNs, libvirt bridges and routed traffic.
  It also bypasses ufw for published ports. Ours are loopback-only.
- It prints the current `FORWARD` policy, ufw status and nftables tables, so
  you can see what would change.

Only after you type `yes` does it:
1. run `apt-get install docker.io`, plus `docker-buildx` (warned about,
   not required, if universe is off) and whichever of the support packages
   are missing (`git curl xz-utils jq iproute2 e2fsprogs socat python3`);
2. add you to the `docker` group, which needs a new login;
3. write `data/state/docker-installed-by-us`, listing only the Docker
   packages that were not there before.

It refuses a non-Ubuntu host, a host that already has Docker (it only says
so), root, and a non-terminal. apt's output goes to
`data/state/install-docker.log`. Built 2026-12-15 and run in a fresh
`ubuntu:26.04` container (both answers, a second run); not yet on a VPS.

`uninstall` offers to remove Docker **only** when that marker exists. Compose
is not needed.

---

## 7. Repository layout

```
codespace                    CLI (bash): setup install-docker up new list shell down rebuild rm
                             logs status sync ssh-auth github-login tunnel update gc backup
                             restore uninstall
docs/GITHUB-APP.md           the GitHub App design (scoped tokens), phase by phase
lib/                         docker-wrapper, credential helper, in-container setup scripts,
                             git-sign-service.py (the host's commit signer) and
                             github-token-service.py (the token broker), Python 3 stdlib
tests/                       broker.sh (the token broker against mock-github.py, a strict mock),
                             repos.sh (customizations.codespaces.repositories, approval),
                             wrapper.sh (the wrapper's allow/refuse policy), secrets.sh (merging,
                             the token table), apt.sh (mirror detection); none needs Docker
manifest                     tool → version, url + sha256 for amd64 and arm64
templates/devcontainer.json  default for repos without one (mcr devcontainers base:ubuntu, multi-arch)
config.example
README.md                    user-facing docs
CLAUDE.md                    this file: design authority
HANDOFF.md                   where things stand, what is untested
.gitignore                   apps/ bin/ data/ .portable-codespaces/
```

At run time, inside the same folder:

```
apps/<tool>/<version>/       Scoop area; code-server versions immutable (chattr +i)
apps/<tool>/current          symlink to the active version
bin/                         shims
.portable-codespaces/        config, secrets/{all, owners/<owner>, repos/<owner>/<repo>, <name>},
                             github-app/{client_id, client_secret, refresh_token}
                             (folders 0700, files 0600)
data/workspaces/<name>/      checkouts; only this is bind-mounted, at /workspaces/<name>
data/refs/                   mounted at /workspaces/refs in every container (NixOS sibling;
                             CONTAINER_REFS=0 turns it off); shared and writable by all
data/state/<name>/           port, mode, last-used, generated devcontainer.json, secrets inbox
data/state/                  preexisting-images, docker-installed-by-us, pulled-images
data/dotfiles/<name>/        per-codespace dotfiles snapshot (no shared writable copy)
data/volumes/<name>          the named volumes a codespace's devcontainer.json made (unlabelled)
data/github/                 sign.sock, token.sock, signing.pub and allowed_signers,
                             mounted read-only at /mnt/github in every codespace
data/ssh-agent/              never mounted: the SSH_KEY agent, source.sock, signing.pub, sign.log
data/broker/                 never mounted: the broker's token cache, entitlements/, lock, log
data/docker/                 isolated mode only: dind's data-root
```

The config is a directory with a distinctive name, not a bare `./config`,
because the CLI *sources* it (Sprites sibling §5).

---

## 8. Known gotchas carried over — encode these as fixes from the start

Found in the siblings and still true here. Their CLAUDE.md files have the
details.

| Gotcha | Handling |
|---|---|
| `devcontainer up` has no `--publish`, and there is no `down` | Reach the editor through the container. `down` is `docker stop` |
| No third-party code-server feature resolves on ghcr | Install code-server ourselves (the immutable mount, §3) |
| `code-server` with no path opens no folder | Pass `remoteWorkspaceFolder` from `up`'s JSON |
| The CLI refuses to guess a `devcontainer.json` | Generate one into `data/state/<name>/` and pass `--override-config --no-lockfile` |
| `--remote-env` and `--secrets-file` don't persist past `up` | Use `--secrets-file` at create, plus a 0600 `~/.codespace-secrets` sourced from `/etc/profile.d`. Start the editor from `bash -l` |
| The dotfiles clone runs before any credential exists | Fetch dotfiles on the host (with `DOTFILES_TOKEN`, else the token) into a per-codespace snapshot, and mount that |
| A shared, writable dotfiles copy is a cross-container hole | One snapshot per codespace |
| `--mount` rejects `readonly` | The immutable bit (code-server), or a directory holding only what is needed |
| Docker named volumes are global to the daemon | `${devcontainerId}` in volume names that hold state |
| Volumes a devcontainer.json asks for are created by Docker from the CLI's `--mount`, **without our label** | `up` records them in `data/volumes/<name>`; `rm` keeps them (the same name finds them again, as `${devcontainerId}` comes from our id label), `rm --repo` removes those no container uses. `uninstall`, `gc` and `backup` read that record, not a label |
| Only `/workspaces/<name>` is a mount | `/workspaces` stays root-owned. `rebuild`/`rm` list anything else under it before discarding |
| `pgrep -f` matches itself | Check liveness with an HTTP probe of `/healthz`, never a process listing |
| A subshell left of `\|\|` runs with `set -e` off | Each step gets its own `\|\| exit 1`, and the result is checked afterwards |
| Anything in `install.sh` that waits for input hangs `up` | Non-interactive `ssh-keygen` (`-P ""`), stdin closed |
| The devcontainer CLI mounts the nearest **git root**, not the workspace folder (`--mount-workspace-git-root` defaults to true) | A workspace without its own `.git` (`new`) would mount the whole install, a git checkout, secrets included. Pass `--mount-workspace-git-root false`; the wrapper refuses that mount anyway (found 2026-12-04) |
| `git -C <dir>` in a folder without its own `.git` answers for the nearest repo above it, here the install | Check for `<dir>/.git` first: a `new` codespace otherwise took the install's origin, and its repo-scoped secrets (found 2026-12-14) |
| **With BuildKit, a build's base image never enters Docker's image list**; it lives only in the build cache. With the legacy builder (Ubuntu's `docker.io` without buildx) it does | The only images a BuildKit host gets from us are `vsc-*`. `pulled-images` matters on legacy-builder hosts. The build cache is shared and left alone (found 2026-12-15) |
| **Images and features install into `/opt`; the docker-in-docker feature mounts a tmpfs over `/tmp`, hiding anything mounted beneath it** (NixOS sibling) | Plumbing goes under `/mnt`, which no image or feature claims: `/mnt/code-server`, `/mnt/dotfiles`, `/mnt/github`. User-facing paths stay where Codespaces puts them (`/workspaces/refs`). Moved from `/opt` 2026-12-20; `up` still starts the editor from `/opt/code-server` in a container made before, and `update` reads either path |
| **Ubuntu's `python3-minimal` has no `http` or `urllib.request`**; only the `python3` package does. A host (or this dev container) with only the minimal one passes a `command -v python3` check, and the broker then fails on import (found 2026-12-20) | `need_full_python` imports what the broker needs, in `setup` and before starting either service, and names `sudo apt-get install python3` |
| **Docker checks a stopped container's bind-mount sources again on `docker start`**, and refuses to start it if one is gone. The move to `/mnt/github` deleted `data/signing`, and a stopped codespace made before could not start (found 2026-12-20 on the user's server) | Never delete a folder an existing container may mount. `up` also recreates, empty, any missing source under `data/` before starting a container (`restore_mount_sources`), so the codespace starts and says what it lacks |
| A leading-dot name is invisible to globs | Refuse leading-dot names and `refs` |
| `code-server` run from a code-server terminal hands its arguments to the running editor | Test with `env -u VSCODE_IPC_HOOK_CLI` |
| The devcontainer CLI gives the container user the host user's uid (`updateRemoteUserUID`) | This is what lets the container read 0700 mounts and write the checkout. Its `updateUID.Dockerfile` **skips it when the uid is taken in the image, root's 0 included**, so as root on the host the editor (uid 1000) could not write anything the host made. Root is refused; any other mismatch is warned about after `up` (`check_uid`) (found 2026-12-14, on the user's DigitalOcean droplet) |
| git refuses a repo owned by another uid ("dubious ownership"), which broke the CLI's clone of the dotfiles snapshot | `safe.directory` for `/mnt/dotfiles` through `--remote-env GIT_CONFIG_*`, which does not outlive `up` |
| A `DOTFILES_INSTALL_COMMAND` typo (`install.sh.`, as in the Sprites sibling) | Warn that it is not in the repo and leave it out, so the CLI tries the usual install scripts |
| Secrets in command lines show up in `ps` | Values travel only in files (0600), never in argv or URLs |

---

## 9. Build order

### Phase 1 — Foundation
- `manifest` and the Scoop installer for amd64 and arm64, with sha256
  verification.
- `setup`: architecture, Docker, cgroup driver, port range, disk floor,
  pre-existing images.
- Host mode only. The docker wrapper and the combined cgroup with caps, both
  verified.
- `up`, `new`, `down`, `rm`, `list`, `shell`, `logs` and `status` on a
  **public** repo, plus `tunnel`.
- Tested on the Pi, then on one production VPS of each architecture.

**Settled from the devcontainer CLI 0.90.0 source (2026-11-19):**
- It hands `docker` its own environment unchanged (`dockerEnv` is the CLI
  host's `process.env`), so the wrapper reads `CODESPACE_*` variables.
- It makes exactly one `docker run`, for the main container, carrying `-l
  <id-label>`, and never `docker create`. Compose goes through `docker
  compose`, which the wrapper cannot cap, so compose configs are refused.
- `read-configuration` rejects `--no-lockfile`. Only `up` takes it.

**Verified on a real host (2026-12-04, DigitalOcean x86_64, Ubuntu 26.04.1,
kernel 7.0, docker.io 29.1.3, 2 vCPU / 4 GB):**
- `systemctl set-property --runtime` works on a slice that doesn't exist yet;
  containers land in it and the kernel files (`cpu.max`, `memory.max`,
  `memory.swap.max`, `pids.max`, `cpu.weight`) hold the caps.
- Ubuntu 26.04 `docker.io` reports `systemd 2`.
- `--oom-score-adj` reaches processes started with `docker exec`: code-server
  and everything else in the slice showed 500.
- CPU: alone, a codespace got 100.3% against a 100% cap; competing with two
  host busy loops, it got ~21% and the host ~182% (weights 10 against 100).
- Memory: an allocation past `MemoryMax` is OOM-killed inside the slice, with
  no swap; the host kept 3.2 GB available.
- `chattr +i` works on ext4. code-server runs in the default image (amd64).
- After a reboot nothing of ours runs, the runtime properties are gone, and
  `up` puts them back before the container starts.

**Found there:**
- Disk-I/O weight has no effect on DigitalOcean's virtio disk (scheduler
  `none`), as expected; `io.weight` is set but not enforced.
- An OOM inside the slice can kill a codespace's init, not only the process
  that used the memory, when many small processes tie on the same OOM score.
  The codespace stops; production is not touched. `up` brings it back.
- The devcontainer CLI publishes `appPort` on `127.0.0.1`, not `0.0.0.0`. It
  stays refused: a fixed host port can collide with production's.

**Verified on arm64 (2026-12-13, Oracle Ampere, Ubuntu 26.04.1, kernel 7.0,
docker.io 29.1.3, 1 vCPU / 4 GB), the install copied with its `.git` as a
real clone would be:** the same list as above, with the arm64 Node,
devcontainer CLI and code-server. Two codespaces busy at once shared the 50%
cap (50% measured); against a host busy loop a codespace got 10% and the
host 91%. `new` no longer mounts the install (the git-root fix).

**Found there:** an image with no arm64 build fails in `docker pull` itself
(nothing is emulated), but the CLI retried and buried the reason. The
wrapper now records it and `up` repeats it last. Ubuntu's `docker.io` has no
buildx; the legacy builder works.

**Still to verify:** the Pi (Ubuntu 24.04, its memory cgroup), and one
production VPS.

### Phase 2 — Identity
- Secrets scopes, token resolution, the credential helper.
- Dotfiles with `DOTFILES_TOKEN`, `ssh-auth` and signing.
- `sync`, to push changed secrets or config into existing codespaces.

**Written 2026-12-14, run in the dev container (no caps, dummy tokens):**
three scopes merged; the token in login and non-login shells; the helper
answers for github.com only; `DOTFILES_TOKEN` kept out; no value in any
process's argv on the host or in the container; identity and `TZ`; dotfiles
installed at create with the secrets; `ssh-auth` in both modes, with signed
commits; `rm` stops the agent. `tests/secrets.sh` covers merging, the token
table and quoting.

**Verified by the user on a real host (2026-12-15, their DigitalOcean
droplet, run as a normal user):** secrets, a private clone and `git push`
with a real PAT, dotfiles, and `ssh-auth` forwarded from Windows OpenSSH
over `ssh -A`, with signed commits. **Phase 2 is done.** The signing issue
found there came from the user's dotfiles, not from here (§3, "The
environment owns git").

**Signing on the host, verified by the user on their server (2026-12-26):**
the signing service of §3, which replaced the relayed agent, signs in both
modes, a forwarded agent from Windows and `SSH_KEY`. **Done.**

### `--config` and the template (2026-12-14)

Run in the dev container: the template brings up this repo despite its own
docker-in-docker config; Claude Code, Node, `gh` and both volumes work; the
choice sticks across `rebuild`; `plain`, `auto` (back to the repo's config,
refused as it should be), a path and a bad value; `.bak` kept; `.persist`
survives `rebuild`, a failed rebuild, and `rm` followed by `up`; `rm --repo`
removes the volumes.

### Phase 3 — Cleanup and disposable hosts
- `install-docker`, `gc`, `update`. **`update` built 2026-12-15:** refuses
  below the disk floor, with local changes to the install's own files, or
  when it cannot fast-forward; `git merge --ff-only @{u}`, shows the new
  commits, then **execs the new `codespace update --after-pull`** (bash reads
  a script as it runs it, so the old process must not continue after the
  pull replaced its file), which installs the manifest's tools and names
  codespaces still mounting an older code-server. Old versions stay until
  `gc`. Run in a throwaway clone with its own origin: behind, up to date,
  local change, diverged, and a real manifest bump (devcontainer 0.89.0
  downloaded, verified, switched to).
- `uninstall`, which is dry-run by default and lists exactly what it would
  remove, then needs `--yes`. **Built 2026-12-15** and run in the dev
  container with a production stand-in (a container and images pulled
  after `setup`, which it left alone), template volumes, an ssh-auth agent
  and a dirty checkout; the Docker-package offer in a fresh `ubuntu:26.04`
  container. Not yet run on a real host, so the slice revert is untested.
- `backup` and `restore`, so a disposable VPS can be destroyed between
  sessions (a stopped droplet is still billed) and the work brought back on
  a fresh one. Agreed with the user 2026-12-13:
  - `backup <file>` stops the codespaces, then writes one compressed archive
    of what cannot be rebuilt: `data/workspaces/` (uncommitted work and
    stashes included), `data/refs/`, `data/state/` (ports, so bookmarks stay
    valid), `.portable-codespaces/` and the named volumes recorded in
    `data/volumes/` (they carry no label, §8).
  - Left out, because they are rebuilt: `apps/` and `bin/` (`setup`
    downloads them again, verified), and containers and images (`up` builds
    them from `devcontainer.json`), as in Codespaces, where only
    `/workspaces` persists. What was `apt install`ed by hand in a container
    is lost; it belongs in `devcontainer.json` or dotfiles.
  - **The archive holds secrets, so it is always encrypted** (a passphrase,
    never on the command line). A plain archive is never written.
  - Nothing architecture-specific is saved, so an x86_64 backup restores
    onto arm64.
  - `restore <file>` into a fresh clone, then `setup` and `up <name>`.
    Restore as the same uid, because the devcontainer CLI maps the container
    user to it. Refuse to restore over existing codespaces.
  - Moving it off the host is the user's tool (rclone); nothing here uploads
    anything.
  - In isolated mode, a full backup (dind stopped, the whole of
    `data/docker/` archived) keeps the containers exactly as they were,
    same architecture only. Decide when isolated mode is built.

### Deferred until there is a use case — isolated mode
Agreed with the user 2026-12-15. Host mode covers what is done today:
production must use it anyway (§3), a disposable VPS is cleaner to destroy
than to uninstall from, and `backup` rebuilds containers from
`devcontainer.json` rather than freezing them. Isolated mode would cost a
privileged dind container, a nested daemon inside our slice, same-path
mounts, a second path through `up`, the wrapper, `verify_container` and
cleanup, and another round of testing on both architectures.

The signal to build it: image builds. In host mode they run in the host's
`dockerd`, outside the caps, so a heavy `devcontainer.json` build could
compete with production for CPU and disk I/O. If that is seen, or many
throwaway codespaces must leave no trace in a shared Docker, build it from
the design in §3 (dind, same-path mounts, `DOCKER_HOST`).

---

## 10. Working agreements

- Run `shellcheck -x codespace $(ls lib/* | grep -v '\.py$') tests/*.sh`,
  `PYTHONPYCACHEPREFIX=$(mktemp -d) python3 -m py_compile lib/*.py tests/*.py`
  (the prefix keeps `__pycache__` out of `lib/`, where the shellcheck glob would
  meet it), `tests/wrapper.sh`,
  `tests/secrets.sh`, `tests/apt.sh`, `tests/broker.sh` and `tests/repos.sh`
  before every commit. All must come
  out clean. A change to what the wrapper
  allows or refuses gets a case in `tests/wrapper.sh`.
- **Test against real hosts**, as the siblings do. This container cannot run
  the system. Say what was verified where, and never claim a cap works
  without measuring it (cgroup files, `docker inspect`, a load test).
- **On a production host, a test must not disturb production either.** Load
  tests run inside the caps, and nothing touches the host Docker's global
  state. Never fill a disk to test the floor.
- Throwaway codespaces and VPSes cost money. Remove the ones you created only
  after the user agrees.
- Comments explain *why*, matching the siblings' tone.
- Never print secret values, not even while debugging. Test for presence
  instead (`test -n "$GH_TOKEN" && echo present`).
- If something in §3 or §5 looks wrong given new evidence, say so and explain
  the trade-off. Don't silently substitute an alternative.
