# syntax=docker/dockerfile:1

# Unbound on Chainguard. Behaves like madnuttah/unbound: same paths, port,
# configuration file and environment variables.

# A merge to main that changes this version or the build number releases it.
ARG UNBOUND_VERSION=1.26.3
# Counts the releases of this Unbound version. Raise it to release the same
# version again, and set it back to 0 for a new version.
ARG BUILD_NUMBER=2

FROM cgr.dev/chainguard/glibc-dynamic:latest@sha256:3371bb1e032be3728ed6c2d511e1304224e1ab491698b9fb931300801fa84e72 AS base

FROM cgr.dev/chainguard/wolfi-base:latest@sha256:b21adfae7b9dbb0d111b082ad484b38ec007d86b3bdc5b67b2bdeafbeebb82d1 AS wolfi

# The base image pins its own packages to exact versions. Unpinning them lets
# them move together with the packages installed on top.
RUN sed -i 's/=.*//' /etc/apk/world && apk upgrade --no-cache


# The startup and health check programs
FROM wolfi AS start

RUN apk add --no-cache build-base cargo-auditable rust

WORKDIR /src
COPY start/ ./
# Puts the list of crates in the programs, for cargo audit and image scanners.
RUN cargo auditable build --release --locked


# checkov:skip=CKV_DOCKER_3:Starts as root only to apply UNBOUND_UID and UNBOUND_GID, then drops to them
FROM wolfi AS build

ARG UNBOUND_VERSION
ARG UNBOUND_SHA256=9a5d920d9bfbfda561a9e14fad286f3d76906d037c5a152c75c895539da5df04

SHELL ["/bin/sh", "-euxo", "pipefail", "-c"]

RUN apk add --no-cache \
    bison \
    build-base \
    curl \
    expat-dev \
    flex \
    gpg \
    gpgv \
    hiredis-dev \
    libevent-dev \
    libsodium-dev \
    nghttp2-dev \
    openssl-dev \
    protobuf-c-dev

WORKDIR /tmp/src

COPY keys/ /tmp/keys/

# gpgv trusts only the vendored key it is given, so a good signature can only
# come from that signer.
# pipefail is set by the SHELL above, which Hadolint does not recognise.
# hadolint ignore=DL4006
RUN for key in nlnetlabs internic; do \
    gpg --batch --dearmor -o "/tmp/keys/$key.gpg" "/tmp/keys/$key.asc"; \
  done && \
  url="https://www.nlnetlabs.nl/downloads/unbound/unbound-${UNBOUND_VERSION}.tar.gz" && \
  curl -fsSL --retry 3 "$url" -o unbound.tar.gz && \
  curl -fsSL --retry 3 "$url.asc" -o unbound.tar.gz.asc && \
  echo "${UNBOUND_SHA256}  unbound.tar.gz" | sha256sum -c - && \
  gpgv --keyring /tmp/keys/nlnetlabs.gpg unbound.tar.gz.asc unbound.tar.gz && \
  tar -xzf unbound.tar.gz --strip-components=1

# The same features as madnuttah/unbound.
RUN ./configure \
    CFLAGS="-O2 -D_FORTIFY_SOURCE=3 -fstack-protector-strong -fstack-clash-protection" \
    --prefix=/usr/local/unbound/unbound.d \
    --with-run-dir=/usr/local/unbound/unbound.d \
    --with-conf-file=/usr/local/unbound/unbound.conf \
    --with-pidfile=/usr/local/unbound/unbound.d/unbound.pid \
    --with-rootkey-file=/usr/local/unbound/iana.d/root.key \
    --with-username=_unbound \
    --with-ssl \
    --with-libevent \
    --with-libnghttp2 \
    --with-libhiredis \
    --with-pthreads \
    --without-pythonmodule \
    --without-pyunbound \
    --disable-shared \
    --enable-dnstap \
    --enable-dnscrypt \
    --enable-cachedb \
    --enable-subnet \
    --enable-event-api \
    --enable-tfo-server \
    --enable-tfo-client \
    --enable-pie \
    --enable-relro-now && \
  make -j"$(nproc)" && \
  make install DESTDIR=/out

# The runtime filesystem: the Chainguard base plus the packages needed here.
# Installing with apk keeps the package database that image scanners read.
COPY --from=base / /rootfs/

# $needed is unquoted because it holds one argument for each library.
# hadolint ignore=DL4006,SC2086
RUN needed="$(readelf -d /out/usr/local/unbound/unbound.d/sbin/unbound \
      /out/usr/local/unbound/unbound.d/sbin/unbound-anchor \
      /out/usr/local/unbound/unbound.d/sbin/unbound-control | \
      sed -n 's/.*(NEEDED).*\[\(.*\)\]/so:\1/p' | sort -u)" && \
  sed -i 's/=.*//' /rootfs/etc/apk/world && \
  # There is no shell in here to run the package manager's ldconfig hook.
  apk upgrade --no-cache --no-commit-hooks --root /rootfs && \
  apk add --no-cache --no-commit-hooks --root /rootfs tzdata $needed && \
  ldconfig -r /rootfs

COPY --from=start /src/target/release/entrypoint /src/target/release/healthcheck /tmp/start/

# hadolint ignore=DL4006
RUN root=/rootfs/usr/local/unbound && \
  mkdir -p "$root/unbound.d/sbin" "$root/sbin" "$root/conf.d" "$root/certs.d" \
    "$root/zones.d" "$root/log.d" "$root/iana.d" && \
  for bin in unbound unbound-anchor unbound-checkconf unbound-control unbound-host; do \
    install -m 755 -s "/out/usr/local/unbound/unbound.d/sbin/$bin" "$root/unbound.d/sbin/$bin"; \
  done && \
  install -m 755 /tmp/start/entrypoint /rootfs/entrypoint && \
  install -m 755 /tmp/start/healthcheck "$root/sbin/healthcheck" && \
  # The name that the health checks of madnuttah/unbound setups use.
  ln -s healthcheck "$root/sbin/healthcheck.sh" && \
  for file in named.cache root.zone; do \
    curl -fsSL --retry 3 "https://www.internic.net/domain/$file" -o "$file" && \
    curl -fsSL --retry 3 "https://www.internic.net/domain/$file.sig" -o "$file.sig" && \
    gpgv --keyring /tmp/keys/internic.gpg "$file.sig" "$file"; \
  done && \
  cp named.cache "$root/iana.d/root.hints" && \
  cp root.zone "$root/iana.d/root.zone" && \
  ./unbound-anchor -l | sed -n 1p > "$root/iana.d/root.key" && \
  test -s "$root/iana.d/root.key" && \
  touch "$root/log.d/unbound.log" && \
  echo '_unbound:x:1000:1000:Unbound:/usr/local/unbound:/sbin/nologin' >> /rootfs/etc/passwd && \
  echo '_unbound:x:1000:' >> /rootfs/etc/group

# Unbound's licence, and the one of the configuration that comes from
# madnuttah/unbound.
COPY LICENSE.madnuttah /rootfs/usr/share/licenses/unbound/
RUN install -m 644 LICENSE /rootfs/usr/share/licenses/unbound/LICENSE

# Unbound is compiled here, so the package database doesn't list it. Scan this
# file as well as the image to find vulnerabilities in Unbound itself.
COPY --chmod=644 <<EOF /rootfs/usr/share/sbom/unbound.cdx.json
{
  "bomFormat": "CycloneDX",
  "specVersion": "1.5",
  "version": 1,
  "components": [
    {
      "bom-ref": "unbound",
      "type": "application",
      "name": "unbound",
      "version": "${UNBOUND_VERSION}",
      "cpe": "cpe:2.3:a:nlnetlabs:unbound:${UNBOUND_VERSION}:*:*:*:*:*:*:*",
      "purl": "pkg:generic/unbound@${UNBOUND_VERSION}"
    }
  ]
}
EOF

COPY --chmod=644 unbound.conf /rootfs/usr/local/unbound/unbound.conf
RUN chown -R 1000:1000 /rootfs/usr/local/unbound


# Shared by the two images below.
FROM scratch AS settings

ARG UNBOUND_VERSION

ENV UNBOUND_VERSION="${UNBOUND_VERSION}" \
  PATH=/usr/local/unbound/unbound.d/sbin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt

LABEL org.opencontainers.image.title="unbound" \
  org.opencontainers.image.description="Unbound, a validating, recursive, caching DNS resolver, built on Chainguard" \
  org.opencontainers.image.source="https://github.com/tastyfrankfurt/uhole" \
  org.opencontainers.image.licenses="BSD-3-Clause AND MIT"

EXPOSE 5335/tcp 5335/udp

HEALTHCHECK --interval=60s --timeout=30s --start-period=15s --retries=5 \
  CMD ["/usr/local/unbound/sbin/healthcheck"]

# Starts as root only to apply UNBOUND_UID and UNBOUND_GID, then drops to them.
# Unbound then replaces this program, and is the only process.
ENTRYPOINT ["/entrypoint"]


# The same image plus a shell, tools to look into DNS and network problems, and
# apk to add more: docker build --target debug
FROM build AS debug-build

RUN apk add --no-cache --no-commit-hooks --root /rootfs \
    apk-tools \
    bash \
    bind-tools \
    busybox \
    curl \
    drill \
    iproute2 \
    openssl \
    procps \
    strace \
    tcpdump && \
  ldconfig -r /rootfs

FROM settings AS debug

COPY --from=debug-build /rootfs/ /


# Last, so that it is what a build without --target makes.
FROM settings AS release

COPY --from=build /rootfs/ /
