# Devcontainer

A polyglot development container with a default-deny egress firewall, intended
for running coding agents with permission prompts turned off. Open the project
in VS Code and choose **Dev Containers: Reopen in Container**.

> [!WARNING]
> This container is not a security boundary. An agent inside it can edit the
> container's own definition — this `.devcontainer` directory sits in the
> workspace it has write access to — and its changes take effect the next time
> the container is rebuilt. That is one of several ways it could escape. The
> container is meant to stop accidental harm to files outside it, like a stray
> `rm -rf`, not to hold an agent that is trying to get out.

Nothing here depends on anything outside this directory — no prebuilt base
image, no shared volumes, no host paths — so it is safe to commit into a
project and share.

## What's inside

| | |
|---|---|
| Base | `node:24-trixie` (Debian 13), user `node`, workspace at `/workspace` |
| Rust | rustup stable, `rustfmt` `clippy` `rust-src` `rust-analyzer` |
| C/C++ | gcc, clang, lld, lldb, gdb, valgrind, cmake, ninja, make, pkg-config |
| Ruby | ruby-full + bundler |
| PHP | php-cli 8.4 + composer, with mbstring, xml, curl, mysql, sqlite3, zip, gd, intl, bcmath |
| Python | python3 + [uv](https://docs.astral.sh/uv/) + pipx, with a venv already active at `/opt/venv` |
| Node | Node 24, npm, pnpm and yarn via corepack |
| Shell | bash (not zsh), with history on a volume |
| CLI | ripgrep, ack, fd, bat, fzf, jq, tree, htop, btop, tmux, vim, gh, delta, shellcheck, sqlite3, strace, ltrace, moreutils, pv, ncdu, entr, and the usual suspects |
| Go | golang-go, with gopls, staticcheck, grpcurl and protoc-gen-go in `~/go/bin` |
| Build | ccache (wired into PATH), autoconf, automake, libtool, bison, flex, nasm, scons, cscope, googletest |
| Network | netstat/ifconfig/route/arp, ss, ip, tcpdump, nmap, traceroute, mtr, telnet, nc, socat, whois, lsof, dig/host/nslookup, ab |
| DB clients | mysql (MariaDB), psql, redis-cli, sqlite3 |
| Documents | pandoc, graphviz, gnuplot, imagemagick, ghostscript, poppler-utils, tesseract (eng) |
| Lean | not installed — allowlisted so `elan` can pull it on demand, see below |
| Agents | Claude Code and Codex, preinstalled and self-updating |

Debian names two binaries differently; the shell aliases `bat`→`batcat` and
`fd`→`fdfind` for you. `yolo` is aliased to
`claude --dangerously-skip-permissions`.

`gcc` and friends resolve through `/usr/lib/ccache`, so C/C++ builds are cached
by default, into a volume that survives rebuilds. `ccache -s` shows the hit
rate; the Debian default cap is 5G per project, `ccache -M 2G` lowers it.

Two document-toolchain caveats. ImageMagick still refuses PDFs even with
ghostscript installed, because Debian ships a policy that sets `rights: None`
for PDF and PS — relax `/etc/ImageMagick-7/policy.xml` if you need it, or use
poppler's `pdftoppm`, which needs neither. And `pandoc -o out.pdf` needs a
LaTeX engine, which is not installed; `texlive-latex-recommended` is about a
gigabyte, so it is opt-in.

### Lean

Lean is deliberately *not* baked into the image: a single Lean toolchain is
2.9 GB, which would take the image from 4.2 GB to over 7 GB for everyone,
including the majority of projects that will never prove a theorem. What is
baked in is the firewall allowlist, so installing it in a running container is
one line:

    curl -sSf https://elan.lean-lang.org/elan-init.sh | sh -s -- -y --default-toolchain stable

`~/.elan/bin` is already on the `PATH` when it exists, so `lean` and `lake`
work in the next shell with no further setup. Add the `leanprover.lean4`
extension in VS Code for editor support.

The allowlist covers `elan.lean-lang.org` (the install script),
`release.lean-lang.org` (the elan binary), `releases.lean-lang.org` (Lean
toolchains), `reservoir.lean-lang.org` (the package index) and
`lakecache.blob.core.windows.net` — the last is Mathlib's prebuilt `.olean`
cache, and without it `lake exe cache get` fails and a Mathlib build takes
hours instead of minutes. Lake's dependencies are git clones from GitHub,
already covered. Note the first two hosts differ by one letter and both are
required.

Budget disk for more than one toolchain. Adding a single dependency is enough
to pull another: `lake update` on a package pinned to a different Lean sees
the `lean-toolchain` file and has elan fetch that version too. Adding
`batteries` to an empty project took `~/.elan` from 2.9 GB to 5.8 GB.

There is no volume for `~/.elan`, so a Rebuild Container loses all of it and
you run the line above again. For a project where that gets old, put it in
`.devcontainer/post-create.local.sh` (see **Customising**) and it reinstalls
itself — at the cost of that download per rebuild. A volume mounted at
`/home/node/.elan` in `docker-compose.yml` is the version that survives.

Nothing in **Supply chain** applies to Lean: `lake` resolves dependencies from
git tags and revisions, and neither elan nor lake has a release-age filter.

## The firewall

`init-firewall.sh` runs at every container start and sets iptables to
default-DROP for egress, permitting only DNS, loopback, the host network, and
the hosts in `allowed-domains.txt` (plus GitHub's published ranges). IPv6 is
blocked outright. It verifies both directions before declaring success:
`example.com` must be unreachable and `api.github.com` must be reachable.

Two properties are deliberate and worth understanding before you change them:

- **The allowlist is baked into the image and read-only at runtime.** There is
  no command for adding a host to a running container, because anything the
  human can run, the agent can run too — and a firewall an agent can widen is
  not a firewall. To allow a new host, edit `allowed-domains.txt` and rebuild.
- **`sudo` is limited to `init-firewall.sh` with no arguments.** Re-running it
  can only reapply the same policy. There is no general-purpose sudo, so
  installing packages mid-session means `docker exec -u root <container> ...`
  from the host, or adding them to the `Dockerfile`.
- **The agent has no route to root.** The container needs `NET_ADMIN` to build
  the firewall at start-up, but `node` never holds it: its effective capability
  set is empty, so `iptables` is denied to it directly. It is in no other
  group, the one sudo-able script is root-owned and takes no arguments, and the
  allowlist that script reads is root-owned `0444`. The test suite asserts all
  of it, because this is the property that makes the rest of the firewall mean
  anything.

A run that fails part way fails closed: it sets every policy to DROP, so
whatever it had allowed by then still works and nothing else does, and every
new shell says so in red. Re-running it recovers. One hostname that will not
resolve is only a warning, so a dead entry in the list cannot cause this.

If instead the red warning says the firewall is *not active*, nothing is
blocking anything. Treat that as "the network is wide open right now".

### Turning it off on purpose

Some work needs the open internet — reading research, pulling from hosts you
cannot enumerate ahead of time, pentesting. For those projects:

```
devc --internet <dir>     # no egress firewall
devc --firewall <dir>     # put it back
```

`devc` prints the effective mode on every run, flag or no flag, so it is never
a property you have to go and look up.

Three things make this safer than it sounds:

- **The choice lives in the gitignored `.env`**, not in `devcontainer.json`. It
  survives a `devc --force` template upgrade, and it never reaches anyone who
  clones the repo — they get the firewalled default, which is the right way
  round for a mistake to fall.
- **The banner changes rather than disappearing.** An opted-out container says
  so in yellow in every shell. The red alarm is kept for a firewall that was
  supposed to be up and is not, so the two never look alike and the red one
  keeps meaning something.
- **The decision is made before `sudo`, not inside it.** `post-start.sh` reads
  `DEVC_FIREWALL` and then either calls `init-firewall.sh` or does not.
  `init-firewall.sh` itself still takes no arguments and still reads nothing
  from the environment, because sudo resets it — so this adds no new way for
  something inside the container to talk to a root process.

What it does not change: `NET_ADMIN` is still granted, so you can raise the
firewall by hand mid-session with `sudo /usr/local/bin/init-firewall.sh` if you
change your mind. And an agent in an `--internet` container has the open
internet, which is the entire point — do not run one on a repo you would not
want reaching the network.

Known rough edge: hosts behind large CDNs (PyPI, crates.io) rotate their A
records, so a fetch will occasionally hit an address that was not resolved at
boot. `sudo /usr/local/bin/init-firewall.sh` re-resolves everything.

The one thing the firewall cannot protect is this directory itself: it lives in
the bind-mounted workspace, so an agent can edit the `Dockerfile` or the
allowlist. Those edits only take effect on the next rebuild, which VS Code
prompts for — but review them like any other diff.

## Supply chain

Most package registries will serve you a version that was published sixty
seconds ago, which is the window a compromised maintainer account gets to work
with. Two settings narrow it, both applied through the compose `environment:`
block because npm and uv rank environment above a project's own `.npmrc` or
`pyproject.toml` — a repo you clone cannot quietly switch them off.

| | Setting | Default |
|---|---|---|
| npm / pnpm | `NPM_CONFIG_MIN_RELEASE_AGE` | 14 days |
| Python | `UV_EXCLUDE_NEWER` | `14 days` |
| npm lifecycle scripts | `NPM_CONFIG_IGNORE_SCRIPTS` | `true` |

Both windows are *relative*, so there is no cutoff date to keep current. Tune
them per project in `.devcontainer/.env`:

    DEVC_MIN_RELEASE_AGE_DAYS=30
    DEVC_UV_EXCLUDE_NEWER=30 days
    DEVC_NPM_IGNORE_SCRIPTS=false

Cargo is deliberately exempt. crates.io has no equivalent mechanism, and Rust
dependencies should track latest.

`ignore-scripts` blocks install-time lifecycle scripts — `postinstall` and
friends, which is how the npm worms propagate. It does **not** affect
`npm run`, `npm test` or `npx`, so ordinary work is unchanged; a package that
genuinely needs a native build step wants
`npm install --ignore-scripts=false`.

### Python, PEP 668, and why `pip` is not pip

Debian marks its system Python externally-managed, so a plain `pip install`
fails with `externally-managed-environment`, and the reflex fix is
`--break-system-packages` — which writes into the system Python *and* escapes
any dependency policy. A virtualenv at `/opt/venv` is active for every shell,
so the error never comes up and nobody goes looking for that flag.

pip itself has no release-age feature; uv does. So `/opt/venv/bin/pip` is a
small wrapper that routes **`pip install`** — the one subcommand that fetches
code — through `uv pip install`. Everything else (`list`, `freeze`, `show`,
`uninstall`, `check`, `config`, `cache`) is real pip, untouched. This matters
because an agent told to install something types `pip install`, not
`uv pip install`, and an unused control is not a control.

    pip install --ignore-cooldown foo   # skip the window, this once
    DEVC_PIP_NO_UV=1 pip install foo    # bypass the wrapper entirely

If uv rejects an argument it has never heard of, the wrapper falls back to real
pip rather than leaving you stuck — and prints a yellow warning saying the
install did not get the window.

One cosmetic consequence: inside a uv project with its own `.venv`, `uv run`
warns that `VIRTUAL_ENV=/opt/venv` "does not match the project environment".
It is right to ignore it and does — the project's `.venv` is used. The warning
is the price of having an environment active by default.

### The agents update themselves

Claude Code is installed with Anthropic's native installer and Codex with
OpenAI's, not from npm, and `downloads.claude.ai` and `releases.openai.com` are
on the allowlist so both can update themselves in place. A container that has
been running for weeks therefore does not sit on whatever versions its image
was built with. `claude update` and `codex update` force it; both are verified
behind the firewall by the test suite.

Installing it from npm is what the image used to do, and it cannot work
alongside the policy above — both settings break it, in different ways:

- `NPM_CONFIG_MIN_RELEASE_AGE` pins any update to a release that is already two
  weeks old. Since Claude Code ships most days, that is reliably *older* than
  what is already installed, so the update is a downgrade and the updater
  reports failure. This is the "couldn't auto-update, run this npm command"
  message, and running that command by hand does not help.
- `NPM_CONFIG_IGNORE_SCRIPTS` skips the package's `postinstall`, which is the
  step that copies the real binary over a placeholder. Skip it and `claude`
  becomes a stub whose only behaviour is to print an error — so the update
  failing above was, on balance, the safer of the two outcomes.

Codex fails differently but fails too: its npm package has no `postinstall`, so
`ignore-scripts` leaves it alone, but the release-age window still holds every
update two weeks back and the npm build has no self-updater at all -- its
"update" path is an error string telling you to reinstall by hand.

Both could have been unpicked with per-package exemptions, but that means
punching a hole in the release-age policy for the two packages that run
everything else. Going native keeps the policy intact and takes both CLIs out
of npm's world altogether. Set `CLAUDE_CODE_VERSION` or `CODEX_VERSION` in
`.env` to pin a version if you would rather not track `latest`.

The trade is deliberate and worth naming: the two CLIs are the dependencies
here that are *exempt* from the release-age window, and the container now
fetches and runs new code during its life rather than only at build time. Both
run as `node` into `node`'s own home — the updaters need no root, and get
none.

### What this does not cover

Worth knowing precisely, because the gaps are the sort people assume are
closed:

- **`npm ci` ignores the window entirely.** The lockfile wins; npm only applies
  a release-age filter when it *resolves*. A repo that commits a lockfile
  containing a fresh malicious version is not protected by any of this.
- **npm downgrades silently.** Where uv errors with a clear
  "filtered by `exclude-newer`" message, npm just picks the newest version in
  range that is old enough — which can be years old, and old is not audited.
- **`python -m pip`** is always real pip. So is the pip inside a venv you make
  yourself with `python -m venv`; use `uv venv`, or install into `/opt/venv`.
- **pipx** shells out to pip internally and is unbounded. `uv tool install` is
  the equivalent that is not.
- **RubyGems has no mechanism at all.** `gem` and `bundler` have no date or
  age filter, and rubygems.org is reachable from the container. This is a
  genuine open gap.
- **Composer and Go** have no mechanism either, but packagist.org and
  proxy.golang.org are not in `allowed-domains.txt`, so the firewall stops
  those fetches before the question arises.
- **Claude Code and Codex are exempt**, by the design above, as is Lean: `lake`
  resolves dependencies from git revisions, and neither `elan` nor `lake` has
  a release-age filter.

Closing the remaining gaps uniformly would mean running a filtering index
proxy in front of each registry — the metadata carries the timestamps needed
(npm packuments have `time`, PyPI's JSON simple API has `upload-time` per
PEP 700) — but it has to run somewhere, and a sidecar is exactly the external
dependency this template avoids.

## Project identity

`init-instance-id.sh` runs on the host before the container is created and
writes `.devcontainer/.env` with a `DEVC_INSTANCE` id, minted once and reused
forever after. Compose names every volume after it.

`.env` is gitignored, which is what makes the identity behave:

| | |
|---|---|
| Rename or move the project | `.env` goes with it → same volumes, state intact |
| Second clone of the same repo | no `.env` → new id → its own container and its own credentials |
| Clone with `.devcontainer` committed, opened directly | id minted on first launch, no `devc` needed |

Deleting `.env` starts the project over with a fresh container.

**Migrating a project that predates instance ids.** A `.devcontainer` is a
copy, not a link to this template, so a project created by an older `devc`
keeps working unchanged and is unaffected by anything here. The only thing that
migrates it is you running `devc --force` in it.

If you do: earlier versions named volumes `devc-claude-${devcontainerId}` —
same scheme, different key — so the project can keep its state by adopting the
old key as its instance id before the first launch:

    # find the old id: the suffix of the project's existing claude volume
    docker ps -a --filter volume=<devc-claude-...> \
        --format '{{.Label "devcontainer.local_folder"}}'
    echo "DEVC_INSTANCE=<that suffix>" >> .devcontainer/.env

Without this the project comes up with new, empty volumes. The old ones are
orphaned rather than deleted, so nothing is lost and this can be done later.

This is why the template uses compose rather than `build.dockerfile`:
`devcontainer.json` can only substitute from the host environment and the
workspace path, so volumes would be keyed to the path and a rename would
silently produce a blank `~/.claude`. Compose re-reads `.env` at up time, which
is the one hook that lets a host-side command decide the name.

## Claude state

`~/.claude` is a docker volume. It survives rebuilds — "Rebuild Container"
replaces the container, not the volume — and now survives renames too, via the
instance id above. It does not survive `docker volume rm`, `docker volume
prune -a`, or VS Code's "Clean up Dev Containers…".

So `claude-backup.sh` also mirrors it into `.devcontainer/claude-state-backup/`
every 15 minutes (`DEVC_BACKUP_INTERVAL`), gitignored, and a fresh container
restores from it automatically at postCreate when its config directory has no
session history.

**Credentials are excluded on purpose.** That is the whole reason this is a
backup rather than just pointing `CLAUDE_CONFIG_DIR` at the workspace: a
gitignore prevents an accidental commit, but it does nothing about
`tar czf release.tgz .`, and an OAuth token should not leave that way. The
trade is that restoring means re-authenticating. Transcripts and history *are*
included, so treat the directory as you would the rest of your working tree.

Manual control:

    devc-claude-backup.sh              # back up now
    devc-claude-backup.sh --restore    # copy it back, without overwriting

## Customising

- **Per project**: add an executable `.devcontainer/post-create.local.sh`. It
  runs unprivileged at postCreate and is gitignored, which also keeps the
  Dockerfile byte-identical across projects so Docker reuses the layer cache.
- **Personal tooling**: `DEVC_STATUSLINE_REPO` and `DEVC_DOTFILES_REPO` are
  cloned at postCreate; set either to empty in `.devcontainer/.env` to skip it.
  The dotfiles repo is expected to contain a `vimrc` file and a `vim/`
  directory. The statusline is re-pulled on every rebuild, and
  `update-statusline` pulls it into a running container — Claude picks up the
  new version on its next refresh, no restart needed.
- **Shell**: drop a `~/.bashrc.local` in the container for local overrides.
- **Timezone**: inherited from the host `TZ`, falling back to `America/Edmonton`.

Git identity is not baked in — VS Code copies your host `.gitconfig` into the
container.

## Tests

`tests/integration.sh` drives the real Dev Containers CLI — the same `up`
invocation "Reopen in Container" issues — through create, reopen, clone,
rename, and recovery from a deleted volume, and checks the things that have
regressed silently before: PATH in a login shell, no `setlocale` warnings, the
firewall marker plus a blocked and an allowlisted host, `sudo` refusing
arguments, the backup daemon, and gitignore actually covering `.env` and the
backup directory.

It creates containers, volumes and images, so it is built not to touch
anything else: every resource is named after a per-run tag, volumes are removed
only when the name carries an instance id that run generated and containers
only by ids it recorded, no form of `prune` is ever invoked, and it snapshots
every container, volume and image id up front to assert at the end that none of
them disappeared.

    tests/integration.sh            # ~10 minutes, most of it image builds
    tests/integration.sh --keep     # leave the containers up for poking at

The harness is excluded from what `devc.sh` copies into a project.

## Maintaining the template

The canonical copy lives in its own repository; `devc.sh` installs it into a
project:

```
devc            # copy into ./.devcontainer
devc <dir>      # copy into <dir>/.devcontainer
devc --force    # overwrite an existing one
```

`devc.sh` and the template's `.git` are excluded from the copy.
