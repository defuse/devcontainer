#!/bin/bash
#
# Runs at every container start, from devcontainer.json's postStartCommand.
#
# Two jobs: bring the egress firewall up unless this project opted out, and
# start the Claude state backup daemon.
#
# The opt-out is DEVC_FIREWALL=off in .devcontainer/.env, which `devc
# --internet` writes and compose passes in. It is read here rather than inside
# init-firewall.sh because that script runs under sudo, and sudo resets the
# environment on purpose -- so a variable an agent exports can never reach a
# root process. Deciding before the sudo call keeps that property intact: this
# reads a value compose set at container start, not one from any live shell.
#
set -uo pipefail

if [ "${DEVC_FIREWALL:-on}" = "off" ]; then
    echo "[devc] egress firewall disabled for this project (devc --internet);" \
         "network access is unrestricted"
else
    sudo /usr/local/bin/init-firewall.sh || true
fi

/usr/local/bin/devc-claude-backup.sh --start-daemon
