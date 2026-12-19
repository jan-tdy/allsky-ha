#!/usr/bin/env bash
# Installs the Allsky API for Home Assistant next to a stock Allsky install
# on Raspberry Pi OS. Run with sudo.
set -euo pipefail

REPO="jan-tdy/allsky-ha"
REF="main"
PORT=8099
BIND="0.0.0.0"
SERVICE_USER="${SUDO_USER:-}"
ALLSKY_HOME=""
MDNS=1
DESTDIR="${DESTDIR:-}"

usage() {
    cat <<USAGE
Usage: sudo ./install.sh [options]
  --user USER    account Allsky runs as (default: the user who ran sudo)
  --home DIR     Allsky directory (default: ~USER/allsky)
  --port PORT    API port (default: ${PORT})
  --bind ADDR    address to listen on (default: ${BIND})
  --ref REF      git ref of ${REPO} to download from (default: ${REF})
  --no-mdns      do not advertise the API over mDNS
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --user) SERVICE_USER="$2"; shift 2 ;;
        --home) ALLSKY_HOME="$2"; shift 2 ;;
        --port) PORT="$2"; shift 2 ;;
        --bind) BIND="$2"; shift 2 ;;
        --ref) REF="$2"; shift 2 ;;
        --no-mdns) MDNS=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

die() { echo "install.sh: $*" >&2; exit 1; }

[ -n "$DESTDIR" ] || [ "$(id -u)" -eq 0 ] || die "run as root (sudo ./install.sh)"
[[ "$PORT" =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || die "invalid port: $PORT"
command -v python3 >/dev/null || die "python3 is required"

[ -n "$SERVICE_USER" ] && [ "$SERVICE_USER" != root ] || die "cannot tell which user runs Allsky; pass --user"
getent passwd "$SERVICE_USER" >/dev/null || die "no such user: $SERVICE_USER"
if [ -z "$ALLSKY_HOME" ]; then
    ALLSKY_HOME="$(getent passwd "$SERVICE_USER" | cut -d: -f6)/allsky"
fi
[ -d "$ALLSKY_HOME/config" ] || die "$ALLSKY_HOME does not look like an Allsky install (no config/ directory); pass --home"

SYSTEMCTL="$(readlink -f "$(command -v systemctl || echo /usr/bin/systemctl)")"
GROUP="$(id -gn "$SERVICE_USER")"
INSTALL_DIR="$DESTDIR/opt/allsky-ha-api"
CONF_DIR="$DESTDIR/etc/allsky-ha-api"
UNIT="$DESTDIR/etc/systemd/system/allsky-ha-api.service"
SUDOERS="$DESTDIR/etc/sudoers.d/allsky-ha-api"
AVAHI="$DESTDIR/etc/avahi/services/allsky-ha-api.service"
SCRIPT_PATH="allsky/rootfs/usr/local/bin/allsky-ha-api.py"
HERE=""
[ -f "${BASH_SOURCE[0]:-}" ] && HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

install -d -m 755 "$INSTALL_DIR" "$CONF_DIR" "$(dirname "$UNIT")" "$(dirname "$SUDOERS")"

if [ -n "$HERE" ] && [ -f "$HERE/../$SCRIPT_PATH" ]; then
    install -m 755 "$HERE/../$SCRIPT_PATH" "$INSTALL_DIR/allsky-ha-api.py"
else
    command -v curl >/dev/null || die "curl is required"
    curl -fsSL "https://raw.githubusercontent.com/$REPO/$REF/$SCRIPT_PATH" -o "$INSTALL_DIR/allsky-ha-api.py.new" \
        || die "could not download the API script (ref: $REF)"
    chmod 755 "$INSTALL_DIR/allsky-ha-api.py.new"
    mv "$INSTALL_DIR/allsky-ha-api.py.new" "$INSTALL_DIR/allsky-ha-api.py"
fi
python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$INSTALL_DIR/allsky-ha-api.py" || die "downloaded script is not valid Python"

TOKEN_FILE="$CONF_DIR/token"
if [ ! -s "$TOKEN_FILE" ]; then
    (umask 077; head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$TOKEN_FILE")
fi
chmod 600 "$TOKEN_FILE"
[ -n "$DESTDIR" ] || chown "$SERVICE_USER:$GROUP" "$TOKEN_FILE"

cat > "$CONF_DIR/env" <<ENV
ALLSKY_HOME=$ALLSKY_HOME
ALLSKY_HA_API_PORT=$PORT
ALLSKY_HA_API_BIND=$BIND
ALLSKY_HA_API_TOKEN_FILE=/etc/allsky-ha-api/token
ALLSKY_HA_STANDALONE=1
ALLSKY_HA_PAUSE_FLAG=
ENV
chmod 644 "$CONF_DIR/env"

cat > "$UNIT" <<UNIT
[Unit]
Description=Allsky API for Home Assistant
After=network-online.target
Wants=network-online.target

[Service]
User=$SERVICE_USER
Group=$GROUP
EnvironmentFile=/etc/allsky-ha-api/env
ExecStart=/usr/bin/python3 -u /opt/allsky-ha-api/allsky-ha-api.py
Restart=always
RestartSec=5
PrivateTmp=true

[Install]
WantedBy=multi-user.target
UNIT

SUDOERS_TMP="$(mktemp)"
trap 'rm -f "$SUDOERS_TMP"' EXIT
cat > "$SUDOERS_TMP" <<SUDO
$SERVICE_USER ALL=(root) NOPASSWD: $SYSTEMCTL start allsky, $SYSTEMCTL stop allsky, $SYSTEMCTL restart allsky, $SYSTEMCTL is-active allsky
SUDO
if command -v visudo >/dev/null; then
    visudo -cf "$SUDOERS_TMP" >/dev/null || die "generated sudoers file is invalid"
fi
install -m 440 "$SUDOERS_TMP" "$SUDOERS"

if [ "$MDNS" -eq 1 ]; then
    if [ -z "$DESTDIR" ] && ! command -v avahi-daemon >/dev/null; then
        echo "Installing avahi-daemon for mDNS discovery..."
        apt-get install -y avahi-daemon >/dev/null || echo "warning: could not install avahi-daemon; add the host manually in Home Assistant" >&2
    fi
    install -d -m 755 "$(dirname "$AVAHI")"
    cat > "$AVAHI" <<AVAHI_XML
<?xml version="1.0" standalone='no'?>
<!DOCTYPE service-group SYSTEM "avahi-service.dtd">
<service-group>
  <name replace-wildcards="yes">Allsky on %h</name>
  <service>
    <type>_allsky._tcp</type>
    <port>$PORT</port>
    <txt-record>api=1</txt-record>
    <txt-record>path=/api/v1</txt-record>
    <txt-record>id=$(hostname)</txt-record>
  </service>
</service-group>
AVAHI_XML
    chmod 644 "$AVAHI"
fi

if [ -z "$DESTDIR" ]; then
    systemctl daemon-reload
    systemctl enable allsky-ha-api >/dev/null 2>&1
    systemctl restart allsky-ha-api
    command -v avahi-daemon >/dev/null && systemctl reload-or-restart avahi-daemon 2>/dev/null || true
    sleep 2
    systemctl is-active --quiet allsky-ha-api || die "service failed to start; see: journalctl -u allsky-ha-api"
fi

ADDR="$(hostname -I 2>/dev/null | awk '{print $1}')"
cat <<DONE

Allsky API installed.

  URL    http://${ADDR:-$(hostname)}:$PORT
  Token  $(cat "$TOKEN_FILE")

In Home Assistant add the Allsky integration (HACS: jan-tdy/allsky-ha-integration).
It is offered automatically when mDNS reaches your Home Assistant; otherwise
choose "Allsky" under Add integration and enter the host, port and token above.
The token is stored in /etc/allsky-ha-api/token.
DONE
