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
the same Unbound with a shell, `dig`, `drill`, `delv`, `host`, `nslookup`, `tcpdump`, `strace`,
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

The normal image has no shell, package manager or DNS client, so
`docker exec -it unbound sh` works only in the debug image.

## Differences from madnuttah/unbound

- **Platforms:** `linux/amd64` and `linux/arm64` only, because Chainguard
  publishes no 32-bit packages.
- **Libraries:** OpenSSL and the other libraries are Chainguard's packages.
  OpenSSL is 4.0, where upstream compiles its own 3.6.
- **One process:** the startup program turns into Unbound, which is then process
  1 and the only process. Upstream keeps `tini` running as root.
- **No shell:** two small Rust programs in `start/` replace the startup and
  health check scripts. They read the same variables and configuration.
- **Health check:** built into the image, so Compose needs no `healthcheck`. If
  your Compose file has madnuttah's, remove it. Written as plain text it needs a
  shell, and the container would be reported as unhealthy. This form also works:
  `test: ["CMD", "/usr/local/unbound/sbin/healthcheck"]`.
- **User:** the container also starts with `--user`, without any capabilities.
- **No QUIC variant:** DNS over QUIC is not compiled in.

The source is checked against a pinned SHA-256 and NLnet Labs' signature, and
the root hints and root zone against InterNIC's. The keys are in `keys/`.

## Releasing

1. Change the `Dockerfile`. For a new Unbound version, update
   `UNBOUND_VERSION` and `UNBOUND_SHA256`, and set `BUILD_NUMBER` to 0. To
   release the same version again, for example after a base image update,
   raise `BUILD_NUMBER`.
2. To write the release notes yourself, put them in
   `.github/release-notes/unbound/<version>-r<build number>.md`. Otherwise GitHub
   writes them from the merged pull requests.
3. Merge to `main`.

Nothing is published if that version and build number already have a git tag.
Otherwise the workflow tests the image on both platforms, creates the tag,
such as `unbound/1.26.3-r0`, with a [GitHub
release](https://github.com/tastyfrankfurt/uhole/releases), and publishes:

| Tag | Moves |
| --- | --- |
| `1.26.3-r0` | never |
| `1.26.3` | to the newest build of that version |
| `latest` | to the newest release |

The debug image gets the same tags with `-debug` at the end.

## Building locally

```sh
docker build -t unbound:test unbound
docker build --target debug -t unbound:debug unbound
ONLINE=1 unbound/test.sh unbound:test unbound:debug
ONLINE=1 unbound/test.sh unbound:debug unbound:debug
```

The programs in `start/` follow the Rust rules of
[log-sentry](https://github.com/tastyfrankfurt/log-sentry): no `unsafe`, no
`unwrap`, `expect` or `panic!` outside tests, and no silenced lints. Their
only dependency is `signal-hook`, because the standard library can't handle
signals. To check them:

```sh
cd unbound/start
cargo fmt --check
cargo clippy --all-targets --locked -- -D warnings
cargo test --locked
cargo audit
cargo deny check
```

`LICENSE.madnuttah` covers the default configuration, which comes from
madnuttah/unbound.
