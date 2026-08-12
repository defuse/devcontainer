#!/usr/bin/env bash
#
# Mirror this container's Claude state into the workspace, minus credentials.
#
# The config directory lives on a docker volume keyed by the workspace path, so
# renaming or moving the project silently gets you a blank ~/.claude. Keeping a
# copy inside .devcontainer/ means the state travels with the repo instead.
#
# Credentials are deliberately excluded. That is the entire reason this is a
# backup rather than simply relocating the config directory into the workspace:
# a gitignore stops an accidental commit, but it does not stop `tar czf
# release.tgz .`, and an OAuth token is not something to hand out that way.
# Restoring therefore means re-authenticating, which is a small price.
#
# Usage:
#   devc-claude-backup.sh                  one-shot backup
#   devc-claude-backup.sh --loop           backup every DEVC_BACKUP_INTERVAL
#   devc-claude-backup.sh --start-daemon   detach a --loop and return
#   devc-claude-backup.sh --restore        copy the backup back, without clobbering
#   devc-claude-backup.sh --restore-if-new restore only into a fresh config dir
#
set -uo pipefail

SRC="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
DEST="${DEVC_BACKUP_DIR:-/workspace/.devcontainer/claude-state-backup}"
INTERVAL="${DEVC_BACKUP_INTERVAL:-900}"
PIDFILE=/tmp/devc-claude-backup.pid
LOGFILE=/tmp/devc-claude-backup.log

# Secret, or regenerated on next start.
EXCLUDES=(
    --exclude=.credentials.json
    --exclude=.git
    --exclude=cache
    --exclude=paste-cache
    --exclude=shell-snapshots
    --exclude=statsig
    --exclude=telemetry
    --exclude=RESTORE.md
)

log() { printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }

# Refuse to point --delete at anything but our own directory.
case "$DEST" in
    */claude-state-backup) ;;
    *) echo "refusing to use '$DEST' as the backup directory" >&2; exit 1 ;;
esac

backup_once() {
    [ -d "$SRC" ] || { log "no config dir at $SRC"; return 1; }
    if [ ! -d "$(dirname "$DEST")" ]; then
        log "no $(dirname "$DEST") -- is the workspace mounted?"
        return 1
    fi
    mkdir -p "$DEST" || return 1

    if ! rsync -a --delete "${EXCLUDES[@]}" "$SRC"/ "$DEST"/; then
        log "rsync failed"
        return 1
    fi

    cat > "$DEST/RESTORE.md" <<EOF
# Claude state backup

Mirrored from \`$SRC\` at $(date '+%Y-%m-%d %H:%M:%S %Z') by
\`devc-claude-backup.sh\`. Gitignored via \`.devcontainer/.gitignore\`.

**Credentials are not included**, on purpose -- see the header of
\`.devcontainer/claude-backup.sh\`. Restoring means re-authenticating.

A fresh container restores this automatically at postCreate when its config
directory is empty, which is what happens after you rename or move the project
and the old docker volume no longer matches. To do it by hand:

    devc-claude-backup.sh --restore
EOF

    log "backed up $(du -sh "$DEST" 2>/dev/null | cut -f1) to $DEST"
    return 0
}

# Existing files always win, so a restore can never clobber live state or the
# statusline that postCreate just installed.
restore() {
    if [ ! -d "$DEST" ]; then
        log "nothing to restore from $DEST"
        return 1
    fi
    mkdir -p "$SRC"
    cp -a -n "$DEST"/. "$SRC"/ 2>/dev/null
    rm -f "$SRC/RESTORE.md"
    log "restored from $DEST (credentials not included -- re-authenticate)"
}

case "${1:-}" in
    --loop)
        echo $$ > "$PIDFILE"
        log "backup loop started, every ${INTERVAL}s"
        while true; do
            backup_once || true
            sleep "$INTERVAL"
        done
        ;;
    --start-daemon)
        if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; then
            echo "devc-claude-backup: already running"
            exit 0
        fi
        # Detached, so postStartCommand is not left waiting on it.
        setsid nohup "$0" --loop >>"$LOGFILE" 2>&1 </dev/null &
        echo "devc-claude-backup: started (every ${INTERVAL}s, log: $LOGFILE)"
        ;;
    --restore)
        restore
        ;;
    --restore-if-new)
        # "New" means the volume has no session history yet -- the state after a
        # rename, a moved folder, or a deleted volume.
        if [ -d "$SRC/projects" ] || [ -f "$SRC/history.jsonl" ]; then
            log "config dir already has state, not restoring"
        else
            restore
        fi
        ;;
    "")
        backup_once
        ;;
    *)
        echo "usage: $0 [--loop|--start-daemon|--restore|--restore-if-new]" >&2
        exit 2
        ;;
esac
