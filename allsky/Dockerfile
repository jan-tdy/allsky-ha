ARG BUILD_FROM
FROM ${BUILD_FROM}

# Which upstream AllskyTeam/allsky git ref to clone — set from build.yaml's
# args, bump it there (and config.yaml's add-on `version`) to track a new
# Allsky release. See https://github.com/AllskyTeam/allsky/releases.
ARG ALLSKY_VERSION=v2026.10.01_01

LABEL io.hass.version="0.5.2" \
      io.hass.type="addon" \
      io.hass.arch="armhf|aarch64|amd64"

ENV DEBIAN_FRONTEND=noninteractive \
    ALLSKY_HOME=/home/allsky/allsky \
    LANG=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    LC_ALL=en_US.UTF-8

# --- base OS -----------------------------------------------------------------
# NOTE, history: this image used to run systemd as PID 1, on the theory
# that Allsky's own install.sh (which creates and manages real systemd
# services for lighttpd/php-fpm/rsyslog/its own capture process) would
# "just work" unmodified. That was wrong, confirmed on real hardware: HA
# Supervisor never grants add-on containers real Docker --privileged mode
# (checked against Supervisor's own source — `full_access`/`privileged:`
# in config.yaml only add a device cgroup rule and a specific capability
# list, never `Privileged: true`, and Supervisor sets no cgroup namespace
# or /sys/fs/cgroup mount for add-ons either). Without that, systemd can't
# take over as an init system and exits almost instantly, before it can
# even write anything to stdout — exactly what happened. See
# allsky/DOCS.md's "Architecture risk" section for the full story.
#
# This image now uses s6-overlay (the standard init for HA add-ons) and a
# small `systemctl` shim (see rootfs/usr/local/bin/systemctl) that makes
# install.sh's own `systemctl start/enable/...` calls manage plain
# background processes instead of talking to a real systemd — see that
# script's own comments for exactly how, and its documented limitations.
RUN apt-get update && apt-get install -y --no-install-recommends \
        sudo \
        git \
        curl \
        gnupg \
        xz-utils \
        ca-certificates \
        locales \
        tzdata \
        whiptail \
        dialog \
        jq \
        gawk \
        usbutils \
        v4l-utils \
        libcap2-bin \
    && sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen \
    && locale-gen \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# --- s6-overlay (init) -------------------------------------------------------
# Verified against https://github.com/home-assistant/docker-base's own
# Dockerfile: current HA base images bundle s6-overlay v3.2.3.2 this same
# way. We install it ourselves here rather than switching BUILD_FROM to
# one of those images, since their exact per-arch tag names weren't
# something this session could confirm from outside; `debian:bookworm-slim`
# (set in build.yaml) stays the base.
ARG S6_OVERLAY_VERSION=3.2.3.2
ARG TARGETARCH
RUN set -eux; \
    case "${TARGETARCH}" in \
        arm64) s6arch="aarch64" ;; \
        amd64) s6arch="x86_64" ;; \
        *) echo "unsupported TARGETARCH=${TARGETARCH} for s6-overlay" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/s6-overlay-noarch.tar.xz \
        "https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-noarch.tar.xz"; \
    curl -fsSL -o "/tmp/s6-overlay-${s6arch}.tar.xz" \
        "https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-${s6arch}.tar.xz"; \
    curl -fsSL -o /tmp/s6-overlay-symlinks-noarch.tar.xz \
        "https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-symlinks-noarch.tar.xz"; \
    curl -fsSL -o "/tmp/s6-overlay-symlinks-${s6arch}.tar.xz" \
        "https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-symlinks-arch.tar.xz"; \
    tar -C / -Jxpf /tmp/s6-overlay-noarch.tar.xz; \
    tar -C / -Jxpf "/tmp/s6-overlay-${s6arch}.tar.xz"; \
    tar -C / -Jxpf /tmp/s6-overlay-symlinks-noarch.tar.xz; \
    tar -C / -Jxpf "/tmp/s6-overlay-symlinks-${s6arch}.tar.xz"; \
    rm -f /tmp/s6-overlay-*.tar.xz

ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2 \
    S6_CMD_WAIT_FOR_SERVICES_MAXTIME=0 \
    S6_CMD_WAIT_FOR_SERVICES=1

# --- Raspberry Pi camera probe tools (arm64 only) ---------------------------
# install.sh's camera detection runs BEFORE its own web-server/dependency
# install step and hard-exits if it finds no camera (get_connected_cameras).
# Its Raspberry Pi probe shells out to rpicam-still/libcamera-still, and
# neither exists in vanilla Debian at all — they're only packaged
# (as rpicam-apps/rpicam-apps-lite) in Raspberry Pi's own apt repository,
# archive.raspberrypi.com/debian, which does serve bookworm/arm64 (verified
# against its Release file and Packages index). So on arm64 that repo and
# its lightweight (no desktop/Qt deps) app package are added at build time,
# ahead of first-run, so camera detection has something to find. This is
# skipped on amd64, where no Pi CSI camera applies anyway — ZWO/QHY USB
# camera detection only needs `lsusb` (usbutils, installed above).
RUN set -eux; \
    if [ "${TARGETARCH}" = "arm64" ]; then \
        curl -fsSL https://archive.raspberrypi.com/debian/raspberrypi.gpg.key \
            | gpg --dearmor -o /usr/share/keyrings/raspberrypi-archive-keyring.gpg; \
        echo "deb [signed-by=/usr/share/keyrings/raspberrypi-archive-keyring.gpg] http://archive.raspberrypi.com/debian/ bookworm main" \
            > /etc/apt/sources.list.d/raspi.list; \
        apt-get update; \
        apt-get install -y --no-install-recommends rpicam-apps-lite; \
        apt-get clean; \
        rm -rf /var/lib/apt/lists/*; \
        for bin in rpicam-still rpicam-vid rpicam-jpeg rpicam-hello \
                   rpicam-raw libcamera-still libcamera-vid libcamera-jpeg \
                   libcamera-hello libcamera-raw; do \
            path="$(command -v "${bin}" || true)"; \
            if [ -n "${path}" ]; then setcap cap_dac_read_search+ep "${path}"; fi; \
        done; \
    fi
# Real hardware (Pi 5) confirmed /dev itself is mounted read-only in this
# add-on's container (full_access's device bind mount, not writable even
# as root — see allsky-ha-first-run-wrapper.sh's own history), so neither
# chmod nor a udev rule can give /dev/dma_heap/* (mode 0600 root:root, no
# group bits to exploit at all) the permissions the unprivileged "allsky"
# user needs. `setcap cap_dac_read_search+ep` on these specific camera
# binaries instead grants them the capability to bypass Unix file READ
# permission checks (not write — CAP_DAC_OVERRIDE would cover both, but
# HA Supervisor doesn't accept that capability at all; see config.yaml's
# own comment on this), independent of /dev's own permissions or
# read-only state. This is enough specifically because libcamera's
# DmaBufAllocator opens dma_heap device nodes O_RDONLY (confirmed
# against raspberrypi/libcamera's dma_buf_allocator.cpp) — a read-only
# open only needs the read check this capability bypasses. The
# setcap'd attribute lives on this binary file, on the container's
# normal (writable) root filesystem, not on /dev. Requires
# `DAC_READ_SEARCH` in config.yaml's `privileged:` list: a process can
# only gain a file capability that's already in its container's
# bounding set. /dev/video*/dev/media* need O_RDWR, which this
# capability doesn't cover, so those are fixed separately — see the
# first-run wrapper's own comment.

# --- non-root "allsky" user -------------------------------------------------
# install.sh assumes a regular user with passwordless sudo (the normal
# Raspberry Pi OS setup), not root — it writes to $HOME, enables services
# via `sudo systemctl` (our shim, see above), etc.
RUN useradd -m -s /bin/bash allsky \
    && echo "allsky ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/allsky \
    && chmod 0440 /etc/sudoers.d/allsky

# --- clone the pinned, unmodified Allsky source -----------------------------
# Cloned into a "seed" directory, not ALLSKY_HOME itself: the live
# ALLSKY_HOME (/home/allsky/allsky) becomes a symlink into /data/allsky —
# Supervisor's persistent per-add-on storage — created on first boot by
# the allsky-ha-init s6 oneshot, so an add-on image update/reinstall
# (which replaces this container's writable layer) doesn't wipe the
# installed Allsky tree, its settings, or captured images.
USER allsky
WORKDIR /home/allsky
RUN git clone --branch "${ALLSKY_VERSION}" --depth 1 \
        https://github.com/AllskyTeam/allsky.git allsky-image-seed

USER root

# --- add-on specific overlay (whiptail/systemctl shims, s6 services) -------
COPY rootfs/ /
RUN chmod +x /usr/local/bin/whiptail \
             /usr/local/bin/systemctl \
             /usr/local/bin/allsky-ha-options.sh \
             /usr/local/bin/allsky-ha-persist-init.sh \
             /usr/local/bin/allsky-ha-first-run.sh \
             /usr/local/bin/allsky-ha-first-run-wrapper.sh \
             /usr/local/bin/allsky-ha-watchdog.sh \
             /etc/s6-overlay/s6-rc.d/allsky-ha-watchdog/run \
    && mkdir -p /etc/allsky-ha-enabled.d \
                /run/allsky-ha-services \
                /var/log/allsky-ha-services \
    && touch /var/log/allsky-ha-first-run.log \
    && chown allsky:allsky /var/log/allsky-ha-first-run.log

ENTRYPOINT ["/init"]
