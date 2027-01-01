# Pi-hole on Chainguard

[Pi-hole](https://pi-hole.net) built on Chainguard's
[wolfi-base](https://images.chainguard.dev/directory/image/wolfi-base/overview)
instead of Alpine. It uses the startup scripts from
[pi-hole/docker-pi-hole](https://github.com/pi-hole/docker-pi-hole), so the
environment variables, volumes and ports in the
[Pi-hole Docker documentation](https://docs.pi-hole.net/docker/) apply here too.

```yaml
services:
  pihole:
    image: ghcr.io/tastyfrankfurt/pihole:latest
    ports:
      - "53:53/tcp"
      - "53:53/udp"
      - "80:80/tcp"
      - "443:443/tcp"
    environment:
      TZ: Europe/London
      FTLCONF_webserver_api_password: change-me
      FTLCONF_dns_listeningMode: ALL
    volumes:
      - ./etc-pihole:/etc/pihole
    # Only needed if Pi-hole is your DHCP server
    # cap_add: [NET_ADMIN]
    restart: unless-stopped
```

## Differences from pihole/pihole

- **Platforms:** `linux/amd64` and `linux/arm64` only, because Chainguard
  publishes no 32-bit or RISC-V packages. 32-bit Raspberry Pi systems need the
  upstream image.
- **Scheduled jobs:** these run under
  [supercronic](https://github.com/aptible/supercronic), because Chainguard's
  busybox has no `crond`. The jobs and their times are the same, but there is no
  `crontab` command. `chainguard.patch` holds all changes to
  the upstream scripts.
- **No package manager:** the image contains only what Pi-hole uses, so
  `ADDITIONAL_PACKAGES` works only in the debug image. Package names there are
  Chainguard's, which can differ from Alpine's.

The `pihole-FTL` binary is the one Pi-hole releases, checked against a pinned
SHA-256. Libraries built into it are updated by Pi-hole releases, not by the
Chainguard base. As with the upstream image, the container starts as root and
runs FTL as the `pihole` user.

## Debug image

Every tag also exists with `-debug` added, such as `latest-debug`. It is the same
Pi-hole plus `apk` and tools such as `strace`, `tcpdump`, `openssl` and `ps` from
procps. To look into a problem, switch the tag and keep the volume:

```sh
docker exec -it pihole bash
```

## Releasing

1. Change the `Dockerfile`. For a new Pi-hole version, update the versions,
   commits and checksums, and set `BUILD_NUMBER` to 0. To release the same
   version again, for example after a base image update, raise `BUILD_NUMBER`.
2. To write the release notes yourself, put them in
   `.github/release-notes/pihole/<version>-r<build number>.md`. Otherwise GitHub
   writes them from the merged pull requests.
3. Merge to `main`.

Nothing is published if that version and build number already have a git tag.
Otherwise the workflow tests the image on both platforms, creates the tag,
such as `pihole/2026.12.0-r0`, with a [GitHub
release](https://github.com/tastyfrankfurt/uhole/releases), and publishes:

| Tag | Moves |
| --- | --- |
| `2026.12.0-r0` | never |
| `2026.12.0` | to the newest build of that version |
| `latest` | to the newest release |

Each also gets its `-debug` version.

## Building locally

```sh
docker build -t pihole:test pihole
pihole/test.sh pihole:test

docker build -t pihole:debug --target debug pihole
DEBUG=1 pihole/test.sh pihole:debug
```
