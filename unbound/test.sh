#!/bin/sh
# Tests a built image: unbound/test.sh IMAGE
# DEBUG=1 also checks the tools of the debug image.
# ONLINE=1 also resolves real names, which needs outbound DNS (port 53).

set -eu

image=$1
name="unbound-test-$$"
conf=$(mktemp -d)
trap 'docker rm -f "$name" >/dev/null 2>&1; rm -rf "$conf"' EXIT

fail() {
    echo "FAIL: $1" >&2
    docker logs "$name" >&2 || true
    exit 1
}

# start DESCRIPTION [docker run options]: waits until Unbound answers.
start() {
    echo "== $1"
    shift
    docker rm -f "$name" >/dev/null 2>&1 || true
    docker run -d --name "$name" "$@" "$image" >/dev/null
    for _ in $(seq 30); do
        if query localhost A | grep -q '127\.0\.0\.1'; then
            return
        fi
        sleep 1
    done
    fail "no answer within 30 seconds"
}

query() {
    docker exec "$name" drill -p 5335 "$@" @127.0.0.1 2>&1 || true
}

runs_as() {
    actual=$(docker exec "$name" sh -c \
        'for p in /proc/[0-9]*; do [ "$(cat "$p/comm")" = unbound ] && stat -c %u:%g "$p"; done; true')
    [ "$actual" = "$1" ] || fail "Unbound runs as '$actual', expected $1"
}

start "default settings"
runs_as 1000:1000
docker exec "$name" /usr/local/unbound/sbin/healthcheck.sh || fail "healthcheck"
docker exec "$name" unbound-checkconf || fail "default configuration"
version=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$image" | sed -n 's/^UNBOUND_VERSION=//p')
docker exec "$name" unbound -V | grep -qx "Version $version" || fail "version is not $version"

if [ "${ONLINE:-}" = 1 ]; then
    echo "== DNSSEC"
    query -D nlnetlabs.nl A | grep -q '^;; flags:.* ad' || fail "nlnetlabs.nl was not validated"
    query dnssec-failed.org A | grep -q 'rcode: SERVFAIL' || fail "a bogus answer was accepted"
    docker exec -e EXTENDED_HEALTHCHECK=true "$name" /usr/local/unbound/sbin/healthcheck.sh || fail "extended healthcheck"
fi

if [ "${DEBUG:-}" = 1 ]; then
    echo "== debug tools"
    docker exec "$name" dig -p 5335 +short localhost @127.0.0.1 | grep -qx '127\.0\.0\.1' || fail "dig"
    for command in "delv -v" "host -V" "nslookup -version" "tcpdump --version" "strace -V" \
        "ss -V" "ip -V" "openssl version" "curl --version" "ps --version" "bash --version" "apk --version"; do
        # shellcheck disable=SC2086 -- the command and its option
        docker exec "$name" $command >/dev/null 2>&1 || fail "$command"
    done
fi

start "UNBOUND_UID and UNBOUND_GID" -e UNBOUND_UID=1234 -e UNBOUND_GID=2345
runs_as 1234:2345
docker exec "$name" su-exec 1234:2345 touch /usr/local/unbound/iana.d/root.key || fail "root.key is not writable"

start "--user, no capabilities" --user 1000:1000 --cap-drop ALL --security-opt no-new-privileges
runs_as 1000:1000

start "read-only filesystem" --read-only
runs_as 1000:1000

cat > "$conf/unbound.conf" <<'CONF'
server:
    interface: 0.0.0.0@5335
    access-control: 0.0.0.0/0 allow
    username: ""
    chroot: ""
    use-syslog: no
    module-config: "cachedb validator iterator"
    local-data: "custom.test. A 192.0.2.1"
CONF
chmod 755 "$conf"
chmod 644 "$conf/unbound.conf"
start "mounted configuration" -v "$conf/unbound.conf:/usr/local/unbound/unbound.conf:ro"
query custom.test A | grep -q '192\.0\.2\.1' || fail "mounted configuration was not used"

echo "All tests passed"
