#!/usr/bin/env bash
# Sets the example up as README.md describes, on a bridge network, and checks
# that the logs arrive in OpenObserve. Needs Docker, sudo, jq and curl.
# Usage: docs/vector/test/run.sh
set -uo pipefail

source=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
cp "$source"/{compose.yaml,vector.yaml,unbound-logging.conf,.env.example} "$work"
cp -r "$source/test" "$work"
cd "$work" || exit 1

failures=0
compose() { docker compose -f compose.yaml -f test/compose.bridge.yaml "$@"; }
cleanup() {
    compose down --timeout 5 >/dev/null 2>&1
    sudo rm -rf "$work"
}
trap cleanup EXIT

# check <description> <command...>: passes if the command succeeds
check() {
    local description=$1 output
    shift
    if output=$("$@" 2>&1); then
        echo "ok      $description"
    else
        echo "FAILED  $description"
        printf '%s\n' "$output" | tail -n 20 | sed 's/^/          /'
        failures=$((failures + 1))
    fi
}

# retry <seconds> <command...>: repeats the command until it succeeds
retry() {
    local end=$((SECONDS + $1))
    shift
    until "$@"; do
        [ "$SECONDS" -lt "$end" ] || return 1
        sleep 3
    done
}

set_env() { sed -i "s|^$1=.*|$1=$2|" .env; }
ask() { docker exec pihole dig +tries=1 +time=10 "$@" @127.0.0.1; }

# search <stream> <condition>: prints the matching events in OpenObserve
search() {
    local now
    now=$(date +%s)
    jq -n --arg sql "SELECT * FROM \"$1\" WHERE $2" --argjson now "$now" \
        '{query: {sql: $sql, start_time: (($now - 3600) * 1000000), end_time: (($now + 60) * 1000000), from: 0, size: 100}}' |
        curl -fsS -u "$ADMIN_EMAIL:$ADMIN_PASSWORD" -H 'Content-Type: application/json' \
            --data @- "http://$OPENOBSERVE_IP:5080/api/default/_search"
}
found() { search "$1" "$2" 2>/dev/null | jq -e '.hits | length > 0' >/dev/null; }
arrives() {
    retry 60 found "$1" "$2" && return
    search "$1" "$2"
    return 1
}

echo "--- setup"
cp .env.example .env
# A different user for each container, and a password with the characters that
# the file says are allowed
set_env UNBOUND_UID 1501
set_env PIHOLE_UID 1502
set_env VECTOR_UID 1503
set_env LOG_GID 1600
# shellcheck disable=SC2016
set_env ADMIN_PASSWORD "'Test\$HOME#1-pass'"
set -a
# shellcheck disable=SC1091
. ./.env
set +a

sed 's|^#\(include-toplevel: .*/conf\.d/\)|\1|' "$source/../../unbound/unbound.conf" >unbound.conf
sudo install -d -o "$UNBOUND_UID" -g "$LOG_GID" -m 750 "$CONFIG_PATH/unbound/log.d"
sudo install -d -o "$VECTOR_UID" -g "$LOG_GID" -m 750 "$CONFIG_PATH/vector"

check "compose.yaml with macvlan is valid" docker compose config --quiet
compose pull --quiet || exit 1
compose up -d || exit 1

docker cp -q test/parsers.yaml vector:/tmp/parsers.yaml
check "the parsers give the expected fields" docker exec vector vector test /etc/vector/vector.yaml /tmp/parsers.yaml

# The first start downloads the blocklists, so wait for a name on them.
blocking() { [ "$(ask +short doubleclick.net 2>/dev/null)" = 0.0.0.0 ]; }
check "Pi-hole starts and blocks" retry 300 blocking
resolving() { ask +short example.com | grep -Eq '^[0-9.]+$'; }
check "Pi-hole resolves through Unbound" retry 60 resolving
check "OpenObserve starts" retry 60 curl -fsS "http://$OPENOBSERVE_IP:5080/healthz"

echo "--- live lines"
# Names with an alias, to get the "(CNAME)" lines
docker exec pihole pihole deny example.org github.com >/dev/null
docker exec pihole pihole --regex '^example\.net$' '^dyna\.wikimedia\.org$' >/dev/null
docker exec pihole pihole-FTL sqlite3 /etc/pihole/gravity.db \
    "INSERT OR IGNORE INTO gravity (domain, adlist_id) SELECT 'dualstack.python.map.fastly.net', MIN(id) FROM adlist;"
docker exec pihole pihole reloadlists >/dev/null
sleep 5
for name in example.org example.net www.github.com www.wikipedia.org www.python.org \
    mask.icloud.com does-not-exist.nlnetlabs.nl dnssec-failed.org; do
    ask "$name" >/dev/null
    # Only the second time does Pi-hole write "(CNAME)".
    ask "$name" >/dev/null
done
# Pi-hole checks DNSSEC itself and tells Unbound not to, so ask Unbound directly.
docker exec pihole dig +tries=1 +time=10 -p 5335 www.dnssec-failed.org "@$UNBOUND_IP" >/dev/null

check "query" arrives pihole "action = 'query' AND query = 'example.com' AND record_type = 'A' AND src_ip = '127.0.0.1'"
check "forwarded" arrives pihole "action = 'forwarded' AND upstream = '$UNBOUND_IP#5335'"
check "reply" arrives pihole "action = 'reply' AND query = 'example.com'"
check "name that doesn't exist" arrives pihole "action = 'nxdomain' AND query = 'does-not-exist.nlnetlabs.nl'"
check "blocked by a list" arrives pihole "block_type = 'gravity' AND query = 'doubleclick.net'"
check "blocked by an exact entry" arrives pihole "block_type = 'exact' AND query = 'example.org'"
check "blocked by a regex" arrives pihole "block_type = 'regex' AND query = 'example.net'"
check "alias of a name on a list" arrives pihole "block_type = 'gravity' AND query = 'www.python.org' AND cname = true"
check "alias of an exact entry" arrives pihole "block_type = 'exact' AND query = 'www.github.com' AND cname = true"
check "alias of a regex match" arrives pihole "block_type = 'regex' AND query = 'www.wikipedia.org' AND cname = true"
check "blocked name behind an alias" arrives pihole "action = 'cname_blocked' AND query = 'github.com'"
check "upstream error" arrives pihole "action = 'upstream_error'"
check "special domain" arrives pihole "block_type = 'special' AND query = 'mask.icloud.com'"
check "Unbound query" arrives unbound "log_type = 'query' AND query = 'example.com' AND src_ip = '$PIHOLE_IP'"
check "Unbound reply" arrives unbound "log_type = 'reply' AND query = 'example.com' AND rcode = 'NOERROR' AND resolve_s >= 0"
check "Unbound error" arrives unbound "log_type = 'error' AND query = 'www.dnssec-failed.org' AND rcode = 'SERVFAIL'"

echo "--- rotation"
inode() { sudo stat -c %i "$CONFIG_PATH/pihole/logs/pihole.log"; }
before=$(inode)
docker exec pihole logrotate -f /etc/logrotate.d/pihole
rotated() { [ "$(inode)" != "$before" ]; }
check "Pi-hole starts a new log file" rotated
ask after-rotation.example.com >/dev/null
check "lines after Pi-hole's rotation arrive" arrives pihole "action = 'query' AND query = 'after-rotation.example.com'"

echo "DIAG start"; sudo ls -lni "$CONFIG_PATH/unbound/log.d"
sudo apt-get install -y auditd >/dev/null 2>&1
sudo auditctl -w "$(realpath "$CONFIG_PATH")/unbound/log.d" -p wa -k gone; sudo auditctl -l
{ echo "$(realpath "$CONFIG_PATH")/unbound/log.d/unbound.log {"; echo "su 1501 1600"; echo "copytruncate"; echo "}"; } >bad.conf
sudo chown root:root bad.conf
sudo logrotate -v -f -s "$work/bad.state" bad.conf
echo "DIAG after bad su"; sudo ls -lni "$CONFIG_PATH/unbound/log.d"
sleep 5; echo "DIAG 5s later"; sudo ls -lni "$CONFIG_PATH/unbound/log.d"
sed -n '/^ *```logrotate/,/^ *```$/{//!p}' "$source/README.md" |
    sed "s|/path/to/data|$(realpath "$CONFIG_PATH")|" >"$work/logrotate.conf"
sudo chown root:root "$work/logrotate.conf"
check "the logrotate example works for unbound.log" sudo logrotate -f -s "$work/logrotate.state" "$work/logrotate.conf"
check "unbound.log was copied" sudo test -s "$CONFIG_PATH/unbound/log.d/unbound.log.1"
ask after-truncation.example.com >/dev/null
check "lines after Unbound's rotation arrive" arrives unbound "log_type = 'query' AND query = 'after-truncation.example.com'"

echo "DIAG end"; sudo ausearch -k gone -i 2>/dev/null | grep -E "type=(SYSCALL|PATH)" | cut -c1-330 | tail -40
echo "--- files"
sudo ls -lnR "$CONFIG_PATH/pihole/logs" "$CONFIG_PATH/unbound" "$CONFIG_PATH/vector" | head -60
echo "--- block lines in pihole.log"
sudo sh -c "cat '$CONFIG_PATH'/pihole/logs/pihole.log*" | grep -E 'blocked|denied|Private Relay|reply error' | sort -u -k 5 | head -40
echo "--- lines that the parsers dropped"
sudo sh -c "cat '$CONFIG_PATH'/vector/*_dropped_*.log" | jq -r .message |
    sed -E 's/^.*(dnsmasq|unbound)\[[0-9:]+\]:? /\1: /' | sort | uniq -c | sort -rn | head -40
echo "--- Vector"
docker logs vector 2>&1 | grep -E 'WARN|ERROR' | head -20
docker exec vector vector --version

compose ps --all
echo "$failures failed"
[ "$failures" -eq 0 ]
