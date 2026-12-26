# Scoped GitHub credentials: a GitHub App per host (plan)

Give each codespace a GitHub token that reaches **only its own
repository**, as a real Codespace's `GITHUB_TOKEN` does, minted on the host
by a GitHub App you register once, so you stop making a PAT for each
codespace. Ported from the NixOS sibling's `docs/GITHUB-APP.md`, which built
and verified this on its VM (phases 1 to 5 there); this file says what
carries over, what changes on a plain Ubuntu host, and in what order it is
built here.

**Status (2026-12-20):** phase 1, signing on the host, is built (CLAUDE.md
§3). **Phases 2 to 4 are built**, run in the dev container against a
strict mock GitHub (§6). The user checked phase 2's login and broker and
phase 3's `gh auth status` and `git pull` on their server; phase 4 on a
real host is still to do. Facts marked *checked* were
read from GitHub's documentation or the sibling's source, or verified on its
VM; facts marked **verify** must be confirmed here, on a real Ubuntu host,
and the design bends if they turn out false.

Decisions taken with the user, 2026-12-20:
- **A new app**, registered for Portable-Codespaces, not the NixOS VM's.
- **Opt-in per host.** A host where you run `codespace github-login` uses
  the app; one where you don't keeps working on PATs exactly as today. The
  company's production hosts stay on PATs.
- **The token table** gains the app below the secrets' own tokens (§4.5).
- **`backup` carries the refresh token** (§5).
- **One read-only folder**, `/mnt/github`, for every host service: the
  signing socket today, the token socket next (done 2026-12-20).

---

## 1. Why

Today a codespace gets whatever token the secrets, the host's environment
or the host's `gh` login provide (CLAUDE.md §3). In practice that is a PAT
made by hand in GitHub's web UI, per codespace or per owner:

| Today | Cost |
|---|---|
| A fine-grained PAT per repository | made by hand, in the web UI, for every new codespace: there is no API to create one (*checked*, sibling §3) |
| One broader PAT in `secrets/all` or `secrets/owners/<owner>` | every codespace can push to every repository that PAT reaches |
| The host's `gh auth token` | an OAuth token: every repository you can reach, in every org, unscoped |

A dependency's install script, a compromised extension or a careless agent
in one codespace can then push to every repository the token reaches. Real
Codespaces does not work this way: a codespace's token is scoped to its
source repository, and anything more is asked for in `devcontainer.json`
and approved by you.

Commit signing no longer adds to this: since phase 1, no codespace holds an
agent, so a codespace cannot use your SSH key to push anywhere (CLAUDE.md
§3).

---

## 2. The target: how Codespaces does it

*Checked* (GitHub's Codespaces security reference, sibling §2):

- The token is scoped read/write to the source repository if you can write
  to it, read-only otherwise.
- Other repositories are added only through `devcontainer.json`, and you
  approve them:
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
- git goes over HTTPS with that token; there is no SSH key in the
  codespace. (Here already: `git@github.com:` remotes are rewritten to
  https inside codespaces.)

Honouring the same block keeps `devcontainer.json` portable in every
direction (CLAUDE.md §1).

---

## 3. Which token

| Option | Acts as | Scoped per repo | Created by | Verdict |
|---|---|---|---|---|
| Fine-grained PAT per repo | you | yes | by hand only | today's way; stays the fallback |
| App **installation** token | `yourapp[bot]` | yes | API | no: pushes and PRs show the bot, not you (*checked*) |
| App **user access** token, scoped down | **you** | yes | API | **chosen**, as in the sibling |

User access tokens (*checked*, GitHub Apps docs, sibling §3):

- Carry only permissions both you and the app have, on repositories both
  can reach.
- Expire after **8 hours**; the refresh token after **6 months** unused.
- Refreshing returns a **new** refresh token and invalidates the old one.
  The broker must persist the new one atomically before using the new
  access token, and refreshes must never run twice at once.
- From the **device flow**, which a headless host needs.
- `POST /applications/{client_id}/token/scoped` (HTTP basic auth with the
  client ID and secret, *checked* on the sibling's VM) takes the account
  token plus `target`, `repositories` and `permissions`, and returns a token
  limited to them: a `ghu_` token acting as you, 8 hours, refused with 403
  by git and the API on any other repository (*checked* there).

---

## 4. Design

```
host                                              codespace
.portable-codespaces/github-app/
  client_id, client_secret, refresh_token
            │
            ▼
token broker ─────┐                               git push ──► credential helper ─┐
                  ├─► data/github/ ══ read-only ══► /mnt/github/token.sock ◄──────┤
signing service ──┘   (sockets, .pub)   bind mount  /mnt/github/sign.sock  ◄──┐   │
                                                    gh ──► shim ──────────────┼───┘
data/broker/: cache, entitlements, lock             git commit -S ──► client ─┘
  (never mounted)
```

What changes from the sibling, because this is a folder on a shared
Ubuntu host rather than a NixOS VM of its own:

| The sibling | Here | Why |
|---|---|---|
| systemd socket units, `Accept=yes` | `socat UNIX-LISTEN:…,fork EXEC:…,nofork`, started by `up`, `ssh-auth` and `github-login` | no units outside the folder (CLAUDE.md §3, §4); `nofork` hands the handler the connection itself, as `Accept=yes` does, so the kernel's peer credentials name the caller (*checked* with the signing service: its log names the container) |
| State in `/persist/github-app/` and `/run/codespace-auth-state/` | `.portable-codespaces/github-app/` (the credentials, 0700/0600) and `data/broker/` (cache, entitlements, lock; 0700, never mounted) | inside the folder; the credentials sit with the other secrets, so one permission rule and `backup` cover them |
| `/run` for cached tokens, gone at reboot | `data/broker/` on disk, cleared when the broker starts | `/run` is outside the folder; clearing at start gives the same effect |
| The VM itself on the app (its phase 5) | **not done**: only `up`'s clone and the dotfiles fetch use the account token | the host's own git and `gh` are the host owner's business, and on production not ours (nothing outside the folder) |
| A launcher setting, `GITHUB_AUTH` | none: the app is used exactly when `github-login` has run on this host and the secrets give the codespace no token | opt-in per host, decided 2026-12-20 |

### 4.1 The app: by hand, in the GitHub web UI

Register a new app for Portable-Codespaces (decided 2026-12-20). Like the
sibling, this is GUI work the docs describe and nothing scripts.

| Setting | Value | Why |
|---|---|---|
| Owner | your account | personal |
| Where can it be installed | Only on this account, at first | org installs need it public (§5) |
| Webhook | **Inactive** | nothing listens |
| Device flow | **Enabled** | the host is headless; GitHub refuses the flow otherwise (*checked*) |
| Expire user authorization tokens | **On** (the default) | a leaked token dies in hours; and without it there is no refresh token, which `github-login` refuses |
| Repository permissions | Contents, Pull requests, Issues, Workflows, Actions, Checks, Deployments, Discussions, Pages, Commit statuses: read and write. Packages read, Metadata read | Codespaces' own ceiling (probed by the sibling, 2026-10-29); each token asks for a subset (§4.6) |
| Install on | **All repositories** | new repos work without revisiting settings; scoping happens per token |

**Changing the ceiling has an order** (*checked*, sibling §4.1): GitHub
refuses a whole scoped token that asks for a permission the app lacks. Add
the permission to the app first, accept it on the installation, and only
then ship a `codespace` that asks for it.

Out of this come a client ID and a client secret. They go into
`.portable-codespaces/github-app/client_id` and `client_secret` (0600),
never into the repo or a command line.

### 4.2 `codespace github-login`: once per host

The sibling's `github-app-login`, as a `codespace` subcommand (bash, curl,
jq), from any SSH session:

1. `POST https://github.com/login/device/code` with the client ID.
2. Print the user code and `https://github.com/login/device`; you enter it
   in Firefox on Windows.
3. Poll `POST https://github.com/login/oauth/access_token` until you approve.
4. Write the refresh token to
   `.portable-codespaces/github-app/refresh_token` (0600), by rename. The
   access token is used once, to check `/user` and
   `/user/installations`, and thrown away.

It refuses root (as `setup` and `up` do), a login with no refresh token
(expiry turned off), and passes every token to curl on stdin, never in
argv (CLAUDE.md §8). It runs again only when the refresh token lapses
(unused for 6 months, or revoked), and the broker says so by name.

**One login per host, never shared.** Each refresh rotates the refresh
token, so two hosts holding the same one lock each other out. Copying
`.portable-codespaces/` from one live host to another is the one way to
break this; `backup`/`restore` is the sanctioned move (§5).

**verify:** how many user tokens GitHub keeps alive per user per app. Each
host's login is one; with several VPSes, the Pi and logins repeated after
lapses, an old one might be revoked silently.

`codespace github-login --status` says whether this host is logged in, as
whom, and when the refresh token was last used, never a token.
`--logout` deletes this host's refresh token after revoking its live
tokens; it does not revoke the app's authorisation on GitHub, which would
cut off every other host too.

### 4.3 The token broker

`lib/github-token-service.py`, ported from the sibling's
`scripts/github-token-service` (Python 3 standard library only, 523 lines
there), on `data/github/token.sock`, one handler per connection, as the
signing service runs:

- `GET /token` returns the token as plain text: what a credential helper
  or a shim needs, readable with nothing but curl. `?repo=owner/name`
  picks that repository's token; without it, the codespace's own. From the
  host itself (below), the account-wide token.
- `GET /whoami`: the caller's codespace, its entitlement and the cached
  tokens' expiry, never a token.
- `POST /revoke?container=<id>`: from the host only, revoke that
  container's tokens at GitHub and forget them.

**Who is asking is read from the kernel, never from the request** (sibling
§4): `SO_PEERPIDFD` gives a pidfd for the connecting process, its PID, then
`/proc/<pid>/cgroup` names its container (`docker-<id>.scope` under
`portablecodespaces.slice`), and the pidfd is checked again afterwards so a
PID reused in between cannot pass for the caller.

- Kernel ≥ 6.5 for `SO_PEERPIDFD`: Ubuntu 24.04 ships 6.8, 26.04 ships 7.0.
  Python has no name for it; the sibling uses 77, the generic value, which
  x86_64 and arm64 share. **verify** on both architectures.
- **The host** means two things at once, as in the sibling: no Docker
  container in the caller's cgroup, **and** the broker's own PID namespace.
  Anything else is refused, not mistaken for the host. **verify** in the
  dev container too, where the CLI itself runs inside a container.
- **The host user only:** the socket is 0600 and its folder 0700, so other
  users on the host cannot connect; codespaces can because their user has
  this uid (CLAUDE.md §8).

**Entitlements**: `up` writes `data/broker/entitlements/<container-id>.json`
after the container exists: the source repository (from the checkout's
`origin`, as `codespace_repo_key` reads it today) plus the approved extra
repositories (§4.7). `rm`, `rebuild` and `gc` drop it. Nothing in a request
can widen it.

**Before the container exists** (added here 2026-12-20; the sibling has no
token there): `up` also writes `name-<codespace>.json` and asks the broker,
as the host, for its token (`GET /token?for=name-<codespace>`; a codespace
asking with `for=` is refused, as it could name another's). That token
clones a private repository on the host, scoped to just that repository,
and reaches the lifecycle commands (`postCreateCommand` and the rest)
through `--secrets-file` as `GITHUB_TOKEN`, as a PAT does. It is also the
one saved in `~/.codespace-secrets`, the fallback when the broker cannot
answer. `rm` revokes it with the codespace.

**Refresh**: under `flock` on `data/broker/refresh.lock`, refresh the
account token when near expiry, write the rotated refresh token by rename,
then use it. Scoped tokens are cached per permission group until a few
minutes before they expire. Tested in the sibling against a strict mock
(each refresh token works once): eight concurrent requests with empty
caches made exactly one refresh.

**Lifetime**: started by `up` (when the host is logged in), `github-login`
and `ssh-auth`, like the signing service; setsid, gone at reboot;
`uninstall` stops it. Its log is `data/broker/broker.log`: which codespace
asked for which repository, never a token.

### 4.4 The codespace side

- **git**: `lib/git-credential-codespace` keeps its order, with the broker
  in the middle: `GH_TOKEN` from `~/.codespace-secrets` (a PAT override),
  then the broker for the repository git names (`credential.useHttpPath`,
  set at system level, so git sends `path=owner/name`, *checked* in the
  sibling), then `GITHUB_TOKEN` as today. When the broker refuses, its
  reason goes to stderr first: in a code-server terminal, git otherwise
  falls back to code-server's password box (*checked*, sibling §4.5).
- **gh**: a shim, `gh-codespace`, linked as `/usr/local/bin/gh` ahead of
  the real one, which fetches a fresh token as `GITHUB_TOKEN` per run and
  execs the real gh, found by walking `PATH` and skipping itself. gh reads
  its token once at start, so a token in the environment would go stale
  after 8 hours. With `GH_TOKEN` set, it does not ask the broker.
- **`GITHUB_TOKEN`** in `~/.codespace-secrets`, filled from the broker at
  `up` and `sync`, and fetched fresh by every login shell
  (`/etc/profile.d/portable-codespaces.sh`; on failure the saved one
  stays). Only a process running for more than 8 hours holds a stale one;
  git and gh are unaffected, as they ask per operation.
- **The clients are copied into each container** by `up` and `sync`, as
  before, rather than served from `/mnt/github` as in the sibling: `up`
  runs on every start anyway, and an old container (no `/mnt/github`)
  still gets them. Revisit if `update` reaching running codespaces without
  `up` matters.
- An image without curl cannot reach the broker: the helper says so, and a
  PAT in the secrets still works.

### 4.5 The token table

The Sprites table (CLAUDE.md §3) with the app inserted, as agreed
2026-12-20:

1. `GH_TOKEN` in the secrets → `GH_TOKEN`
2. `GITHUB_TOKEN` in the secrets → `GITHUB_TOKEN`
3. **The app, when this host is logged in → `GITHUB_TOKEN`, scoped to the
   codespace's repository, from the broker**
4. `GH_TOKEN` in the host's environment → `GH_TOKEN`
5. `GITHUB_TOKEN` in the host's environment → `GITHUB_TOKEN`
6. `gh auth token` on the host → `GITHUB_TOKEN`

- **A token in the secrets means PAT mode for that codespace**: the broker
  is not consulted for it at all. That is the fallback for an org that has
  not installed the app, and for production hosts, which simply never run
  `github-login`.
- A logged-in host never hands codespaces its environment's tokens or its
  `gh` login, which are unscoped; that is the point.
- `up` records the mode in `data/state/<name>/github_auth` (`app`, `pat` or
  `none`) and prints which, never a value. `status <name>` shows it.
- `tests/secrets.sh` gains the new rows: the app below both secrets names,
  above the environment and `gh`, and never placing a `GH_TOKEN`.

### 4.6 Permissions per token

As in the sibling (§4.6 there), the source repository gets by default what
a real codespace's token carries: **write** on Contents, Pull requests,
Issues and Workflows; **read** on Actions, Checks, Deployments,
Discussions, Pages and Commit statuses; no Packages. More is asked for in
`customizations.codespaces.repositories` and approved at `up`.

Workflows write by default is Codespaces' choice, kept for parity, and a
trade: a codespace can push a changed workflow, which runs with the
repository's secrets once triggered.

Read-only when you cannot push to the source repository, as in Codespaces.

Nothing reaches what the app lacks: repository administration (`gh repo
create`, settings, deletion), secrets and variables, publishing packages,
deploy keys, webhooks, or account scope. Those answer 403 "Resource not
accessible by integration". For them, a narrow PAT under **its own name**
in that codespace's secrets, used per command
(`GH_TOKEN=$PROJECTS_TOKEN gh …`), never as `GH_TOKEN` itself, which would
switch the whole codespace to PAT mode (§4.5). Raising the app's ceiling
for a one-off raises it for every host's account token too.

### 4.7 Parity with Codespaces

**Other repositories.** At `up`, `customizations.codespaces.repositories`
is read through `devcontainer read-configuration`, which `up` already
calls (JSONC and `--override-config` handled by the CLI, *checked* in the
sibling with CLI 0.87.0), and normalised as Codespaces does: `read-all`,
`write-all`, or a map; `owner/*` for every repository of the owner. Then:

- **Same owner only**, as Codespaces requires and `/token/scoped` needs;
  others dropped with a note.
- **Clamped to the app's permissions**; anything beyond dropped with a
  note, since GitHub would refuse the whole token.
- **The source repository's entry adds to its defaults.**
- **Approved on the host.** The codespace can write the
  `devcontainer.json` it came from, so honouring every request would let a
  compromised codespace widen its own token at the next `up`. Anything new
  or widened is shown and asked about; without a terminal it is left out
  and `up` says so. Approvals live in
  `data/state/<name>/repositories.approved`.

**One token per permission set.** A scoped token carries one set of
permissions for all its repositories, so the broker groups the entitlement
by owner and permissions, one token each, and returns the group covering
the repository git names (a named entry before an `owner/*` one).

**Read-only where you cannot push**: the broker asks `GET /repos/{o}/{r}`
with the account token; `permissions.push` false turns that repository's
permissions to read, a 404 drops it.

**Revocation**: `rm`, `rebuild` (the old container) and `gc` call `POST
/revoke`, which `DELETE`s each live token at
`/applications/{client_id}/token`. Best effort: a failure is logged and the
codespace goes anyway, the token lapsing within 8 hours. `uninstall`
revokes every token the broker holds.

### 4.8 The host's own uses of the account token

Only two, both already done with a token today:

- `up owner/repo` clones a private repository on the host
  (`git_with_token`) with the broker's account token when the codespace
  will be in app mode.
- Dotfiles are fetched with `DOTFILES_TOKEN`, else that same token.

The CLI asks the broker over its socket like any client; the broker
recognises the host by the two kernel checks in §4.3. The token stays in
the CLI's environment for that one git command, as today.

---

## 5. Consequences to accept or solve

- **Organisations must install the app.** A user access token reaches only
  where both you and the app can. An org's repositories need the app
  installed on that org, which means making it public (app settings,
  Advanced) and an org owner installing or approving it. Otherwise, a PAT
  in `secrets/owners/<org>` keeps that org's codespaces in PAT mode.
  `gh auth login` needs no install because it is an OAuth app, whose
  tokens reach everything and cannot be narrowed (*checked*, sibling §5).
- **Issues, PRs and comments made through gh carry the app's name**
  ("opened … with <app>"). Commits and pushes show nothing. Only a PAT
  avoids it (*checked*, sibling §5).
- **Root on the host can read the refresh token**, and through it act as
  you on every repository the app is installed on, within the app's
  permissions, until you revoke it. That is why production hosts stay on
  PATs. It is narrower than today's host `gh` login (an OAuth token on
  disk with no ceiling at all).
- **`backup` carries the refresh token** (decided 2026-12-20), in the
  encrypted archive with the rest of `.portable-codespaces/`. **After
  restoring onto a new host, the old one must never run the broker
  again**: each refresh invalidates the other's token, and whichever
  refreshes second is locked out until `github-login`. `restore` says so;
  nothing can detect it, since the old host may simply be switched off. If
  in doubt, `github-login` on the new host: one code in the browser. The broker's cache (`data/broker/`) is
  left out of the backup.
- **Signing is unaffected**: it still needs `ssh-auth` after a reboot or a
  new `ssh -A` session. Only authentication moves.
- **A lapsed or revoked authorisation** cuts codespaces in app mode off
  from GitHub until `github-login`, which needs only a browser. Codespaces
  in PAT mode are untouched.
- **Codespaces made before `/mnt/github`** cannot reach the broker; they
  fall back to whatever token their secrets give, and `up` names them for
  `rebuild`.

---

## 6. Phases

Each ships on its own and leaves the system working.

1. **Signing on the host. Done** (built 2026-12-16; moved to `/mnt/github`
   2026-12-20). No codespace holds an agent. Verified in the dev container,
   then by the user on their server in both modes, a forwarded agent and
   `SSH_KEY` (2026-12-26).
2. **App, login and broker on the host. Built 2026-12-20.** The app is
   registered (the user). `github-login`, `--status`, `--logout`; the
   broker; entitlements (the source repository, default permissions)
   written by `up`, dropped with their tokens revoked by `rm`,
   `uninstall`, and for gone containers (`rebuild`) at the next `up`;
   `need_full_python` (Ubuntu's python3-minimal lacks `http`, found here).
   Codespaces' own tokens are untouched.

   *Run in the dev container* against `tests/mock-github.py`, with a real
   codespace: `github-login` through the device flow (a pending poll, then
   approval), the refresh token 0600 by rename; `--status`; from inside the
   codespace a scoped token for its repository (the mock saw exactly that
   repository and the default permissions), 403 for another repository,
   403 for `/revoke`, `/whoami` naming the right container, `/mnt/github`
   read-only; a plain container with the folder mounted and no entitlement
   refused; `rebuild` revoked the old container's token and the new one got
   its own; `rm` revoked; `--logout` revoked and forgot the login.
   `tests/broker.sh` (24 cases then, 27 with phase 3's `for=` and name revocation) covers rotation, caching, grouping,
   read-only, owner/*, replanning, revocation, a lapsed login, eight
   concurrent requests making one refresh, no token in the log, and the
   loopback-only test override.

   *Still to do on a real host:* `github-login` with the real app; from a
   codespace, `curl --unix-socket /mnt/github/token.sock http://host/token`
   then `git ls-remote` and `git push --dry-run` with that token to its own
   repository (accepted) and to another (403); and §4.2's question on how
   many logins GitHub keeps alive per user.
3. **Codespaces switch. Built 2026-12-20.** The token table (§4.5), with
   `tests/secrets.sh` rows for it; the pre-create token (§4.3); the
   credential helper and the gh shim asking the broker in app mode
   (`/etc/portable-codespaces-github`); a fresh `GITHUB_TOKEN` in every
   login shell; `useHttpPath`; the dotfiles fetched with the account token
   (§4.8); `github_auth` in `status`; `sync` switching between app and PAT
   mode, revoking what it drops; `github-login` switching running
   codespaces.

   *Run in the dev container* against the mock, with a real codespace: a
   `new` codespace (no repository) got no token and said why, and once it
   had an `origin` its `up` gave an app token while the dev container's own
   `GITHUB_TOKEN` stayed out; inside, git got a fresh scoped token for its
   repository and, for another, the broker's reason then the saved token;
   gitlab.com got nothing; each login shell's `GITHUB_TOKEN` was fresh, not
   the saved one; the gh shim replaced a stale `GITHUB_TOKEN` and left a
   `GH_TOKEN` override alone; a PAT added to its secrets and `sync`
   switched it to PAT mode (git got the PAT, its entitlements dropped and
   revoked), and removing it switched back; `rm` revoked the rest: 4 tokens
   issued, 4 revoked, none in the log.

   *Still to do on a real host:* `git push` and `gh pr list` in a codespace
   on the app; a private repository cloned by `up` with the pre-create
   token; a private dotfiles repository with the account token; a
   codespace past 8 hours.
4. **Parity. Built 2026-12-20.** Extra repositories with approval
   (`approve_repositories`, asked before the image build), one token per
   permission set, read-only where you cannot push, revocation on `rm`,
   `rebuild` and `uninstall`; `gc` does not exist yet and must drop
   entitlements as `rm` does when it is built. `sync` applies existing
   approvals and never asks.

   *Run in the dev container* against the mock: a request for a
   repository you can only read (`write-all`), the codespace's own
   (`actions: write`) and another owner's. The other owner was dropped
   with a note; without a terminal nothing was granted and `up` said how
   to approve; from a terminal (`script`) one `y` granted both, and the
   next `up` did not ask again. Inside, git got a write token for its own
   repository with `actions=write` added to the defaults, a separate
   read-only token for the read-only repository, and the saved token plus
   the broker's reason for an unlisted one. Removing a request from the
   config dropped its approval, and the replan revoked its token.
   `tests/repos.sh` (12 cases) covers normalising, clamping, the dropped
   cases, approval without a terminal, widened requests and the
   entitlement.

   *Still to do on a real host:* an extra repository pushed to; a
   repository you can only read refused a push (needs an organisation
   repository with read access); `/token/scoped` with an `owner/*` group.

Docs with each: README (registering the app, `github-login`, the PAT
fallback), `config.example`, CLAUDE.md §3 and §8, HANDOFF.

---

## 7. Tests

- **`tests/broker.sh`**, needing no Docker and no GitHub, as the sibling
  tested its broker: the real handler against a mock GitHub (a stdlib HTTP
  server where each refresh token works once). Rotation persisted across
  refreshes; cache hits make no calls; concurrent requests make one
  refresh; a lapsed refresh token answers "run codespace github-login";
  grouping, named before wildcard, read-only without push, a 404 dropped;
  revocation; a codespace refused `/revoke` and the host the account token
  only from its own PID namespace. The API base URL is overridable for
  this test only, and the broker refuses the override unless a test flag
  is set too, so a token can never be sent elsewhere by a stray
  environment variable.
- **`tests/secrets.sh`**: the new token-table rows.
- **The dev container**: the client side against a stub broker, and the
  caller identification.
- **A real host**, with the app registered:
  - [ ] In a codespace for repo A: `git push` to A works; to B, refused;
        `gh pr create` on A shows **you** as author.
  - [ ] A codespace left running past 8 hours still pushes, and `gh` still
        works.
  - [ ] After `rm`, its cached token no longer works.
  - [ ] An extra repository is asked about at `up`; once approved it
        pushes, a `read-all` one is refused a push, an unlisted one is
        refused outright.
  - [ ] A repository you can only read gets a read-only token even when
        asked for write (needs an org repository with read access).
  - [ ] A host not logged in, and a codespace with a PAT in its secrets on
        a logged-in host, behave exactly as before.
  - [ ] Two hosts logged in separately both keep working past several
        refreshes.
  - [ ] `backup` on one host, `restore` on a fresh one, and the restored
        broker refreshes; the old host, if started, is the one locked out.
