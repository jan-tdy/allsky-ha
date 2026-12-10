#!/bin/bash
# Runs once, on the container's first boot, as the "allsky" user, via the
# allsky-ha-first-run s6 oneshot (see allsky-ha-first-run-wrapper.sh,
# which drops to this user before exec'ing this script). It drives the
# real, unmodified upstream install.sh non-interactively (see the
# "whiptail" shim in this same directory for how that works) so that
# normal Allsky upgrades (through the Allsky WebUI's own "Update" button,
# which uses install.sh --update) keep working afterwards, per the design
# discussed in https://github.com/AllskyTeam/allsky/discussions/5717.
#
# Deliberately does NOT pass --skip/--skip2: in the pinned install.sh,
# those make install_webserver_et_al() and install_dependencies_etc()
# return before installing lighttpd/php-fpm/the compile toolchain — they
# exist for re-running on a machine that already has Allsky's packages,
# which a fresh container never does. Running the plain installer means
# it does its own apt-get installs and `make -C src`, same as on a Pi.
#
# install.sh also hard-exits if it detects no camera at all, so this
# add-on genuinely needs a camera attached and visible in the container
# before first-run can succeed — see DOCS.md.
set -uo pipefail

# Defensive default: nothing explicitly exports the image's
# `ENV ALLSKY_HOME=...` into this script's environment (it's invoked via
# `su -l`, which starts a fresh login environment).
ALLSKY_HOME="${ALLSKY_HOME:-/home/allsky/allsky}"

# The marker MUST live inside ${ALLSKY_HOME}, not ${HOME}: ${HOME}
# (/home/allsky) is in the container's disposable writable layer, while
# ${ALLSKY_HOME} is a symlink into /data/allsky (see
# allsky-ha-persist-init.sh), which survives an add-on image update. A
# marker outside the persisted tree would "forget" that install already
# ran on every image update, and re-running install.sh against an
# existing install can overwrite already-configured settings — the
# whiptail shim auto-answers its "already installed, continue?" prompt
# with "Yes".
MARKER="${ALLSKY_HOME}/.ha-install-complete"
LOG="/var/log/allsky-ha-first-run.log"

exec > >(tee -a "$LOG") 2>&1

if [ -f "$MARKER" ]; then
    echo "[allsky-ha] Allsky already installed (marker ${MARKER} present); skipping first-run install."
    exit 0
fi

source /usr/local/bin/allsky-ha-options.sh

echo "[allsky-ha] Starting unattended first-run install."
echo "[allsky-ha] hostname=${ALLSKY_HA_HOSTNAME} locale=${ALLSKY_HA_LOCALE} camera_type=${ALLSKY_HA_CAMERA_TYPE} timezone=${ALLSKY_HA_TIMEZONE:-<unset>}"

# --- hostname -------------------------------------------------------------
if command -v hostnamectl >/dev/null 2>&1; then
    sudo hostnamectl set-hostname "${ALLSKY_HA_HOSTNAME}" || \
        echo "[allsky-ha] WARN: hostnamectl failed, continuing with container's default hostname."
else
    sudo hostname "${ALLSKY_HA_HOSTNAME}" || true
fi

# --- locale ----------------------------------------------------------------
if ! locale -a 2>/dev/null | grep -qi "^$(echo "${ALLSKY_HA_LOCALE}" | tr -d '-' | sed 's/UTF8/UTF-8/')$"; then
    echo "[allsky-ha] Generating locale ${ALLSKY_HA_LOCALE}."
    echo "${ALLSKY_HA_LOCALE} UTF-8" | sudo tee -a /etc/locale.gen >/dev/null
    sudo locale-gen "${ALLSKY_HA_LOCALE}" || \
        echo "[allsky-ha] WARN: locale-gen failed for ${ALLSKY_HA_LOCALE}, continuing anyway."
fi
export LANG="${ALLSKY_HA_LOCALE}"
export LANGUAGE="${ALLSKY_HA_LOCALE%%.*}:en"
export LC_ALL="${ALLSKY_HA_LOCALE}"

# --- timezone ----------------------------------------------------------------
# No systemd/dbus in this container (see Dockerfile), so no timedatectl —
# set it the plain Debian way instead.
if [ -n "${ALLSKY_HA_TIMEZONE}" ]; then
    if [ -f "/usr/share/zoneinfo/${ALLSKY_HA_TIMEZONE}" ]; then
        sudo ln -sf "/usr/share/zoneinfo/${ALLSKY_HA_TIMEZONE}" /etc/localtime
        echo "${ALLSKY_HA_TIMEZONE}" | sudo tee /etc/timezone >/dev/null
    else
        echo "[allsky-ha] WARN: unknown timezone ${ALLSKY_HA_TIMEZONE} (no /usr/share/zoneinfo/${ALLSKY_HA_TIMEZONE}), leaving unset."
    fi
fi

# --- run the unmodified upstream installer, unattended ---------------------
cd "${ALLSKY_HOME}" || { echo "[allsky-ha] ERROR: ${ALLSKY_HOME} not found."; exit 1; }

export ALLSKY_HA_UNATTENDED=1
export ALLSKY_HA_DEFAULT_INPUT="${ALLSKY_HA_HOSTNAME}"
# Tried in order against each menu's tags (locale codes, camera types,
# ...), first match wins; a menu whose tags match none of these falls
# back to its first-listed option (see the "whiptail" shim). Locale
# variants are listed first: install.sh's locale-selection dialog is
# also a --menu, and if the shim picked a locale other than the one
# already exported below, install.sh treats that as a locale change,
# asks to reboot, gets "No" from this same shim (containers shouldn't
# self-reboot) — and then EXITS 0 without finishing the rest of the
# install. Matching the locale menu correctly avoids that path entirely.
export ALLSKY_HA_MENU_PREFERENCE="${ALLSKY_HA_LOCALE},${ALLSKY_HA_LOCALE%%.*},${ALLSKY_HA_CAMERA_TYPE}"
export PATH="/usr/local/bin:${PATH}"
export DEBIAN_FRONTEND=noninteractive

# --- camera device diagnostics ---------------------------------------------
# Printed unconditionally (success or not) so this shows up in the add-on's
# own Supervisor-visible log on every attempt, with no exec/terminal access
# into the container needed — see DOCS.md's "Host camera prerequisite":
# these nodes only exist if the CSI overlay loaded on the HOST, which this
# add-on cannot do or detect on its own.
echo "[allsky-ha] Camera device diagnostics (CSI overlay/host-side, see DOCS.md):"
echo "[allsky-ha]   /dev/video*: $(ls /dev/video* 2>&1 | tr '\n' ' ')"
echo "[allsky-ha]   /dev/media*: $(ls /dev/media* 2>&1 | tr '\n' ' ')"
if command -v v4l2-ctl >/dev/null 2>&1; then
    echo "[allsky-ha]   v4l2-ctl --list-devices:"
    v4l2-ctl --list-devices 2>&1 | sed 's/^/[allsky-ha]     /'
else
    echo "[allsky-ha]   (v4l2-ctl not installed; raw /dev listing above is all we have.)"
fi

# Run the exact probe install.sh's own determineCommandToUse() runs
# (timeout 120 "${CMD}" --timeout 1 --nopreview), but with our own
# stderr captured and printed unconditionally: install.sh itself calls
# this with IGNORE_ERRORS=true from inside get_connected_cameras(), so
# its real failure reason only ever reaches Allsky's OWN internal log
# (via display_msg --logonly), never this add-on's Supervisor-visible
# log. If the host-level diagnostics above show the sensor IS bound
# (e.g. dmesg has "Using sensor imx477 ... for capture"), the next
# place to look is here — a libcamera/pipeline-handler failure inside
# THIS container is a different problem from a missing host overlay.
if command -v rpicam-still >/dev/null 2>&1; then
    echo "[allsky-ha]   rpicam-still --list-cameras:"
    rpicam-still --list-cameras 2>&1 | sed 's/^/[allsky-ha]     /'
    PROBE_OUT="$(timeout 120 rpicam-still --timeout 1 --nopreview -o /tmp/allsky-ha-camera-probe.jpg 2>&1)"
    PROBE_RC=$?
    # rpicam-still is setuid root (see Dockerfile's dma_heap comment), so the
    # file it just created is root-owned; this script runs as the
    # unprivileged "allsky" user, and /tmp's sticky bit means only the
    # owner (or root) may unlink a file there — plain `rm -f` fails with
    # "Operation not permitted" (harmless, but noisy). `sudo rm -f` instead.
    sudo rm -f /tmp/allsky-ha-camera-probe.jpg
    echo "[allsky-ha]   rpicam-still --timeout 1 --nopreview exit code: ${PROBE_RC}"
    echo "${PROBE_OUT}" | sed 's/^/[allsky-ha]     /'
elif command -v libcamera-still >/dev/null 2>&1; then
    echo "[allsky-ha]   libcamera-still --list-cameras:"
    libcamera-still --list-cameras 2>&1 | sed 's/^/[allsky-ha]     /'
else
    echo "[allsky-ha]   Neither rpicam-still nor libcamera-still found on PATH."
fi

echo "[allsky-ha] Launching upstream install.sh (unattended via whiptail shim)."
install_rc=0
# install.sh is explicitly designed to be re-run until it finishes (see the
# STATUS_NO_FINISH_REBOOT comment below) — so far that re-run only ever
# happened by the user restarting the whole add-on by hand. Real Pi 5
# hardware testing found a `capture_RPi` segfault (RET=139) while saving
# camera capabilities right after install.sh's own earlier camera-detection
# probe had just opened and closed the same CSI camera — a classic
# open-right-after-close race on the Pi's CSI/ISP hardware, not a logic
# bug: re-running install.sh from scratch (i.e. exactly what manually
# restarting the add-on did) made it get further each time, consistent
# with a transient, not permanent, failure. So retry in-process here,
# a bounded number of times, instead of making the user restart the whole
# container by hand for every attempt.
INSTALL_MAX_ATTEMPTS=3
attempt=1
while :; do
    [ "$attempt" -gt 1 ] && echo "[allsky-ha] Retrying install.sh (attempt ${attempt}/${INSTALL_MAX_ATTEMPTS})..."

    # install.sh's own output also goes into this attempt-only file (as
    # well as $LOG, via the script-wide `exec` redirection above), so the
    # status scan right below can look at just THIS attempt — $LOG
    # accumulates across every container start/attempt and is never
    # truncated, so scanning it directly would let a stale failure from an
    # earlier attempt/boot fail a later, genuinely successful run.
    RUN_LOG="$(mktemp /tmp/allsky-ha-install-run.XXXXXX)"
    ./install.sh 2>&1 | tee -a "$RUN_LOG"
    install_rc="${PIPESTATUS[0]}"

    # install.sh can exit 0 ("success") while having actually stopped early —
    # e.g. STATUS_NO_REBOOT when it declines its own locale-change reboot
    # prompt, or STATUS_NOT_CONTINUE if a menu got cancelled — without having
    # run web-server setup, dependency installs, or the compile step. Exit
    # code alone can't tell these apart from a genuine full install, so also
    # scan this attempt's own output for its status text.
    #
    # STATUS_NO_FINISH_REBOOT ("but the Pi needs a reboot") is its own case,
    # and on a FRESH install it's the NORMAL path, not an edge case: upstream
    # only clears its REBOOT_NEEDED flag on an in-place upgrade from a recent
    # prior version (is_reboot_needed()), so a first-ever install always
    # reaches do_done() with REBOOT_NEEDED still "true" and exits 0 here
    # *before* install.sh ever starts Allsky's capture. Re-running is what
    # actually finishes it: on that next run, install.sh's
    # handle_prior_installation() sees the saved STATUS_NO_FINISH_REBOOT
    # status and shows a different, one-time "have you already performed
    # those steps?" dialog, which the whiptail shim now answers "Yes" to
    # (see that script) — THAT run calls install.sh's own start_Allsky and
    # marks the install complete. So this status must also be treated as
    # "not finished yet" here, the same as the other two — and the retry
    # loop below now handles that re-run itself, in-process.
    if [ "$install_rc" -eq 0 ] && grep -qiE \
            'elected not to reboot|none selected|must reboot|desired locale not found|the Pi needs a reboot' \
            "$RUN_LOG"; then
        echo "[allsky-ha] install.sh exited 0 but its own output shows it stopped early"
        echo "[allsky-ha] (declined reboot / cancelled menu / needs-reboot checkpoint), not finished."
        install_rc=1
    fi
    rm -f "$RUN_LOG"

    [ "$install_rc" -eq 0 ] && break
    [ "$attempt" -ge "$INSTALL_MAX_ATTEMPTS" ] && break
    attempt=$((attempt + 1))
    sleep 15
done

if [ "$install_rc" -eq 0 ]; then
    echo "[allsky-ha] install.sh finished successfully."
    date > "$MARKER"
else
    rc="$install_rc"
    echo "[allsky-ha] ERROR: install.sh did not complete after ${INSTALL_MAX_ATTEMPTS} attempts (status ${rc})."
    echo "[allsky-ha] If no camera is attached/detected, this is expected: install.sh"
    echo "[allsky-ha] refuses to continue without one. Attach a camera and restart the add-on."
    echo "[allsky-ha] No marker file written, so this will retry on next container start."
    echo "[allsky-ha] You can also run it by hand: 'ha addons terminal allsky' or 'docker exec -it addon_local_allsky bash', then re-run as the allsky user:"
    echo "[allsky-ha]   su - allsky -c 'cd ${ALLSKY_HOME} && ALLSKY_HA_UNATTENDED=1 ./install.sh'"
    echo "[allsky-ha] or drop ALLSKY_HA_UNATTENDED to get the real interactive whiptail dialogs over a TTY instead."
    exit "$rc"
fi
