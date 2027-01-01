#!/bin/sh
# Tests a built image: unbound/test.sh IMAGE DEBUG_IMAGE
# The debug image supplies the DNS client. To test it too, pass it as both.
# ONLINE=1 also resolves real names, which needs outbound DNS (port 53).

set -eu

image=$1
debug_image=$2
name="unbound-test-$$"
healthcheck=/usr/local/unbound/sbin/healthcheck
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
    for _ in $(seq 20); do
        if query localhost A | grep -q '127\.0\.0\.1'; then
            return
        fi
        sleep 1
    done
    fail "Unbound does not answer"
}

query() {
    docker run --rm --network "container:$name" --entrypoint drill "$debug_image" \
        -p 5335 "$@" @127.0.0.1 2>&1 || true
}

runs_as() {
    docker top "$name" -eo pid,uid,gid,comm | grep -qE "^ *[0-9]+ +$1 +$2 +unbound\$" || {
        docker top "$name" -eo pid,uid,gid,comm >&2
        fail "Unbound does not run as $1:$2"
    }
}

# owned_by UID GID: checks the owner of the files that Unbound updates.
owned_by() {
    docker cp "$name:/usr/local/unbound/iana.d" - | tar -tv --numeric-owner >"$conf/list"
    ! grep -v " $1/$2 " "$conf/list" || fail "iana.d does not belong to $1:$2"
}

# only_process NAME: Unbound replaces the startup program, and nothing stays
# behind, such as the processes of health checks.
only_process() {
    docker top "$name" -eo pid,stat,comm | tail -n +2 >"$conf/list"
    [ "$(awk '{print $3}' "$conf/list")" = "$1" ] || {
        cat "$conf/list" >&2
        fail "$1 is not the only process"
    }
}

# stops EXIT_CODE: Docker ends the container by force after 10 seconds.
stops() {
    before=$(date +%s)
    docker stop -t 10 "$name" >/dev/null
    [ $(($(date +%s) - before)) -lt 5 ] || fail "the container does not stop by itself"
    code=$(docker inspect -f '{{.State.ExitCode}}' "$name")
    [ "$code" = "$1" ] || fail "the container stopped with exit code $code, expected $1"
}

start "default settings"
runs_as 1000 1000
owned_by 1000 1000
docker exec "$name" "$healthcheck" || fail "healthcheck"
docker exec "$name" "$healthcheck.sh" >/dev/null || fail "healthcheck under its old name"
! docker exec -e HEALTHCHECK_PORT=5336 "$name" "$healthcheck" || fail "healthcheck passes for a closed port"
! docker exec -e EXTENDED_HEALTHCHECK=true -e EXTENDED_HEALTHCHECK_DOMAIN=missing.test \
    "$name" "$healthcheck" || fail "extended healthcheck passes for a missing name"
docker exec -e EXTENDED_HEALTHCHECK=true -e EXTENDED_HEALTHCHECK_DOMAIN=localhost \
    "$name" "$healthcheck" || fail "extended healthcheck"
docker exec "$name" unbound-checkconf || fail "default configuration"
version=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$image" | sed -n 's/^UNBOUND_VERSION=//p')
docker exec "$name" unbound -V | grep -qx "Version $version" || fail "version is not $version"

if [ "${ONLINE:-}" = 1 ]; then
    echo "== DNSSEC"
    query -D nlnetlabs.nl A | grep -q '^;; flags:.* ad' || fail "nlnetlabs.nl was not validated"
    query dnssec-failed.org A | grep -q 'rcode: SERVFAIL' || fail "a bogus answer was accepted"
    docker exec -e EXTENDED_HEALTHCHECK=true "$name" "$healthcheck" || fail "extended healthcheck online"
fi

if [ "$image" = "$debug_image" ]; then
    echo "== debug tools"
    docker exec "$name" dig -p 5335 +short localhost @127.0.0.1 | grep -qx '127\.0\.0\.1' || fail "dig"
    for command in "delv -v" "host -V" "nslookup -version" "tcpdump --version" "strace -V" \
        "ss -V" "ip -V" "openssl version" "curl --version" "ps --version" "bash --version" "apk --version"; do
        # shellcheck disable=SC2086 -- the command and its option
        docker exec "$name" $command >/dev/null 2>&1 || fail "$command"
    done
else
    echo "== no shell or package manager"
    docker export "$name" | tar -t >"$conf/list"
    grep -q '^usr/local/unbound/' "$conf/list" || fail "cannot list the files"
    ! grep -E '(^|/)(sh|ash|bash|busybox|apk)$' "$conf/list" || fail "the image should not have these"
fi

start "--user, no capabilities" --user 1000:1000 --cap-drop ALL --security-opt no-new-privileges
runs_as 1000 1000

start "DISABLE_SET_PERMS" -e DISABLE_SET_PERMS=true -e UNBOUND_UID=1234
runs_as 0 0

start "read-only filesystem" --read-only
runs_as 1000 1000

# The name _unbound has to follow the changed ids for this to start.
mkdir "$conf/conf.d"
cat >"$conf/unbound.conf" <<'CONF'
server:
    interface: 0.0.0.0@5335
    access-control: 0.0.0.0/0 allow
    username: "_unbound"
    chroot: ""
    use-syslog: no
    module-config: "cachedb validator iterator"
include-toplevel: "/usr/local/unbound/conf.d/*.conf"
CONF
cat >"$conf/conf.d/test.conf" <<'CONF'
server:
    local-data: "custom.test. A 192.0.2.1"
remote-control:
    control-enable: yes
    control-interface: /usr/local/unbound/unbound.d/control.sock
CONF
chmod 755 "$conf" "$conf/conf.d"
chmod 644 "$conf/unbound.conf" "$conf/conf.d/test.conf"
start "UNBOUND_UID, UNBOUND_GID and mounted configuration" \
    -e UNBOUND_UID=1234 -e UNBOUND_GID=2345 \
    -v "$conf/unbound.conf:/usr/local/unbound/unbound.conf:ro" \
    -v "$conf/conf.d:/usr/local/unbound/conf.d:ro"
runs_as 1234 2345
owned_by 1234 2345
query custom.test A | grep -q '192\.0\.2\.1' || fail "mounted configuration was not used"
docker exec -e ENABLE_STATS=true "$name" "$healthcheck" || fail "healthcheck with statistics"
docker cp "$name:/usr/local/unbound/log.d/unbound-stats.log" - | tar -xO |
    grep -q '^total\.num\.queries=[0-9]*,' || fail "statistics"

only_process unbound

echo "== stop"
stops 0

echo "== stop during the update of the root key"
# The update waits for data from this pipe, which never comes.
mkfifo -m 666 "$conf/root.key"
docker rm -f "$name" >/dev/null
docker run -d --name "$name" -v "$conf/root.key:/usr/local/unbound/iana.d/root.key" "$image" >/dev/null
for _ in $(seq 20); do
    docker top "$name" -eo pid,comm | grep -q unbound-anchor && break
    sleep 0.5
done
docker top "$name" -eo pid,comm | grep -q unbound-anchor || fail "the update does not wait"
stops 143

echo "== invalid UNBOUND_UID"
if docker run --rm -e UNBOUND_UID=root "$image"; then
    fail "an invalid UNBOUND_UID was accepted"
fi

echo "All tests passed"
