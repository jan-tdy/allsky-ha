ARG BUILD_FROM
FROM ${BUILD_FROM}

# Which upstream AllskyTeam/allsky git ref to clone — set from build.yaml's
# args, bump it there (and config.yaml's add-on `version`) to track a new
# Allsky release. See https://github.com/AllskyTeam/allsky/releases.
ARG ALLSKY_VERSION=v2026.10.01_01

LABEL io.hass.version="0.1.0" \
      io.hass.type="addon" \
      io.hass.arch="armhf|aarch64|amd64"

ENV DEBIAN_FRONTEND=noninteractive \
    ALLSKY_HOME=/home/allsky/allsky \
    LANG=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    LC_ALL=en_US.UTF-8

# --- base OS + systemd-as-PID1 ---------------------------------------------
# Allsky's install.sh is designed for a full Raspberry Pi OS / Debian
# system: it expects systemd units it creates to actually start, sudo to
# work, and apt/git/make to be available. Per the design discussed in
# https://github.com/AllskyTeam/allsky/discussions/5717 (comments from
# @benhartwich and @EricClaeys), the least-assumption way to keep upstream
# upgrades working is to run systemd as PID 1 inside the container and let
# the real, unmodified installer manage its own services.
RUN apt-get update && apt-get install -y --no-install-recommends \
        systemd \
        systemd-sysv \
        dbus \
        sudo \
        git \
        curl \
        gnupg \
        ca-certificates \
        locales \
        whiptail \
        dialog \
        jq \
        gawk \
        usbutils \
    && sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen \
    && locale-gen \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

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
ARG TARGETARCH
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
    fi

# Trim the systemd unit graph down to what a container actually needs,
# following the common "systemd in Docker" pattern (as used by e.g.
# jrei/systemd-debian) so boot is fast and nothing tries to touch real
# hardware consoles, swap, etc. that don't make sense in a container.
RUN (cd /lib/systemd/system/sysinit.target.wants/ && \
        for unit in *; do \
            [ "$unit" = "systemd-tmpfiles-setup.service" ] || rm -f "$unit"; \
        done) ; \
    rm -f /lib/systemd/system/multi-user.target.wants/* ; \
    rm -f /etc/systemd/system/*.wants/* ; \
    rm -f /lib/systemd/system/local-fs.target.wants/* ; \
    rm -f /lib/systemd/system/sockets.target.wants/*udev* ; \
    rm -f /lib/systemd/system/sockets.target.wants/*initctl* ; \
    rm -f /lib/systemd/system/basic.target.wants/* ; \
    true

# --- non-root "allsky" user -------------------------------------------------
# install.sh assumes a regular user with passwordless sudo (the normal
# Raspberry Pi OS setup), not root — it writes to $HOME, enables services
# via `sudo systemctl`, etc.
RUN useradd -m -s /bin/bash allsky \
    && echo "allsky ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/allsky \
    && chmod 0440 /etc/sudoers.d/allsky

# --- clone the pinned, unmodified Allsky source -----------------------------
# Cloned into a "seed" directory, not ALLSKY_HOME itself: the live
# ALLSKY_HOME (/home/allsky/allsky) becomes a symlink into /data/allsky —
# Supervisor's persistent per-add-on storage — created on first boot by
# allsky-ha-persist-init.service, so an add-on image update/reinstall
# (which replaces this container's writable layer) doesn't wipe the
# installed Allsky tree, its settings, or captured images.
USER allsky
WORKDIR /home/allsky
RUN git clone --branch "${ALLSKY_VERSION}" --depth 1 \
        https://github.com/AllskyTeam/allsky.git allsky-image-seed

USER root

# --- add-on specific overlay (whiptail shim, first-run script, unit) -------
COPY rootfs/ /
RUN chmod +x /usr/local/bin/whiptail \
             /usr/local/bin/allsky-ha-options.sh \
             /usr/local/bin/allsky-ha-persist-init.sh \
             /usr/local/bin/allsky-ha-first-run.sh \
    && mkdir -p /etc/systemd/system/multi-user.target.wants \
    && ln -sf /etc/systemd/system/allsky-ha-persist-init.service \
              /etc/systemd/system/multi-user.target.wants/allsky-ha-persist-init.service \
    && ln -sf /etc/systemd/system/allsky-ha-first-run.service \
              /etc/systemd/system/multi-user.target.wants/allsky-ha-first-run.service

STOPSIGNAL SIGRTMIN+3
ENTRYPOINT ["/sbin/init"]
