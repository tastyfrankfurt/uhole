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
  `crontab` command. `supercronic.patch` holds the change.
- **`ADDITIONAL_PACKAGES`:** names refer to Chainguard packages, which can differ
  from Alpine's.

The `pihole-FTL` binary is the one Pi-hole releases, checked against a pinned
SHA-256. Libraries built into it are updated by Pi-hole releases, not by the
Chainguard base. As with the upstream image, the container starts as root and
runs FTL as the `pihole` user.

## Releasing

Push a git tag made of the image name, the Pi-hole version and a build number:

```sh
git tag pihole/2026.12.0-r0
git push origin pihole/2026.12.0-r0
```

The workflow tests the image on both platforms and publishes:

| Tag | Moves |
| --- | --- |
| `2026.12.0-r0` | never |
| `2026.12.0` | to the newest build of that version |
| `latest` | to the newest release |

Raise the build number to rebuild the same Pi-hole version, for example after a
base image update. For a new Pi-hole version, first update the versions, commits
and checksums in the `Dockerfile`.

## Building locally

```sh
docker build -t pihole:test pihole
pihole/test.sh pihole:test
```
