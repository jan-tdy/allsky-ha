#!/bin/bash
# Runs as the s6 longrun "allsky-ha-watchdog" for the whole life of the
# container. There is no real systemd here (see /usr/local/bin/systemctl's
# own comments for why), so nothing restarts a crashed service and
# nothing re-starts "enabled" services after a plain container restart on
# its own — this loop is what does both, in place of systemd's
# multi-user.target + Restart=.
#
# It intentionally does NOT wait for allsky-ha-first-run to finish: on
# the very first boot nothing is "enabled" yet (install.sh enables
# lighttpd/php-fpm/rsyslog/Allsky's own services itself, partway through
# its own run, via the systemctl shim), so this loop finds nothing to do
# until then. On every boot AFTER the first, the enabled markers from the
# previous run already exist, so this starts them immediately rather
# than waiting on allsky-ha-first-run (which, on a non-first boot, just
# checks its completion marker and exits right away anyway — but there's
# no reason to serialize behind it).
set -u

# PERSISTENT (under /data) — must match the systemctl shim's own
# ENABLED_DIR exactly. See that script's comment (0.5.17) for why this
# moved out of /etc: real hardware testing found services correctly
# baked into the image (0.5.16) still never started, because the
# "enabled" bookkeeping this loop reads was being thrown away on every
# container recreate and install.sh (the only thing that ever calls
# `systemctl enable`) never runs a second time once this add-on's own
# persistent install-complete marker exists.
ENABLED_DIR="/data/allsky-ha-enabled.d"
CHECK_INTERVAL=10

mkdir -p "$ENABLED_DIR"

echo "[allsky-ha-watchdog] Starting; checking enabled services every ${CHECK_INTERVAL}s."

while :; do
    if [ -d "$ENABLED_DIR" ]; then
        for marker in "$ENABLED_DIR"/*; do
            [ -e "$marker" ] || continue
            name="$(basename "$marker")"
            if ! /usr/local/bin/systemctl is-active "$name" >/dev/null 2>&1; then
                echo "[allsky-ha-watchdog] ${name} is enabled but not running; starting it."
                /usr/local/bin/systemctl start "$name"
            fi
        done
    fi
    sleep "$CHECK_INTERVAL"
done
