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

# Set by allsky-ha-api.py when capture was stopped from Home Assistant.
PAUSE_FLAG="/run/allsky-ha-api/paused"

# Defensive default, same as allsky-ha-first-run.sh's own.
ALLSKY_HOME="${ALLSKY_HOME:-/home/allsky/allsky}"

mkdir -p "$ENABLED_DIR"

apt_save_tick=0

# first-run touches this once it has finished regenerating configs and
# restarting the core services. Starting services before that only races
# its restart, which can leave php-fpm unable to bind its socket.
REGEN_DONE_FLAG="/run/allsky-ha-regen-done"
REGEN_WAIT_MAX=120
regen_waited=0

echo "[allsky-ha-watchdog] Starting; checking enabled services every ${CHECK_INTERVAL}s."

while :; do
    # 0.5.24: re-read the add-on's own `watchdog` option every
    # iteration (not just once at startup), so toggling it in the
    # add-on's configuration takes effect on the add-on's next restart
    # without needing an image rebuild. Added after a user asked for
    # this to be optional: clicking Allsky's own WebUI "Stop" button
    # (as opposed to "Disable") only calls `systemctl stop`, so the
    # service stays marked "enabled" here — without this toggle, this
    # loop would start it right back up again within ~10s, fighting a
    # plain manual Stop. "Restart" is unaffected either way, since it
    # also calls "stop" then "start" itself. Default true (self-heals a
    # crashed service after a fresh install/restart); turn off if you
    # want Allsky's own Stop/Restart WebUI buttons to behave exactly as
    # they do on a real Pi (no real systemd there to auto-restart
    # anything either).
    # shellcheck disable=SC1091
    source /usr/local/bin/allsky-ha-options.sh 2>/dev/null

    # An empty one_instance() lock (saveImage, timelapse, uploads) is never
    # valid and blocks that job forever; clear it once it is 30s old.
    /usr/local/bin/allsky-ha-lock-cleanup.sh empty

    # Record packages installed since the image was built (e.g. by Allsky's
    # WebUI "Update") so they get reinstalled after a container recreate.
    apt_save_tick=$(( (apt_save_tick + 1) % 6 ))
    if [ "$apt_save_tick" -eq 0 ]; then
        /usr/local/bin/allsky-ha-apt-persist.sh save >/dev/null 2>&1
    fi

    if [ "$apt_save_tick" -eq 3 ]; then
        /usr/local/bin/allsky-ha-fix-perms.sh >/dev/null 2>&1
    fi

    if [ ! -e "$REGEN_DONE_FLAG" ] && [ "$regen_waited" -lt "$REGEN_WAIT_MAX" ]; then
        regen_waited=$(( regen_waited + CHECK_INTERVAL ))
        sleep "$CHECK_INTERVAL"
        continue
    fi

    if [ "${ALLSKY_HA_WATCHDOG:-true}" = "true" ] && [ -d "$ENABLED_DIR" ]; then
        for marker in "$ENABLED_DIR"/*; do
            [ -e "$marker" ] || continue
            name="$(basename "$marker")"
            if [ "$name" = "allsky.service" ] && [ -e "$PAUSE_FLAG" ]; then
                continue
            fi
            if ! /usr/local/bin/systemctl is-active "$name" >/dev/null 2>&1; then
                echo "[allsky-ha-watchdog] ${name} is enabled but not running; starting it."
                /usr/local/bin/systemctl start "$name"
            fi
        done
    fi
    sleep "$CHECK_INTERVAL"
done
