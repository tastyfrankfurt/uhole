#!/usr/bin/env bash
# Starts the given image and checks that Pi-hole works in it.
# Usage: pihole/test.sh <image>
# Set DEBUG=1 for the debug image.
set -uo pipefail

image=${1:?usage: $0 <image>}
default=pihole-test-default-$$
custom=pihole-test-custom-$$
secret=$(mktemp)
failures=0

cleanup() {
    docker rm -f "$default" "$custom" >/dev/null 2>&1
    rm -f "$secret"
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

# in_default/in_custom <script>: runs a script inside the container
in_default() { docker exec "$default" bash -o pipefail -c "$1"; }
in_custom() { docker exec "$custom" bash -o pipefail -c "$1"; }

# logged <container> <text>
logged() { docker logs "$1" 2>&1 | grep -F -- "$2" >/dev/null; }

wait_healthy() {
    for _ in $(seq 90); do
        [ "$(docker inspect -f '{{.State.Running}}' "$1")" = true ] || break
        # "Version info" is printed once startup has finished
        logged "$1" "Version info" && docker exec "$1" dig +short +retry=0 @127.0.0.1 pi.hole >/dev/null && return 0
        sleep 2
    done
    echo "$1 did not start:"
    docker logs "$1" 2>&1 | tail -n 60
    exit 1
}

printf 'test-password' >"$secret"
chmod 644 "$secret"

docker run -d --name "$default" "$image" >/dev/null || exit 1
docker run -d --name "$custom" \
    --cap-add NET_ADMIN \
    -e TZ=Europe/Berlin \
    -e PIHOLE_UID=456 -e PIHOLE_GID=457 \
    -e FTLCONF_webserver_port=8080 \
    -e "FTLCONF_dns_upstreams=1.1.1.1;9.9.9.9" \
    -e ADDITIONAL_PACKAGES=nano \
    -e WEBPASSWORD_FILE=pihole_password \
    -v "$secret:/run/secrets/pihole_password:ro" \
    "$image" >/dev/null || exit 1
wait_healthy "$default"
wait_healthy "$custom"

echo "$image: $(docker exec "$default" grep -c ^P: /usr/lib/apk/db/installed) packages, $(docker exec "$default" du -sxm / 2>/dev/null | cut -f1) MB unpacked"

echo "Largest packages (MB):"
docker exec "$default" awk -F: '$1 == "P" { name = $2 } $1 == "I" { printf "%6.1f %s\n", $2 / 1048576, name }' \
    /usr/lib/apk/db/installed | sort -rn | head -n 25
docker exec "$default" bash -c 'find / -xdev -type f -size +1000k -printf "%s %p\n" 2>/dev/null || find / -xdev -type f -size +1000k -exec ls -l {} +' | sort -k5 -rn | head -40

echo "--- default settings"
check "resolves a normal domain" in_default 'dig +short @127.0.0.1 example.com | grep -E "^[0-9.]+$"'
check "blocks a domain from the default blocklist" in_default '[ "$(dig +short @127.0.0.1 doubleclick.net)" = 0.0.0.0 ]'
check "serves the web interface" in_default 'curl -fsSL http://localhost/admin/ | grep -i "pi-hole"'
check "assigns a random web password" logged "$default" "assigning random password"
check "FTL runs as the pihole user" in_default '[ "$(stat -c %U "/proc/$(pidof pihole-FTL)")" = pihole ]'
check "FTL has its network capabilities" in_default 'getcap /usr/bin/pihole-FTL | grep cap_net_raw'
check "FTL binary passes its own checksum" in_default 'pihole-FTL verify'
check "scheduler is running" in_default 'pidof supercronic'
check "logrotate configuration is valid" in_default 'logrotate -d /etc/logrotate.d/pihole'
check "scheduled blocklist update works" in_default 'cmd=$(grep updateGravity /crontab.txt | sed -E "s/^([^ ]+ +){5}//"); sh -c "$cmd" && grep -i "done" /var/log/pihole/pihole_updateGravity.log'
check "version check finds the installed versions" in_default 'pihole updatechecker && . /etc/pihole/versions && [[ $CORE_VERSION == v* && $WEB_VERSION == v* && $FTL_VERSION == v* ]]'
check "version file belongs to the pihole user" in_default '[ "$(stat -c "%a %U" /etc/pihole/versions)" = "644 pihole" ]'
check "pihole deny blocks a domain" in_default 'pihole deny example.org && sleep 3 && [ "$(dig +short @127.0.0.1 example.org)" = 0.0.0.0 ]'
check "health check passes" in_default 'dig -p $(pihole-FTL --config dns.port) +short +norecurse +retry=0 @127.0.0.1 pi.hole'

# Exercises the other commands, and fails if one of them needs a missing tool.
check "pihole commands find all their tools" in_default '
    for args in "-v" "status" "disable" "enable" "query doubleclick.net" "allow example.net" \
        "reloaddns" "reloadlists" "setpassword test" "debug" "logrotate"; do
        case "$args" in
            debug) pihole debug </dev/null ;; # without an answer it uploads nothing
            logrotate) logrotate -f /etc/logrotate.d/pihole ;;
            *) pihole $args ;;
        esac
    done >/tmp/commands.log 2>&1
    ! grep -iE "command not found|: not found|unrecognized option|invalid option" /tmp/commands.log'
check "no missing tools at startup" bash -c "! docker logs $default 2>&1 | grep -iE 'command not found|: not found|unrecognized option|invalid option'"

echo DIAG; in_default 'head -c 1500 /tmp/commands.log; grep -niE "lscpu|not found|no such|tricorder|locale" /tmp/commands.log | head -40; wc /tmp/commands.log; tail -50 /tmp/commands.log'; echo ENDDIAG
echo "--- custom settings"
check "PIHOLE_UID and PIHOLE_GID are applied" in_custom '[ "$(id -u pihole):$(id -g pihole)" = 456:457 ]'
check "FTLCONF_ variables are applied" in_custom 'pihole-FTL --config -q dns.upstreams | grep 9.9.9.9'
check "web interface moves to the chosen port" in_custom 'curl -fsSL http://localhost:8080/admin/'
if [ -n "${DEBUG:-}" ]; then
    check "ADDITIONAL_PACKAGES are installed" in_custom 'command -v nano'
    check "debug tools are present" in_custom 'command -v apk addr2line openssl strace tcpdump && strace -V && tcpdump --version'
else
    check "ADDITIONAL_PACKAGES says to use the debug image" logged "$custom" "ADDITIONAL_PACKAGES is ignored"
    check "package manager is absent" in_custom '! command -v apk'
    check "package database is kept for scanners" in_custom 'grep -q "^P:git$" /usr/lib/apk/db/installed'
fi
check "TZ is applied" in_custom 'date +%Z | grep -E "^CES?T$"'
check "web password is read from a secret" in_custom 'curl -fsS -d "{\"password\":\"test-password\"}" http://localhost:8080/api/auth | jq -e .session.valid'

echo "--- shutdown"
check "stops within the default timeout" docker stop "$default"
check "FTL exits cleanly" logged "$default" "pihole-FTL exited with status 0"

if [ "$failures" -gt 0 ]; then
    echo "$failures checks failed. Log of the default container:"
    docker logs "$default" 2>&1 | tail -n 80
    exit 1
fi
echo "All checks passed."
