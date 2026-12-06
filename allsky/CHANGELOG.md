# Changelog

## 0.1.0

- Initial unofficial Home Assistant add-on: Debian + systemd container
  cloning AllskyTeam/allsky `v2026.10.01_01`, unattended first-run via a
  `whiptail`-shimmed `install.sh`, Ingress WebUI, `full_access` device
  passthrough.
- Persist the installed Allsky tree, settings, and captured images under
  `/data/allsky` (Supervisor's per-add-on persistent storage) via a
  symlink set up on every boot, so an add-on image update no longer wipes
  them.
- Run the plain, unmodified `install.sh` instead of `install.sh --skip`:
  on a bare container, `--skip`/`--skip2` skip the very steps (installing
  `lighttpd`/`php-fpm`, compiling Allsky's capture binary) that make the
  WebUI work in the first place.
- Install Raspberry Pi camera probe tools (`rpicam-apps-lite`, via
  Raspberry Pi's own apt repo) on the `aarch64` image, and `usbutils`
  (`lsusb`) on both — without them, `install.sh`'s camera detection finds
  nothing and exits, even with a camera physically attached.
- Remove `Before=lighttpd.service` from the first-run unit: it deadlocked
  against `install.sh`'s own synchronous `systemctl start lighttpd`
  call, since that start was ordered to wait for a oneshot that was in
  turn waiting on it.
