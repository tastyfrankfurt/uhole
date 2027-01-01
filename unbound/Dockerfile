# syntax=docker/dockerfile:1

# Unbound on Chainguard. Behaves like madnuttah/unbound: same paths, port,
# configuration file and environment variables.

# The release workflow checks the git tag against this version.
ARG UNBOUND_VERSION=1.26.3

FROM cgr.dev/chainguard/glibc-dynamic:latest@sha256:0a108c741a47b38a7c4d5ba28b7cbed0784c003f806a046c2ddd5ca6fdc9bde6 AS base

FROM cgr.dev/chainguard/wolfi-base:latest@sha256:74d536b01031e1db25591bbad60e580f3cd971931b0137514156327da6b1ab3b AS build

ARG UNBOUND_VERSION
ARG UNBOUND_SHA256=9a5d920d9bfbfda561a9e14fad286f3d76906d037c5a152c75c895539da5df04

SHELL ["/bin/sh", "-euxo", "pipefail", "-c"]

# The base image pins its own packages to exact versions. Unpinning them lets
# them move together with the packages installed here.
RUN sed -i 's/=.*//' /etc/apk/world && \
  apk upgrade --no-cache && \
  apk add --no-cache \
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

RUN needed="$(readelf -d /out/usr/local/unbound/unbound.d/sbin/unbound \
      /out/usr/local/unbound/unbound.d/sbin/unbound-anchor \
      /out/usr/local/unbound/unbound.d/sbin/unbound-control | \
      sed -n 's/.*(NEEDED).*\[\(.*\)\]/so:\1/p' | sort -u)" && \
  sed -i 's/=.*//' /rootfs/etc/apk/world && \
  # The package manager's ldconfig hook needs a shell, which the base lacks.
  apk add --no-cache --root /rootfs --no-commit-hooks busybox && \
  apk upgrade --no-cache --root /rootfs && \
  # shellcheck disable=SC2086 -- one argument for each library
  apk add --no-cache --root /rootfs drill su-exec tini tzdata $needed

RUN root=/rootfs/usr/local/unbound && \
  mkdir -p "$root/unbound.d/sbin" "$root/sbin" "$root/conf.d" "$root/certs.d" \
    "$root/zones.d" "$root/log.d" "$root/iana.d" && \
  for bin in unbound unbound-anchor unbound-checkconf unbound-control unbound-host; do \
    install -m 755 -s "/out/usr/local/unbound/unbound.d/sbin/$bin" "$root/unbound.d/sbin/$bin"; \
  done && \
  install -m 755 /out/usr/local/unbound/unbound.d/sbin/unbound-control-setup "$root/unbound.d/sbin/" && \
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

# Unbound's licence, and the one of the configuration and scripts that come from
# madnuttah/unbound.
COPY LICENSE.madnuttah /rootfs/usr/share/licenses/unbound/
RUN install -m 644 LICENSE /rootfs/usr/share/licenses/unbound/LICENSE

COPY --chmod=755 root/ /rootfs/
RUN chmod 644 /rootfs/usr/local/unbound/unbound.conf && \
  chown -R 1000:1000 /rootfs/usr/local/unbound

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
  CMD ["/usr/local/unbound/sbin/healthcheck.sh"]

# Starts as root only to apply UNBOUND_UID and UNBOUND_GID, then drops to them.
ENTRYPOINT ["/sbin/tini", "--", "/entrypoint"]


# The same image plus tools to look into DNS and network problems, and apk to
# add more: docker build --target debug
FROM build AS debug-build

RUN apk add --no-cache --root /rootfs \
    apk-tools \
    bash \
    bind-tools \
    curl \
    iproute2 \
    openssl \
    procps \
    strace \
    tcpdump

FROM settings AS debug

COPY --from=debug-build /rootfs/ /


# Last, so that it is what a build without --target makes.
FROM settings AS release

COPY --from=build /rootfs/ /
