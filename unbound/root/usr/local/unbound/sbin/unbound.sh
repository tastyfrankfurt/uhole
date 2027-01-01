#!/bin/sh

set -eu

unbound_root=/usr/local/unbound

echo "Unbound ${UNBOUND_VERSION:-unknown} on Chainguard, running as $(id -u):$(id -g)"

# Exits with 1 when it has updated the key, which is not an error. Without
# network, Unbound starts with the key that is already there.
"$unbound_root/unbound.d/sbin/unbound-anchor" -a "$unbound_root/iana.d/root.key" || true

exec "$unbound_root/unbound.d/sbin/unbound" -d -c "$unbound_root/unbound.conf"
