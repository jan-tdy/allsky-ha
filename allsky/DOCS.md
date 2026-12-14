# Allsky (unofficial) — Home Assistant add-on

This add-on runs the unmodified [AllskyTeam/allsky](https://github.com/AllskyTeam/allsky)
software inside a Debian + s6-overlay container, managed by Home Assistant
Supervisor. It is **not official, not affiliated with, and not endorsed by
the Allsky Team** — see [Attribution & licensing](#attribution--licensing)
below. It grew out of
[AllskyTeam/allsky discussion #5717](https://github.com/AllskyTeam/allsky/discussions/5717),
where the approach was discussed with the Allsky maintainers.

## Architecture risk (please read)

> **This add-on's own code (the `systemctl` shim and the `allsky-ha-watchdog`
> process-supervision loop, below) is new, custom, and NOT yet confirmed
> working end-to-end on real hardware.** An earlier version of this
> add-on ran real systemd as PID 1, on the theory that Allsky's own
> `install.sh` — which creates and manages real systemd services for
> `lighttpd`/`php-fpm`/`rsyslog`/its own capture process — would then
> "just work" unmodified. **That was tried on real hardware and
> confirmed broken**: the container crashed (exit code 255) within
> about a second of every start, with zero log output, because HA
> Supervisor never grants add-on containers real Docker `--privileged`
> mode — checked directly against Supervisor's own source — which
> systemd needs to manage cgroups as an init system. See
> [Known limitations](#known-limitations) for what's still unverified
> about the replacement approach below.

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
Allsky — use the Allsky WebUI's own settings for that; these options only
steer the one-time first-run install.

## Protection Mode (required — easy to miss)

**Supervisor does not actually grant `full_access`, `privileged`
capabilities, or disable AppArmor just because `config.yaml` asks for
them.** Every add-on runs with **Protection Mode on by default**, and
while it's on, Supervisor silently withholds those regardless of what
the add-on requests. You must turn it off for this specific add-on:

**Settings → Add-ons → Allsky (unofficial) → Info tab → toggle
"Protection mode" off**, then (re)start the add-on.

Skip this and the add-on will very likely start with no real camera
access at all, since `full_access`/the specific device passthrough it
needs gets silently withheld. If you're not comfortable running an
add-on without Protection Mode, this add-on's whole approach (unmodified
Allsky, which itself expects broad system access) isn't a good fit —
see [Architecture risk](#architecture-risk-please-read) above.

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

## Device access

The add-on requests `full_access: true` (for camera/device passthrough)
plus a small `privileged:` capability list (`SYS_ADMIN`, `SYS_RESOURCE`,
`SYS_TIME` — a conservative carry-over from an earlier systemd-based
design, not yet re-verified as the minimal set this add-on actually
needs — plus `DAC_READ_SEARCH`, see below) and `apparmor: false`. All of
this requires Protection Mode off (above). Allsky needs direct access to
whatever subset of the following the attached camera/sensors require,
and this varies by hardware:

- Raspberry Pi CSI camera: `/dev/video*`, `/dev/media*`, `/dev/dma_heap*`
- USB cameras (ZWO, generic): `/dev/bus/usb`
- GPIO/I2C sensors: `/dev/gpiochip*`, `/dev/i2c-*`

`full_access` is broader than strictly necessary for any one camera, but
narrower per-device passthrough isn't expressive enough in the add-on
schema to cover "whichever of these exist on this specific host." If
you're uncomfortable with that, you can fork this add-on and switch to
an explicit `devices:` list for your specific hardware.

`full_access` only clears the container's cgroup device rules (the
kernel-level "may this container open this device at all" check) — it
doesn't change the device files' own Unix permissions inside the
container, and the unprivileged `allsky` user Allsky actually runs as
has no supplementary groups. Confirmed on real Pi 5 hardware: with the
CSI sensor correctly bound at the kernel level (visible in `dmesg`),
`v4l2-ctl` still failed to open `/dev/video0` ("Permission denied") and
`rpicam-still` still failed to allocate a capture buffer ("Could not
open any dmaHeap device"), both as plain DAC permission errors, not
missing devices.

A `chmod a+rw` fix on these device nodes was tried first and proved
impossible: also confirmed on real Pi 5 hardware, this container's
`/dev` is mounted **read-only** (`chmod` fails with "Read-only file
system" even as root), and `/dev/dma_heap/*` is mode `0600 root:root`
— no group bits at all, so no permission fix on the device nodes
themselves (chmod, chgrp, ACLs, a udev rule run from inside the
container) can work, short of changing the HOST, which this add-on
cannot do.

`/dev/dma_heap/*` is fixed with two layers on the `rpicam-*`/
`libcamera-*` binaries in the Dockerfile, both living on the binary
files themselves (the container's normal writable root filesystem,
not `/dev` — unaffected by `/dev` being read-only):

1. `setcap cap_dac_read_search+ep`. `CAP_DAC_OVERRIDE` would bypass
   both read and write permission checks and was tried first
   (0.5.0/0.5.1), but **HA Supervisor doesn't accept that capability
   at all** — it's not in Supervisor's own allowed
   [`Capabilities`](https://github.com/home-assistant/supervisor/blob/main/supervisor/docker/const.py)
   list, so an add-on requesting it fails to install/update entirely
   (an automated review on PR #8 caught this after those two versions
   had already merged). `CAP_DAC_READ_SEARCH` *is* on that list.
   Needs `DAC_READ_SEARCH` in config.yaml's `privileged:` list: a
   container can only hand a process a file capability already in its
   own bounding set.
2. `chmod u+s` (setuid root). Real Pi 5 + IMX477 hardware testing of
   0.5.2 (step 1 alone) showed this wasn't enough: a `getcap`'d test
   copy of `cat` proved `CAP_DAC_READ_SEARCH` genuinely let the
   unprivileged `allsky` user `open()` `/dev/dma_heap/*` (the open
   succeeded; only `cat`'s own `read()` failed, because dma_heap nodes
   aren't meant to be read as a byte stream — expected, not a sign of
   a permission problem), yet `rpicam-still` still failed with "Could
   not open any dmaHeap device". The reason: that message comes from
   `rpicam-apps`'s **own** `DmaHeap` helper class
   (`core/dma_heaps.cpp`), separate from libcamera's internal
   `DmaBufAllocator` — it opens the same dma_heap nodes `O_RDWR`, not
   `O_RDONLY` like libcamera's own allocator does (confirmed against
   `raspberrypi/libcamera`'s `dma_buf_allocator.cpp` for the latter,
   `raspberrypi/rpicam-apps`'s `dma_heaps.cpp` for the former).
   `CAP_DAC_READ_SEARCH` only bypasses reads, so it fixed libcamera's
   path but not rpicam-apps's own one — and `CAP_DAC_OVERRIDE`, which
   would cover both, is the capability Supervisor rejects (above). A
   setuid-root binary sidesteps that entirely: it runs with euid 0,
   which already has full DAC bypass in any container by default
   (`CAP_DAC_OVERRIDE` is one of Docker's baseline capabilities, never
   something that needs requesting through config.yaml's
   `privileged:` list). `setcap`/`DAC_READ_SEARCH` are kept alongside
   it as a fallback for libcamera's own path specifically, in case
   setuid doesn't apply for some reason (e.g. a `nosuid` mount).

`/dev/video*`/`/dev/media*` need `O_RDWR` too, but *do* have group
bits (unlike `/dev/dma_heap/*`), so those are fixed the ordinary way
instead: the first-run wrapper adds the `allsky` user to a group
matching `/dev/video0`'s actual GID, read at container start (not
hardcoded — confirmed this varies between Raspberry Pi OS
versions/hosts), same as how install.sh itself adds its invoking user
to the `video` group later in a normal (non-containerized) install.

Allsky's own capture process (compiled from source by `install.sh`,
not present at image-build time) does **not** need any of this
itself: confirmed against upstream `AllskyTeam/allsky` source
(`scripts/functions.sh` sets its camera command to `rpicam-still`,
falling back to `libcamera-still`; the compiled `capture_RPi` binary's
`takeOneExposure()` just shells out to that same command via
`system()`/`exec()`) — it never touches `dma_heap` itself, so the
Dockerfile-level fix above covers Allsky's nightly capture too, not
just `install.sh`'s one-off probe.

With every `/dev` permission issue above actually fixed (confirmed on
real Pi 5 hardware — a `getcap`'d `cat` could open `/dev/dma_heap/*` as
the `allsky` user, and `rpicam-still` had zero permission/capability
errors left even as root), `rpicam-still`/`libcamera-still` *still*
reported `"No cameras available!"`, with no syscall error of any kind.
`strace` showed `libcamera` never even calling `open()` on
`/dev/media*` — not a permissions problem at all, since this happened
identically as root.

Root cause, found in upstream `libcamera`'s own source
(`src/libcamera/device_enumerator_udev.cpp`): this build's device
enumerator calls `udev_enumerate_add_match_is_initialized()` when
scanning for candidate devices. That function only accepts a device
that **udev's own database** (`/run/udev/data/cMAJOR:MINOR`) marks as
initialized — and that database is written by a running `udevd`
processing device events, not just by the device nodes existing in
`/dev`. This container never ran `udevd` by default (confirmed:
`/run/udev/data/` was entirely empty, every lookup there returned
`ENOENT`), so no device was ever considered "initialized", and
`libcamera`'s enumerator silently found zero candidate devices —
regardless of `/dev` permissions, capabilities, or which user ran it.
`media-ctl`/`v4l2-ctl` were never affected by this, because they call
the Media Controller/V4L2 ioctls on the device nodes directly and
don't consult udev's database at all — which is exactly why those two
tools kept working throughout this entire investigation while
`rpicam-still` didn't.

0.5.4 tried to fix this by installing the `udev` package and running a
one-shot `udevd` + `udevadm trigger`/`settle` (a "coldplug") in
`allsky-ha-persist-init.sh`. A post-merge review correctly flagged that
this likely doesn't work in this container: `udevadm trigger` asks the
kernel to replay a device's "add" event by writing to its
`/sys/.../uevent` attribute — and HA Supervisor never runs an app in
Docker's real `--privileged` mode, `full_access: true` (which this
add-on does set, for camera/device passthrough) included. Per
Supervisor's own documentation: "the Supervisor never runs an app in
Docker's privileged mode, and full_access only widens device access."
So `/sys` stays read-only here regardless of any capability setting
this add-on could request, and that write would fail with `EROFS`,
silently no-op'd behind the coldplug's own `|| echo WARNING` fallback.

Fixed properly in 0.5.5, confirmed against systemd's own source
(`src/libsystemd/sd-device/device-private.c`): the `is_initialized`
check is set the moment a device's udev database file is successfully
read, and a *missing* file is the only thing that counts as "not
initialized" — its contents don't matter. So `allsky-ha-persist-init.sh`
no longer runs `udevd`/`udevadm` at all; it just creates an empty
`/run/udev/data/cMAJOR:MINOR` for every `/dev/media*`, `/dev/video*`
and `/dev/v4l-subdev*` node already present on every container start.
`/run` is a tmpfs, always writable regardless of `/sys`'s mount mode,
so this needs no extra capability and no `udev` package (dropped from
the Dockerfile).

## WebUI access

- **Ingress** (default): the add-on shows up in the Home Assistant
  sidebar, proxied through Supervisor.
- **Direct port**: also published on host port `8092` → container port
  `80`, in case Ingress doesn't get along with some part of Allsky's
  WebUI (e.g. features that assume they're served from `/`).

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

Note: the installer is run **without** `--skip`/`--skip2`. Those flags
exist for re-running `install.sh` on a machine that already has Allsky's
packages and web server installed — on the pinned version this add-on
tracks, passing either on a bare container makes `install_webserver_et_al()`
and most of `install_dependencies_etc()` return immediately, **before**
installing `lighttpd`, `php-fpm`, or Allsky's other dependencies, so the
WebUI would never actually come up. Running the plain installer means it
does its own `apt-get install`s and compiles its capture binary at
first-run, same as it would on a fresh Raspberry Pi — slower on first
boot (needs internet), but actually functional.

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

**This is a best-effort, generic shim, not a guarantee.** It was written
by reading `install.sh` from the outside, not by exhaustively testing
every dialog it can show across every Allsky version. If first-run
install doesn't fully complete (check the add-on log, and
`/var/log/allsky-ha-first-run.log` inside the container), you can finish
it by hand:

```bash
ha addons terminal allsky         # or: docker exec -it addon_local_allsky bash
su - allsky
cd ~/allsky
ALLSKY_HA_UNATTENDED=1 ./install.sh     # retry the unattended run, or
./install.sh                            # drop the env var for the real interactive whiptail dialogs
```

If you hit a dialog the shim answers wrong, please open an issue on this
repo with the dialog text — the shim can usually be taught about it.

## Bumping the Allsky version

1. Edit `ALLSKY_VERSION` in `allsky/build.yaml` (and the matching default
   in `allsky/Dockerfile`) to the new tag from
   [AllskyTeam/allsky releases](https://github.com/AllskyTeam/allsky/releases).
2. Bump this add-on's own `version` in `allsky/config.yaml`
   (independent of Allsky's version — this is the add-on wrapper's own
   version number). Release notes are drafted automatically from merged
   PR titles by the Release Drafter workflow.
3. Merge/push those changes to `main` (or run the workflow manually via
   "Run workflow" in the Actions tab) — `.github/workflows/build.yml`
   triggers on pushes to `main` under `allsky/**`, not on tags, and
   rebuilds/republishes the multi-arch image.

Note this only changes what a **fresh install** clones. An already-running
add-on upgrades Allsky itself through Allsky's own WebUI "Update" button,
same as on a real Pi — it is not tied to this add-on's image version.

### Publishing the image (public GHCR packages)

**One-time, manual, repo-owner-only step.** The very first time
`.github/workflows/build.yml` pushes each architecture's image, GHCR
creates that container package as **private** by default — per GitHub's
own docs, there is no API route to change that, only each package's own
Settings page, and only the account that owns it can do it. Home
Assistant Supervisor has no GHCR credentials configured, so it can only
pull a **public** image. Until this is done, installs will fail to pull
the image. For each of the two packages (`allsky-ha-aarch64`,
`allsky-ha-amd64`), on `github.com/jan-tdy?tab=packages` (or the
package's own page): **Package settings → Danger Zone → Change
visibility → Public**, then type the package's name to confirm. This is
a one-way change (GitHub does not let you make a package private again)
and only needs doing once per package, ever — new versions pushed to an
already-public package stay public.

## Known limitations

- **Biggest one**: the custom `systemctl` shim and `allsky-ha-watchdog`
  process supervision (see [Architecture risk](#architecture-risk-please-read))
  are new, untested-on-real-hardware code, replacing a systemd-as-PID-1
  approach that *was* tried and confirmed broken. They cover
  `ExecStart`/`ExecStartPre`/`User`/`Group`/`WorkingDirectory`/
  `Environment`/`EnvironmentFile`/`PIDFile` from real unit files, which
  is what install.sh's and Allsky's own units are expected to use — but
  if some service Allsky creates needs something beyond that (socket
  activation, `Type=notify` readiness, specific restart/backoff
  behavior), it may not behave quite like it would under real systemd.
  See `rootfs/usr/local/bin/systemctl`'s own comments for exactly what's
  supported.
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
  hasn't been tested against real ZWO hardware.
- `amd64` images exist for completeness/non-Pi HA hosts, but `install.sh`
  is itself Pi-oriented in places (e.g. `vcgencmd`, `rpi.gpio` handling) —
  expect some Pi-specific Allsky features to be unavailable off real Pi
  hardware regardless of what runs this add-on.
- The Raspberry Pi CSI camera probe tools (`rpicam-apps-lite`, from
  Raspberry Pi's own apt repository, `archive.raspberrypi.com/debian`)
  are only installed on the `aarch64` image — there's no CSI camera to
  probe for on `amd64` anyway. If you're on `amd64` with a ZWO USB
  camera, that's unaffected: USB detection only needs `lsusb`
  (`usbutils`), which is installed on both architectures.
- `log_level` is currently a placeholder option — Allsky's own log
  verbosity is controlled by the normal Allsky WebUI settings.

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
