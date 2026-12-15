#!/bin/bash
# Runs as root on EVERY container start, before allsky-ha-first-run.sh
# AND before allsky-ha-watchdog, via the allsky-ha-init oneshot both of
# those depend on. Despite the filename, it now does two unrelated
# things, both needed before anything camera-related runs:
#
# 1. Seeds a minimal udev database so libcamera's device enumerator can
#    find CSI cameras at all (see the block below).
# 2. Makes sure the live Allsky tree (${ALLSKY_LIVE_DIR}, normally
#    /home/allsky/allsky) is a symlink into /data/allsky — Home
#    Assistant Supervisor's persistent per-add-on storage — instead of
#    a plain directory in the container's writable layer, which is
#    discarded whenever the add-on's image is updated or the container
#    is otherwise recreated (see DOCS.md: "Persistence").
#
# On the very first start, /data/allsky doesn't exist yet: this seeds it
# from the image's baked-in clone (${ALLSKY_IMAGE_SEED}). On every start
# after that, /data/allsky already holds the real, user-configured
# install, so it's left alone — only the symlink is (re)created, which
# matters after an image update replaces the container and therefore
# replaces ${ALLSKY_LIVE_DIR} with a fresh plain directory again.
set -euo pipefail

# --- udev database for libcamera (CSI cameras only) -------------------------
# Real Pi 5 + IMX477 hardware testing (0.5.3) found that, even with every
# /dev permission issue fixed, rpicam-still/libcamera still reported "No
# cameras available!" with ZERO related syscall errors — confirmed via
# strace that libcamera never even calls open() on /dev/media*, as root
# or otherwise. Root cause, found in libcamera's own source
# (device_enumerator_udev.cpp): this build's device enumerator calls
# `udev_enumerate_add_match_is_initialized()`, which only accepts a
# device that udev's own database (/run/udev/data/cMAJOR:MINOR) marks as
# initialized (media-ctl/v4l2-ctl are unaffected because they talk to the
# device nodes directly and don't consult udev's database at all).
#
# 0.5.4 tried to satisfy this by running a one-shot udevd + `udevadm
# trigger` coldplug. That turned out to be unreliable in this container:
# `udevadm trigger` re-triggers kernel uevents by writing to each
# device's /sys/.../uevent attribute, and HA Supervisor never runs an
# app in Docker's real --privileged mode, full_access: true (which this
# add-on does set) included — confirmed in Supervisor's own
# documentation (contributors.home-assistant.io's Nov 2026 "fewer
# default capabilities" post: "the Supervisor never runs an app in
# Docker's privileged mode, and full_access only widens device
# access"). So /sys stays read-only here regardless of any capability
# or full_access setting this add-on could request, and that write
# would fail with EROFS — silently no-op'd behind the
# `|| echo WARNING` fallback.
#
# 0.5.5 fix, confirmed against systemd's own source
# (src/libsystemd/sd-device/device-private.c): the "is_initialized"
# check a device gets is set the moment its db file is successfully
# read, and a missing db file is the only thing that counts as "not
# initialized" (device_has_db() is a plain access(path, F_OK) check) —
# the file's *contents* don't matter for this gate. So instead of
# needing a running udevd and a /sys write, we just create an empty
# database file for every media/video4linux device node that already
# exists in /dev. /run is a tmpfs, always writable regardless of /sys's
# mount mode, so this needs no udevd, no udevadm, and no capability
# this add-on doesn't already have.
mkdir -p /run/udev/data
for devnode in /dev/media[0-9]* /dev/video[0-9]* /dev/v4l-subdev[0-9]*; do
    [ -c "${devnode}" ] || continue
    maj_hex="$(stat -c '%t' "${devnode}")"
    min_hex="$(stat -c '%T' "${devnode}")"
    dbfile="/run/udev/data/c$((16#${maj_hex})):$((16#${min_hex}))"
    [ -e "${dbfile}" ] || : > "${dbfile}"
done

# --- /etc/hosts entry for our own hostname ----------------------------------
# Real Pi 5 hardware logs showed "sudo: unable to resolve host <name>:
# No address associated with hostname" on every sudo call throughout
# install.sh. Harmless (sudo still runs the command either way — it's
# just trying to resolve the hostname for its own logging/PAM checks),
# but noisy. Docker sets the container's hostname itself; nothing adds
# a matching /etc/hosts entry, so add one (the usual Debian convention)
# if it's missing.
CURRENT_HOSTNAME="$(hostname)"
if ! grep -q "[[:space:]]${CURRENT_HOSTNAME}$" /etc/hosts 2>/dev/null; then
    echo "127.0.1.1	${CURRENT_HOSTNAME}" >> /etc/hosts || true
fi

DATA_DIR="/data/allsky"
IMAGE_SEED="/home/allsky/allsky-image-seed"
LIVE_DIR="/home/allsky/allsky"

mkdir -p /data

if [ ! -e "$DATA_DIR" ]; then
    echo "[allsky-ha] First start: seeding persistent Allsky tree at ${DATA_DIR}."
    cp -a "$IMAGE_SEED" "$DATA_DIR"
    # Only chown recursively right after seeding. Doing this on every boot
    # would walk the entire capture archive (images, timelapses, keograms
    # accumulated over months) each time, which can be slow enough to blow
    # past this unit's own start timeout for no benefit — install.sh and
    # Allsky itself already run as the allsky user, so files they create
    # later are already correctly owned.
    chown -R allsky:allsky "$DATA_DIR"
fi

if [ -L "$LIVE_DIR" ]; then
    if [ "$(readlink "$LIVE_DIR")" != "$DATA_DIR" ]; then
        ln -sfn "$DATA_DIR" "$LIVE_DIR"
    fi
elif [ -e "$LIVE_DIR" ]; then
    echo "[allsky-ha] ${LIVE_DIR} exists as a real directory (fresh image layer); replacing with a symlink to ${DATA_DIR}."
    rm -rf "$LIVE_DIR"
    ln -s "$DATA_DIR" "$LIVE_DIR"
else
    ln -s "$DATA_DIR" "$LIVE_DIR"
fi
chown -h allsky:allsky "$LIVE_DIR"

timeout 420 /usr/local/bin/allsky-ha-apt-persist.sh restore || true

# Reinstalled packages (e.g. systemd) must never replace the systemctl shim.
ln -sf /usr/local/bin/systemctl /usr/bin/systemctl
