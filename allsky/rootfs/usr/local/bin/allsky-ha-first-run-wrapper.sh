#!/bin/sh
# s6 oneshot "up" target for allsky-ha-first-run. Runs as root by
# default (s6-rc oneshots do), but install.sh and allsky-ha-first-run.sh
# assume a normal, non-root user with passwordless sudo for the specific
# commands that need root (the usual Raspberry Pi OS setup) — some
# installers also just refuse to run at all as root. `su -l` drops to
# the allsky user with a proper login environment (HOME, etc.) before
# handing off to the real first-run script.
#
# Camera device permissions (/dev/video*, /dev/media*, /dev/dma_heap*):
# NOT fixed here. Confirmed on real Pi 5 hardware that this container's
# /dev is mounted read-only (chmod on these nodes fails with "Read-only
# file system" even as root), and /dev/dma_heap/* is mode 0600
# root:root (no group bits at all) — no in-container chmod/chgrp/ACL on
# the device nodes themselves can work. Fixed instead via `setcap
# cap_dac_override+ep` on the specific camera binaries in the
# Dockerfile (see its own comment) plus `DAC_OVERRIDE` in config.yaml's
# `privileged:` list — that grants those binaries the capability to
# bypass Unix file permission checks entirely, independent of /dev's
# own (unfixable, from in here) permissions.
exec su -s /bin/sh -l allsky -c /usr/local/bin/allsky-ha-first-run.sh
