# Allsky API for Raspberry Pi OS

Runs the same REST API the add-on ships, next to a stock
[Allsky](https://github.com/AllskyTeam/allsky) install on Raspberry Pi OS.
Home Assistant runs on another machine and talks to it with the
[Allsky integration](https://github.com/jan-tdy/allsky-ha-integration).

## Install

On the Pi that runs Allsky:

```
curl -fsSL https://raw.githubusercontent.com/jan-tdy/allsky-ha/main/standalone/install.sh | sudo bash
```

or from a clone: `sudo ./standalone/install.sh`. The script prints the URL and
the token at the end. Options:

| Option | Default | |
|---|---|---|
| `--user USER` | the user who ran `sudo` | account Allsky runs as |
| `--home DIR` | `~USER/allsky` | Allsky directory |
| `--port PORT` | `8099` | API port |
| `--bind ADDR` | `0.0.0.0` | listen address |
| `--ref REF` | `main` | git ref to download the script from |
| `--no-mdns` | | do not advertise the API |

What it sets up:

- `/opt/allsky-ha-api/allsky-ha-api.py`, run by `allsky-ha-api.service` as the Allsky user
- `/etc/allsky-ha-api/token`, mode 600, owned by the Allsky user (kept on reinstall)
- `/etc/sudoers.d/allsky-ha-api`: the Allsky user may run only
  `systemctl start|stop|restart|is-active allsky` without a password
- `/etc/avahi/services/allsky-ha-api.service`: advertises `_allsky._tcp` so Home Assistant
  finds the Pi on its own (installs `avahi-daemon` if missing)

Every request needs `Authorization: Bearer <token>`. The API listens on all interfaces,
so keep port 8099 inside your LAN.

## Home Assistant

Install the integration with HACS (custom repository `jan-tdy/allsky-ha-integration`,
category Integration), restart, then confirm the discovered **Allsky** card, or add
the integration by hand with the Pi's address, port and token.

## Endpoints

`GET /api/v1/state`, `GET /api/v1/media/{image,keogram,startrails}`, `POST /api/v1/control`
with `{"action": "start" | "stop" | "restart"}`.

```
curl -H "Authorization: Bearer $TOKEN" http://allsky.local:8099/api/v1/state
```

## Update and remove

Update by running the install command again (the token stays). Remove with
`sudo ./standalone/uninstall.sh`, which deletes the service, sudoers rule, mDNS entry and token.
