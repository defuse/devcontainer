#!/bin/bash
#
# Runs once, as the container user, after the container is created and before
# the firewall comes up (postCreate precedes postStart), so the clones below
# still have open network.
#
# Everything here is optional and driven by containerEnv, so this same image
# works for someone who wants none of it.
#
set -uo pipefail

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SETTINGS_FILE="$CLAUDE_DIR/settings.json"
STATUSLINE_REPO="${DEVC_STATUSLINE_REPO:-}"
DOTFILES_REPO="${DEVC_DOTFILES_REPO:-}"

log() { echo "[devc] $*"; }

# ---------------------------------------------------------------------------
# Claude statusline. The repo is checked out *into* ~/.claude, which already
# exists as a volume, so init+fetch+checkout rather than a plain clone.
# ---------------------------------------------------------------------------
if [ -n "$STATUSLINE_REPO" ]; then
    mkdir -p "$CLAUDE_DIR"
    if [ -f "$CLAUDE_DIR/statusline.sh" ]; then
        log "statusline already present, updating"
        git -C "$CLAUDE_DIR" pull --ff-only origin main || log "statusline update failed, keeping existing copy"
    else
        log "installing statusline from $STATUSLINE_REPO"
        if git -C "$CLAUDE_DIR" init -q \
           && git -C "$CLAUDE_DIR" remote add origin "$STATUSLINE_REPO" \
           && git -C "$CLAUDE_DIR" fetch -q origin \
           && git -C "$CLAUDE_DIR" checkout -q -t origin/main; then
            log "statusline installed"
        else
            log "statusline install failed; continuing without it"
        fi
    fi
fi

# ---------------------------------------------------------------------------
# Claude settings. Merge rather than overwrite so a re-run never clobbers
# anything the user changed inside the container.
# ---------------------------------------------------------------------------
mkdir -p "$CLAUDE_DIR"
DESIRED=$(jq -n --arg tz "${TZ:-America/Edmonton}" '{
  effortLevel: "xhigh",
  editorMode: "vim",
  agentPushNotifEnabled: true,
  skipDangerousModePermissionPrompt: true,
  env: { TZ: $tz }
}')
if [ -f "$CLAUDE_DIR/statusline.sh" ]; then
    DESIRED=$(echo "$DESIRED" | jq '. + {statusLine: {type: "command", command: "~/.claude/statusline.sh"}}')
fi

if [ -s "$SETTINGS_FILE" ] && jq -e . "$SETTINGS_FILE" >/dev/null 2>&1; then
    tmp=$(mktemp)
    # Existing values win, so hand edits inside the container stick.
    if jq -s '.[0] * .[1]' <(echo "$DESIRED") "$SETTINGS_FILE" > "$tmp"; then
        mv "$tmp" "$SETTINGS_FILE"
    else
        rm -f "$tmp"
        log "could not merge settings.json, leaving it alone"
    fi
else
    echo "$DESIRED" > "$SETTINGS_FILE"
fi
log "claude settings written to $SETTINGS_FILE"

# ---------------------------------------------------------------------------
# Recover state from the in-workspace backup. This is the path taken after the
# project is renamed or moved: the config volume is keyed by workspace path, so
# a new path means an empty ~/.claude, but the backup travelled with the repo.
# Runs after the statusline install, and never overwrites an existing file.
# ---------------------------------------------------------------------------
/usr/local/bin/devc-claude-backup.sh --restore-if-new || log "restore check failed"

# ---------------------------------------------------------------------------
# Optional dotfiles repo, expected to contain a 'vimrc' and a 'vim' directory.
# ---------------------------------------------------------------------------
if [ -n "$DOTFILES_REPO" ] && [ ! -e "$HOME/.vim-repo" ]; then
    log "installing dotfiles from $DOTFILES_REPO"
    if git clone -q --depth 1 "$DOTFILES_REPO" "$HOME/.vim-repo"; then
        [ -d "$HOME/.vim-repo/vim" ] && ln -sfn "$HOME/.vim-repo/vim" "$HOME/.vim"
        [ -f "$HOME/.vim-repo/vimrc" ] && ln -sfn "$HOME/.vim-repo/vimrc" "$HOME/.vimrc"
        mkdir -p "$HOME/.vim-repo/vim/swap"
        log "dotfiles installed"
    else
        log "dotfiles clone failed; continuing with stock vim"
    fi
fi

# ---------------------------------------------------------------------------
# Per-project hook. Lives in the workspace, runs unprivileged, and is no more
# trusted than the repo it ships with.
# ---------------------------------------------------------------------------
LOCAL_HOOK=/workspace/.devcontainer/post-create.local.sh
if [ -x "$LOCAL_HOOK" ]; then
    log "running $LOCAL_HOOK"
    "$LOCAL_HOOK" || log "local hook exited non-zero"
elif [ -f "$LOCAL_HOOK" ]; then
    log "running $LOCAL_HOOK (not executable, invoking with bash)"
    bash "$LOCAL_HOOK" || log "local hook exited non-zero"
fi

log "post-create complete"
