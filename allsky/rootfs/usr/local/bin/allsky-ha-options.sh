#!/bin/bash
# Reads the Home Assistant add-on options file (/data/options.json, written
# by the Supervisor from config.yaml's `options`/`schema`) and exports its
# values as ALLSKY_HA_* environment variables. Meant to be sourced, not run:
#   source /usr/local/bin/allsky-ha-options.sh
set -u

OPTIONS_FILE="/data/options.json"

_opt() {
    # _opt <jq filter> — for string options. jq's own `//` treats a
    # JSON `false` as falsy too, so this must NOT be used for a boolean
    # option (see _opt_bool below) — harmless here since none of these
    # string options are ever boolean.
    if [ -f "$OPTIONS_FILE" ]; then
        jq -r "$1 // \"\"" "$OPTIONS_FILE" 2>/dev/null
    fi
}

_opt_bool() {
    # _opt_bool <jq filter> — for boolean options specifically. Codex
    # review finding on PR #24: `$1 // ""` turns an explicit `false`
    # into an empty string too (jq's `//` treats `false` as falsy, same
    # as `null`), which this script's own `${VAR:-true}" default then
    # silently turned back into "true" — an explicit `watchdog: false`
    # option was never actually honored. Only fall back on a genuinely
    # missing/null value.
    if [ -f "$OPTIONS_FILE" ]; then
        jq -r "if ($1) == null then \"\" else (($1) | tostring) end" "$OPTIONS_FILE" 2>/dev/null
    fi
}

ALLSKY_HA_HOSTNAME="$(_opt '.hostname')"
ALLSKY_HA_LOCALE="$(_opt '.locale')"
ALLSKY_HA_TIMEZONE="$(_opt '.timezone')"
ALLSKY_HA_CAMERA_TYPE="$(_opt '.camera_type')"
ALLSKY_HA_LOG_LEVEL="$(_opt '.log_level')"
ALLSKY_HA_WATCHDOG="$(_opt_bool '.watchdog')"

export ALLSKY_HA_HOSTNAME="${ALLSKY_HA_HOSTNAME:-allsky}"
export ALLSKY_HA_LOCALE="${ALLSKY_HA_LOCALE:-en_US.UTF-8}"
export ALLSKY_HA_TIMEZONE="${ALLSKY_HA_TIMEZONE:-}"
export ALLSKY_HA_CAMERA_TYPE="${ALLSKY_HA_CAMERA_TYPE:-RPi}"
export ALLSKY_HA_LOG_LEVEL="${ALLSKY_HA_LOG_LEVEL:-info}"
export ALLSKY_HA_WATCHDOG="${ALLSKY_HA_WATCHDOG:-true}"
