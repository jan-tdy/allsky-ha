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

source /usr/local/bin/allsky-ha-options.sh

# 0.5.19: export LANG here already, BEFORE the "ensure core services"
# block below (not just in the "locale" section further down, which
# only runs on a fresh install and anyway runs AFTER that block). Real
# hardware testing found lighttpd failing to (re)start on every boot
# after the very first with "Undefined env variable: LANG" / a config
# parser error: Allsky's own lighttpd.conf.repo template has
# `"LANG" => env.LANG` in its setenv.add-environment block, and lighttpd
# reads that from ITS OWN process environment at start time — if LANG
# isn't exported yet when we enable/start lighttpd below, this always
# fails, every single boot (this add-on's own first-run script, not a
# one-off issue with how the bug was manually reproduced over `docker
# exec`). Doesn't need full locale generation (further down) first,
# just the plain env var set to a non-empty value.
export LANG="${ALLSKY_HA_LOCALE}"

# 0.5.35: export these directly here too, not just as this image's
# container-wide `ENV` (Dockerfile) — Codex review caught a real gap in
# the 0.5.34/0.5.35 sudo `env_keep` / php-fpm `clear_env` fixes: this
# very script is itself invoked via `su -l allsky` (a LOGIN shell,
# allsky-ha-first-run-wrapper.sh's own last line), and `-l` discards the
# calling process's environment (Docker's own container-wide `ENV`
# included) before this script's own code ever runs — the same
# category of "environment lost crossing a boundary" problem as the
# sudo/php-fpm ones, just one hop earlier, and one our `env_keep` fix
# can't reach: there's nothing left for `sudo` to preserve by the time
# this script makes its own `sudo systemctl start/restart` calls for
# allsky.service and php8.2-fpm.service. Exporting the known values
# directly, right here, means every downstream `sudo` call this script
# itself makes has them to carry through — and once php8.2-fpm's own
# MASTER process has been started this way, `clear_env = no` (set
# below) correctly passes them on to every php-fpm WORKER too.
export BLINKA_FORCECHIP="BCM2712"
export BLINKA_FORCEBOARD="RASPBERRY_PI_5"

# --- hostname / locale / timezone (every boot) --------------------------------
# /etc/localtime, /etc/timezone, /etc/locale.gen and the hostname live in the
# container's writable layer, so they have to be re-applied on every start.
# No systemd here, so hostnamectl only prints "System has not been booted".
if sudo hostname "${ALLSKY_HA_HOSTNAME}" 2>/dev/null; then
    grep -q "[[:space:]]${ALLSKY_HA_HOSTNAME}$" /etc/hosts \
        || echo "127.0.1.1	${ALLSKY_HA_HOSTNAME}" | sudo tee -a /etc/hosts >/dev/null
fi

want_locale="$(echo "${ALLSKY_HA_LOCALE}" | tr -d '-' | tr '[:upper:]' '[:lower:]')"
if ! locale -a 2>/dev/null | tr -d '-' | tr '[:upper:]' '[:lower:]' | grep -qx "${want_locale}"; then
    echo "[allsky-ha] Generating locale ${ALLSKY_HA_LOCALE}."
    echo "${ALLSKY_HA_LOCALE} UTF-8" | sudo tee -a /etc/locale.gen >/dev/null
    sudo locale-gen "${ALLSKY_HA_LOCALE}" || \
        echo "[allsky-ha] WARN: locale-gen failed for ${ALLSKY_HA_LOCALE}, continuing anyway."
fi

# No systemd/dbus in this container, so no timedatectl.
if [ -n "${ALLSKY_HA_TIMEZONE}" ]; then
    if [ -f "/usr/share/zoneinfo/${ALLSKY_HA_TIMEZONE}" ]; then
        sudo ln -sf "/usr/share/zoneinfo/${ALLSKY_HA_TIMEZONE}" /etc/localtime
        echo "${ALLSKY_HA_TIMEZONE}" | sudo tee /etc/timezone >/dev/null
    else
        echo "[allsky-ha] WARN: unknown timezone ${ALLSKY_HA_TIMEZONE} (no /usr/share/zoneinfo/${ALLSKY_HA_TIMEZONE}), leaving unset."
    fi
fi

# 0.5.35: the stale/empty tmp/saveImage-pid.txt lock cleanup that used to
# run right here was moved out into its own always-succeeding s6 oneshot,
# allsky-ha-lock-cleanup.sh (see that file for the full history/rationale
# — one_instance()'s "Process  still has lock" forever-lock bug). It runs
# before both this script and allsky-ha-watchdog, same ordering as
# before, but no longer ties allsky-ha-watchdog's own startup to this
# script's (i.e. install.sh's) success/failure (0.5.35 Codex review
# finding on PR #31: install.sh legitimately exits non-zero when no
# camera is attached yet, and the "ensure core services" block directly
# below already starts lighttpd/php-fpm/rsyslog/allsky/etc. BEFORE
# install.sh ever runs — those already-running services need the
# watchdog's crash recovery regardless of whether install.sh itself goes
# on to succeed).

# 0.5.17: explicitly (re-)enable and start the core services on EVERY
# boot, not just once. History: install.sh itself is the only thing
# that ever calls `systemctl enable` on lighttpd/php-fpm/rsyslog/
# avahi-daemon/allsky.service, and it only runs once (gated by the
# $MARKER check right below) — real hardware testing found that even
# after 0.5.16 baked the packages themselves into the image, and 0.5.17
# moved the "enabled" bookkeeping to persistent /data (see the
# systemctl shim's own comment), a container that skips install.sh
# entirely (every boot after the very first) never calls `enable` at
# all, so there was nothing for allsky-ha-watchdog.sh to even look at.
# Doing it here, unconditionally, on every boot, means these services
# come up correctly regardless of which branch below this point runs.
# `sudo` matches how install.sh itself invokes these same systemctl
# calls (lighttpd/php-fpm/etc. bind privileged ports or need root
# initially before dropping privileges); a unit that doesn't exist yet
# (e.g. allsky.service before install.sh has ever run) just logs the
# systemctl shim's own harmless "no unit file found" and moves on.
#
# Before that: Allsky's own `config_repo/Makefile install` target is
# what actually WRITES the allsky.service/allskyperiodic.service/
# allskyserver.service unit files (plus its udev rule, logrotate and
# rsyslog config) — install.sh's own install_dependencies_etc() runs it
# once, via `sudo make install`, same non-persistent-/etc-across-a-
# container-recreate problem as everything else in this history. Unlike
# the apt packages (0.5.16), these can't be baked into the image at
# build time — they're templated per-install (owner, paths) — so
# instead just re-run the same, idempotent `make install` here, every
# boot, before trying to enable/start anything that depends on it. Safe
# to run even before install.sh has ever run once (config_repo/ is part
# of Allsky's own source tree, present from the image seed): it only
# (re)writes config/unit files, touches nothing camera- or
# settings-related.
if [ -d "${ALLSKY_HOME}/config_repo" ]; then
    echo "[allsky-ha] Re-installing Allsky's systemd units/udev rule/logging config (idempotent; regenerates anything lost to a container recreate)."
    ( cd "${ALLSKY_HOME}/config_repo" && sudo make install ) 2>&1 | sed "s/^/[allsky-ha]   /"
    sudo /usr/local/bin/systemctl daemon-reload 2>&1 | sed "s/^/[allsky-ha]   /"
fi

# 0.5.27: same story again, yet another file — install.sh's own
# create_sudoers() (scripts/installUpgradeFunctions.sh) templates
# config_repo/sudoers.repo -> /etc/sudoers.d/allsky once, during its own
# one-time run. Without it, only the "allsky" user has passwordless
# sudo (granted by this add-on's own Dockerfile) — the WebUI itself,
# running as www-data, has NONE, even though dozens of Allsky's own PHP
# pages call `sudo ...` as www-data: Stop/Start/Reload the allsky
# service, clearing System Messages (includes/messageutil.php's
# `sudo rm -f`), config backup/restore, WiFi/DHCP, i2c, etc.
# /etc/sudoers.d is non-persistent — same bug class as everything else
# in this history. Confirmed on real hardware: the WebUI's "System
# Messages" Clear button silently did nothing, because www-data isn't
# in sudoers so its `sudo rm -f` always failed. Regenerate it every
# boot from Allsky's own persistent template, with the same `sed`
# substitutions create_sudoers() uses, and validate with `visudo -cf`
# before installing so a malformed file can never lock out sudo.
REPO_SUDOERS_FILE="${ALLSKY_HOME}/config_repo/sudoers.repo"
if [ -f "${REPO_SUDOERS_FILE}" ]; then
    echo "[allsky-ha] Regenerating /etc/sudoers.d/allsky (www-data needs passwordless sudo for many WebUI actions; idempotent)."
    ALLSKY_SCRIPTS="${ALLSKY_HOME}/scripts"
    ALLSKY_UTILITIES="${ALLSKY_SCRIPTS}/utilities"
    TMP_SUDOERS="/tmp/allsky-ha-sudoers.$$"
    sed \
        -e "s;XX_ALLSKY_OWNER_XX;allsky;" \
        -e "s;XX_ALLSKY_SCRIPTS_XX;${ALLSKY_SCRIPTS};" \
        -e "s;XX_ALLSKY_UTILITIES_XX;${ALLSKY_UTILITIES};" \
        "${REPO_SUDOERS_FILE}" > "${TMP_SUDOERS}"
    # 0.5.35: sudo's own default `env_reset` behaviour strips almost
    # every environment variable (BLINKA_FORCECHIP/BLINKA_FORCEBOARD,
    # see this image's own ENV, included) before running the target
    # command as the new user — this is sudo's own well-documented
    # default, nothing to do with this add-on's own sudoers.d file
    # specifically. Every path that (re)starts allsky.service goes
    # through a `sudo systemctl ...` call somewhere: Allsky's own WebUI
    # (html/includes/allskySettings.php, running as www-data),
    # allsky-ha-watchdog.sh, and this very script, all alike. Without an
    # explicit `env_keep`, Module Manager's "import board" fix (0.5.32)
    # only ever worked by accident, when a process happened to reach
    # python3 through a chain with no sudo boundary in it at all.
    # Confirmed on real hardware: a live, currently-running allsky.sh
    # (started via `sudo systemctl restart`) had NEITHER variable in its
    # own /proc/<pid>/environ, reproducing the exact same "import board"
    # NotImplementedError this add-on had already fixed once. `env_keep`
    # is a `Defaults` line, which applies regardless of which user or
    # command invokes sudo — one line here covers every one of those
    # call sites at once.
    echo 'Defaults env_keep += "BLINKA_FORCECHIP BLINKA_FORCEBOARD"' >> "${TMP_SUDOERS}"
    if sudo visudo -cf "${TMP_SUDOERS}" >/dev/null 2>&1; then
        sudo install -m 0644 "${TMP_SUDOERS}" /etc/sudoers.d/allsky
    else
        echo "[allsky-ha] ERROR: generated sudoers file failed validation; leaving /etc/sudoers.d/allsky untouched." >&2
    fi
    rm -f "${TMP_SUDOERS}"
fi

# 0.5.26: same story again, yet another file — install.sh's own
# create_allsky_logs() (install.sh) chmod 664 + chgrp's
# /var/log/allsky.log and /var/log/allskyperiodic.log once, during its
# own one-time run, so the WebUI (running as www-data, a different
# user/group than "allsky") can read them on the System -> Logs page.
# /var/log is non-persistent — same bug class as everything else in
# this history. Confirmed on real hardware: the WebUI's own Logs page
# showed "Unable to read the log file. Check file path and permissions
# for the web server user." rsyslog (started above) recreates these
# files itself on its own first write after a container recreate, with
# its own default (more restrictive) permissions — touch+chmod+chgrp
# them here too, every boot, so www-data can always read them
# regardless of whether rsyslog has written to them yet this boot.
sudo /usr/local/bin/allsky-ha-fix-perms.sh

echo "[allsky-ha] Fixing /var/log/allsky*.log permissions so the WebUI (www-data) can read them (idempotent)."
sudo touch /var/log/allsky.log /var/log/allskyperiodic.log
sudo chmod 664 /var/log/allsky.log /var/log/allskyperiodic.log
sudo chgrp allsky /var/log/allsky.log /var/log/allskyperiodic.log

# 0.5.22: same story again, different file — src/Makefile's own
# `install` target (run once by install.sh's install_dependencies_etc()
# via `make -C src install`) copies capture_RPi/capture_ZWO/keogram/
# startrails/uhubctl into ${ALLSKY_HOME}/bin (persistent — those are
# fine), but copies `sunwait` to the SYSTEM path /usr/bin (non-
# persistent, same bug class as everything else in this history).
# Without it, Allsky's own WebUI (html/includes/functions.php,
# initialize_variables()) calls `exec("sunwait ...")` to figure out
# day/night, gets an unexpected exit code back since the command isn't
# found, and crashes with an uncaught PHP error ("Call to a member
# function addMessage() on null") — confirmed on real hardware as the
# actual cause of a 500 from the WebUI once lighttpd/php-fpm themselves
# were both working correctly. `sunwait` itself was already compiled
# once (its sources are under ${ALLSKY_HOME}/src, persistent) — this
# just re-installs the existing binary, no recompile, so it's safe and
# cheap to run every boot, same pattern as everything else here.
if [ -x "${ALLSKY_HOME}/src/sunwait" ]; then
    echo "[allsky-ha] Re-installing sunwait to /usr/bin (idempotent; lost to a container recreate otherwise)."
    sudo install "${ALLSKY_HOME}/src/sunwait" /usr/bin/sunwait 2>&1 | sed "s/^/[allsky-ha]   /"
fi

# 0.5.32: pre-install `gpiod` into Allsky's own persistent venv.
# scripts/modules/allsky_shared.py (imported by every module, including
# ones with nothing to do with GPIO) unconditionally does `import
# board` (Adafruit Blinka). The FIRST time that runs, Blinka's own
# platformdetect notices `gpiod` (its actual GPIO backend on Linux)
# isn't installed and offers an INTERACTIVE "Install them into the
# current Python environment? [Y/n]" prompt on stdin — confirmed on
# real hardware. Allsky's own Module Manager calls this non-
# interactively (a PHP-spawned Python process with no TTY attached), so
# that prompt can only hang or fail, turning any module install into a
# generic "Failed to install <module>" in the WebUI with no useful
# detail. Installing gpiod into the venv ourselves, ahead of time, means
# Blinka's own check always finds it already there and this prompt
# never triggers. ${ALLSKY_HOME}/venv is itself persistent (under
# /data), so this is a one-time cost per venv, not per boot — but pip
# itself is the cheapest possible way to check "is this already
# installed", so running it unconditionally every boot (same pattern as
# everything else in this file) costs nothing once it's already there.
if [ -x "${ALLSKY_HOME}/venv/bin/pip" ]; then
    echo "[allsky-ha] Ensuring 'gpiod' is installed in Allsky's venv (idempotent; Blinka/board otherwise prompts interactively on first use, which hangs non-interactive callers like the Module Manager)."
    "${ALLSKY_HOME}/venv/bin/pip" install --quiet 'gpiod>=2.2.2,<3' 2>&1 | sed "s/^/[allsky-ha]   /"
fi

# 0.5.19: same story, different file — Allsky's own lighttpd vhost
# config (create_lighttpd_config_file() in installUpgradeFunctions.sh)
# is ALSO written straight to /etc/lighttpd/lighttpd.conf by install.sh,
# ALSO only once. Without this, lighttpd starts (0.5.17/0.5.18) but
# serves Debian's own placeholder page, not Allsky's WebUI — confirmed
# on real hardware. Regenerate it here too, every boot, from the exact
# same repo template and substitutions install.sh itself uses (all of
# these are fixed for this add-on's own layout, nothing install.sh-run-
# specific). Safe before install.sh has ever run (the template is part
# of the image seed); this only overwrites lighttpd's OWN config file,
# nothing camera- or settings-related.
REPO_LIGHTTPD_FILE="${ALLSKY_HOME}/config_repo/lighttpd.conf.repo"
if [ -f "${REPO_LIGHTTPD_FILE}" ]; then
    echo "[allsky-ha] Re-installing Allsky's lighttpd vhost config (idempotent)."
    ALLSKY_WEBUI="${ALLSKY_HOME}/html"
    ALLSKY_WEBSERVER_OWNER="www-data"
    ALLSKY_WEBSERVER_GROUP="www-data"
    ALLSKY_CURRENT_DIR="${ALLSKY_HOME}/tmp/current_images"
    ALLSKY_IMAGES="${ALLSKY_HOME}/images"
    ALLSKY_WEBSITE="${ALLSKY_WEBUI}/allsky"
    ALLSKY_WEB_LOGS="${ALLSKY_HOME}/config/logs/weblogs"
    ALLSKY_DOCUMENTATION="${ALLSKY_WEBUI}/docs"
    ALLSKY_OVERLAY="${ALLSKY_HOME}/config/overlay"
    ALLSKY_MY_OVERLAY_TEMPLATES="${ALLSKY_OVERLAY}/myTemplates"
    LIGHTTPD_TMP="$(mktemp /tmp/lighttpd.conf.XXXXXX)"
    sed \
        -e "s;XX_ALLSKY_WEBUI_XX;${ALLSKY_WEBUI};g" \
        -e "s;XX_ALLSKY_WEBSERVER_OWNER_XX;${ALLSKY_WEBSERVER_OWNER};g" \
        -e "s;XX_ALLSKY_WEBSERVER_GROUP_XX;${ALLSKY_WEBSERVER_GROUP};g" \
        -e "s;XX_ALLSKY_HOME_XX;${ALLSKY_HOME};g" \
        -e "s;XX_ALLSKY_CURRENT_DIR_XX;${ALLSKY_CURRENT_DIR};g" \
        -e "s;XX_ALLSKY_IMAGES_XX;${ALLSKY_IMAGES};g" \
        -e "s;XX_ALLSKY_WEBSITE_XX;${ALLSKY_WEBSITE};g" \
        -e "s;XX_ALLSKY_WEB_LOGS_XX;${ALLSKY_WEB_LOGS};g" \
        -e "s;XX_ALLSKY_DOCUMENTATION_XX;${ALLSKY_DOCUMENTATION};g" \
        -e "s;XX_ALLSKY_OVERLAY_XX;${ALLSKY_OVERLAY};g" \
        -e "s;XX_ALLSKY_MY_OVERLAY_TEMPLATES_XX;${ALLSKY_MY_OVERLAY_TEMPLATES};g" \
            "${REPO_LIGHTTPD_FILE}" > "${LIGHTTPD_TMP}"
    echo "# Allsky changes" >> "${LIGHTTPD_TMP}"
    sudo install -m 0644 "${LIGHTTPD_TMP}" /etc/lighttpd/lighttpd.conf
    rm -f "${LIGHTTPD_TMP}"
    sudo lighty-disable-mod fastcgi-php >/dev/null 2>&1
    sudo lighty-enable-mod fastcgi-php-fpm >/dev/null 2>&1
    # 0.5.21 fix: Debian's packaged lighttpd fastcgi-php-fpm.conf (not an
    # Allsky template — this is the package's own default, enabled by
    # lighty-enable-mod above) points at the generic socket path
    # "/run/php/php-fpm.sock", but php8.2-fpm's own pool config
    # (/etc/php/8.2/fpm/pool.d/www.conf) listens on the version-specific
    # "/run/php/php8.2-fpm.sock" — confirmed on real hardware: lighttpd
    # ran fine, php-fpm ran fine, but the WebUI returned 503 because
    # lighttpd could never connect to PHP ("No such file or directory"
    # on the generic path). Point lighttpd at the real socket path.
    # Idempotent; safe to run every boot, same as everything else here.
    for f in /etc/lighttpd/conf-enabled/*fastcgi-php-fpm* /etc/lighttpd/conf-available/*fastcgi-php-fpm*; do
        [ -f "$f" ] || continue
        sudo sed -i 's#/run/php/php-fpm\.sock#/run/php/php8.2-fpm.sock#' "$f"
    done
    # 0.5.35: php-fpm's own default `clear_env = yes` strips almost
    # every environment variable from its own WORKER processes (this
    # image's own ENV, BLINKA_FORCECHIP/BLINKA_FORCEBOARD included) -
    # the exact same category of problem the 0.5.34 sudo `env_keep` fix
    # addresses for `sudo systemctl ...` call sites, but this one is php-
    # fpm's own default, with no sudo involved at all. Allsky's own
    # Module Manager "Test" feature runs a module directly via PHP
    # (html/includes/moduleinstallerutil.php), as the www-data php-fpm
    # worker, with no sudo in between — confirmed on real hardware: even
    # with 0.5.34's sudo env_keep fix already deployed (and working for
    # the WebUI's own Start/Stop buttons and the normal capture/overlay
    # pipeline, both of which DO go through sudo systemctl), a Module
    # Manager "Test" still failed with the identical "import board"
    # NotImplementedError. `clear_env = no` is the simplest fix: it lets
    # ALL of php-fpm's own environment through to its workers (matching
    # this image's own container-wide ENV automatically) instead of
    # requiring every single variable to be named individually via
    # `env[NAME] = value`. Idempotent (sed only inserts the line if it
    # isn't already the uncommented, correct value); safe to run every
    # boot, same as everything else here.
    for f in /etc/php/8.2/fpm/pool.d/*.conf; do
        [ -f "$f" ] || continue
        if grep -q '^[[:space:]]*clear_env[[:space:]]*=' "$f"; then
            sudo sed -i 's/^[[:space:]]*clear_env[[:space:]]*=.*/clear_env = no/' "$f"
        else
            echo "clear_env = no" | sudo tee -a "$f" >/dev/null
        fi
    done
fi

# 0.5.20: `enable --now` for everything EXCEPT the services whose
# config we just (re)wrote above (lighttpd, allsky/allskyperiodic/
# allskyserver) — those get an explicit, unconditional `restart`
# instead. Codex review on PR #22 caught a real race: allsky-ha-watchdog
# only depends on allsky-ha-init, same as this script, so on a
# container recreate it can already have started a persisted-enabled
# lighttpd (from the OLD config, before this script's regeneration
# above even ran) by the time we get here — and `enable --now` is a
# no-op for a service the watchdog already started, so the regenerated
# config would never actually take effect that boot. `restart` always
# stops-then-starts, so the freshly (re)written config is what actually
# ends up running regardless of which of the two raced first.
# avahi-daemon is deliberately NOT in this list (0.5.20): it needs a
# real dbus, which this container doesn't have, so it never actually
# starts — real hardware testing showed allsky-ha-watchdog retrying it
# forever, every 10s, flooding the logs with "ERROR: avahi-daemon.service
# is not running after start" for no benefit (it's just mDNS/.local
# hostname advertisement, not needed for the WebUI or capture). Leave it
# un-enabled rather than chase making it work in a container with no
# dbus for something this add-on doesn't need.
sudo /usr/local/bin/systemctl disable avahi-daemon.service 2>&1 | sed "s/^/[allsky-ha]   /"

echo "[allsky-ha] Ensuring core services (lighttpd, php-fpm, rsyslog, allsky, allskyperiodic, allskyserver) are enabled and running with the config just (re)written above."
sudo /usr/local/bin/systemctl enable php8.2-fpm.service rsyslog.service \
    lighttpd.service allsky.service allskyperiodic.service allskyserver.service \
    2>&1 | sed "s/^/[allsky-ha]   /"
# 0.5.35: php8.2-fpm.service moved from `start` to this `restart` line
# (same reasoning/fix as the 0.5.20 comment above, for the same race,
# now against this script's own clear_env rewrite too — Codex review
# finding on PR #31: splitting allsky-ha-watchdog's dependency down to
# just allsky-ha-lock-cleanup, instead of the whole allsky-ha-first-run
# script, means the watchdog can now start php8.2-fpm.service from its
# persisted enabled marker in parallel with this script, i.e. possibly
# BEFORE the clear_env rewrite above ever runs. `start` is then a no-op
# against an already-running service, so the Module Manager's "Test"
# feature — which runs via php-fpm WORKERS directly, no `sudo` involved
# — would keep losing BLINKA_FORCECHIP/BLINKA_FORCEBOARD for that whole
# boot. `restart` always stops-then-starts, same as it already does for
# lighttpd/allsky/allskyperiodic/allskyserver, so the just-rewritten
# clear_env=no config is what actually ends up running regardless of
# which of the two services (this script vs. the watchdog) started
# php-fpm first.
sudo /usr/local/bin/systemctl restart lighttpd.service allsky.service allskyperiodic.service allskyserver.service \
    php8.2-fpm.service \
    2>&1 | sed "s/^/[allsky-ha]   /"
sudo /usr/local/bin/systemctl start rsyslog.service \
    2>&1 | sed "s/^/[allsky-ha]   /"

sudo touch /run/allsky-ha-regen-done

if [ -f "$MARKER" ]; then
    echo "[allsky-ha] Allsky already installed (marker ${MARKER} present); skipping first-run install."
    exit 0
fi

echo "[allsky-ha] Starting unattended first-run install."
echo "[allsky-ha] hostname=${ALLSKY_HA_HOSTNAME} locale=${ALLSKY_HA_LOCALE} camera_type=${ALLSKY_HA_CAMERA_TYPE} timezone=${ALLSKY_HA_TIMEZONE:-<unset>}"

export LANG="${ALLSKY_HA_LOCALE}"
export LANGUAGE="${ALLSKY_HA_LOCALE%%.*}:en"
export LC_ALL="${ALLSKY_HA_LOCALE}"

# --- run the unmodified upstream installer, unattended ---------------------
cd "${ALLSKY_HOME}" || { echo "[allsky-ha] ERROR: ${ALLSKY_HOME} not found."; exit 1; }

export ALLSKY_HA_UNATTENDED=1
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
# install.sh's own output also goes into this attempt-only file (as well
# as $LOG, via the script-wide `exec` redirection above), so the status
# scan right below can look at just THIS run — $LOG accumulates across
# every container start and is never truncated, so scanning it directly
# would let a stale failure from an earlier boot fail a later, genuinely
# successful run.
RUN_LOG="$(mktemp /tmp/allsky-ha-install-run.XXXXXX)"
./install.sh 2>&1 | tee -a "$RUN_LOG"
install_rc="${PIPESTATUS[0]}"
sudo /usr/local/bin/allsky-ha-apt-persist.sh save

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
# *before* install.sh ever starts Allsky's capture. Retrying (next
# container restart) is what actually finishes it: on that second run,
# install.sh's handle_prior_installation() sees the saved
# STATUS_NO_FINISH_REBOOT status and shows a different, one-time
# "have you already performed those steps?" dialog, which the whiptail
# shim now answers "Yes" to (see that script) — THAT run calls
# install.sh's own start_Allsky and marks the install complete. So this
# status must also be treated as "not finished yet" here, the same as
# the other two.
#
# NOTE, history: 0.5.9 added an in-process retry loop here (3 attempts,
# 15s apart), on the theory that a capture_RPi segfault seen on real Pi 5
# hardware was a transient CSI-camera open/close race that a fresh
# install.sh run would recover from, same as the user manually restarting
# the add-on repeatedly had appeared to. Real hardware testing (0.5.10)
# disproved that: retrying in-process didn't avoid the segfault on attempt
# 1, and made attempts 2 and 3 WORSE — they failed camera detection
# entirely ("No connected cameras were detected"), something that had
# never happened on a real container restart. In-process retry clearly
# leaves the CSI/libcamera stack in a worse state than a full container
# restart does (fresh process tree, persist-init re-running, etc.), so
# retrying here was actively harmful, not just unhelpful. Reverted to a
# single attempt per container start (0.5.11).
if [ "$install_rc" -eq 0 ] && grep -qiE \
        'elected not to reboot|none selected|must reboot|desired locale not found|the Pi needs a reboot' \
        "$RUN_LOG"; then
    echo "[allsky-ha] ERROR: install.sh exited 0 but its own output shows it stopped early"
    echo "[allsky-ha] (declined reboot / cancelled menu / needs-reboot checkpoint), not finished."
    echo "[allsky-ha] Treating as a failure so the next container start can finish it."
    install_rc=1
fi
rm -f "$RUN_LOG"

if [ "$install_rc" -eq 0 ]; then
    echo "[allsky-ha] install.sh finished successfully."
    date > "$MARKER"
else
    rc="$install_rc"
    echo "[allsky-ha] ERROR: install.sh did not complete (status ${rc})."
    echo "[allsky-ha] If no camera is attached/detected, this is expected: install.sh"
    echo "[allsky-ha] refuses to continue without one. Attach a camera and restart the add-on."
    echo "[allsky-ha] If the log above instead shows 'the Pi needs a reboot', that's also"
    echo "[allsky-ha] expected on a fresh install (see the comment above this check) — just"
    echo "[allsky-ha] restart the add-on once more to let install.sh finish on its next run."
    echo "[allsky-ha] No marker file written, so this will retry on next container start."
    echo "[allsky-ha] You can also run it by hand: 'ha addons terminal allsky' or 'docker exec -it addon_local_allsky bash', then re-run as the allsky user:"
    echo "[allsky-ha]   su - allsky -c 'cd ${ALLSKY_HOME} && ALLSKY_HA_UNATTENDED=1 ./install.sh'"
    echo "[allsky-ha] or drop ALLSKY_HA_UNATTENDED to get the real interactive whiptail dialogs over a TTY instead."
    exit "$rc"
fi
