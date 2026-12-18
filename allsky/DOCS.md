# Allsky (unofficial) Home Assistant add-on

This add-on runs the unmodified [AllskyTeam/allsky](https://github.com/AllskyTeam/allsky)
software inside a Debian + s6-overlay container, managed by Home Assistant
Supervisor. It is **not official, not affiliated with, and not endorsed by
the Allsky Team** — see [Attribution & licensing](#attribution--licensing)
below. It grew out of
[AllskyTeam/allsky discussion #5717](https://github.com/AllskyTeam/allsky/discussions/5717),
where the approach was discussed with the Allsky maintainers.


## What this does

- Builds a container using [s6-overlay](https://github.com/just-containers/s6-overlay)
  (the standard init for HA add-ons) as PID 1, plus a custom `systemctl`
  shim (`rootfs/usr/local/bin/systemctl`) and a background watchdog
  (`rootfs/usr/local/bin/allsky-ha-watchdog.sh`) — because Allsky's own
  `install.sh` creates and manages real systemd services (`lighttpd`,
  `php-fpm`, `rsyslog`, and Allsky's own capture/periodic/server
  services) and calls `systemctl` to control them, but there is no real
  systemd in this container (see "Architecture risk" above). The shim
  reads those same unit files itself and runs each service as a plain
  supervised background process instead — see that script's own
  comments for exactly what it does and doesn't support.
- Clones a **pinned** Allsky release at image build time (see
  [Bumping the Allsky version](#bumping-the-allsky-version)).
- On the container's **first boot only**, runs the real, upstream
  `install.sh` non-interactively (see
  [How unattended install works](#how-unattended-install-works)) to finish
  setup: install Allsky's own OS packages, compile its capture binary,
  and enable its services.
- After that, the add-on behaves like a normal Allsky install: use
  Allsky's own WebUI to configure the camera, and use its own "Update"
  button (`install.sh --update`) for future Allsky upgrades — this add-on
  does not reimplement Allsky's installer logic, so upstream upgrades
  should keep working the same way they do on a real Pi.

## Options

| Option | Default | Meaning |
|---|---|---|
| `hostname` | `allsky` | Container hostname, and the default answer for install.sh's hostname prompt. |
| `locale` | `en_US.UTF-8` | Locale generated and exported before install. |
| `timezone` | *(empty)* | IANA timezone (e.g. `Europe/Madrid`); left alone if empty. |
| `camera_type` | `RPi` | One of `RPi`, `ZWO` — the only two the pinned installer's own camera detection probes for (see [Known limitations](#known-limitations)). Used as a hint for the first-run camera-selection dialog — not a guarantee. |
| `log_level` | `info` | Reserved for future use; not yet wired into Allsky's own logging. |

Changing these after the first boot has no effect on an already-installed
Allsky(use the Allsky WebUI's own settings for that).

## Protection Mode (required)

**Settings → Add-ons → Allsky (unofficial) → Info tab → toggle
"Protection mode" off**, then (re)start the add-on.

## Host camera prerequisite (not something this add-on can do for you)

**Before any of the device-passthrough below helps at all**, the Pi's CSI
camera needs its device tree overlay enabled in `config.txt`, on the
**boot partition of the host** — not inside this add-on's container, and
not something any Supervisor add-on, capability, or `full_access` can
reach or substitute for. Until that overlay loads, the **CSI camera
pipeline's own** `/dev/video*`/`/dev/media*` nodes (the sensor driver —
e.g. `imx708`/`imx219` — and its associated `unicam`/CFE nodes) simply
don't exist on the host at all, so there's nothing for this add-on to
pass through. (Other `/dev/video*` nodes can still exist without any
camera attached — the SoC's own `bcm2835-codec`/`bcm2835-isp` drivers
register theirs independently — so their mere presence doesn't mean a
camera overlay is loaded.)

How to set it, on HAOS:

1. Check first whether `camera_auto_detect=1` is already set and
   working for you — most official Pi cameras are found by that alone,
   with no overlay line needed. **Only if that doesn't work**, add the
   right manual overlay for your camera to `config.txt` on the boot
   partition (Raspberry Pi's own camera docs list one per sensor, e.g.
   `dtoverlay=imx708` for Camera Module 3, `dtoverlay=imx219` for
   Camera Module 2) — and when you do, also **set
   `camera_auto_detect=0`** in the same file. Per Raspberry Pi's own
   docs, leaving auto-detection on alongside a manual overlay can stop
   the camera initializing properly.
2. The `CONFIG`-labelled USB drive does **not** support importing
   `config.txt` itself — it's only useful here to drop an
   `authorized_keys` file, to set up the **host's own SSH** (port
   22222, key-based). Once that's in, edit `config.txt` on the boot
   partition over that SSH connection — **not** the regular
   "Terminal & SSH" add-on, which explicitly does not have access to
   the host filesystem. If you'd rather not enable host SSH, editing
   the boot partition's `config.txt` directly from another computer
   (e.g. with the SD card/boot media removed) also works. Check
   [Home Assistant's OS config docs](https://www.home-assistant.io/common-tasks/os/)
   for the current, authoritative steps.
3. Reboot the Pi (the whole device, not just this add-on) for the
   overlay to take effect.
4. **Be careful**: a bad `config.txt` edit can prevent a Pi 3/4 from
   booting at all. Keep a way to recover (e.g. re-flash, or edit the SD
   card's boot partition from another computer) before experimenting.

This add-on cannot detect or fix a missing overlay for you — if
`/dev/video*` isn't there on the host, first-run's camera detection will
simply fail the same way it would on a bare Pi with no camera attached
(see [How unattended install works](#how-unattended-install-works)).

## WebUI access

- **Ingress** (default): the add-on shows up in the Home Assistant
  sidebar, proxied through Supervisor.
- **Direct port**: also published on host port `8092` → container port
  `80`, in case Ingress doesn't get along with some part of Allsky's
  WebUI (e.g. features that assume they're served from `/`).

## Home Assistant integration

The add-on runs a small authenticated API (container port `8099`, internal
network only) and announces itself to Home Assistant through Supervisor
discovery. Install the
[allsky-ha-integration](https://github.com/jan-tdy/allsky-ha-integration)
custom integration (HACS) and Home Assistant offers the add-on under
**Settings → Devices & services**; no host or token needs to be typed in.
It exposes the camera image, keogram and startrails, every Allsky variable
(including module data) as sensors, and start/stop/restart of capture. The
API token is generated on first start and kept in `/data`.

Stopping capture from Home Assistant keeps it stopped (the watchdog skips
`allsky.service`) until you start it again or restart the add-on.

## Persistence

The upstream installer writes everything (its own code, your settings,
captured images) under one directory, `ALLSKY_HOME` (`~/allsky`). An HA
add-on's container is routinely recreated — on every image update, and
on some restarts — and anything in its writable layer that isn't under
`/data` (Supervisor's persistent per-add-on storage) is lost when that
happens.

So `ALLSKY_HOME` (`/home/allsky/allsky`) is actually a **symlink into
`/data/allsky`**, set up on every container start by
`allsky-ha-persist-init.service`/`.sh` before first-run install even
runs: on the very first start it seeds `/data/allsky` from the image's
baked-in clone; on every start after that it leaves `/data/allsky` (your
real install) untouched and just re-creates the symlink, since an image
update replaces the container's own `/home/allsky/allsky` with a fresh
plain directory again. Net effect: update the add-on image as often as
you like, your Allsky config and captured images survive.

## How unattended install works

Allsky's `install.sh` is written to be run interactively, via `whiptail`
dialogs (locale, camera type, hostname, a final reboot prompt, etc.), and
as of this writing has **no built-in non-interactive/unattended flag**.
This add-on works around that with a shim: `rootfs/usr/local/bin/whiptail`
is placed earlier on `PATH` than the real `/usr/bin/whiptail`, and while
first-run is in progress it auto-answers every dialog:

The installer also **hard-exits if it detects no camera at all**
(`get_connected_cameras`). This add-on cannot work around that — a camera
genuinely has to be attached and visible in the container (see
[Device access](#device-access)) before first-run can succeed. If it's
missing, first-run fails cleanly, logs why, and retries on the next
container start.

- yes/no and message dialogs: "Yes"/"OK" — **except** a yes/no dialog
  whose text mentions "reboot," which gets "No," so install.sh's final
  `sudo reboot now` is never triggered inside the container. The one
  exception to that exception: install.sh's own "have you already
  performed those steps?" re-run checklist (shown on a later run, after
  a prior run exited saying a reboot is needed) gets "Yes" — see
  [Known limitations](#known-limitations) for why that reboot-needed
  exit happens on every fresh install, and why it takes one extra add-on
  restart to actually finish.
- text-input dialogs: whatever default value `install.sh` itself offered
  (if any), else `allsky` (or whatever `hostname` option you set).
- menu dialogs (e.g. camera selection): the **first listed option**,
  unless the `camera_type` add-on option text-matches one of the listed
  menu tags, in which case that one is picked instead.

If you hit a dialog the shim answers wrong, please open an issue on this
repo with the dialog text — the shim can usually be taught about it.

## Known limitations

- **A fresh install needs the add-on to be restarted once partway
  through.** Upstream `install.sh` only skips its end-of-install "a
  reboot is needed" step when upgrading from a recent prior version —
  on a first-ever install it always takes that path, and exits having
  installed Allsky's dependencies/web server but **not yet started
  Allsky's capture**. This add-on treats that as "not finished" and
  retries on the next container start, where `install.sh` recognizes
  the prior run and finishes the one remaining step (starting Allsky)
  itself. So: install, start the add-on, and if the log
  (`/var/log/allsky-ha-first-run.log`) says "the Pi needs a reboot,"
  just restart the add-on once more.
- Only tested conceptually against the Allsky CSI-camera (RPi `libcamera`)
  path; ZWO USB cameras should work once `/dev/bus/usb` is reachable (it
  is, under `full_access`), but weren't the primary target of this first
  version. **QHY is not an option**: the pinned Allsky release's own
  camera-detection code only probes for Raspberry Pi cameras and ZWO USB
  devices — a QHY camera can't complete first-run regardless of device
  passthrough, because install.sh never looks for one.
- **ZWO USB camera device permissions aren't applied automatically yet.**
  `install.sh`'s own `make install` step installs a udev rule
  (`asi.rules`, mode `0666` on matching USB nodes) and then calls
  `udevadm control -R`/`trigger` to make a running `udevd` apply it
  immediately — this container has no real `udevd` (see "Device
  access"), so that call is a no-op (see `rootfs/usr/local/bin/udevadm`)
  and the rule is never actually applied to the live device node. This
  isn't a regression from that no-op shim: before it existed, the same
  call just failed outright and aborted the whole install for every
  camera type, CSI included. It's an existing gap specific to ZWO/USB
  cameras that still needs its own fix (likely the same group-membership
  approach `allsky-ha-first-run-wrapper.sh` uses for `/dev/video*`, but
  for `/dev/bus/usb/*` instead) — not yet done because this add-on
  hasn't been tested against real ZWO hardware

## Attribution & licensing

- [AllskyTeam/allsky](https://github.com/AllskyTeam/allsky) is MIT
  licensed, originally created by Thomas Jacquin and now maintained by the
  Allsky Team. This add-on clones it, unmodified, from the upstream
  repository at image build time — it does not vendor or redistribute
  Allsky's source in this repo.
- This add-on itself (the Dockerfile, scripts, and Home Assistant
  manifests in this repository) is separate, original code, MIT licensed
  by its own author (see this repo's `LICENSE`).
- "Allsky" is the upstream project's name; this add-on is explicitly
  labelled **"Allsky (unofficial)"** and carries no claim of endorsement
  by, or affiliation with, the Allsky Team.
