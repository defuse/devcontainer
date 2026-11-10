#!/bin/bash
#
# Install or update the Claude statusline from DEVC_STATUSLINE_REPO.
#
# post-create.sh runs this once when the container is created; run it by hand
# as `update-statusline` to pick up fixes pushed since then, without a rebuild.
# Claude re-runs the script on every refresh, so a running session shows the
# new version straight away.
#
# The repo is checked out *into* ~/.claude, which already exists as a volume,
# so the first install is init+fetch+checkout rather than a plain clone. The
# checkout is forced so that copies of the scripts restored from the backup are
# replaced by the repo's; nothing outside the repo's own files is touched.
# github.com is on the allowlist, so this works behind the firewall.
#
set -uo pipefail

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SETTINGS_FILE="$CLAUDE_DIR/settings.json"
STATUSLINE_REPO="${DEVC_STATUSLINE_REPO:-}"

log() { echo "[devc] $*"; }

if [ -z "$STATUSLINE_REPO" ]; then
    log "DEVC_STATUSLINE_REPO is empty; no statusline to install"
    exit 0
fi

mkdir -p "$CLAUDE_DIR"
# Keyed on a checked-out commit rather than on statusline.sh, because the
# backup restores the script without .git, and a first install that failed part
# way leaves a repo with no commit in it.
if old=$(git -C "$CLAUDE_DIR" rev-parse -q --verify HEAD 2>/dev/null); then
    if ! git -C "$CLAUDE_DIR" pull -q --ff-only origin main; then
        log "statusline update failed, keeping existing copy"
        exit 1
    fi
    new=$(git -C "$CLAUDE_DIR" rev-parse -q --verify HEAD)
    if [ "$old" = "$new" ]; then
        log "statusline already up to date ($(git -C "$CLAUDE_DIR" log -1 --format=%h))"
    else
        log "statusline updated:"
        git -C "$CLAUDE_DIR" log --format='  %h %s' "$old..$new"
    fi
    exit 0
fi

log "installing statusline from $STATUSLINE_REPO"
if ! { git -C "$CLAUDE_DIR" init -q \
       && { git -C "$CLAUDE_DIR" remote add origin "$STATUSLINE_REPO" 2>/dev/null \
            || git -C "$CLAUDE_DIR" remote set-url origin "$STATUSLINE_REPO"; } \
       && git -C "$CLAUDE_DIR" fetch -q origin \
       && git -C "$CLAUDE_DIR" checkout -q -f -t origin/main; }; then
    log "statusline install failed; continuing without it"
    exit 1
fi
log "statusline installed"

# post-create.sh only points settings.json at the script when it exists, so an
# install that failed there and succeeds here still has to wire it up. Existing
# values win, as they do in post-create.sh.
if [ -s "$SETTINGS_FILE" ] && jq -e . "$SETTINGS_FILE" >/dev/null 2>&1; then
    if ! jq -e '.statusLine' "$SETTINGS_FILE" >/dev/null 2>&1; then
        tmp=$(mktemp)
        if jq '. + {statusLine: {type: "command", command: "~/.claude/statusline.sh"}}' \
               "$SETTINGS_FILE" > "$tmp"; then
            mv "$tmp" "$SETTINGS_FILE"
            log "statusline enabled in $SETTINGS_FILE"
        else
            rm -f "$tmp"
        fi
    fi
fi
