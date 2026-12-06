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
- Have the whiptail shim prefer the configured locale (and its language
  prefix) in menu dialogs, not just `camera_type`: the locale picker is
  also a `--menu`, and picking the wrong one made `install.sh` treat it
  as a locale change, ask to reboot, get "No" from the same shim, and
  exit 0 without finishing — which first-run previously mistook for a
  complete install. first-run now also scans its own log for that
  "declined/cancelled" status text as a backstop, regardless of exit code.
- Remove `QHY` from the `camera_type` option: the pinned Allsky release's
  camera detection only probes for Raspberry Pi and ZWO USB cameras, so
  QHY could never actually complete first-run.
- Scope the "did install.sh actually finish" status scan to the current
  attempt's own output, not the cumulative, never-truncated first-run
  log — otherwise a stale failure from an earlier boot could fail a
  later, genuinely successful run.
- Raise the first-run unit's `TimeoutStartSec` from 30 minutes to 2
  hours: install.sh's own documentation estimates full setup can take
  up to an hour on slower/lower-end supported Pi hardware.
- Add `privileged: [SYS_ADMIN, SYS_RESOURCE, SYS_TIME]` and
  `apparmor: false` to `config.yaml`: `full_access` alone is a
  hardware-access flag, not a capability grant, and systemd (our PID 1)
  needs real capabilities plus a non-default AppArmor profile to manage
  cgroups/mounts. Document prominently that all of this (including
  `full_access`) is withheld by Supervisor's default-on Protection Mode
  regardless of what `config.yaml` requests, and that systemd-as-PID-1
  under Supervisor has no known precedent and isn't confirmed to work
  on real hardware yet.
- Handle `install.sh`'s `STATUS_NO_FINISH_REBOOT` exit: on a **fresh**
  install, upstream's `REBOOT_NEEDED` flag is never cleared (that only
  happens on an in-place upgrade from a recent prior version), so
  `install.sh` always exits 0 at that checkpoint — before it has
  started Allsky's capture — saying a reboot is needed. first-run's
  status-text backstop now also scans for this ("the Pi needs a
  reboot") and treats it as "not finished," so the marker isn't written
  and it retries on the next container start. On that retry,
  `install.sh` itself shows a different, one-time "have you already
  performed those steps?" dialog, which the whiptail shim now answers
  "Yes" to (that dialog's text also happens to mention "reboot," so it
  needed its own exception from the shim's normal "decline any dialog
  that mentions reboot" rule) — that run is what actually calls
  `install.sh`'s own `start_Allsky` and marks the install complete.
- Document that the two GHCR packages this workflow pushes to
  (`allsky-ha-aarch64`, `allsky-ha-amd64`) are created **private** by
  GHCR on their first push, and that there's no API/workflow way to
  flip that — only a one-time, manual, repo-owner-only step in each
  package's own Settings page does it (see `DOCS.md`). Without it,
  Supervisor (no GHCR credentials) can't pull the image at all.
- Document the Raspberry Pi CSI camera's host-level `config.txt`
  device-tree-overlay prerequisite: it's below Supervisor/add-on level
  entirely (no `/dev/video*`/`/dev/media*` exist on the host at all
  until it's enabled), so nothing in this add-on's own config —
  `full_access`, `privileged`, device passthrough — can substitute for
  it or detect it's missing beyond failing camera detection the same
  way a bare Pi with no camera would.
