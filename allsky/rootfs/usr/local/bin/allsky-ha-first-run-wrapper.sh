#!/bin/sh
# s6 oneshot "up" target for allsky-ha-first-run. Runs as root by
# default (s6-rc oneshots do), but install.sh and allsky-ha-first-run.sh
# assume a normal, non-root user with passwordless sudo for the specific
# commands that need root (the usual Raspberry Pi OS setup) — some
# installers also just refuse to run at all as root. `su -l` drops to
# the allsky user with a proper login environment (HOME, etc.) before
# handing off to the real first-run script.
#
# Camera device nodes (confirmed on real Pi 5 hardware: /dev/video*,
# /dev/media*, and /dev/dma_heap/*) come from the container's own fresh
# /dev on every start, owned root:video/root:root with group-only
# permissions. The "allsky" user has no supplementary groups (just a
# plain `useradd -m`), so even though `full_access: true` gives this
# add-on's cgroup the right to open these devices at all, the "allsky"
# user's own DAC permissions on the device files still say no —
# confirmed by `v4l2-ctl --list-devices` logging "Permission denied" on
# /dev/video0 and rpicam-still logging "Could not open any dmaHeap
# device" in allsky-ha-first-run.sh's diagnostics, despite the sensor
# being correctly bound at the kernel level (dmesg). Matching GIDs would
# be more surgical, but the host's video/render GIDs aren't known ahead
# of time, so just open these specific nodes up for everyone. This has
# to re-run on every container start, not just first-run: a fresh
# container gets fresh (default-permission) device nodes each time, and
# Allsky's ongoing capture process (not just install.sh) needs this too.
#
# NOT suppressing stderr here on purpose: a first attempt at this
# swallowed chmod's own errors (2>/dev/null), and on real hardware the
# "allsky" user still got "Permission denied" afterwards with no clue
# why in this add-on's log — chmod itself may be failing (e.g. /dev
# bind-mounted read-only, or a cgroup/LSM denial that looks like EPERM
# rather than a plain DAC issue), not just being a no-op. Print
# precisely what we attempted and the before/after permissions so the
# next failure is diagnosable from the Supervisor log alone.
echo "[allsky-ha] Fixing up camera device permissions for the allsky user:"
ls -la /dev/video0 /dev/media0 /dev/dma_heap/ 2>&1 | sed 's/^/[allsky-ha]   before: /'
chmod -v a+rw /dev/video* /dev/media* /dev/dma_heap/* 2>&1 | sed 's/^/[allsky-ha]   /'
ls -la /dev/video0 /dev/media0 /dev/dma_heap/ 2>&1 | sed 's/^/[allsky-ha]   after:  /'

exec su -s /bin/sh -l allsky -c /usr/local/bin/allsky-ha-first-run.sh
