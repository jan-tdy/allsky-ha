#!/bin/bash
# s6 oneshot: clear a stale/empty saveImage.sh PID lock on every boot,
# independently of whether the unattended install.sh run that follows
# (in allsky-ha-first-run.sh) succeeds or fails.
#
# History (0.5.34): this cleanup used to live inline in
# allsky-ha-first-run.sh, with allsky-ha-watchdog depending on that
# whole script succeeding, so the watchdog would not start cleaning up
# a *stale* lock before a real, currently-running saveImage.sh could be
# killed by a premature restart. But install.sh legitimately exits
# non-zero on a first run with no camera attached yet (see
# allsky-ha-first-run.sh), and that script's own lines 371-377 already
# enable+start the core services (lighttpd, php-fpm, rsyslog, allsky,
# allskyperiodic, allskyserver) *before* ever invoking install.sh. So
# gating the watchdog's own startup on install.sh's exit code left
# those already-enabled, already-running services with no watchdog
# crash-recovery for the rest of that boot whenever install.sh failed
# (Codex review finding on PR #31). 0.5.35 splits the lock cleanup out
# into this own oneshot, which always exits 0, keeping the original
# ordering guarantee (cleanup before the watchdog's first lock check)
# without tying the watchdog's startup to install.sh's success at all.
set -u

ALLSKY_HOME="${ALLSKY_HOME:-/home/allsky/allsky}"
rm -f "${ALLSKY_HOME}/tmp/saveImage-pid.txt" 2>/dev/null || true

exit 0
