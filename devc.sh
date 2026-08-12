#!/usr/bin/env bash
#
# Drop this devcontainer template into a project.
#
#   devc              install into the current directory
#   devc <dir>        install into <dir>
#   devc --force      overwrite an existing .devcontainer
#
# The result is self-contained and safe to commit: no host paths, no
# dependency on volumes or images from any other project.
#
set -euo pipefail

SRC="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

force=0
target=""
for arg in "$@"; do
    case "$arg" in
        -f|--force) force=1 ;;
        -h|--help)
            sed -n '2,12p' "${BASH_SOURCE[0]}" | sed 's/^#\s\?//'
            exit 0
            ;;
        -*) echo "devc: unknown option: $arg" >&2; exit 2 ;;
        *)
            [ -n "$target" ] && { echo "devc: too many arguments" >&2; exit 2; }
            target="$arg"
            ;;
    esac
done

target="${target:-$PWD}"
[ -d "$target" ] || { echo "devc: no such directory: $target" >&2; exit 1; }

dest="$(cd -- "$target" && pwd)/.devcontainer"

if [ "$dest" = "$SRC" ]; then
    echo "devc: refusing to copy the template over itself" >&2
    exit 1
fi

if [ -e "$dest" ]; then
    if [ "$force" -eq 0 ]; then
        echo "devc: $dest already exists (use --force to overwrite)" >&2
        exit 1
    fi
    echo "devc: overwriting $dest"
    rm -rf -- "$dest"
fi

mkdir -p -- "$dest"

# Everything except the template's own git history, this installer, its test
# harness, and any instance id belonging to the template checkout itself.
tar -C "$SRC" -cf - \
    --exclude=.git \
    --exclude=devc.sh \
    --exclude=tests \
    --exclude=.env \
    --exclude=claude-state-backup \
    . | tar -C "$dest" -xf -

# Belt and braces: the copy must never carry a .git directory into a project.
rm -rf -- "$dest/.git"

echo "devc: created $dest"
echo
echo "Next:"
echo "  code \"$target\"      then: Dev Containers: Reopen in Container"
echo "  git add .devcontainer   to share it with the rest of the project"
