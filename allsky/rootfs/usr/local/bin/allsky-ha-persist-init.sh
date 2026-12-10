#!/bin/bash
# Runs as root on EVERY container start, before allsky-ha-first-run.sh
# AND before allsky-ha-watchdog, via the allsky-ha-init oneshot both of
# those depend on. Despite the filename, it now does two unrelated
# things, both needed before anything camera-related runs:
#
# 1. Brings up a one-shot udevd + coldplug so libcamera's device
#    enumerator can find CSI cameras at all (see the block below).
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
# initialized — and that database is written by a running udevd
# processing device events, not just by the sysfs nodes existing. This
# container never runs udevd by default, so that database is always
# empty, and libcamera finds zero cameras regardless of permissions or
# capabilities (media-ctl/v4l2-ctl are unaffected because they talk to
# the device nodes directly and don't consult udev's database at all).
#
# Fix: do a one-shot udevd + coldplug on every container start, before
# anything camera-related runs (install.sh's probe and the long-running
# capture service both depend on this, which is why it lives here in the
# init step both of them depend on, not in allsky-ha-first-run.sh).
# Device nodes are fresh every container start, so this can't be
# skipped after the first run the way the Allsky install itself can.
UDEVD=""
for candidate in /lib/systemd/systemd-udevd /usr/lib/systemd/systemd-udevd \
                  /sbin/udevd /lib/udev/udevd /usr/lib/udev/udevd; do
    if [ -x "${candidate}" ]; then
        UDEVD="${candidate}"
        break
    fi
done
if [ -n "${UDEVD}" ]; then
    mkdir -p /run/udev
    if "${UDEVD}" --daemon; then
        udevadm trigger --action=add || echo "[allsky-ha] WARNING: udevadm trigger failed." >&2
        udevadm settle --timeout=10 || echo "[allsky-ha] WARNING: udevadm settle timed out." >&2
    else
        echo "[allsky-ha] WARNING: ${UDEVD} --daemon failed to start; libcamera-based CSI camera detection will likely fail (see DOCS.md's 'Device access' section)." >&2
    fi
else
    echo "[allsky-ha] WARNING: no udevd binary found; libcamera-based CSI camera detection will likely fail (see DOCS.md's 'Device access' section)." >&2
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
