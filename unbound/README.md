# Unbound on Chainguard

[Unbound](https://nlnetlabs.nl/projects/unbound/) compiled from source on
Chainguard's
[wolfi-base](https://images.chainguard.dev/directory/image/wolfi-base/overview)
and shipped on
[glibc-dynamic](https://images.chainguard.dev/directory/image/glibc-dynamic/overview).
It replaces [madnuttah/unbound](https://github.com/madnuttah/unbound-docker),
which is built on Alpine: paths, port, default configuration and environment
variables are the same.

```yaml
services:
  unbound:
    image: ghcr.io/tastyfrankfurt/unbound:latest
    ports:
      - "5335:5335/tcp"
      - "5335:5335/udp"
    restart: unless-stopped
```

To change the configuration, mount your own file at
`/usr/local/unbound/unbound.conf`. The folders `conf.d`, `zones.d`, `certs.d`
and `log.d` next to it are there for files that it includes.

| Variable | Default | Purpose |
| --- | --- | --- |
| `UNBOUND_UID`, `UNBOUND_GID` | `1000` | User and group that Unbound runs as |
| `DISABLE_SET_PERMS` | `false` | `true` skips the user change and runs as the container's user |
| `HEALTHCHECK_PORT` | `5335` | Port that the health check looks for |
| `EXTENDED_HEALTHCHECK` | `false` | `true` also resolves a name |
| `EXTENDED_HEALTHCHECK_DOMAIN` | `nlnetlabs.nl` | The name to resolve |
| `ENABLE_STATS` | `false` | `true` writes statistics to `log.d`, which needs `remote-control` enabled |

## Debug image

Every tag also exists with `-debug` at the end, such as `latest-debug`. It is
the same Unbound with `dig`, `delv`, `host`, `nslookup`, `tcpdump`, `strace`,
`ss`, `ip`, `openssl`, `curl`, `ps`, `bash` and `apk` added. Change the tag in
your setup, then:

```sh
docker exec -it unbound dig -p 5335 +dnssec example.com @127.0.0.1
docker exec -it unbound tcpdump -ni any port 53 or port 5335
```

To look into a running container of the normal image without replacing it, start
the debug image in its network:

```sh
docker run --rm -it --network container:unbound --entrypoint bash \
  ghcr.io/tastyfrankfurt/unbound:latest-debug
```

The normal image has `drill`, `unbound-host` and a busybox shell.

## Differences from madnuttah/unbound

- **Platforms:** `linux/amd64` and `linux/arm64` only, because Chainguard
  publishes no 32-bit packages.
- **Libraries:** OpenSSL and the other libraries are Chainguard's packages.
  OpenSSL is 4.0, where upstream compiles its own 3.6.
- **Health check:** built into the image, so Compose needs no `healthcheck`.
- **User:** the container also starts with `--user`, without any capabilities.
- **No QUIC variant:** DNS over QUIC is not compiled in.

The source is checked against a pinned SHA-256 and NLnet Labs' signature, and
the root hints and root zone against InterNIC's. The keys are in `keys/`.

## Releasing

Push a git tag made of the image name, the Unbound version and a build number:

```sh
git tag unbound/1.26.3-r0
git push origin unbound/1.26.3-r0
```

The workflow tests the image on both platforms and publishes:

| Tag | Moves |
| --- | --- |
| `1.26.3-r0` | never |
| `1.26.3` | to the newest build of that version |
| `latest` | to the newest release |

The debug image gets the same tags with `-debug` at the end.

Raise the build number to rebuild the same Unbound version, for example after a
base image update. For a new Unbound version, first update `UNBOUND_VERSION`
and `UNBOUND_SHA256` in the `Dockerfile`.

## Building locally

```sh
docker build -t unbound:test unbound
ONLINE=1 unbound/test.sh unbound:test

docker build --target debug -t unbound:debug unbound
DEBUG=1 ONLINE=1 unbound/test.sh unbound:debug
```

`LICENSE.madnuttah` covers the configuration and scripts taken from
madnuttah/unbound.
