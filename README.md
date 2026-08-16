# Devcontainer

A polyglot development container with a default-deny egress firewall, intended
for running coding agents with permission prompts turned off. Open the project
in VS Code and choose **Dev Containers: Reopen in Container**.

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
| Python | python3 + venv + pipx + [uv](https://docs.astral.sh/uv/) |
| Node | Node 24, npm, pnpm and yarn via corepack |
| Shell | bash (not zsh), with history on a volume |
| CLI | ripgrep, ack, fd, bat, fzf, jq, tree, htop, btop, tmux, vim, gh, delta, shellcheck, sqlite3, strace, ltrace, moreutils, pv, ncdu, entr, and the usual suspects |
| Go | golang-go, with gopls, staticcheck, grpcurl and protoc-gen-go in `~/go/bin` |
| Build | ccache (wired into PATH), autoconf, automake, libtool, bison, flex, nasm, scons, cscope, googletest |
| Network | netstat/ifconfig/route/arp, ss, ip, tcpdump, nmap, traceroute, mtr, telnet, nc, socat, whois, lsof, dig/host/nslookup, ab |
| DB clients | mysql (MariaDB), psql, redis-cli, sqlite3 |
| Documents | pandoc, graphviz, gnuplot, imagemagick, ghostscript, poppler-utils, tesseract (eng) |
| Agent | Claude Code, preinstalled |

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

If the firewall is not active, every new shell prints a red warning. Treat that
as "this container is not a sandbox right now".

Known rough edge: hosts behind large CDNs (PyPI, crates.io) rotate their A
records, so a fetch will occasionally hit an address that was not resolved at
boot. `sudo /usr/local/bin/init-firewall.sh` re-resolves everything.

The one thing the firewall cannot protect is this directory itself: it lives in
the bind-mounted workspace, so an agent can edit the `Dockerfile` or the
allowlist. Those edits only take effect on the next rebuild, which VS Code
prompts for — but review them like any other diff.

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
- **Personal tooling**: `DEVC_STATUSLINE_REPO` and `DEVC_DOTFILES_REPO` in
  `devcontainer.json` are cloned at postCreate. Blank them out to skip. The
  dotfiles repo is expected to contain a `vimrc` file and a `vim/` directory.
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
