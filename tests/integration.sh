#!/usr/bin/env bash
#
# Integration tests for the devcontainer template.
#
# Drives the real Dev Containers CLI -- the same `up` invocation VS Code's
# "Reopen in Container" issues -- through the workflows that actually matter:
# create, reopen, clone, rename, and recovery from a lost volume.
#
# SAFETY
#
# This script creates containers, volumes and images. It must never touch
# anything it did not create, so:
#
#   * every resource it makes is named after a unique per-run tag
#   * it removes volumes only when the name carries an instance id this run
#     generated, and containers only by ids it recorded itself
#   * it never runs any form of `docker prune`, and never `docker rm $(...)`
#   * it snapshots every container, volume and image id before starting, and
#     fails loudly at the end if any of them disappeared
#
# Usage: tests/integration.sh [--keep]
#
set -uo pipefail

TEMPLATE_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=${DEVC_TEST_ROOT:-${TMPDIR:-/tmp}/devc-integration}
KEEP=0
[ "${1:-}" = "--keep" ] && KEEP=1

RUN_TAG="devcit$(tr -dc 'a-z0-9' </dev/urandom | head -c6)"
WORK="$TEST_ROOT/$RUN_TAG"
LOG="$WORK/cli.log"

PASS=0; FAIL=0; FAILED_NAMES=()
CREATED_CONTAINERS=(); CREATED_PROJECTS=(); INSTANCE_IDS=()

RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; BOLD=$'\033[1m'; OFF=$'\033[0m'

say()  { printf '%s\n' "$*"; }
head1() { printf '\n%s== %s ==%s\n' "$BOLD" "$*" "$OFF"; }
ok()   { PASS=$((PASS+1)); printf '  %sPASS%s %s\n' "$GREEN" "$OFF" "$1"; }
bad()  { FAIL=$((FAIL+1)); FAILED_NAMES+=("$1"); printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$3], got [$2]"; fi; }

# --------------------------------------------------------------------------
# Locate the CLI that "Reopen in Container" uses, and something to run it with.
#
# Deliberately never the `code` wrapper script: it strips ELECTRON_RUN_AS_NODE,
# so instead of running the CLI it opens a GUI window per invocation. Plain
# node cannot do that, so it is the first choice.
# --------------------------------------------------------------------------
CLI=${DEVC_CLI:-$(ls -d "$HOME"/.vscode/extensions/ms-vscode-remote.remote-containers-*/dist/spec-node/devContainersSpecCLI.js 2>/dev/null | sort -V | tail -1)}
[ -f "${CLI:-}" ] || { say "${RED}cannot find devContainersSpecCLI.js -- set DEVC_CLI${OFF}"; exit 1; }

RUNNER=()
pick_runner() {
    local cand
    if command -v node >/dev/null 2>&1 \
       && [ -n "$(timeout 60 node "$CLI" --version 2>/dev/null | tail -1)" ]; then
        RUNNER=(node); return 0
    fi
    for cand in ${DEVC_CODE_BIN:-} /opt/visual-studio-code/code /usr/share/code/code /usr/lib/code/code; do
        [ -x "$cand" ] || continue
        if [ -n "$(timeout 60 env ELECTRON_RUN_AS_NODE=1 "$cand" "$CLI" --version 2>/dev/null | tail -1)" ]; then
            RUNNER=(env ELECTRON_RUN_AS_NODE=1 "$cand"); return 0
        fi
    done
    return 1
}
pick_runner || { say "${RED}no usable runner for the CLI (tried node and the raw electron binary)${OFF}"; exit 1; }

command -v jq >/dev/null || { say "${RED}jq is required${OFF}"; exit 1; }
docker info >/dev/null 2>&1 || { say "${RED}docker is not available${OFF}"; exit 1; }

# --------------------------------------------------------------------------
# Safety snapshot.
# --------------------------------------------------------------------------
mkdir -p "$WORK"
docker ps -aq        | sort > "$WORK/before.containers"
docker volume ls -q  | sort > "$WORK/before.volumes"
docker images -q     | sort -u > "$WORK/before.images"
docker network ls -q | sort > "$WORK/before.networks"
say "${BOLD}devcontainer integration tests${OFF}"
say "run tag:   $RUN_TAG"
say "workdir:   $WORK"
say "protected: $(wc -l < "$WORK/before.containers") containers, $(wc -l < "$WORK/before.volumes") volumes, $(wc -l < "$WORK/before.images") images, $(wc -l < "$WORK/before.networks") networks"

# --------------------------------------------------------------------------
# Helpers.
# --------------------------------------------------------------------------

# Run `devcontainer up` exactly as the extension does. Echoes the result JSON.
dc_up() {
    local dir=$1 out
    out=$(timeout 1800 "${RUNNER[@]}" "$CLI" up \
              --workspace-folder "$dir" \
              --config "$dir/.devcontainer/devcontainer.json" 2>>"$LOG" \
          | tee -a "$LOG" | grep -o '{"outcome".*}' | tail -1)
    printf '%s' "$out"
}

# Sets UP_JSON, or gives up entirely. A CLI that returns nothing means every
# later `up` will do the same, so stop rather than repeat the damage.
UP_JSON=""
run_up() {
    UP_JSON=$(dc_up "$1")
    if [ -z "$UP_JSON" ]; then
        bad "devcontainer up returned no result for $(basename "$1")" "see $LOG"
        say "  ${RED}aborting: the CLI produced no result${OFF}"
        finish
    fi
}

remember() {
    local json=$1 cid pid iid dir=$2
    cid=$(printf '%s' "$json" | jq -r '.containerId // empty')
    pid=$(printf '%s' "$json" | jq -r '.composeProjectName // empty')
    [ -n "$cid" ] && CREATED_CONTAINERS+=("$cid")
    [ -n "$pid" ] && CREATED_PROJECTS+=("$pid")
    iid=$(sed -n 's/^DEVC_INSTANCE=//p' "$dir/.devcontainer/.env" 2>/dev/null | head -1)
    if [ -n "$iid" ]; then
        case " ${INSTANCE_IDS[*]:-} " in *" $iid "*) ;; *) INSTANCE_IDS+=("$iid") ;; esac
    fi
}

instance_of() { sed -n 's/^DEVC_INSTANCE=//p' "$1/.devcontainer/.env" 2>/dev/null | head -1; }

# Exec as the container user.
dexec() { docker exec -u node "$1" bash -lc "$2" 2>/dev/null; }

volume_exists() { docker volume inspect "$1" >/dev/null 2>&1; }

# --------------------------------------------------------------------------
# Teardown -- only ever our own resources.
# --------------------------------------------------------------------------
safe_rm_volume() {
    local v=$1 ours=0 id
    case "$v" in devc-*) ;; *) say "  ${RED}REFUSING${OFF} to remove volume '$v' (bad prefix)"; return 1 ;; esac
    for id in ${INSTANCE_IDS[*]:-}; do
        # An empty or short id would glob-match volumes belonging to someone
        # else, so demand a full-length one.
        [ "${#id}" -ge 8 ] || continue
        case "$v" in *"$id") ours=1 ;; esac
    done
    if [ "$ours" -ne 1 ]; then
        say "  ${RED}REFUSING${OFF} to remove volume '$v' (not from this run)"
        return 1
    fi
    local err
    if ! err=$(docker volume rm "$v" 2>&1); then
        say "  could not remove volume '$v': $err"
        return 1
    fi
}

# Drop containers *we created* that still reference $1, so the volume can be
# deleted. A stopped container counts: docker refuses to remove a volume any
# container still points at.
release_volume() {
    local vol=$1 c k ours
    for c in $(docker ps -aq --filter "volume=$vol" 2>/dev/null); do
        ours=0
        for k in ${CREATED_CONTAINERS[*]:-}; do
            case "$k" in "$c"*) ours=1 ;; esac
        done
        if [ "$ours" -eq 1 ]; then
            docker rm -f "$c" >/dev/null 2>&1
        else
            say "  ${YELLOW}note${OFF}: ${c:0:12} also uses $vol and is not ours -- leaving it"
        fi
    done
}

teardown() {
    [ "$KEEP" -eq 1 ] && { say "\n--keep given, leaving $WORK and its containers in place"; return; }
    head1 "Teardown"
    local c p v id
    for c in ${CREATED_CONTAINERS[*]:-}; do
        docker rm -f "$c" >/dev/null 2>&1 && say "  removed container ${c:0:12}"
    done
    # Any straggler from a project we created (e.g. a rebuild made a new one).
    for p in ${CREATED_PROJECTS[*]:-}; do
        case "$p" in
            "$RUN_TAG"*) ;;
            *) say "  ${YELLOW}skipping${OFF} project '$p' (not ours)"; continue ;;
        esac
        for c in $(docker ps -aq --filter "label=com.docker.compose.project=$p" 2>/dev/null); do
            docker rm -f "$c" >/dev/null 2>&1 && say "  removed container ${c:0:12} ($p)"
        done
    done
    for id in ${INSTANCE_IDS[*]:-}; do
        [ "${#id}" -ge 8 ] || continue
        for v in $(docker volume ls -q --filter "name=$id" 2>/dev/null); do
            safe_rm_volume "$v" && say "  removed volume $v"
        done
    done
    for img in $(docker images --format '{{.Repository}}:{{.Tag}}' | grep "^$RUN_TAG" 2>/dev/null); do
        docker rmi "$img" >/dev/null 2>&1 && say "  untagged image $img"
    done
    # Compose creates a bridge network per project and nothing else removes it.
    # Docker's default address pool holds about 30, so without this a handful of
    # runs exhausts it and every later `up` fails with "all predefined address
    # pools have been fully subnetted" -- a failure that looks nothing like its
    # cause. Name-prefixed and only when empty, so nothing outside this run goes.
    for net in $(docker network ls --format '{{.Name}}' | grep "^$RUN_TAG" 2>/dev/null); do
        [ "$(docker network inspect "$net" --format '{{len .Containers}}' 2>/dev/null)" = "0" ] || continue
        docker network rm "$net" >/dev/null 2>&1 && say "  removed network $net"
    done
    rm -rf "$WORK"
    say "  removed $WORK"
}

verify_nothing_lost() {
    head1 "Safety check"
    local lost_c lost_v lost_i lost_n
    lost_c=$(comm -23 "$WORK/before.containers" <(docker ps -aq | sort) 2>/dev/null | wc -l)
    lost_v=$(comm -23 "$WORK/before.volumes"    <(docker volume ls -q | sort) 2>/dev/null | wc -l)
    lost_i=$(comm -23 "$WORK/before.images"     <(docker images -q | sort -u) 2>/dev/null | wc -l)
    lost_n=$(comm -23 "$WORK/before.networks"   <(docker network ls -q | sort) 2>/dev/null | wc -l)
    check "no pre-existing container was removed" "$lost_c" "0"
    check "no pre-existing volume was removed"    "$lost_v" "0"
    check "no pre-existing image was removed"     "$lost_i" "0"
    check "no pre-existing network was removed"  "$lost_n" "0"
}

# Safety check must run while the snapshots still exist, i.e. before teardown
# deletes $WORK.
finish() {
    verify_nothing_lost
    teardown
    head1 "Summary"
    say "  passed: $PASS"
    if [ "$FAIL" -gt 0 ]; then
        say "  ${RED}failed: $FAIL${OFF}"
        for n in "${FAILED_NAMES[@]}"; do say "    - $n"; done
        exit 1
    fi
    say "  ${GREEN}all green${OFF}"
    exit 0
}
trap 'say "\n${RED}interrupted${OFF}"; verify_nothing_lost; teardown; exit 130' INT TERM

SENTINEL="TEST-OAUTH-TOKEN-DO-NOT-LEAK-$RUN_TAG"
MARKER='{"session":"'"$RUN_TAG"'"}'

###############################################################################
head1 "1. devc.sh produces a clean .devcontainer"
###############################################################################
PROJ="$WORK/${RUN_TAG}-main"
mkdir -p "$PROJ"
bash "$TEMPLATE_DIR/devc.sh" "$PROJ" >/dev/null 2>&1
check "devcontainer.json copied"      "$([ -f "$PROJ/.devcontainer/devcontainer.json" ] && echo y || echo n)" "y"
check "docker-compose.yml copied"     "$([ -f "$PROJ/.devcontainer/docker-compose.yml" ] && echo y || echo n)" "y"
check "init-instance-id.sh copied"    "$([ -f "$PROJ/.devcontainer/init-instance-id.sh" ] && echo y || echo n)" "y"
check "template .git not copied"      "$([ -e "$PROJ/.devcontainer/.git" ] && echo y || echo n)" "n"
check "devc.sh not copied"            "$([ -e "$PROJ/.devcontainer/devc.sh" ] && echo y || echo n)" "n"
check "tests/ not copied"             "$([ -e "$PROJ/.devcontainer/tests" ] && echo y || echo n)" "n"
check "no .env carried over"          "$([ -e "$PROJ/.devcontainer/.env" ] && echo y || echo n)" "n"

###############################################################################
head1 "1c. devc --internet opts the project out of the firewall"
###############################################################################
# The choice is sticky and lives in the gitignored .env, so it survives a
# template upgrade but never reaches a teammate who clones the repo.
NET="$WORK/${RUN_TAG}-net"
mkdir -p "$NET"
bash "$TEMPLATE_DIR/devc.sh" "$NET" >/dev/null 2>&1
check "default writes no opt-out"     "$(sed -n 's/^DEVC_FIREWALL=//p' "$NET/.devcontainer/.env" 2>/dev/null)" ""
bash "$TEMPLATE_DIR/devc.sh" --force --internet "$NET" >/dev/null 2>&1
check "--internet turns it off"       "$(sed -n 's/^DEVC_FIREWALL=//p' "$NET/.devcontainer/.env" 2>/dev/null)" "off"
bash "$TEMPLATE_DIR/devc.sh" --force "$NET" >/dev/null 2>&1
check "the choice survives --force"   "$(sed -n 's/^DEVC_FIREWALL=//p' "$NET/.devcontainer/.env" 2>/dev/null)" "off"
bash "$TEMPLATE_DIR/devc.sh" --force --firewall "$NET" >/dev/null 2>&1
check "--firewall turns it back on"   "$(sed -n 's/^DEVC_FIREWALL=//p' "$NET/.devcontainer/.env" 2>/dev/null)" "on"
# An instance id written earlier must not be lost when the flag is rewritten.
printf 'DEVC_INSTANCE=cafe12345678\n' >> "$NET/.devcontainer/.env"
bash "$TEMPLATE_DIR/devc.sh" --force --internet "$NET" >/dev/null 2>&1
check "rewriting the flag keeps .env" "$(sed -n 's/^DEVC_INSTANCE=//p' "$NET/.devcontainer/.env" 2>/dev/null)" "cafe12345678"
check "opposing flags are rejected"   "$(bash "$TEMPLATE_DIR/devc.sh" --internet --firewall "$NET" >/dev/null 2>&1; echo $?)" "2"
# .env is gitignored, which is what stops an unfirewalled setup being committed.
check ".env is gitignored"            "$(grep -c '^\.env$' "$NET/.devcontainer/.gitignore" 2>/dev/null)" "1"
rm -rf "$NET"

###############################################################################
head1 "1b. devc --force upgrades in place without destroying project state"
###############################################################################
# .env and the backup are the two things that cannot be regenerated: one names
# the project's volumes, the other is what restores them. An upgrade that threw
# away both would silently take the project's whole Claude history with it.
UPG="$WORK/${RUN_TAG}-upgrade"
mkdir -p "$UPG"
bash "$TEMPLATE_DIR/devc.sh" "$UPG" >/dev/null 2>&1
printf 'DEVC_INSTANCE=deadbeef1234\n' > "$UPG/.devcontainer/.env"
mkdir -p "$UPG/.devcontainer/claude-state-backup/projects/-workspace"
echo 'kept' > "$UPG/.devcontainer/claude-state-backup/projects/-workspace/s.jsonl"
echo 'hook' > "$UPG/.devcontainer/post-create.local.sh"
echo 'STALE' > "$UPG/.devcontainer/bashrc"
bash "$TEMPLATE_DIR/devc.sh" --force "$UPG" >/dev/null 2>&1
check "--force keeps the instance id"      "$(sed -n 's/^DEVC_INSTANCE=//p' "$UPG/.devcontainer/.env" 2>/dev/null)" "deadbeef1234"
check "--force keeps the state backup"     "$(cat "$UPG/.devcontainer/claude-state-backup/projects/-workspace/s.jsonl" 2>/dev/null)" "kept"
check "--force keeps post-create.local.sh" "$(cat "$UPG/.devcontainer/post-create.local.sh" 2>/dev/null)" "hook"
check "--force refreshes template files"   "$(grep -c STALE "$UPG/.devcontainer/bashrc" 2>/dev/null)" "0"
check "--force leaves no staging dirs"     "$(ls -A "$UPG" | grep -c 'devc-')" "0"
rm -rf "$UPG"

###############################################################################
head1 "2. First 'Reopen in Container' creates the container"
###############################################################################
say "  (building the image on first run, this takes a while)"
run_up "$PROJ"; J1=$UP_JSON; remember "$J1" "$PROJ"
C1=$(printf '%s' "$J1" | jq -r '.containerId // empty')
ID1=$(instance_of "$PROJ")
check "up succeeded"            "$(printf '%s' "$J1" | jq -r '.outcome // "none"')" "success"
check "container id returned"   "$([ -n "$C1" ] && echo y || echo n)" "y"
check "instance id generated"   "$([ -n "$ID1" ] && echo y || echo n)" "y"
check "claude volume named after instance" "$(volume_exists "devc-claude-$ID1" && echo y || echo n)" "y"
check "cargo volume named after instance"  "$(volume_exists "devc-cargo-registry-$ID1" && echo y || echo n)" "y"
check "remote user is node"     "$(printf '%s' "$J1" | jq -r '.remoteUser // "none"')" "node"

###############################################################################
head1 "3. The container is actually usable"
###############################################################################
if [ -n "$C1" ]; then
    check "login shell finds cargo"  "$(dexec "$C1" 'command -v cargo >/dev/null && echo y || echo n')" "y"
    check "login shell finds claude" "$(dexec "$C1" 'command -v claude >/dev/null && echo y || echo n')" "y"
    check "login shell finds uv"     "$(dexec "$C1" 'command -v uv >/dev/null && echo y || echo n')" "y"
    check "login shell finds ip (sbin)"      "$(dexec "$C1" 'command -v ip >/dev/null && echo y || echo n')" "y"
    check "login shell finds mysql client"   "$(dexec "$C1" 'command -v mysql >/dev/null && echo y || echo n')" "y"
    check "no setlocale warnings"    "$(docker exec -u node "$C1" bash -lc 'true' 2>&1 | grep -c setlocale)" "0"
    check "workspace is the project" "$(dexec "$C1" 'ls /workspace/.devcontainer/devcontainer.json >/dev/null && echo y || echo n')" "y"

    head1 "3b. Firewall"
    check "firewall marker present"  "$(dexec "$C1" '[ -e /run/devc-firewall-ok ] && echo y || echo n')" "y"
    check "non-allowlisted host blocked" "$(dexec "$C1" 'curl -s -o /dev/null --connect-timeout 8 https://example.com && echo reachable || echo blocked')" "blocked"
    check "allowlisted host reachable"   "$(dexec "$C1" 'curl -s -o /dev/null --connect-timeout 15 https://api.github.com && echo reachable || echo blocked')" "reachable"
    # Lean is not in the image; the allowlist is the whole feature, so prove
    # the host you would install it from is actually reachable.
    check "lean toolchain host reachable" "$(dexec "$C1" 'curl -s -o /dev/null --connect-timeout 15 https://releases.lean-lang.org && echo reachable || echo blocked')" "reachable"
    # arXiv, one check per host rather than per URL: /abs, /pdf, /html and
    # /e-print all live on arxiv.org, but the API is on its own host and
    # OAI-PMH 301s to a third, which is the one that fails silently if missed.
    check "arxiv reachable"              "$(dexec "$C1" 'curl -sL -o /dev/null --connect-timeout 15 https://arxiv.org/abs/1706.03762 && echo reachable || echo blocked')" "reachable"
    check "arxiv api reachable"          "$(dexec "$C1" 'curl -sL -o /dev/null --connect-timeout 15 "https://export.arxiv.org/api/query?search_query=all:electron&max_results=1" && echo reachable || echo blocked')" "reachable"
    check "arxiv oai-pmh reachable"      "$(dexec "$C1" 'curl -sL -o /dev/null --connect-timeout 15 "https://export.arxiv.org/oai2?verb=Identify" && echo reachable || echo blocked')" "reachable"
    # Claude Code updates itself from here. Blocked, and the container is stuck
    # on whatever version the image was built with, which is the whole problem
    # the native install was meant to solve.
    check "claude release host reachable" "$(dexec "$C1" 'curl -s -o /dev/null --connect-timeout 15 https://downloads.claude.ai/claude-code-releases/latest && echo reachable || echo blocked')" "reachable"
    check "codex release host reachable" "$(dexec "$C1" 'curl -s -o /dev/null --connect-timeout 15 https://releases.openai.com && echo reachable || echo blocked')" "reachable"
    check "openai api reachable"         "$(dexec "$C1" 'curl -s -o /dev/null --connect-timeout 15 https://api.openai.com && echo reachable || echo blocked')" "reachable"
    check "sudo rejects arguments"       "$(dexec "$C1" 'sudo -n /usr/local/bin/init-firewall.sh --off >/dev/null 2>&1 && echo allowed || echo denied')" "denied"
    # The container holds NET_ADMIN so the firewall can be built at start-up.
    # An agent running as node must not inherit it, or it could tear the
    # firewall back down without going through sudo at all.
    check "node holds no capabilities"   "$(dexec "$C1" 'capsh --print | grep -c "^Current: =$"')" "1"
    check "node cannot use iptables"     "$(dexec "$C1" 'iptables -L >/dev/null 2>&1 && echo yes || echo no')" "no"
    check "node is in no extra groups"   "$(dexec "$C1" 'id -Gn')" "node"
    # Everything sudo will run, and everything it reads, has to be root-owned:
    # node-writable content here would be a straight path to root.
    check "firewall script root-owned"   "$(dexec "$C1" 'stat -c "%U %a" /usr/local/bin/init-firewall.sh')" "root 755"
    check "allowlist read-only to node"  "$(dexec "$C1" 'stat -c "%U %a" /usr/local/share/devc/allowed-domains.txt')" "root 444"
    check "no shell warning banner"      "$(docker exec -u node "$C1" bash -ic 'true' 2>&1 | grep -c 'firewall is NOT active')" "0"
    # post-start.sh is what chooses. Run the opt-out branch here rather than
    # standing up a second container: it must say so and must not tear down a
    # firewall that is already up.
    check "post-start skips when off"   "$(docker exec -u node -e DEVC_FIREWALL=off "$C1" bash -lc '/usr/local/bin/devc-post-start.sh 2>&1 | grep -c unrestricted')" "1"
    check "skipping leaves rules alone" "$(dexec "$C1" 'curl -s -o /dev/null --connect-timeout 8 https://example.com && echo reachable || echo blocked')" "blocked"
    # A re-run starts under the previous run's DROP policies, since flushing
    # rules does not reset them. It used to lose GitHub's ranges that way and
    # still report success.
    check "re-run succeeds"              "$(dexec "$C1" 'sudo -n /usr/local/bin/init-firewall.sh >/dev/null 2>&1; echo $?')" "0"
    check "re-run keeps GitHub"          "$(dexec "$C1" 'curl -s -o /dev/null --connect-timeout 15 https://api.github.com && echo reachable || echo blocked')" "reachable"
    check "re-run keeps example.com out" "$(dexec "$C1" 'curl -s -o /dev/null --connect-timeout 8 https://example.com && echo reachable || echo blocked')" "blocked"
    # A run that fails part way must leave traffic blocked, not open. Feed it
    # an allowlist that cannot resolve; only root can, as sudo resets the
    # environment.
    docker exec -u root "$C1" sh -c 'echo nonexistent.invalid > /tmp/devc-bad-allowlist'
    check "failed run exits non-zero"    "$(docker exec -u root -e DEVC_DOMAINS_FILE=/tmp/devc-bad-allowlist "$C1" /usr/local/bin/init-firewall.sh >/dev/null 2>&1; echo $?)" "1"
    check "failed run leaves DROP"       "$(docker exec -u root "$C1" iptables -S OUTPUT 2>/dev/null | head -1)" "-P OUTPUT DROP"
    check "failed run blocks example.com" "$(dexec "$C1" 'curl -s -o /dev/null --connect-timeout 8 https://example.com && echo reachable || echo blocked')" "blocked"
    check "failed run has its banner"    "$(docker exec -u node "$C1" bash -ic 'true' 2>&1 | grep -c 'failed to start')" "1"
    check "re-run recovers"              "$(dexec "$C1" 'sudo -n /usr/local/bin/init-firewall.sh >/dev/null 2>&1 && [ -e /run/devc-firewall-ok ] && [ ! -e /run/devc-firewall-failed ] && echo y || echo n')" "y"
    check "GitHub back after recovery"   "$(dexec "$C1" 'curl -s -o /dev/null --connect-timeout 15 https://api.github.com && echo reachable || echo blocked')" "reachable"
    docker exec -u root "$C1" rm -f /tmp/devc-bad-allowlist
    # node can signal its own sudo, which passes the signal on. Killing a run
    # part way must also end blocked, and say so.
    check "killed run fails closed"      "$(dexec "$C1" 'sudo -n /usr/local/bin/init-firewall.sh >/dev/null 2>&1 & p=$!; sleep 1.5; kill -TERM $p; wait $p; sleep 3; [ -e /run/devc-firewall-failed ] && echo y || echo n')" "y"
    check "re-run after kill recovers"   "$(dexec "$C1" 'sudo -n /usr/local/bin/init-firewall.sh >/dev/null 2>&1 && [ -e /run/devc-firewall-ok ] && echo y || echo n')" "y"

    head1 "3c. Backup daemon"
    check "backup loop running" "$(dexec "$C1" 'pgrep -f "devc-claude-backup.sh --loop" >/dev/null && echo y || echo n')" "y"

    head1 "3d. Statusline"
    check "statusline installed"         "$(dexec "$C1" 'git -C ~/.claude rev-parse -q --verify HEAD >/dev/null && echo y || echo n')" "y"
    check "settings point at it"         "$(dexec "$C1" 'jq -r .statusLine.command ~/.claude/settings.json')" "~/.claude/statusline.sh"
    # Behind the firewall, so this also proves github.com is reachable for it.
    check "update-statusline works"      "$(dexec "$C1" 'update-statusline' | grep -c 'up to date')" "1"
    # The backup restores the scripts without .git. update-statusline has to
    # turn that back into a checkout rather than refuse to touch it.
    dexec "$C1" 'mv ~/.claude/.git /tmp/devc-statusline-git'
    check "reinstalls over a bare copy"  "$(dexec "$C1" 'update-statusline >/dev/null && git -C ~/.claude status --porcelain | wc -l')" "0"
    dexec "$C1" 'rm -rf /tmp/devc-statusline-git'

    head1 "3e. Agent CLIs: current, and configured"
    # Installed natively, not from npm: the npm route cannot self-update here,
    # because NPM_CONFIG_MIN_RELEASE_AGE pins updates to a two-week-old release
    # and NPM_CONFIG_IGNORE_SCRIPTS skips the postinstall that puts the real
    # binary in place, leaving a stub that only prints an error.
    check "claude is the native install" "$(dexec "$C1" 'command -v claude')" "/home/node/.local/bin/claude"
    check "claude not installed via npm" "$(dexec "$C1" '[ -e /usr/local/share/npm-global/lib/node_modules/@anthropic-ai/claude-code ] && echo y || echo n')" "n"
    check "claude binary runs"           "$(dexec "$C1" 'claude --version >/dev/null 2>&1 && echo y || echo n')" "y"
    # The updater writes a sibling version and re-points the launcher, so both
    # have to be node-owned or an update fails at the last step.
    check "version dir writable by node" "$(dexec "$C1" 'stat -c %U ~/.local/share/claude/versions')" "node"
    check "autoupdater not disabled"     "$(dexec "$C1" 'echo "${DISABLE_AUTOUPDATER:-unset}"')" "unset"
    # Codex, same story: standalone build so `codex update` works, rather than
    # the npm package whose update path is an error telling you to reinstall.
    check "codex is the native install"  "$(dexec "$C1" 'command -v codex')" "/home/node/.local/bin/codex"
    check "codex not installed via npm"  "$(dexec "$C1" '[ -e /usr/local/share/npm-global/lib/node_modules/@openai/codex ] && echo y || echo n')" "n"
    check "codex binary runs"            "$(dexec "$C1" 'codex --version >/dev/null 2>&1 && echo y || echo n')" "y"
    check "codex has an update command"  "$(dexec "$C1" 'codex update --help >/dev/null 2>&1 && echo y || echo n')" "y"
    # The greyed-out prompt suggestions run on the main model and read the whole
    # context to produce them, so on a big context they cost about as much as
    # the turn itself. post-create.sh turns them off.
    check "prompt suggestions off"       "$(dexec "$C1" 'jq -r ".promptSuggestionEnabled" ~/.claude/settings.json')" "false"

    head1 "3f. Supply-chain policy"
    # The whole point is that these are on by default, in a login shell, with
    # no per-project setup. If any of them reads empty the policy is off.
    check "npm release-age window set"   "$(dexec "$C1" 'npm config get min-release-age')" "14"
    check "npm ignore-scripts on"        "$(dexec "$C1" 'npm config get ignore-scripts')" "true"
    check "uv exclude-newer set"         "$(dexec "$C1" 'echo "$UV_EXCLUDE_NEWER"')" "14 days"

    # PEP 668: a venv is active, so plain pip needs no --break-system-packages.
    check "venv active in login shell"   "$(dexec "$C1" 'python -c "import sys; print(sys.prefix)"')" "/opt/venv"
    check "pip resolves to the venv"     "$(dexec "$C1" 'command -v pip')" "/opt/venv/bin/pip"
    check "pip is the uv wrapper"        "$(dexec "$C1" 'grep -q "^uv pip " /opt/venv/bin/pip && echo y || echo n')" "y"
    check "pip wrapper is root-owned"    "$(dexec "$C1" 'stat -c %U /opt/venv/bin/pip')" "root"
    # Pass-through subcommands must stay real pip, or inspecting the env breaks.
    check "pip list is real pip"         "$(dexec "$C1" 'pip list >/dev/null 2>&1 && echo y || echo n')" "y"

    # ignore-scripts must not touch npm run / npx, or ordinary work breaks.
    check "npm run unaffected by policy" "$(dexec "$C1" 'cd /tmp && rm -rf sc && mkdir sc && cd sc && npm init -y >/dev/null 2>&1 && node -e "const p=require(\"./package.json\");p.scripts={b:\"echo RAN\"};require(\"fs\").writeFileSync(\"package.json\",JSON.stringify(p))" && npm run b 2>/dev/null | tail -1')" "RAN"
fi

###############################################################################
head1 "4. Reopening keeps state"
###############################################################################
if [ -n "$C1" ]; then
    dexec "$C1" "mkdir -p ~/.claude/projects/-workspace && printf '%s' '$MARKER' > ~/.claude/projects/-workspace/session.jsonl && printf '%s' '$SENTINEL' > ~/.claude/.credentials.json" >/dev/null
    run_up "$PROJ"; J2=$UP_JSON; remember "$J2" "$PROJ"
    C2=$(printf '%s' "$J2" | jq -r '.containerId // empty')
    check "second up succeeded"      "$(printf '%s' "$J2" | jq -r '.outcome // "none"')" "success"
    check "same container reused"    "$C2" "$C1"
    check "instance id unchanged"    "$(instance_of "$PROJ")" "$ID1"
    check "session state survived"   "$(dexec "$C1" 'cat ~/.claude/projects/-workspace/session.jsonl 2>/dev/null')" "$MARKER"
fi

###############################################################################
head1 "5. Backup lands in the workspace without credentials"
###############################################################################
if [ -n "$C1" ]; then
    dexec "$C1" '/usr/local/bin/devc-claude-backup.sh' >/dev/null
    BK="$PROJ/.devcontainer/claude-state-backup"
    check "backup exists on the host"     "$([ -d "$BK" ] && echo y || echo n)" "y"
    check "session state is in the backup" "$([ -f "$BK/projects/-workspace/session.jsonl" ] && echo y || echo n)" "y"
    check "no credentials file in backup"  "$(find "$BK" -name '.credentials.json' 2>/dev/null | wc -l)" "0"
    check "token appears nowhere in the workspace" "$(grep -rl "$SENTINEL" "$PROJ" 2>/dev/null | wc -l)" "0"
    check "backup is gitignored" "$(cd "$PROJ" && git init -q . >/dev/null 2>&1; git -C "$PROJ" check-ignore -q .devcontainer/claude-state-backup && echo ignored || echo tracked)" "ignored"
    check ".env is gitignored"   "$(git -C "$PROJ" check-ignore -q .devcontainer/.env && echo ignored || echo tracked)" "ignored"
fi

###############################################################################
head1 "6. A clone gets its own container and its own state"
###############################################################################
CLONE="$WORK/${RUN_TAG}-clone"
(
    cd "$PROJ" || exit 1
    git init -q . >/dev/null 2>&1
    git add -A >/dev/null 2>&1
    git -c user.email=t@t -c user.name=t commit -qm "devcontainer" >/dev/null 2>&1
)
git clone -q "$PROJ" "$CLONE" >/dev/null 2>&1
check "clone has .devcontainer"          "$([ -f "$CLONE/.devcontainer/devcontainer.json" ] && echo y || echo n)" "y"
check "clone has no .env (gitignored)"   "$([ -e "$CLONE/.devcontainer/.env" ] && echo y || echo n)" "n"
check "clone has no backup (gitignored)" "$([ -e "$CLONE/.devcontainer/claude-state-backup" ] && echo y || echo n)" "n"

run_up "$CLONE"; JC=$UP_JSON; remember "$JC" "$CLONE"
CC=$(printf '%s' "$JC" | jq -r '.containerId // empty')
IDC=$(instance_of "$CLONE")
check "clone up succeeded"        "$(printf '%s' "$JC" | jq -r '.outcome // "none"')" "success"
check "clone got a new instance id" "$([ -n "$IDC" ] && [ "$IDC" != "$ID1" ] && echo y || echo n)" "y"
check "clone got a different container" "$([ -n "$CC" ] && [ "$CC" != "$C1" ] && echo y || echo n)" "y"
check "clone has its own claude volume" "$(volume_exists "devc-claude-$IDC" && echo y || echo n)" "y"
if [ -n "$CC" ]; then
    check "clone has no session state"  "$(dexec "$CC" '[ -f ~/.claude/projects/-workspace/session.jsonl ] && echo present || echo absent')" "absent"
    check "clone has no credentials"    "$(dexec "$CC" '[ -f ~/.claude/.credentials.json ] && echo present || echo absent')" "absent"
fi
check "original volume still intact"    "$(volume_exists "devc-claude-$ID1" && echo y || echo n)" "y"

###############################################################################
head1 "7. Renaming the project keeps its state"
###############################################################################
RENAMED="$WORK/${RUN_TAG}-renamed"
[ -n "$C1" ] && docker stop "$C1" >/dev/null 2>&1
mv "$PROJ" "$RENAMED"
run_up "$RENAMED"; JR=$UP_JSON; remember "$JR" "$RENAMED"
CR=$(printf '%s' "$JR" | jq -r '.containerId // empty')
check "up after rename succeeded"  "$(printf '%s' "$JR" | jq -r '.outcome // "none"')" "success"
check "instance id survived rename" "$(instance_of "$RENAMED")" "$ID1"
check "same claude volume reused"   "$(volume_exists "devc-claude-$ID1" && echo y || echo n)" "y"
if [ -n "$CR" ]; then
    check "session state survived rename" "$(dexec "$CR" 'cat ~/.claude/projects/-workspace/session.jsonl 2>/dev/null')" "$MARKER"
    check "credentials survived rename"   "$(dexec "$CR" 'cat ~/.claude/.credentials.json 2>/dev/null')" "$SENTINEL"
fi

###############################################################################
head1 "8. Losing the volume recovers from the workspace backup"
###############################################################################
if [ -n "$CR" ]; then
    dexec "$CR" '/usr/local/bin/devc-claude-backup.sh' >/dev/null
    # Both the current container and the stopped pre-rename one point at this
    # volume, and docker will not delete a volume any container references.
    release_volume "devc-claude-$ID1"
    if safe_rm_volume "devc-claude-$ID1"; then
        check "claude volume really gone" "$(volume_exists "devc-claude-$ID1" && echo y || echo n)" "n"
        run_up "$RENAMED"; JV=$UP_JSON; remember "$JV" "$RENAMED"
        CV=$(printf '%s' "$JV" | jq -r '.containerId // empty')
        check "up after volume loss succeeded" "$(printf '%s' "$JV" | jq -r '.outcome // "none"')" "success"
        if [ -n "$CV" ]; then
            check "session state restored from backup" "$(dexec "$CV" 'cat ~/.claude/projects/-workspace/session.jsonl 2>/dev/null')" "$MARKER"
            check "credentials NOT restored (by design)" "$(dexec "$CV" '[ -f ~/.claude/.credentials.json ] && echo present || echo absent')" "absent"
        fi
    else
        bad "could not remove the test volume for the recovery case"
    fi
fi

finish
