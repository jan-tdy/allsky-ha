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
SAVEIMAGE_LOCK="${ALLSKY_HOME}/tmp/saveImage-pid.txt"

mkdir -p "$ENABLED_DIR"

# 0.5.35: tracks whether $SAVEIMAGE_LOCK was ALREADY seen empty on the
# previous loop iteration — see the empty-lock check below for why.
saveimage_lock_was_empty="false"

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

    # 0.5.35: self-heal an invalid (empty) saveImage.sh lock at RUNTIME,
    # not just at boot. Codex review caught a real gap in the 0.5.34
    # first-run-only cleanup: if saveImage.sh is force-killed (e.g. by
    # an OOM kill, or manual intervention) mid-write to this file AFTER
    # first-run has already completed for this boot, the empty lock
    # then survives and Allsky's own one_instance() (scripts/
    # functions.sh) keeps rejecting every future capture until the
    # add-on is fully restarted — exactly the stuck-Live-View symptom
    # 0.5.34 fixed, just re-triggered later in the same boot. An EMPTY
    # lock file can never be valid (one_instance() always writes a real
    # PID into it)...
    #
    # ...EXCEPT for one narrow, genuinely transient window: Codex review
    # caught that one_instance() itself (`echo "${PID}" > "${PID_FILE}"`)
    # opens this file with truncation (">"), which can momentarily
    # create a legitimate, real, in-progress capture's lock as a
    # zero-byte file an instant before the PID is actually written.
    # Deleting it in that exact instant would be worse than the bug
    # this is meant to fix: the live writer's own file descriptor still
    # points at the now-unlinked inode (its own write still succeeds,
    # harmlessly, into a detached, un-findable file), while a SECOND,
    # brand new saveImage.sh invocation would then find no lock file at
    # all, create its own, and run fully concurrently with the first —
    # exactly the data-corruption scenario one_instance() exists to
    # prevent in the first place. A real write like this completes in
    # microseconds, so only remove an empty lock once it has been seen
    # empty on two consecutive checks ~10s apart — overwhelmingly long
    # enough to tell a stuck, invalid lock (0.5.34's own actual bug)
    # apart from this narrow write-in-progress window.
    if [ -f "$SAVEIMAGE_LOCK" ] && [ ! -s "$SAVEIMAGE_LOCK" ]; then
        if [ "$saveimage_lock_was_empty" = "true" ]; then
            echo "[allsky-ha-watchdog] Removing empty/invalid saveImage.sh lock file (empty for two consecutive checks)."
            rm -f "$SAVEIMAGE_LOCK"
            saveimage_lock_was_empty="false"
        else
            saveimage_lock_was_empty="true"
        fi
    else
        saveimage_lock_was_empty="false"
    fi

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
