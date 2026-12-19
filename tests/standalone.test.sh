#!/usr/bin/env bash
# Runs standalone/install.sh and uninstall.sh against a scratch DESTDIR.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export DESTDIR="$TMP/root"
mkdir -p "$TMP/home/allsky/config"
USER_NAME=nobody

fail() { echo "FAIL: $*" >&2; exit 1; }

"$ROOT/standalone/install.sh" --user "$USER_NAME" --home "$TMP/home/allsky" --port 18099 >"$TMP/out" 2>&1 || { cat "$TMP/out"; fail "install"; }
grep -q 'http://.*:18099' "$TMP/out" || fail "URL not printed"
TOKEN="$(cat "$DESTDIR/etc/allsky-ha-api/token")"
[ "${#TOKEN}" -eq 64 ] || fail "token length"
grep -q "$TOKEN" "$TMP/out" || fail "token not printed"
[ "$(stat -c %a "$DESTDIR/etc/allsky-ha-api/token")" = 600 ] || fail "token mode"
grep -q "^$USER_NAME ALL=(root) NOPASSWD:" "$DESTDIR/etc/sudoers.d/allsky-ha-api" || fail "sudoers"
[ "$(grep -o 'systemctl' "$DESTDIR/etc/sudoers.d/allsky-ha-api" | wc -l)" -eq 4 ] || fail "sudoers commands"
! grep -q 'ALL$' "$DESTDIR/etc/sudoers.d/allsky-ha-api" || fail "sudoers too broad"
grep -q "^User=$USER_NAME" "$DESTDIR/etc/systemd/system/allsky-ha-api.service" || fail "unit user"
grep -q '<type>_allsky._tcp</type>' "$DESTDIR/etc/avahi/services/allsky-ha-api.service" || fail "avahi type"
grep -q '<port>18099</port>' "$DESTDIR/etc/avahi/services/allsky-ha-api.service" || fail "avahi port"
python3 -c 'import xml.dom.minidom,sys; xml.dom.minidom.parse(sys.argv[1])' "$DESTDIR/etc/avahi/services/allsky-ha-api.service" || fail "avahi xml"

"$ROOT/standalone/install.sh" --user "$USER_NAME" --home "$TMP/home/allsky" --port 18099 >/dev/null 2>&1
[ "$(cat "$DESTDIR/etc/allsky-ha-api/token")" = "$TOKEN" ] || fail "token changed on reinstall"

"$ROOT/standalone/install.sh" --user "$USER_NAME" --home "$TMP/nope" >/dev/null 2>&1 && fail "accepted a missing Allsky home"
"$ROOT/standalone/install.sh" --user "$USER_NAME" --home "$TMP/home/allsky" --port 99999 >/dev/null 2>&1 && fail "accepted a bad port"

"$ROOT/standalone/uninstall.sh" >/dev/null
for f in etc/allsky-ha-api etc/sudoers.d/allsky-ha-api etc/systemd/system/allsky-ha-api.service etc/avahi/services/allsky-ha-api.service opt/allsky-ha-api; do
    [ ! -e "$DESTDIR/$f" ] || fail "uninstall left $f"
done
echo "standalone installer ok"
