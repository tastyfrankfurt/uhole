# syntax=docker/dockerfile:1

# Pi-hole on Chainguard's wolfi-base. Follows
# https://github.com/pi-hole/docker-pi-hole, whose startup scripts it reuses.
#
# To move to a new Pi-hole release, update the versions, commits and checksums
# in the "source" stage together with PIHOLE_VERSION. Each commit is checked
# against its tag, so a tag that moves upstream fails the build.

# Version of the upstream docker-pi-hole release this image corresponds to.
# A merge to main that changes it or the build number releases it.
ARG PIHOLE_VERSION=2026.12.0
# Counts the releases of this Pi-hole version. Raise it to release the same
# version again, and set it back to 0 for a new version.
ARG BUILD_NUMBER=0

FROM cgr.dev/chainguard/wolfi-base:latest@sha256:b21adfae7b9dbb0d111b082ad484b38ec007d86b3bdc5b67b2bdeafbeebb82d1 AS base


# checkov:skip=CKV_DOCKER_3:Starts as root like upstream, to set capabilities and run scheduled jobs; FTL runs as the pihole user
FROM base AS source

ARG PIHOLE_VERSION
ARG DOCKER_COMMIT=0528566b0a83dc5ca57f62a0cad7b41840ccaaab
ARG CORE_VERSION=v6.7
ARG CORE_COMMIT=f961c0b318cbfdb2e3e628e2f60c35952a915968
ARG WEB_VERSION=v6.6.2
ARG WEB_COMMIT=4680a252bcc1a7be4eb3de66069e8dac3eccc2f3
ARG PADD_VERSION=v4.2.0
ARG PADD_COMMIT=48840b7ba6b5bbd60ea8caa1e0a1893b64715a52
ARG FTL_VERSION=v6.9.1
ARG FTL_SHA256_AMD64=f947fb7801f5de49db32791af0795c70f35f66e993b7afa2fee2e86ccfd68c24
ARG FTL_SHA256_ARM64=eb8be626d709ccf0398ee444a277c292c9c49d77d4925fbcf64ee0d95b38728d
ARG TARGETARCH

RUN apk add --no-cache coreutils curl git

COPY chainguard.patch /tmp/chainguard.patch

# Everything the final image needs is collected under /out.
#
# Core and Web keep their git metadata on a branch called "master", because
# Pi-hole's version check reads the installed versions from it.
# hadolint ignore=DL3003
RUN set -eu; \
    clone() { \
        git clone --quiet --depth 1 --branch "$2" "https://github.com/pi-hole/$1.git" "$4"; \
        test "$(git -C "$4" rev-parse HEAD)" = "$3"; \
        git -C "$4" checkout --quiet -b master; \
    }; \
    clone pi-hole "$CORE_VERSION" "$CORE_COMMIT" /out/etc/.pihole; \
    clone web "$WEB_VERSION" "$WEB_COMMIT" /out/var/www/html/admin; \
    clone PADD "$PADD_VERSION" "$PADD_COMMIT" /tmp/padd; \
    clone docker-pi-hole "$PIHOLE_VERSION" "$DOCKER_COMMIT" /tmp/docker; \
    git -C /tmp/docker apply /tmp/chainguard.patch; \
    \
    cd /out/etc/.pihole; \
    install -Dm755 -t /out/opt/pihole gravity.sh advanced/Scripts/*.sh advanced/Scripts/COL_TABLE; \
    install -Dm755 -t /out/opt/pihole advanced/Templates/pihole-FTL-prestart.sh advanced/Templates/pihole-FTL-poststop.sh; \
    install -Dm755 -t /out/usr/local/bin pihole; \
    install -Dm644 advanced/bash-completion/pihole.bash /out/etc/bash_completion.d/pihole; \
    install -Dm644 advanced/bash-completion/pihole-ftl.bash /out/etc/bash_completion.d/pihole-FTL; \
    install -Dm644 advanced/Templates/logrotate /out/etc/logrotate.d/pihole; \
    install -d /out/etc/pihole /out/var/log/pihole /out/var/lib/logrotate; \
    install -Dm755 /tmp/padd/padd.sh /out/usr/local/bin/padd; \
    \
    cd /tmp/docker/src; \
    install -Dm755 -t /out/usr/bin bash_functions.sh prefix-time.sh start.sh; \
    install -Dm644 -t /out crontab.txt; \
    echo "$PIHOLE_VERSION" > /out/pihole.docker.tag

# Upstream's release binary. It is statically linked, so it does not depend on
# the C library of the base image.
# hadolint ignore=DL4006
RUN set -eu; \
    case "$TARGETARCH" in \
        amd64) sha256="$FTL_SHA256_AMD64" ;; \
        arm64) sha256="$FTL_SHA256_ARM64" ;; \
        *) echo "Unsupported architecture: $TARGETARCH"; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 -o /tmp/pihole-FTL \
        "https://github.com/pi-hole/FTL/releases/download/${FTL_VERSION}/pihole-FTL-${TARGETARCH}"; \
    echo "${sha256}  /tmp/pihole-FTL" | sha256sum -c -; \
    install -Dm755 -t /out/usr/bin /tmp/pihole-FTL


# Pi-hole with everything it needs, and still with the package manager.
FROM base AS pihole

# The base image pins its own packages to exact versions. Unpinning them lets
# them move together with the packages installed here.
RUN sed -i 's/=.*//' /etc/apk/world \
    && apk upgrade --no-cache \
    && apk add --no-cache \
        bash \
        bind-tools \
        coreutils \
        curl \
        git \
        grep \
        iproute2 \
        jq \
        libcap-utils \
        logrotate \
        ncurses \
        # Provides getent, which the blocklist update uses to check DNS
        posix-libc-utils-bin \
        setpriv \
        supercronic \
        tzdata \
    && addgroup -S -g 1000 pihole \
    && adduser -S -G pihole -u 1000 pihole \
    # The version check runs as the pihole user, and git refuses to read
    # repositories owned by someone else unless they are listed here.
    && git config --system --add safe.directory /etc/.pihole \
    && git config --system --add safe.directory /var/www/html/admin \
    && chmod a+r /etc/gitconfig

COPY --from=source /out/ /

# Upstream publishes this file without versions, so it cannot be pinned.
# checkov:skip=CKV_DOCKER_4:Accepted risk, upstream offers no version or checksum for this file
ADD --chmod=0644 https://ftl.pi-hole.net/macvendor.db /macvendor.db

RUN pihole-FTL -vv && supercronic -test /crontab.txt


# Removes the package manager. Its database stays, because image scanners read
# it. wolfi-base is the metapackage that requires apk-tools.
FROM pihole AS slim

RUN apk del --no-cache wolfi-base apk-tools


# Shared by the two images below.
FROM scratch AS settings

ARG PIHOLE_VERSION

LABEL org.opencontainers.image.title="pihole" \
      org.opencontainers.image.description="Pi-hole on a Chainguard base" \
      org.opencontainers.image.source="https://github.com/tastyfrankfurt/uhole" \
      org.opencontainers.image.version="${PIHOLE_VERSION}"

ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt \
    DNSMASQ_USER=pihole \
    FTL_CMD=no-daemon

EXPOSE 53/tcp 53/udp 67/udp 80/tcp 123/udp 443/tcp

# The port comes from a command, which needs a shell.
# hadolint ignore=DL3025
HEALTHCHECK CMD dig -p $(pihole-FTL --config dns.port) +short +norecurse +retry=0 @127.0.0.1 pi.hole || exit 1

ENTRYPOINT ["start.sh"]


# The same image plus apk and tools to look into problems:
# docker build --target debug
FROM pihole AS debug-build

# binutils lets FTL name the source lines in a crash report.
RUN apk add --no-cache \
        bash-completion \
        binutils \
        openssl \
        procps \
        psmisc \
        strace \
        tcpdump \
        unzip \
        wget

FROM settings AS debug

# hadolint ignore=DL3067
COPY --from=debug-build / /


# Last, so that it is what a build without --target makes. Copying into an empty
# image leaves no trace of the removed files in earlier layers.
FROM settings AS release

# hadolint ignore=DL3067
COPY --from=slim / /
