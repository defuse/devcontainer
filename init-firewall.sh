#!/bin/bash
#
# Default-DROP egress firewall for the devcontainer.
#
# Runs as root from postStartCommand. The container user may re-run it via a
# no-argument sudo rule, which can only ever reapply this exact policy -- there
# is deliberately no helper for adding hosts at runtime, because the agent
# could call it too. Widen the allowlist by editing allowed-domains.txt and
# rebuilding.
#
set -euo pipefail
IFS=$'\n\t'

DOMAINS_FILE=${DEVC_DOMAINS_FILE:-/usr/local/share/devc/allowed-domains.txt}
MARKER=/run/devc-firewall-ok

warn() { echo "WARNING: $*" >&2; }
die()  { echo "ERROR: $*" >&2; exit 1; }

# The marker is what the shell prompt checks. Clear it up front so a failure
# part way through can never leave a stale "firewall is up" claim behind.
rm -f "$MARKER"

[ "$(id -u)" -eq 0 ] || die "must run as root (expected: sudo $0)"
[ -r "$DOMAINS_FILE" ] || die "allowlist not readable: $DOMAINS_FILE"

if ! iptables -L -n >/dev/null 2>&1; then
    die "iptables is unavailable. The container needs --cap-add=NET_ADMIN --cap-add=NET_RAW; see runArgs in devcontainer.json."
fi

# 1. Capture Docker's embedded-DNS NAT rules before flushing, or name
#    resolution dies with the rest of the table.
DOCKER_DNS_RULES=$(iptables-save -t nat | grep "127\.0\.0\.11" || true)

iptables -F
iptables -X
iptables -t nat -F
iptables -t nat -X
iptables -t mangle -F
iptables -t mangle -X
ipset destroy allowed-domains 2>/dev/null || true

if [ -n "$DOCKER_DNS_RULES" ]; then
    echo "Restoring Docker DNS rules..."
    iptables -t nat -N DOCKER_OUTPUT 2>/dev/null || true
    iptables -t nat -N DOCKER_POSTROUTING 2>/dev/null || true
    echo "$DOCKER_DNS_RULES" | xargs -L 1 iptables -t nat
else
    echo "No Docker DNS rules to restore"
fi

# DNS, SSH and loopback have to work before the default policy flips to DROP.
iptables -A OUTPUT -p udp --dport 53 -j ACCEPT
iptables -A INPUT -p udp --sport 53 -j ACCEPT
iptables -A OUTPUT -p tcp --dport 53 -j ACCEPT
iptables -A INPUT -p tcp --sport 53 -m state --state ESTABLISHED -j ACCEPT
iptables -A OUTPUT -p tcp --dport 22 -j ACCEPT
iptables -A INPUT -p tcp --sport 22 -m state --state ESTABLISHED -j ACCEPT
iptables -A INPUT -i lo -j ACCEPT
iptables -A OUTPUT -o lo -j ACCEPT

ipset create allowed-domains hash:net

# ---------------------------------------------------------------------------
# GitHub publishes its ranges; use them instead of resolving github.com, whose
# A records are a small rotating subset.
# ---------------------------------------------------------------------------
echo "Fetching GitHub IP ranges..."
gh_ranges=$(curl -s --connect-timeout 10 https://api.github.com/meta || true)
if [ -n "$gh_ranges" ] && echo "$gh_ranges" | jq -e '.web and .api and .git' >/dev/null 2>&1; then
    while read -r cidr; do
        if [[ ! "$cidr" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}/[0-9]{1,2}$ ]]; then
            continue
        fi
        ipset add allowed-domains "$cidr" 2>/dev/null || true
    done < <(echo "$gh_ranges" | jq -r '(.web + .api + .git)[]' | aggregate -q)
    echo "Added GitHub ranges"
else
    warn "could not fetch GitHub IP ranges; git operations against GitHub may fail"
fi

# ---------------------------------------------------------------------------
# Resolve the allowlist. A single unresolvable host is a warning, not a fatal
# error -- one flaky lookup should not stop the container from coming up.
# ---------------------------------------------------------------------------
resolved_any=0
while read -r domain; do
    domain=${domain%%#*}
    domain=$(echo "$domain" | tr -d '[:space:]')
    [ -n "$domain" ] || continue

    ips=$(dig +noall +answer +time=3 +tries=2 A "$domain" | awk '$4 == "A" {print $5}')
    if [ -z "$ips" ]; then
        warn "failed to resolve $domain"
        continue
    fi
    while read -r ip; do
        [[ "$ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || continue
        ipset add allowed-domains "$ip" 2>/dev/null || true
        resolved_any=1
    done < <(echo "$ips")
done < "$DOMAINS_FILE"

[ "$resolved_any" -eq 1 ] || die "no allowlisted domain resolved; refusing to bring up a firewall that blocks everything"

# Reaching the host (and its docker subnet) keeps port forwarding and locally
# served dev servers working.
HOST_IP=$(ip route | grep default | cut -d" " -f3 || true)
if [ -n "$HOST_IP" ]; then
    HOST_NETWORK=$(echo "$HOST_IP" | sed "s/\.[0-9]*$/.0\/24/")
    echo "Host network detected as: $HOST_NETWORK"
    iptables -A INPUT -s "$HOST_NETWORK" -j ACCEPT
    iptables -A OUTPUT -d "$HOST_NETWORK" -j ACCEPT
else
    warn "could not detect host network; port forwarding may not work"
fi

iptables -P INPUT DROP
iptables -P FORWARD DROP
iptables -P OUTPUT DROP

iptables -A INPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m set --match-set allowed-domains dst -j ACCEPT
iptables -A OUTPUT -j REJECT --reject-with icmp-admin-prohibited

# IPv4-only rules leak completely if the container has IPv6. Docker usually
# does not, but close it anyway rather than depend on that.
if command -v ip6tables >/dev/null 2>&1 && ip6tables -L -n >/dev/null 2>&1; then
    ip6tables -F || true
    ip6tables -A INPUT -i lo -j ACCEPT || true
    ip6tables -A OUTPUT -o lo -j ACCEPT || true
    ip6tables -P INPUT DROP || true
    ip6tables -P FORWARD DROP || true
    ip6tables -P OUTPUT DROP || true
    echo "IPv6 egress blocked"
fi

echo "Firewall configuration complete. Verifying..."

if curl --connect-timeout 5 -s https://example.com >/dev/null 2>&1; then
    die "verification failed - https://example.com is still reachable"
fi
echo "  blocked: https://example.com (expected)"

if ! curl --connect-timeout 5 -s https://api.github.com/zen >/dev/null 2>&1; then
    warn "https://api.github.com is not reachable; GitHub access will not work"
else
    echo "  allowed: https://api.github.com (expected)"
fi

touch "$MARKER"
echo "Firewall active."
