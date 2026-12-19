#!/usr/bin/env bash
# Removes the Allsky API for Home Assistant. Run with sudo.
set -euo pipefail

DESTDIR="${DESTDIR:-}"
[ -n "$DESTDIR" ] || [ "$(id -u)" -eq 0 ] || { echo "uninstall.sh: run as root" >&2; exit 1; }

if [ -z "$DESTDIR" ] && command -v systemctl >/dev/null; then
    systemctl disable --now allsky-ha-api 2>/dev/null || true
fi

rm -f "$DESTDIR/etc/systemd/system/allsky-ha-api.service" \
      "$DESTDIR/etc/sudoers.d/allsky-ha-api" \
      "$DESTDIR/etc/avahi/services/allsky-ha-api.service"
rm -rf "$DESTDIR/opt/allsky-ha-api" "$DESTDIR/etc/allsky-ha-api"

if [ -z "$DESTDIR" ] && command -v systemctl >/dev/null; then
    systemctl daemon-reload
fi
echo "Allsky API removed. The token is gone; remove the integration entry in Home Assistant."
