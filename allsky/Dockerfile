ARG BUILD_FROM
FROM ${BUILD_FROM}

# Which upstream AllskyTeam/allsky git ref to clone — set from build.yaml's
# args, bump it there (and config.yaml's add-on `version`) to track a new
# Allsky release. See https://github.com/AllskyTeam/allsky/releases.
ARG ALLSKY_VERSION=v2026.10.01_01

LABEL io.hass.version="0.7.3" \
      io.hass.type="addon" \
      io.hass.arch="armhf|aarch64|amd64"

ENV DEBIAN_FRONTEND=noninteractive \
    ALLSKY_HOME=/home/allsky/allsky \
    LANG=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    LC_ALL=en_US.UTF-8 \
    BLINKA_FORCECHIP=BCM2712 \
    BLINKA_FORCEBOARD=RASPBERRY_PI_5
# BLINKA_FORCECHIP/BLINKA_FORCEBOARD (0.5.32): Allsky's own Module
# Manager (html/includes/moduleinstallerutil.php) failed to install ANY
# module with a Python traceback from `import board` (Adafruit Blinka,
# imported unconditionally by scripts/modules/allsky_shared.py, which
# every module imports): "NotImplementedError: adafruit-platformdetect
# ... was unable to identify the board". Confirmed on real hardware:
# Blinka's own board-autodetection reads /proc/device-tree/model, which
# does not exist in this container at all (HA Supervisor/Docker doesn't
# expose it, even with full_access), even though /proc/cpuinfo (which
# Blinka doesn't check for this) correctly shows "Model: Raspberry Pi 5
# Model B Rev 1.1" the whole time. These two env vars are Blinka's own
# documented override mechanism to skip autodetection entirely and
# assume a specific board/chip — confirmed directly: `import board`
# failed without them and succeeded with them, on the same hardware, in
# the same container. Harmless on amd64 (no module that imports `board`
# does anything GPIO-specific without real Pi hardware to act on
# anyway).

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
#
# `build-essential`/`pkg-config`: real Pi 5 hardware testing (0.5.5) found
# install.sh's `make -C src` step (which compiles Allsky's own
# capture_RPi/capture_ZWO/etc. binaries, see src/Makefile) failing with
# "make: command not found" — this image's base (debian:bookworm-slim)
# doesn't ship a compiler toolchain by default, unlike Raspberry Pi OS,
# which install.sh assumes. src/Makefile also shells out to `pkg-config`
# to get libusb/opencv compile flags.
# `procps`: install.sh's swap-size calculation (installUpgradeFunctions.sh)
# uses `free`, which isn't in this base image either; without it, install.sh
# still proceeds (falls back to a default swap size) but the real one goes
# uncalculated.
# `libopencv-dev`/`libusb-dev`/`libusb-1.0-0-dev`: install.sh's own
# install_dependencies() step (installUpgradeFunctions.sh) apt-get installs
# these itself at RUN time (not build time) so capture_RPi/capture_ZWO can
# compile against them. That's fine the first time, but real Pi 5 hardware
# testing (0.5.9) found it breaks across a container recreate: the compiled
# binary and install.sh's own "dependencies already installed" status both
# live on /data/allsky (persistent), while apt-installed packages land in
# the container's writable root filesystem (NOT persistent) — so after a
# fresh container, install.sh sees its saved status and skips reinstalling
# them, but the actual .so files are gone, and the already-compiled
# capture_RPi then fails at *run* time with "error while loading shared
# libraries: libopencv_imgcodecs.so.406: cannot open shared object file".
# Baking them into the image itself (same fix pattern as build-essential/
# pkg-config above) means they're always present, independent of
# install.sh's own install/skip bookkeeping.
# `wget`: real Pi 5 hardware testing (0.5.15) found install.sh's
# get_lat_long() (installUpgradeFunctions.sh) uses `wget -q --spider
# http://www.google.com` to check for an internet connection before trying
# IP-based geolocation (ipinfo.io) for the Latitude/Longitude prompt.
# `wget` isn't in this base image, so that check always "failed" (command
# not found), geolocation was always skipped, and the Latitude/Longitude
# whiptail dialog always got an empty default — which, combined with a
# since-fixed bug in this add-on's own whiptail shim (see that script's
# own history comment), made install.sh hang in an infinite re-prompt
# loop. Installing wget lets geolocation actually get a chance to work
# when the container has internet access, which answers that prompt with
# a real coordinate instead of needing the empty-default fallback at all.
#
# `lighttpd` / `php-fpm` / `php-gd` / `php-sqlite3` / `php-curl` /
# `php-zip` / `avahi-daemon` / `hwinfo` / `tree` / `i2c-tools` / `ffmpeg` /
# `lftp` / `imagemagick` / `sqlite3` / `bc` / `swig` / `rsyslog` /
# `libatlas-base-dev` / `python3-pip` / `python3-full` / `libgfortran5` /
# `libopenblas0-pthread`: real Pi 5 hardware testing (0.5.16) found install
# actually completing (segfault fixed in 0.5.14, lat/long hang fixed in
# 0.5.15) but the WebUI never loading at all — lighttpd, php-fpm and every
# other package in this list were confirmed installed and RUNNING right
# after that successful install.sh run (lighttpd.service had a real PID),
# but gone without a trace after the add-on's next restart (`dpkg -l`
# showed none of them installed, and `systemctl start lighttpd` failed
# with "no unit file found"). Exact same root cause as the
# libopencv-dev/libusb-dev case above, just for a different, larger set
# of packages: these are ALL installed by install.sh itself via
# run_aptGet() at RUN time (install_webserver_et_al(),
# install_dependencies_etc(), create_allsky_logs(), install_PHP_modules(),
# install_Python() — see install.sh), not baked into the image, so they
# live in the container's non-persistent writable layer. Once this add-on's
# own `.ha-install-complete` marker exists (persistent, under /data),
# allsky-ha-first-run.sh never runs install.sh again on a later container
# recreate — so none of these packages, nor the services that depend on
# them, ever come back. Baking the whole set into the image itself (same
# fix pattern as libopencv-dev/libusb-dev) means they survive every
# container recreate regardless of install.sh's own run-once bookkeeping.
# install.sh's own run_aptGet() calls for these at first-run time become
# harmless no-ops (apt-get install on an already-installed package), and
# its own config/start steps (lighttpd config, PHP module enable, venv
# creation, etc.) still run exactly as before.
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
#
# `python3-picamera2` is added here too (0.5.16), not in the main
# apt-get RUN above: install.sh's own install_webserver_et_al() installs
# it via run_aptGet alongside php-fpm/avahi-daemon/etc (same non-persistent-
# across-container-recreate bug as that whole package list — see the main
# RUN's comment), but it isn't in vanilla Debian's own repos at all, only
# in Raspberry Pi's (same as rpicam-apps-lite above) — so amd64 (which
# has no CSI camera and doesn't reach this repo at all) can't get it
# either way, same as the probe tools below.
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
# Real hardware (Pi 5) confirmed /dev itself is mounted read-only in this
# add-on's container (full_access's device bind mount, not writable even
# as root — see allsky-ha-first-run-wrapper.sh's own history), so neither
# chmod nor a udev rule can give /dev/dma_heap/* (mode 0600 root:root, no
# group bits to exploit at all) the permissions the unprivileged "allsky"
# user needs.
#
# Real hardware testing on 0.5.2 (DAC_READ_SEARCH alone) showed the
# "allsky" user could open dma_heap devices for READ (confirmed with a
# setcap'd `cat`: open() succeeded, only the unrelated read() itself
# failed, since dma_heap nodes aren't meant to be read as a byte
# stream) — but rpicam-still/libcamera-still still failed with "Could
# not open any dmaHeap device". Root cause (confirmed against
# raspberrypi/rpicam-apps's own source, core/dma_heaps.cpp): rpicam-apps
# has its OWN separate DmaHeap helper class, independent of libcamera's
# internal DmaBufAllocator, and it opens dma_heap nodes O_RDWR, not
# O_RDONLY. CAP_DAC_READ_SEARCH only bypasses READ permission checks, so
# it fixes libcamera's own (O_RDONLY) path but not rpicam-apps's (O_RDWR)
# one.
#
# Fix: `chmod u+s` (setuid root) on these same binaries, WITHOUT also
# setcap'ing them (0.5.30, real hardware testing).
# This project's history (0.5.2 through 0.5.28) combined `setcap
# cap_dac_read_search+ep` *and* `chmod u+s` on the same binary, believing
# both together were strictly safer ("belt and suspenders") than either
# alone. That combination was itself the bug, and it was a bad one:
# per capabilities(7)'s execve() transition rules, a binary that carries
# ANY explicit file capabilities does NOT get the classic "plain
# setuid-root inherits the full capability bounding set" behavior at
# all — its permitted/effective capability sets become EXACTLY the
# file's own listed capabilities (here, only cap_dac_read_search) AND
# NOTHING ELSE, even though the process's euid is still 0. So this
# binary ran as euid 0 with CAP_DAC_OVERRIDE actually absent from its
# capability set the entire time. That silently happened to work for
# /dev/dma_heap/* (mode 0600, owned root:root): euid 0 IS the file's
# owner, so plain owner permission bits already grant access with no
# capability needed at all, regardless of what's actually in the
# process's capability set. It silently did NOT work for writing/
# creating files in Allsky's own ${ALLSKY_HOME}/tmp/current_images/
# (owned allsky:www-data, not root): euid 0 is neither that owner nor
# in that group, so access fell through to the directory's "other" bits
# (r-x, no write) — and WITHOUT CAP_DAC_OVERRIDE in its actual
# (capability-limited) set, root got denied exactly like any other
# non-owning user would. Confirmed directly on real hardware: capture
# reliably got as far as "Still capture image received" (camera/
# dma_heap access via owner-match always worked) and then failed with
# "ERROR: *** failed to open file .../image-*.jpg ***" on EVERY single
# capture — reproduced with `strace`, and independently confirmed by
# running the real (setcap+setuid) binary directly, bypassing this
# add-on's own rpicam-still wrapper shim entirely, with the identical
# failure. Removing the setcap call restores the classic, unqualified
# setuid-root behavior: no file capabilities at all means the kernel
# grants the full capability bounding set on exec, which already
# includes CAP_DAC_OVERRIDE (one of Docker's default 14 capabilities,
# not something that needs to be requested via config.yaml's
# `privileged:` list at all) — covering both the dma_heap O_RDWR open
# AND writing Allsky's own output images, with a single, simpler
# mechanism.
#
# This also covers Allsky's own nightly capture, not just install.sh's
# one-off camera probe: confirmed against upstream AllskyTeam/allsky's
# source (scripts/functions.sh sets CMD_TO_USE_=rpicam-still, falling
# back to libcamera-still; capture_RPi.cpp's takeOneExposure() just
# shells out to that same command via system()/exec()) — Allsky's own
# compiled `capture_RPi` binary never touches dma_heap itself, so no
# separate runtime fix is needed for it.
#
# /dev/video*/dev/media* need their own fix (group membership, not
# DAC) — see the first-run wrapper's own comment.

# --- non-root "allsky" user -------------------------------------------------
# install.sh assumes a regular user with passwordless sudo (the normal
# Raspberry Pi OS setup), not root — it writes to $HOME, enables services
# via `sudo systemctl` (our shim, see above), etc.
#
# `-G www-data` (0.5.33): on real Raspberry Pi OS, the default user
# (e.g. "pi") comes pre-configured as a member of a long list of groups,
# www-data included — not something install.sh itself ever sets up, just
# an ambient assumption its own runtime code relies on. Confirmed on
# real hardware: scripts/modules/allsky_shared.py's set_permissions(),
# called constantly by the flow/module system (every capture, via
# saveImage.sh -> flow-runner.py), does `os.chown(file_name, -1, gid)`
# to set a file's GROUP to www-data (ALLSKY_WEBSERVER_GROUP) without
# changing its owner — POSIX allows an unprivileged, non-root file OWNER
# to change a file's group, but only to a group that process is ITSELF
# a member of. Our own "allsky" user, created here with no extra groups,
# was never a www-data member, so every one of these calls failed with
# "PermissionError: [Errno 1] Operation not permitted", spamming
# tracebacks into allsky's own log on every single capture. Adding
# "allsky" to "www-data" here mirrors Raspberry Pi OS's own real-world
# default and fixes this at the root, the same way a real Pi install
# never hits it in the first place.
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
             /etc/s6-overlay/s6-rc.d/allsky-ha-watchdog/run \
    && mkdir -p /run/allsky-ha-services \
                /var/log/allsky-ha-services \
    && touch /var/log/allsky-ha-first-run.log \
    && chown allsky:allsky /var/log/allsky-ha-first-run.log

# 0.5.29 fix: force /usr/bin/systemctl (== /bin/systemctl, Debian's /bin is
# a symlink to /usr/bin) to be OUR shim, not whatever real systemd
# binary one of the apt packages installed above pulled in as a
# transitive dependency. Allsky's own WebUI (html/includes/
# allskySettings.php's Start/Stop/Restart buttons) hardcodes the
# ABSOLUTE path `sudo /bin/systemctl ...`, bypassing $PATH entirely —
# so having our shim win on $PATH lookup (/usr/local/bin before
# /usr/bin, already true) was never enough for THIS specific caller.
# Confirmed on real hardware: clicking "Start" in the WebUI after
# allsky.service self-stopped (its own "max consecutive errors reached"
# logic) failed with systemd's own real error: "System has not been
# booted with systemd as init system (PID 1). Can't operate. Failed to
# connect to bus: Host is down." — proof a REAL systemctl binary exists
# at that path in this image, silently shadowing our shim for every
# caller that doesn't rely on $PATH. Overwriting it here, after every
# apt-get RUN has already run, makes our shim authoritative regardless
# of which package pulled in the real one or in what order.
#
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
