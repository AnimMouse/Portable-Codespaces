# Portable-Codespaces

A GitHub Codespaces-like system for any Ubuntu VPS or Raspberry Pi. The whole
install is one folder in `~`: clone it, run `codespace setup`, and open
code-server editors in your browser through an SSH tunnel.

> **Status: Phase 1 (host mode, caps) verified on x86_64 and arm64 (Ubuntu
> 26.04); Phase 2 (secrets, git push, dotfiles, ssh-auth) verified on a real
> host. Phase 3 in progress: install-docker, update and uninstall are built;
> backup, restore and gc are next.** Host mode with
> `setup`, `up`, `down`, `rm`, `list`, `shell`, `logs`, `status` and `tunnel`.
> Plus `sync` and `ssh-auth`. See [HANDOFF.md](HANDOFF.md).

This is the third sibling of
[NixOS-Codespaces-VirtualBox](https://github.com/AnimMouse/NixOS-Codespaces-VirtualBox)
(a VM on a Windows PC) and
[Sprites-Codespaces](https://github.com/AnimMouse/Sprites-Codespaces)
(Fly.io Sprites).

| | NixOS-Codespaces-VirtualBox | Sprites-Codespaces | **Portable-Codespaces** |
|---|---|---|---|
| Runs on | a NixOS VM on your PC | Fly.io Sprites | **any Ubuntu host** (x86_64 or arm64) |
| A codespace is | a container on the VM | a sprite | **a container on the host** |
| Editor at | `https://localhost:800x` | `https://cs-<name>-<org>.sprites.app` | **`http://localhost:<port>`, via `ssh -L`** |
| Installed as | the whole OS | a CLI on your PC | **one folder in `~`** |

## Designed for shared servers

The main use is borrowing the idle CPU of servers that already run production
work, without disturbing it:

- All codespaces together are capped (by default 50% of the CPUs and 40% of
  the RAM), get a low CPU priority, and are the first thing the kernel kills
  when memory runs out.
- Nothing global on the host's Docker is touched; everything created is
  labelled, and only labelled things are ever removed.
- Editors listen on `127.0.0.1` only. Nothing starts at boot unless you ask.
- `codespace uninstall` removes everything it created, and only that.

## Getting started on a fresh VPS

Ubuntu 24.04 or 26.04, x86_64 or arm64, as a normal user with sudo (not
root; see below if root is all your provider gives you). Everything besides the
apt packages below is downloaded into the folder, pinned and checksummed in
[`manifest`](manifest).

### If you log in as root

Some providers, DigitalOcean among them, give you only `root`.
Portable-Codespaces refuses to run as root, because the codespace's user
cannot be given uid 0. Everything the server made for it, your checkout
included, would belong to someone the editor is not. Make a normal user
once, as root:

```bash
adduser you                                   # pick a password; sudo asks for it
usermod -aG sudo you
rsync --archive --chown=you:you ~/.ssh /home/you   # your SSH key, for logging in as you
```

Then log in as that user (`ssh you@your-server`, and `ssh -A -L …` later
on) and follow the steps below from there. If you already installed as
root, clean that up first, as root:

```bash
cd /root/portable-codespaces
./codespace list                                   # then, for each:
./codespace rm <name> --repo
docker network rm portable-codespaces
find apps/code-server -exec chattr -i {} +
cd ~ && rm -rf /root/portable-codespaces
```

### On the server

1. Get the folder:

   ```bash
   sudo apt-get update && sudo apt-get install -y git
   git clone https://github.com/AnimMouse/Portable-Codespaces ~/portable-codespaces
   cd ~/portable-codespaces
   ```

2. Docker, on a disposable host. It tells you what Docker changes on the
   host (it is root, and it rewrites the firewall) and installs only after
   you type `yes`: Ubuntu's `docker.io` and buildx, plus the few packages
   Portable-Codespaces needs (jq, socat and the like). Then log in again,
   for the docker group:

   ```bash
   ./codespace install-docker
   exit
   ```

   On a server that already runs Docker, skip it and install only the
   others: `sudo apt-get install -y curl xz-utils jq iproute2 e2fsprogs socat python3`.

3. Check that the caps can be enforced, then make the config:

   ```bash
   docker info --format '{{.CgroupDriver}} {{.CgroupVersion}}'   # must say: systemd 2
   cat /sys/fs/cgroup/cgroup.controllers                        # must include: cpu memory pids
   cd ~/portable-codespaces
   mkdir -p .portable-codespaces && chmod 700 .portable-codespaces
   cp config.example .portable-codespaces/config
   ```

   On a Raspberry Pi without `memory`, add `cgroup_enable=memory
   cgroup_memory=1` to `/boot/firmware/cmdline.txt` and reboot.

4. Edit `.portable-codespaces/config`; every setting is explained there.
   The usual ones:

   ```bash
   PORT_BASE=9001                  # give each host its own range, e.g. 9101 on the Pi
   GIT_NAME="Your Name"
   GIT_EMAIL=you@example.com
   #DOTFILES_REPOSITORY=owner/dotfiles
   #DOTFILES_INSTALL_COMMAND=install.sh # exactly as named in that repo
   #TIMEZONE=Asia/Manila
   #CPU_MAX=50%                    # the defaults; raise them on a box of your own
   #MEM_MAX=40%
   ```

5. Your GitHub PAT, for private repos, `git push` and `gh`, without it
   landing in your shell history:

   ```bash
   ( umask 077; mkdir -p .portable-codespaces/secrets
     read -rsp 'PAT: ' t; echo; printf 'GH_TOKEN=%s\n' "$t" > .portable-codespaces/secrets/all )
   ```

   Every secret lives under `.portable-codespaces/secrets/`, as `KEY=value`
   lines, merged broadest first like Codespaces secrets:

   | File | Applies to |
   |---|---|
   | `secrets/all` | every codespace |
   | `secrets/owners/<owner>` | every codespace of that org or user |
   | `secrets/repos/<owner>/<repo>` | every codespace of that repo |
   | `secrets/<name>` | one codespace |

   Being one folder, it takes one rule to keep tools away from it, for
   example `Read(.portable-codespaces/secrets/**)` under `deny` in Claude
   Code's permissions. Files from the older layout are moved in
   automatically.

6. Set up (one sudo prompt, to make code-server immutable), then start a
   codespace (the first build takes a few minutes):

   ```bash
   ./codespace setup
   ./codespace up owner/repo
   ```

### On your PC

7. Open the tunnel; `./codespace tunnel` on the server prints the exact
   line, or a `LocalForward` block for `~/.ssh/config`. `-A` forwards your
   agent, for signing:

   ```powershell
   ssh -A -L 9001:127.0.0.1:9001 you@your-server
   ```

8. Open **http://localhost:9001/** in your browser.

9. Optional: in that `ssh -A` session, turn on signed commits for every
   codespace on the server, running or not yet made (your key never touches
   the server):

   ```bash
   cd ~/portable-codespaces && ./codespace ssh-auth
   ```

   A signing service on the server signs each commit through your agent and
   hands the codespace only the signature. No codespace ever gets the agent
   itself, which could also log in to GitHub as you, so there is no `ssh`
   with your key inside a codespace; git reaches GitHub over https with the
   token, `git@github.com:` remotes included. Signing works while that
   `ssh -A` session is open; after reconnecting, run `ssh-auth` again.

   Without `ssh -A`, it uses `SSH_KEY` from the config instead: a key on the
   server, unlocked once (one passphrase prompt) into an agent that lasts
   until the server reboots. On a shared production server, prefer
   forwarding: root there could read the key file and the agent's memory.

   `git log --show-signature` inside verifies them against your key, when
   `GIT_EMAIL` is set in the config: it must be the email you commit with.

   With `COMMIT_SIGNING=require` in the config, commits in a codespace fail
   until you do, saying so, instead of quietly going unsigned. A codespace
   made before 2026-12-16 needs `./codespace rebuild <name>` once to sign
   (the checkout is kept).

### Day to day

| | |
|---|---|
| `./codespace list` (or `ls`) | name, port, state, days idle and the editor's URL on your PC, as in the NixOS sibling. IDLE counts days since a stopped codespace was last used; `failed` is a container whose setup (`postCreateCommand` and the like) failed, left running to debug with `shell`. The repo it came from is in `status <name>` |
| `./codespace up <name>` | start one again (after a reboot too: nothing starts at boot) |
| `./codespace down <name>` | stop it; the container is kept |
| `./codespace down --all` | stop every running codespace, e.g. before `sudo poweroff` (save your files first: whatever runs in a terminal is killed) |
| `./codespace sync <name>` | push changed secrets or config into it |
| `./codespace ssh-auth` | commit signing in every codespace, from an `ssh -A` session (again after a reboot or a new session) |
| `./codespace shell <name>` | a terminal in it, from the server. `-- 'cd x && make'` runs one shell line; `-- cmd arg…` runs a command with its arguments as given |
| `./codespace status [name]` | caps, disk, usage, editor health |
| `./codespace rm <name> [--repo]` | remove it; `--repo` deletes the checkout and its volumes (`.persist`, Claude's state) too |

### Scoped GitHub tokens with your own GitHub App

Instead of a PAT per codespace, a GitHub App you register once gives each
codespace a token that reaches only its own repository, as in GitHub
Codespaces: git, `gh` and `GITHUB_TOKEN` inside all use it, refreshed as
needed. Optional, per server: a server where you never log in keeps using
PATs. [docs/GITHUB-APP.md](docs/GITHUB-APP.md) has the design.

A codespace that needs other repositories of the same owner asks for them
as in Codespaces, and `up` asks you before granting (from a terminal; `sync`
never asks):

```jsonc
"customizations": {
  "codespaces": {
    "repositories": {
      "you/other-repo": { "permissions": { "contents": "write" } },
      "you/lib":        { "permissions": "read-all" }
    }
  }
}
```

Where you can only read a repository, its token only reads, whatever is
asked.

1. Register the app on GitHub with the settings in
   [docs/GITHUB-APP.md §4.1](docs/GITHUB-APP.md#41-the-app-by-hand-in-the-github-web-ui),
   and install it on your account (All repositories).
2. On the server, put its client ID and a client secret in
   `.portable-codespaces/github-app/client_id` and `client_secret`.
3. Log the server in; it prints a code to enter at github.com/login/device
   in your browser:

   ```bash
   ./codespace github-login             # once per server
   ./codespace github-login --status    # as whom, and until when
   ./codespace github-login --logout    # revoke this server's tokens, forget its login
   ```

Once logged in, every codespace with a GitHub repository uses the app,
the running ones at once. To keep one on a PAT (an organisation that has
not installed your app, for example), put `GH_TOKEN=...` in its secrets
(`secrets/<name>`, or `secrets/owners/<org>` for all of an org's) and
`./codespace sync <name>`; `./codespace status <name>` says which it uses.

Each server logs in on its own. Never copy `.portable-codespaces/` from
one running server to another: each refresh replaces the login token, so
two servers sharing one lock each other out.

### Choosing the devcontainer.json

A repo's own `.devcontainer/devcontainer.json` is used when it has one; a
repo without one gets [`templates/devcontainer.json`](templates/devcontainer.json):
Ubuntu 26.04, `gh`, Node, Claude Code with its state on a volume, and
`/workspaces/.persist`, a folder of the codespace's own outside the checkout
that a rebuild keeps. `up`, `new` and `rebuild` take `--config` to pick
another:

| `--config` | Uses |
|---|---|
| `repo` | the repo's own config |
| `template` | the template, even over the repo's own config |
| `plain` | just `DEFAULT_IMAGE`, nothing else |
| a path | any devcontainer.json on the server |
| `auto` | forget an earlier choice |

```bash
./codespace up owner/repo --config template      # e.g. a repo whose config needs docker-in-docker
./codespace rebuild repo --config plain
```

A choice sticks to the codespace. Anything but `repo` is copied to
`data/state/<name>/devcontainer.json`: edit it, then `./codespace rebuild
<name>`. Giving `--config` again rewrites it and keeps the old one as `.bak`.
Every config, whichever you pick, still gets the caps and the refusals.

### What persists, and `/workspaces/refs`

| Inside the codespace | On the server | Survives `rebuild` / `rm` |
|---|---|---|
| `/workspaces/<name>` | `data/workspaces/<name>/` | **yes** (`rm --repo` deletes it) |
| `/workspaces/refs` | `data/refs/` | **yes**, and shared with every codespace |
| `/workspaces/.persist`, `~/.claude` (the template) | Docker volumes | **yes** (`rm --repo` deletes them) |
| anything else: `$HOME`, `/tmp`, installed packages | the container | no |

In real Codespaces all of `/workspaces` persists, so cloning a repo next to
your project for reference just works. Here only the project is kept, so, as
in the NixOS sibling, `/workspaces/refs` gives you the same shape:

```bash
cd /workspaces/refs && git clone https://github.com/someone/library
cd /workspaces/project && ls ../refs/library
```

Clone a big reference repo once and every codespace can read it. Because
every codespace can also *write* there, it is the wrong place for anything
project-specific or secret, or anything that runs on its own.
`CONTAINER_REFS=0` in the config turns the mount off (takes a `rebuild`).

`refs` is a reserved codespace name, since one called that would hide every
reference repo from itself. For a repo really named `refs`: `./codespace up
owner/refs --name refs-upstream`.

### apt inside codespaces

Codespaces download packages from the server's own Ubuntu mirror (for
example `mirrors.digitalocean.com`), usually the nearest there is. Set
`APT_MIRROR=http://…/ubuntu` in the config to choose another, or
`APT_MIRROR=off` to keep Ubuntu's defaults. As in any container, run `sudo
apt-get update` before your first `apt install`.

### Updating

```bash
./codespace update
```

It pulls the newest Portable-Codespaces into the folder (refusing if you
changed its files, or if it cannot simply fast-forward), shows what came in,
then downloads and checks any tool versions the new manifest pins. Your
config, secrets and `data/` are never touched. Running codespaces keep the
code-server they were created with; `update` names them, and `./codespace
rebuild <name>` moves one to the new version.

### Keeping the server up to date

On a server of your own (a disposable VPS, the Pi). On a production server,
the host's updates and reboots belong to whoever runs production, not to
Portable-Codespaces.

```bash
sudo apt update && sudo apt full-upgrade
[ -f /var/run/reboot-required ] && cat /var/run/reboot-required.pkgs && sudo reboot
```

- `full-upgrade`, not `upgrade`: a new kernel arrives as a new package,
  which plain `upgrade` holds back.
- A new kernel or libc only takes effect after a reboot. Most other fixes
  apply at once, as `needrestart` restarts the services still running old
  libraries.
- After a reboot nothing of ours starts by itself: `./codespace up <name>`,
  then `./codespace ssh-auth` from an `ssh -A` session.
- Ubuntu's cloud images install security updates daily already
  (`unattended-upgrades`; `/etc/apt/apt.conf.d/20auto-upgrades` shows both
  settings as `"1"`), but never reboot. Look at `/var/run/reboot-required`
  now and then on a server that lives more than a few days.
- An upgrade of `docker.io` restarts Docker, which stops the running
  codespaces: `up` them again. `apt policy docker.io` shows which pocket it
  comes from; packages in `universe` may only get security fixes with
  Ubuntu Pro (free for up to 5 personal machines).

On a fresh disposable VPS: `full-upgrade` and reboot once, before `setup`.

apt does not reach inside codespaces or this folder:

| What | Brought up to date by |
|---|---|
| A codespace's image (its base image and features) | `./codespace rebuild <name>`: built again from `devcontainer.json`, the checkout kept |
| Node, the devcontainer CLI, code-server | `./codespace update` (pinned in `manifest`) |
| Packages installed by hand in a codespace | `sudo apt upgrade` inside it; lost at `rebuild`, so they belong in `devcontainer.json` |

### Removing it

```bash
cd ~/portable-codespaces
./codespace uninstall          # lists what it would remove; changes nothing
./codespace uninstall --yes    # removes it
cd ~ && rm -rf ~/portable-codespaces
```

It removes only what it made: the codespaces' containers and volumes, the
`vsc-*` images and the base images it pulled, its network, the caps, the
signing service, the ssh-auth agent and code-server's immutable bit. Images and containers that
were there before, or that anything else uses, are left alone. If
`install-docker` added Docker, it asks whether to remove that too. It
leaves the folder itself, and first names any checkout with work that is
on no remote (uncommitted changes, stashes, unpushed commits).

On a disposable VPS, a provider snapshot keeps your work between sessions
until `backup` and `restore` exist (Phase 3).

## License

[MPL-2.0](LICENSE), as the siblings.
