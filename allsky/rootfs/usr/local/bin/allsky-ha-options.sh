#!/bin/bash
# Reads the Home Assistant add-on options file (/data/options.json, written
# by the Supervisor from config.yaml's `options`/`schema`) and exports its
# values as ALLSKY_HA_* environment variables. Meant to be sourced, not run:
#   source /usr/local/bin/allsky-ha-options.sh
set -u

OPTIONS_FILE="/data/options.json"

_opt() {
    # _opt <jq filter> <fallback>
    if [ -f "$OPTIONS_FILE" ]; then
        jq -r "$1 // \"\"" "$OPTIONS_FILE" 2>/dev/null
    fi
}

ALLSKY_HA_HOSTNAME="$(_opt '.hostname')"
ALLSKY_HA_LOCALE="$(_opt '.locale')"
ALLSKY_HA_TIMEZONE="$(_opt '.timezone')"
ALLSKY_HA_CAMERA_TYPE="$(_opt '.camera_type')"
ALLSKY_HA_LOG_LEVEL="$(_opt '.log_level')"
ALLSKY_HA_WATCHDOG="$(_opt '.watchdog')"

export ALLSKY_HA_HOSTNAME="${ALLSKY_HA_HOSTNAME:-allsky}"
export ALLSKY_HA_LOCALE="${ALLSKY_HA_LOCALE:-en_US.UTF-8}"
export ALLSKY_HA_TIMEZONE="${ALLSKY_HA_TIMEZONE:-}"
export ALLSKY_HA_CAMERA_TYPE="${ALLSKY_HA_CAMERA_TYPE:-RPi}"
export ALLSKY_HA_LOG_LEVEL="${ALLSKY_HA_LOG_LEVEL:-info}"
export ALLSKY_HA_WATCHDOG="${ALLSKY_HA_WATCHDOG:-true}"
