#!/bin/sh
# s6 oneshot "up" target for allsky-ha-first-run. Runs as root by
# default (s6-rc oneshots do), but install.sh and allsky-ha-first-run.sh
# assume a normal, non-root user with passwordless sudo for the specific
# commands that need root (the usual Raspberry Pi OS setup) — some
# installers also just refuse to run at all as root. `su -l` drops to
# the allsky user with a proper login environment (HOME, etc.) before
# handing off to the real first-run script.
#
# /dev/dma_heap/* permissions: NOT fixed here, can't be — confirmed on
# real Pi 5 hardware that this container's /dev is mounted read-only
# (chmod fails with "Read-only file system" even as root), and
# /dev/dma_heap/* is mode 0600 root:root (no group bits at all), so no
# in-container chmod/chgrp/ACL on the node itself can work. Fixed
# instead via `setcap cap_dac_read_search+ep` on the specific camera
# binaries in the Dockerfile (see its own comment) plus
# `DAC_READ_SEARCH` in config.yaml's `privileged:` list.
#
# /dev/video*/dev/media* permissions: THAT capability only bypasses
# read checks, not the O_RDWR these need, so fix them the ordinary
# way instead — group membership. Confirmed on real Pi 5 hardware
# these nodes are group-owned (mode 0660), but by whatever GID the
# HOST happens to use for its "video"-equivalent group, which varies
# between Raspberry Pi OS versions/hosts and isn't knowable at image
# build time — so add the "allsky" user to a (possibly new) group
# matching /dev/video0's actual GID at container start, not a
# hardcoded one. This has to re-run on every container start, not
# just first-run: a fresh container gets fresh device nodes each
# time, and group membership from a previous start's /etc/group
# doesn't carry over the container image rebuild/restart either.
video_gid="$(stat -c '%g' /dev/video0 2>/dev/null || true)"
if [ -n "${video_gid}" ]; then
    video_group="$(getent group "${video_gid}" | cut -d: -f1)"
    if [ -z "${video_group}" ]; then
        video_group="allsky-video"
        groupadd -g "${video_gid}" "${video_group}" 2>/dev/null || true
    fi
    usermod -aG "${video_group}" allsky 2>/dev/null || true
fi

exec su -s /bin/sh -l allsky -c /usr/local/bin/allsky-ha-first-run.sh
