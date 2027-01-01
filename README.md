# uhole

[![Unbound image](https://github.com/tastyfrankfurt/uhole/actions/workflows/unbound.yml/badge.svg?event=push)](https://github.com/tastyfrankfurt/uhole/actions/workflows/unbound.yml)
[![Pi-hole image](https://github.com/tastyfrankfurt/uhole/actions/workflows/pihole.yml/badge.svg?event=push)](https://github.com/tastyfrankfurt/uhole/actions/workflows/pihole.yml)
[![CodeQL](https://github.com/tastyfrankfurt/uhole/actions/workflows/codeql.yml/badge.svg?branch=main)](https://github.com/tastyfrankfurt/uhole/actions/workflows/codeql.yml)
[![Dockerfile scan](https://github.com/tastyfrankfurt/uhole/actions/workflows/dockerfile-scan.yml/badge.svg?branch=main)](https://github.com/tastyfrankfurt/uhole/actions/workflows/dockerfile-scan.yml)
[![Published image scan](https://github.com/tastyfrankfurt/uhole/actions/workflows/image-scan.yml/badge.svg?branch=main)](https://github.com/tastyfrankfurt/uhole/actions/workflows/image-scan.yml)
[![Unbound release](https://img.shields.io/github/v/tag/tastyfrankfurt/uhole?filter=unbound%2F*&label=release)](https://github.com/tastyfrankfurt/uhole/pkgs/container/unbound)
[![Pi-hole release](https://img.shields.io/github/v/tag/tastyfrankfurt/uhole?filter=pihole%2F*&label=release)](https://github.com/tastyfrankfurt/uhole/pkgs/container/pihole)
[![License: MIT](https://img.shields.io/github/license/tastyfrankfurt/uhole)](LICENSE)

Unbound and Pi-hole container images built on Chainguard's Wolfi packages
instead of Alpine, for `linux/amd64` and `linux/arm64`.

| Image | Based on | Documentation |
| --- | --- | --- |
| `ghcr.io/tastyfrankfurt/unbound` | [madnuttah/unbound](https://github.com/madnuttah/unbound-docker) | [unbound/README.md](unbound/README.md) |
| `ghcr.io/tastyfrankfurt/pihole` | [pihole/pihole](https://github.com/pi-hole/docker-pi-hole) | [pihole/README.md](pihole/README.md) |

To search the query logs of both in OpenObserve, see the
[Vector example](docs/vector/README.md) for Docker Compose.
