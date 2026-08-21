#!/bin/bash
# Installed as /opt/venv/bin/pip and /opt/venv/bin/pip3.
#
# pip has no way to refuse a package that was published ten minutes ago; uv
# does, via UV_EXCLUDE_NEWER. Routing the one subcommand that fetches code
# through uv puts the supply-chain cooldown on the path an agent actually
# takes, since an agent asked to install something types `pip install`, not
# `uv pip install`. Every other subcommand -- list, freeze, show, uninstall,
# check, config, cache -- is real pip, so nothing about inspecting the
# environment changes.
#
# Escape hatches, in increasing bluntness:
#   pip install --ignore-cooldown ...   this one command, real pip, explicit
#   DEVC_PIP_NO_UV=1 pip install ...    this one command, real pip
#   python -m pip install ...           always real pip, never bounded
set -uo pipefail

VENV_PY=/opt/venv/bin/python

real_pip() { exec "$VENV_PY" -m pip "$@"; }

warn() { printf '\033[1;33mdevc: %s\033[0m\n' "$1" >&2; }

[ -n "${DEVC_PIP_NO_UV:-}" ] && real_pip "$@"
command -v uv >/dev/null 2>&1 || real_pip "$@"

# The subcommand is the first argument that is not a flag.
sub=""
for arg in "$@"; do
    case "$arg" in
        -*) ;;
         *) sub="$arg"; break ;;
    esac
done
[ "$sub" = install ] || real_pip "$@"

# Flags pip takes that uv does not. --user and --break-system-packages are
# both ways of getting around PEP 668, which having a venv already active
# makes unnecessary; dropping them is what the caller meant anyway.
args=()
for arg in "$@"; do
    case "$arg" in
        --ignore-cooldown)
            shift_out=1
            ;;
        --user|--break-system-packages|--no-warn-script-location)
            ;;
        *)
            args+=("$arg")
            ;;
    esac
done

if [ -n "${shift_out:-}" ]; then
    warn "--ignore-cooldown: installing without the release-age window."
    set -- "${args[@]}"
    real_pip "$@"
fi

uv pip "${args[@]}"
status=$?

# Exit 2 is clap's "I did not understand these arguments". Rather than leave
# the caller stuck on a flag uv has never heard of, fall back -- loudly, so
# the log shows this install skipped the window.
if [ "$status" -eq 2 ]; then
    warn "uv rejected those arguments; falling back to pip."
    warn "this install is NOT subject to UV_EXCLUDE_NEWER."
    real_pip "$@"
fi
exit "$status"
