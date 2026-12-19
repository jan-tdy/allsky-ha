ARG BUILD_FROM
FROM ${BUILD_FROM}

# Which upstream AllskyTeam/allsky git ref to clone — set from build.yaml's
# args, bump it there (and config.yaml's add-on `version`) to track a new
# Allsky release. See https://github.com/AllskyTeam/allsky/releases.
ARG ALLSKY_VERSION=v2026.10.01_01

LABEL io.hass.version="0.8.2" \
      io.hass.type="addon" \
      io.hass.arch="armhf|aarch64|amd64"

ENV DEBIAN_FRONTEND=noninteractive \
    ALLSKY_HOME=/home/allsky/allsky \
    LANG=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    LC_ALL=en_US.UTF-8 \
    BLINKA_FORCECHIP=BCM2712 \
    BLINKA_FORCEBOARD=RASPBERRY_PI_5
# --- base OS -----------------------------------------------------------------
RUN apt-get update && apt-get install -y --no-install-recommends \
        sudo \
        git \
        curl \
        wget \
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
        build-essential \
        pkg-config \
        procps \
        libopencv-dev \
        libusb-dev \
        libusb-1.0-0-dev \
        lighttpd \
        php-fpm \
        php-gd \
        php-sqlite3 \
        php-curl \
        php-zip \
        avahi-daemon \
        hwinfo \
        tree \
        i2c-tools \
        ffmpeg \
        lftp \
        imagemagick \
        sqlite3 \
        bc \
        swig \
        rsyslog \
        libatlas-base-dev \
        python3-pip \
        python3-full \
        libgfortran5 \
        libopenblas0-pthread \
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
        apt-get install -y --no-install-recommends rpicam-apps-lite liblgpio-dev python3-picamera2; \
        apt-get clean; \
        rm -rf /var/lib/apt/lists/*; \
        for bin in rpicam-still rpicam-vid rpicam-jpeg rpicam-hello \
                   rpicam-raw libcamera-still libcamera-vid libcamera-jpeg \
                   libcamera-hello libcamera-raw; do \
            path="$(command -v "${bin}" || true)"; \
            if [ -n "${path}" ]; then \
                chmod u+s "${path}"; \
            fi; \
        done; \
    fi
# --- non-root "allsky" user -------------------------------------------------
# install.sh assumes a regular user with passwordless sudo (the normal
# Raspberry Pi OS setup), not root — it writes to $HOME, enables services
# via `sudo systemctl` (our shim, see above), etc.
RUN useradd -m -s /bin/bash -G www-data allsky \
    && echo "allsky ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/allsky \
    && chmod 0440 /etc/sudoers.d/allsky

RUN mkdir -p /usr/share/allsky-ha \
    && apt-mark showmanual | sort > /usr/share/allsky-ha/apt-baseline.txt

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
             /usr/local/bin/udevadm \
             /usr/local/bin/rpicam-still \
             /usr/local/bin/libcamera-still \
             /usr/local/bin/allsky-ha-options.sh \
             /usr/local/bin/allsky-ha-persist-init.sh \
             /usr/local/bin/allsky-ha-first-run.sh \
             /usr/local/bin/allsky-ha-first-run-wrapper.sh \
             /usr/local/bin/allsky-ha-lock-cleanup.sh \
             /usr/local/bin/allsky-ha-apt-persist.sh \
             /usr/local/bin/allsky-ha-fix-perms.sh \
             /usr/local/bin/allsky-ha-watchdog.sh \
             /usr/local/bin/allsky-ha-api.py \
             /etc/s6-overlay/s6-rc.d/allsky-ha-api/run \
             /etc/s6-overlay/s6-rc.d/allsky-ha-watchdog/run \
    && mkdir -p /run/allsky-ha-services \
                /var/log/allsky-ha-services \
    && touch /var/log/allsky-ha-first-run.log \
    && chown allsky:allsky /var/log/allsky-ha-first-run.log

# A later `apt-get install` (WebUI module installs, apt-persist restore on
# every boot) can pull in the real `systemd` package, whose file list
# includes /usr/bin/systemctl and would overwrite the symlink. The dpkg
# diversion sends the package's copy to systemctl.distrib instead, and the
# apt hook re-asserts the symlink after every dpkg run.
RUN dpkg-divert --local --rename --divert /usr/bin/systemctl.distrib --add /usr/bin/systemctl \
    && ln -sf /usr/local/bin/systemctl /usr/bin/systemctl \
    && ln -sf /usr/local/bin/systemctl /bin/systemctl \
    && printf 'DPkg::Post-Invoke { "ln -sf /usr/local/bin/systemctl /usr/bin/systemctl"; };\n' \
        > /etc/apt/apt.conf.d/99allsky-ha-systemctl

ENTRYPOINT ["/init"]
