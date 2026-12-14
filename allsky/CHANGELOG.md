# Changelog

## 0.5.35

**Fixed a Codex review finding on the 0.5.34 fix: the new
`allsky-ha-watchdog` → `allsky-ha-first-run` s6 dependency could leave
already-running core services with no crash-recovery for an entire boot
whenever `install.sh` failed (e.g. no camera attached yet on first
run).**

`allsky-ha-first-run.sh` enables and starts the core services
(lighttpd, php-fpm, rsyslog, allsky, allskyperiodic, allskyserver)
*before* it ever invokes the upstream `install.sh` — and `install.sh`
genuinely exits non-zero whenever no camera is attached (expected on a
fresh add-on install). Since 0.5.34 made `allsky-ha-watchdog` wait for
the whole `allsky-ha-first-run` oneshot to *succeed* (to avoid a
different race — see 0.5.34 below), a failed `install.sh` run meant the
watchdog never started at all for that boot, leaving those
already-enabled, already-running services with no restart-on-crash
protection.

Split the stale/empty `tmp/saveImage-pid.txt` lock cleanup out of
`allsky-ha-first-run.sh` into its own new, always-succeeding s6 oneshot
(`allsky-ha-lock-cleanup`). Both `allsky-ha-first-run` and
`allsky-ha-watchdog` now depend on this new oneshot instead of
`allsky-ha-watchdog` depending on the whole `allsky-ha-first-run`
script — keeping the original ordering guarantee (the lock is cleaned up
before the watchdog's first check, so it never deletes a real,
currently-held lock) without tying the watchdog's own startup to
`install.sh`'s success or failure.

That split introduced a new, narrower race Codex also caught on review:
`allsky-ha-watchdog` could now start `php8.2-fpm.service` from its
persisted "enabled" marker *in parallel* with `allsky-ha-first-run.sh`,
possibly before that script's own `clear_env = no` rewrite ran — and
since the script only `systemctl start`ed (not restarted) php-fpm, an
already-running php-fpm (started first by the watchdog) kept its stale
`clear_env = yes` config, losing `BLINKA_FORCECHIP`/`BLINKA_FORCEBOARD`
for every php-fpm WORKER (Module Manager "Test" calls these directly, no
`sudo` involved) for that whole boot. Moved `php8.2-fpm.service` from the
`start` line to the `restart` line in `allsky-ha-first-run.sh`'s "ensure
core services" block — the same fix already used there for
lighttpd/allsky/allskyperiodic/allskyserver since 0.5.20, for the same
race.

## 0.5.34

**Live View could get permanently stuck on a stale image, with no
errors visible anywhere explaining why: `tmp/saveImage-pid.txt` (the
simple "only one save at a time" PID lock `saveImage.sh` uses) could
end up EMPTY, which `one_instance()` treats as held forever, not just
stale.**

Confirmed directly: an empty lock file makes `[[ -d "/proc/${CURRENT_PID}" ]]`
evaluate `[[ -d "/proc/" ]]` (an empty PID appended to "/proc/" is just
"/proc/", which always exists) - always true, so every future capture
aborted with "Another saveImage is in progress", forever, with the exact
symptom visible in the log: "Process  still has lock" (note the two
spaces - the holder PID was blank) and a downstream `ps -fp ''` failure
("list of process IDs must follow -p"). Reproduced the empty-file
condition directly: force-killing `saveImage.sh` (e.g. `pkill -9`) at
the exact moment it (re)writes this file truncates it before the new
PID is written.

A stale lock file surviving a container recreate can never be valid in
the first place - no PID from a previous container instance can
possibly still be running in a fresh one - but `one_instance()` has no
way to know that.

Fix: remove `tmp/saveImage-pid.txt` on every boot, before anything can
race against it. Codex review caught a real ordering gap in this fix
itself: `allsky-ha-watchdog` and `allsky-ha-first-run` (the s6 service
that runs this cleanup) both depend only on `allsky-ha-init`, so on an
already-installed container restart the watchdog can start
`allsky.service` (and so capture) before first-run has run this
cleanup — deleting a lock a real, currently-running `saveImage.sh`
instance legitimately holds, letting a second one start concurrently
and defeating `one_instance()` entirely. Fixed by adding
`allsky-ha-first-run` (a oneshot) as an explicit s6 dependency of
`allsky-ha-watchdog`, so s6 waits for the former to fully finish before
the latter starts. Confirmed safe: `allsky-ha-first-run.sh` only exits
non-zero before `install.sh` has ever completed once (e.g. no camera
attached yet), a state with nothing "enabled" for the watchdog to
manage anyway, so gating the watchdog on it this way costs nothing in
that case either.

If you're hitting this now on existing hardware, fix it immediately
without waiting for the image rebuild: `rm -f /data/allsky/tmp/saveImage-pid.txt`.

Codex review caught a real gap in this fix: clearing the lock only at
boot doesn't recover a container where it goes empty again LATER in
the same boot (e.g. an OOM kill, or manual intervention, mid-write,
after first-run has already run once) - the add-on would need a full
restart to self-heal. Fixed by also checking for (and clearing) an
empty lock file in `allsky-ha-watchdog.sh`'s own ~10s loop, alongside
its other self-healing checks, so this now recovers automatically at
runtime too, not just at boot.

Codex review then caught a real race in that very fix: `one_instance()`
opens the lock file with truncation, which can momentarily make a
legitimate, in-progress capture's lock look like an empty/invalid one
for an instant before the real PID is written. Deleting it in that
exact window would be worse than the original bug - a second,
concurrent capture could start right alongside the first, the very
thing `one_instance()` exists to prevent. Fixed by only removing an
empty lock once it has been seen empty on two consecutive ~10s checks,
long enough to tell a genuinely stuck lock apart from this narrow
write-in-progress window.

**A second, unrelated regression found while testing the above: Module
Manager's "import board" fix (0.5.32) only worked by accident.**

`sudo`'s own default `env_reset` behaviour strips almost every
environment variable - `BLINKA_FORCECHIP`/`BLINKA_FORCEBOARD` (this
image's own `ENV`) included - before running the target command as the
new user. This is sudo's own well-documented default, nothing specific
to this add-on's sudoers file. Every path that (re)starts
`allsky.service` goes through a `sudo systemctl ...` call somewhere:
Allsky's own WebUI (running as `www-data`), `allsky-ha-watchdog.sh`,
and this add-on's own first-run script, all alike - so 0.5.32's fix
only ever worked when a process happened to reach `python3` through a
chain with no `sudo` boundary in it at all. Confirmed directly on real
hardware: a live, currently-running `allsky.sh` (started via
`sudo systemctl restart`) had NEITHER variable in its own
`/proc/<pid>/environ`, reproducing the exact same "import board"
`NotImplementedError` 0.5.32 had already (incompletely) fixed, and
verified the mechanism itself in a sandbox: a test variable vanished
across a plain `sudo`, and survived with an explicit `env_keep`.

Fix: add `Defaults env_keep += "BLINKA_FORCECHIP BLINKA_FORCEBOARD"` to
this add-on's own regenerated sudoers file. A `Defaults` line applies
regardless of which user or command invokes `sudo`, so this one line
covers every call site at once.

**A third regression in the same family: Module Manager's "Test"
feature still failed with the identical "import board" error, even
with the `env_keep` fix above already deployed.**

Module Manager's "Test" runs a module directly via PHP
(`html/includes/moduleinstallerutil.php`), as the `www-data` php-fpm
worker, with no `sudo` in between at all - so the `env_keep` fix above
(which only helps `sudo` call sites) never applied to this one.
php-fpm's own default `clear_env = yes` strips almost every environment
variable from its own worker processes before anything else runs - the
same category of problem as `sudo`'s `env_reset`, just a different
layer, with no `sudo` involved.

Fix: set `clear_env = no` in every php-fpm pool config
(`/etc/php/8.2/fpm/pool.d/*.conf`), letting ALL of php-fpm's own
environment through to its workers (matching this image's own
container-wide `ENV` automatically) instead of requiring every single
variable to be named individually via `env[NAME] = value`.

**Codex review caught the real, one-hop-earlier gap in both fixes
above: this add-on's own first-run script never had these variables to
begin with.**

`allsky-ha-first-run-wrapper.sh`'s own last line invokes
`allsky-ha-first-run.sh` via `su -l allsky` - a LOGIN shell, which
discards the calling process's environment (this image's own
container-wide `ENV`, `BLINKA_FORCECHIP`/`BLINKA_FORCEBOARD` included)
before the script's own code ever runs. By the time this script makes
its own `sudo systemctl start/restart` calls for `allsky.service` and
`php8.2-fpm.service`, there was nothing left for the sudoers
`env_keep` fix to preserve.

Fix: export both variables directly inside `allsky-ha-first-run.sh`
itself, instead of relying on them surviving the `su -l` hop from this
image's container-wide `ENV`.

## 0.5.33

**`allsky_shared.py`'s `set_permissions()` spammed
`PermissionError: [Errno 1] Operation not permitted` on `os.chown(...)`
for `tmp/extra`, `tmp/extra/allsky_camera.json`, `tmp/overlaydebug.txt`
on every single capture.**

Called constantly by the flow/module system (every capture, via
`saveImage.sh` -> `flow-runner.py`), `set_permissions()` does
`os.chown(file_name, -1, gid)` to set a file's GROUP to `www-data`
(`ALLSKY_WEBSERVER_GROUP`) without changing its owner. POSIX allows an
unprivileged, non-root file OWNER to change a file's group, but only to
a group that process is ITSELF a member of. This add-on's own "allsky"
user, created with no extra groups, was never a `www-data` member - on
real Raspberry Pi OS this is never an issue because the default user
(e.g. "pi") comes pre-configured as a member of a long list of groups,
`www-data` included, as an ambient assumption Allsky's own runtime code
relies on without ever setting it up itself.

Fix: create the "allsky" user as a member of "www-data" too, mirroring
Raspberry Pi OS's own real-world default.

If you're hitting this now on existing hardware, fix it immediately
without waiting for the image rebuild: `sudo usermod -aG www-data allsky`
then restart `allsky.service`.

## 0.5.32

**Module Manager failed to install ANY module ("Failed to install
X") - unrelated to capture, this is Allsky's own Python module
system.**

Every module imports `scripts/modules/allsky_shared.py`, which
unconditionally does `import board` (Adafruit Blinka), regardless of
whether the specific module actually needs GPIO. Confirmed on real
hardware: this failed with `NotImplementedError: adafruit-
platformdetect ... was unable to identify the board`. Root cause:
Blinka's own board autodetection reads `/proc/device-tree/model`,
which does not exist in this container at all (HA Supervisor/Docker
doesn't expose it, even with `full_access`), even though
`/proc/cpuinfo` (which Blinka doesn't check for this) correctly shows
the real "Raspberry Pi 5" model the whole time.

A second, compounding issue: even once Blinka's board detection is
fixed, its first real use also wants to install its own `gpiod`
dependency, and does so via an INTERACTIVE "Install them into the
current Python environment? [Y/n]" prompt - which hangs/fails when
triggered non-interactively, as Allsky's own Module Manager does (a
PHP-spawned Python process with no TTY).

Fix: set `BLINKA_FORCECHIP=BCM2712` / `BLINKA_FORCEBOARD=RASPBERRY_PI_5`
(Blinka's own documented override to skip autodetection) as container-
wide environment variables, and pre-install `gpiod` into Allsky's own
persistent venv every boot (idempotent - pip is a no-op once it's
already there), so Blinka's own check never finds it missing and never
prompts. Verified directly: `import board` failed without these and
succeeded with them, on the same hardware, in the same container.

## 0.5.31

**0.5.30 fixed capture itself, but the WebUI's Live View still never
updated: saveImage.sh's own in-place "stretch" step
(`convert "$IMG" ... "$IMG"`) failed on EVERY image with "unable to
open image ... Invalid argument" / "ERROR: Unable to stretch image;
not saving."**

Direct side effect of 0.5.30's own fix: `rpicam-still` now runs
setuid-root with no file capabilities, so it writes its output file as
root, and root's default umask (022) makes that a plain 644
(`rw-r--r--`) file - the owning user (root) can read/write it, but the
"allsky" group only gets read. Allsky's own saveImage.sh then rewrites
that exact file in place (`convert "$IMG" -sigmoidal-contrast ...
"$IMG"`) running as the plain, unprivileged "allsky" user, which can
open the file for reading (group read is enough) but cannot reopen it
for writing back to the same path, since a plain 644 file's group has
no write bit at all.

Confirmed on real hardware: every single capture succeeded after
0.5.30 (no more "failed to open file"), but the stretch step then
failed on every one of them, so `image.jpg` - the file the WebUI's
Live View actually serves - never updated past its startup placeholder
image, even though real captures were piling up successfully as
`image-*.jpg`. Reproduced directly: `convert` writing to a *different*
destination succeeded on the exact same source file; only overwriting
it in place, as saveImage.sh does, failed.

Fix: set a permissive `umask 002` in this add-on's own
`rpicam-still`/`libcamera-still` wrapper shims, before exec'ing the
real, setuid-root binary. umask is a plain process attribute - it is
NOT reset by a setuid transition, so it carries through to the real
binary's own file creation, making its new files 664 (`rw-rw-r--`)
instead of 644. The "allsky" group (which the "allsky" user, running
saveImage.sh, belongs to) then has write access too, letting the
in-place convert succeed.

If you're hitting this now on existing hardware, fix the already-
captured files once by hand: `chmod 664 /data/allsky/tmp/current_images/image-*.jpg`.

## 0.5.30

**The actual root cause of "failed to open file .../image-*.jpg" /
"maximum number of consecutive errors of 5 reached" - every single
capture, 100% reproducible. Not a permissions, duplicate-process or
disk-space issue after all: this project's own `setcap` + `setuid`
combination on rpicam-still silently stripped it down to a single
capability, losing CAP_DAC_OVERRIDE.**

Found by hand-tracing on real hardware after exhausting every other
theory (directory permissions, disk/inode space, duplicate capture_RPi
processes, this add-on's own rpicam-still wrapper shim, mount options)
- confirmed with `strace`, confirmed by running the real binary
directly (bypassing this add-on's own wrapper shim entirely) with the
identical failure, and finally confirmed with a standalone C test
binary reproducing the exact capability transition in isolation.

Root cause: since 0.5.2, this project's Dockerfile has run BOTH
`setcap cap_dac_read_search+ep` AND `chmod u+s` (setuid root) on
rpicam-still/libcamera-still, believing both together were strictly
safer ("belt and suspenders") than either alone. Per `capabilities(7)`'s
execve() transition rules, a binary carrying ANY explicit file
capabilities does NOT get the classic "plain setuid-root inherits the
full capability bounding set" behavior - its capability set becomes
EXACTLY what the file lists (here, only `cap_dac_read_search`) and
nothing else, even with euid 0. Verified directly: a standalone test
binary with setuid alone got the full capability set (`CapEff`
included `CAP_DAC_OVERRIDE`); the identical binary with setuid +
`setcap cap_dac_read_search` got `CapEff = cap_dac_read_search` ONLY -
`CAP_DAC_OVERRIDE` entirely absent.

That silently worked for `/dev/dma_heap/*` (mode 0600, owned
`root:root`): euid 0 IS that owner, so plain owner permission bits
already grant access, no capability needed at all. It silently did NOT
work for writing to Allsky's own `${ALLSKY_HOME}/tmp/current_images/`
(owned `allsky:www-data`, not root): euid 0 is neither that owner nor
in that group, so access fell to the directory's "other" permission
bits (`r-x`, no write) - and without `CAP_DAC_OVERRIDE` actually
present, root got denied exactly like any other non-owning user. This
is why capture always got as far as "Still capture image received"
(camera/dma_heap access always worked) and then failed to write the
output file, every single time, on every single capture.

Fix: drop the `setcap` call entirely, keep only `chmod u+s`. A binary
with no file capabilities at all gets the full capability bounding set
on exec via the classic setuid-root behavior, which already includes
`CAP_DAC_OVERRIDE` (one of Docker's default 14 capabilities) - covering
both the dma_heap `O_RDWR` open and writing Allsky's own output images
with a single, simpler mechanism.

## 0.5.29

**WebUI's Start/Stop/Restart buttons for Allsky failed with systemd's
own real error: "System has not been booted with systemd as init
system (PID 1). Can't operate. Failed to connect to bus: Host is
down."**

Root cause: Allsky's own WebUI (`html/includes/allskySettings.php`)
hardcodes the *absolute path* `sudo /bin/systemctl ...` for its Start/
Stop/Restart buttons, bypassing `$PATH` entirely. One of this image's
apt packages pulls in the real `systemd` package as a transitive
dependency, which installs a REAL `systemctl` binary at
`/usr/bin/systemctl` (== `/bin/systemctl`, Debian's `/bin` is a symlink
to `/usr/bin`). That real binary sat right next to our own shim at
`/usr/local/bin/systemctl` - our shim wins for anything that resolves
`systemctl` via `$PATH` (it comes first), but Allsky's own hardcoded
absolute-path calls went straight to the real, non-functional binary
instead, which of course fails immediately since there's no real
systemd running in this container.

Fix: after all apt packages are installed, forcibly symlink
`/usr/bin/systemctl` and `/bin/systemctl` to our own shim, so every
caller gets it - whether it resolves `systemctl` via `$PATH` or calls
an absolute path directly.

## 0.5.28

**Capture kept failing with "failed to open file .../image-*.jpg" and
"failed to acquire camera ... Device or resource busy" - because our
own `systemctl` shim never actually killed the capture process on
stop/restart, so duplicate `capture_RPi` processes piled up fighting
over the one physical camera.**

Root cause, found by hand-tracing real hardware: `allsky.sh`
(`ExecStart` of `allsky.service`) deliberately traps away SIGTERM/
SIGINT/SIGHUP (`trap "catch_signal" SIGTERM SIGINT SIGHUP` with
`catch_signal() { return 0; }`) - it has its own stop mechanism, meant
for a real systemd that eventually escalates to SIGKILL via
`TimeoutStopSec`. Its direct child, the actual capture program
(`capture_RPi`/`capture_ZWO`), runs in the *foreground* inside
`allsky.sh`, blocking on it synchronously.

Our `systemctl` shim's `do_stop()` only ever signalled the *one*
tracked pid (`allsky.sh` itself). SIGKILLing a parent never propagates
to its children - so killing `allsky.sh` merely orphaned the
still-running `capture_RPi`, which kept the camera/DMA-heap device open
forever. The next start then spawned a brand new `capture_RPi`
alongside the orphaned old one, and both fought over the same physical
camera - confirmed on real hardware (`pgrep -af capture_RPi` showing
two separate PIDs, and a manual `strace` repro showing "Could not open
any dmaHeap device" / "Device or resource busy" when a second instance
tried to grab the camera the first was still holding).

Fix: `do_start()` now launches each service with job control (`set -m`)
so it gets its own process *group* (pgid == its own pid); `do_stop()`
now signals that whole group (`kill -TERM/-KILL -- "-$pid"`) instead of
just the one tracked pid, so a SIGKILL reaches every descendant,
`capture_RPi` included. Reproduced and verified the exact
parent-ignores-SIGTERM + foreground-child scenario in a sandbox before
pushing: a plain single-pid `kill -KILL` left the child running; the
process-group kill reliably killed both.

If you're hitting this now on existing hardware, kill the orphaned
processes once by hand before updating: `sudo pkill -9 -f capture_RPi`.

## 0.5.27

**WebUI's "System Messages" Clear button did nothing. Same non-
persistence bug, this time for sudo itself.**

`install.sh`'s own `create_sudoers()` templates `config_repo/
sudoers.repo` into `/etc/sudoers.d/allsky` once, during its own
one-time run, granting the `allsky` user full passwordless sudo AND
`www-data` (the webserver) passwordless sudo for the dozens of specific
commands Allsky's own PHP pages run as `www-data` via `sudo` (Stop/
Start/Reload the allsky service, `includes/messageutil.php`'s
`sudo rm -f` to clear System Messages, config backup/restore, WiFi/
DHCP, i2c, etc). This add-on's own Dockerfile only ever granted
passwordless sudo to the `allsky` user, never to `www-data` - and since
`/etc/sudoers.d` is non-persistent (container writable layer), even if
it had been granted once it would be lost on every container recreate.
Same bug class as everything else in this history.

Real-hardware symptom: the WebUI's "System Messages" Clear button
silently did nothing - its `sudo rm -f` always failed because
`www-data` has no sudo access at all.

Fix: regenerate `/etc/sudoers.d/allsky` every boot from Allsky's own
persistent `config_repo/sudoers.repo` template, with the same `sed`
substitutions `create_sudoers()` uses, validated with `visudo -cf`
before being installed so a malformed file can never lock out sudo.

## 0.5.26

**WebUI's own System -> Logs page: "Unable to read the log file. Check
file path and permissions for the web server user." Same non-
persistence bug, one more file (pair).**

`install.sh`'s own `create_allsky_logs()` `chmod 664` +
`chgrp allsky`'s `/var/log/allsky.log` and `/var/log/allskyperiodic.log`
once, during its own one-time run, so the WebUI (running as `www-data`,
a different user/group than `allsky`) can read them. `/var/log` is
non-persistent, same bug class as everything else in this history:
`rsyslog` recreates these files itself on its own first write after a
container recreate, with its own default, more restrictive
permissions.

Fix: `touch` + `chmod 664` + `chgrp allsky` both log files every boot,
regardless of whether `rsyslog` has written to them yet.

## 0.5.25

**0.5.23 fixed missing CSS/JS under Ingress, but saving Settings then
gave "404: Not Found" — the same Ingress sub-path problem, in HTTP
redirects this time, not page content.**

Confirmed on real hardware after a Settings save. Allsky's own
`redirect()` helper (`html/includes/functions.php`) sends the browser's
*next* request to a root-relative URL too, two different ways:

- a plain `Location: /index.php?...` HTTP header (normal 302, or the
  AJAX "custom 278" variant) — the 0.5.23 fix only rewrote HTML body
  content, never touched HTTP headers, so this still broke under
  Ingress exactly like the CSS/JS did.
- a JSON body `{"redirect": "/index.php?...", "message": ...}` (the
  AJAX `useJsonForAjax` variant, which Allsky's own JavaScript reads
  and navigates to directly) — invisible to the HTML-only rewrite,
  since its `Content-Type` is `application/json`.

Both are now rewritten too, from the same prepend script, each scoped
narrowly: the `Location` header only when it's genuinely root-relative
(never touches an already-absolute or protocol-relative URL), and the
JSON case only rewrites the specific `redirect` field — any other JSON
API response (`execute.php` and friends) is left completely untouched.
Verified the JSON-rewrite logic directly (including that a `message`
field that happens to contain a path-like string is correctly left
alone).

## 0.5.24

**Made `allsky-ha-watchdog`'s auto-restart optional.**

It restarts anything "enabled" that isn't running, every ~10 seconds —
needed since there's no real systemd here to do that on its own. But
that also means clicking Allsky's own WebUI "Stop" button (as opposed
to "Disable") only calls `systemctl stop`, which doesn't clear the
"enabled" marker — so the watchdog was undoing a plain manual Stop
within ~10 seconds, fighting the WebUI's own button.

Added a `watchdog` add-on option (default `true`, so a fresh install
still self-heals on its own). Turn it off if you want Allsky's own
Stop/Restart WebUI buttons to behave exactly as they do on a real Pi
(which also has no systemd auto-restarting anything crashed or
stopped). This only affects the ongoing auto-heal loop — the initial
start of enabled services at container boot is handled separately in
`allsky-ha-first-run.sh` and isn't affected by this option.

## 0.5.23

**WebUI loaded (0.5.22), but with zero CSS/JS when opened from Home
Assistant's sidebar (Ingress) — a real, documented Home Assistant
limitation, not another infra persistence bug, fixed without touching
Allsky's own code.**

Confirmed on real hardware: the page HTML loaded fine through Ingress,
but every asset 404'd. Allsky's own templates hardcode root-relative
links (`href="/css/allsky.css"`). Home Assistant's own developer docs
spell this out directly: Ingress serves an add-on under a per-install
sub-path (e.g. `/api/hassio_ingress/<token>/`), and "Absolute links,
like `/static/app.js` ..., point to Home Assistant instead of your app
and fail." Direct, non-Ingress access (the add-on's own port, or the
"Open Web UI" button) was never affected, since there's no sub-path to
account for there.

Home Assistant's own documented fix is for the app to use relative URLs
throughout — not something this project can do without modifying
Allsky's own source, which it deliberately never does. Instead: a small
PHP `auto_prepend_file` (loaded ahead of every PHP request, entirely
outside Allsky's own tree) rewrites `href="/`/`src="/`/`action="/` in
HTML responses to include the Ingress path, read from the
`X-Forwarded-Prefix` header Home Assistant 2026.12+ sets on every
Ingress-proxied request (falling back to the older, deprecated
`X-Ingress-Path`, same value, for earlier HA Core releases) — both
confirmed against Home Assistant's own developer documentation. A
direct, non-Ingress request sends neither header, so the page is served
completely unmodified in that case. Non-HTML responses (JSON API
endpoints Allsky's own JavaScript calls) are left untouched, checked via
each response's own `Content-Type`.

Unlike almost everything else in this history, this doesn't need
regenerating on every boot: both new files are baked directly into the
image, which is always fresh on every container recreate.

## 0.5.22

**lighttpd and php-fpm both reachable now (0.5.21), but the WebUI
crashed with a PHP fatal error — the same non-persistence bug, one
more time, for `sunwait`.**

`html/includes/functions.php`'s `initialize_variables()` calls
`exec("sunwait poll exit set angle ...")` to determine day/night.
Confirmed on real hardware: `sunwait` was missing from `/usr/bin`, so
the `exec()` call returned an unexpected exit code, hit a code path
that calls `$status->addMessage(...)` on a `$status` that was never
initialized, and PHP crashed with "Call to a member function
addMessage() on null".

Root cause: `src/Makefile`'s `install` target (run once by
`install.sh`) copies `capture_RPi`/`capture_ZWO`/`keogram`/
`startrails`/`uhubctl` into `${ALLSKY_HOME}/bin` (persistent — those
are fine) but copies `sunwait` specifically to the system path
`/usr/bin` (non-persistent — same bug class as every other fix in this
history, just a different single file this time).

Fix: re-install the already-compiled `sunwait` binary (its sources
under `${ALLSKY_HOME}/src` are persistent, so this is a cheap `install`
with no recompile) to `/usr/bin` every boot.

## 0.5.21

**lighttpd and php-fpm both run correctly now (0.5.20), but the WebUI
still returned 503 — a socket path mismatch between Debian's packaged
lighttpd config and php8.2-fpm's own pool config.**

Confirmed on real hardware: `lighttpd/error.log` showed
`establishing connection failed: socket: unix:/run/php/php-fpm.sock:
No such file or directory`, while `ps aux` and php-fpm's own log
showed it genuinely running fine. Debian's packaged
`fastcgi-php-fpm.conf` (enabled via `lighty-enable-mod`, not an Allsky
template) points at the generic `/run/php/php-fpm.sock`, but
`/etc/php/8.2/fpm/pool.d/www.conf` listens on the version-specific
`/run/php/php8.2-fpm.sock` — the two never matched on this image.

Fix: rewrite that socket path to the real one every boot, right after
enabling the fastcgi-php-fpm lighttpd module (idempotent, same pattern
as everything else in this history).

Also noted for the next real-hardware test: `allsky.service` itself
exits cleanly and immediately with "Stopping Allsky: Allsky settings
need review" (not a crash) until Latitude/Longitude are set in the
WebUI — `allsky-ha-watchdog` keeps restarting it every ~10s in the
meantime, which is expected, if noisy, until that's done once in the
WebUI.

## 0.5.20

**The actual root cause behind the recurring "Address already in use" /
"Another FPM instance seems to already listen" flakiness — a real bug
in this add-on's own `systemctl` shim, found by hand-tracing real
hardware behavior, not guessed at.**

Real hardware testing kept hitting the same shape of failure for both
lighttpd and php-fpm: `systemctl start` reported the service as
"already stopped" then failed to bind its port/socket, while `ps aux`
showed the OLD process from an earlier start very much still alive.

Root cause: `do_start()`'s wait loop for a unit's `PIDFile=` only
checked that the file *existed*, never that its *content* had actually
changed — so a leftover PIDFile from a previous run satisfied the wait
instantly, before the new process had a chance to overwrite it with
its own PID. `tracked_pid()` then kept reading the OLD PID. On the next
stop, `do_stop()` correctly found that stale PID was dead (`kill -0`
failed) and reported "already stopped" — without ever touching the
REAL still-running old process, which kept holding the port/socket the
next start attempt needed.

Fix: `do_start()` now deletes any PIDFile= right before launching, so
the wait loop genuinely waits for the new process's own fresh one.
`do_stop()` now also kills by matching the unit's exact `ExecStart=`
command line, as a safety net regardless of whether the PID-based kill
found the real process.

Also, `avahi-daemon` is no longer auto-enabled: it needs a real `dbus`,
which this container doesn't have, so it never actually starts, and
`allsky-ha-watchdog` was retrying it every 10 seconds forever,
flooding the logs for something this add-on doesn't need (mDNS/.local
hostname advertisement, not the WebUI or capture).

Also fixed, from Codex's review of PR #22: `allsky-ha-first-run.sh`
regenerates lighttpd's and Allsky's own service configs every boot, but
`allsky-ha-watchdog` can race it (both only depend on `allsky-ha-init`)
and start those services from the OLD config first — `enable --now` is
then a no-op since they're already "running". Those specific services
now get an explicit, unconditional `restart` instead, so the freshly
written config always takes effect regardless of which process wins
the race.

## 0.5.19

**Every service finally starts (0.5.17/0.5.18), but the WebUI showed
Debian's lighttpd placeholder page, not Allsky — and fixing that
exposed an ordering bug in 0.5.17's own fix.**

Two things, found on real hardware:

1. Allsky's own lighttpd vhost config (`create_lighttpd_config_file()`
   in `installUpgradeFunctions.sh`) is written straight to
   `/etc/lighttpd/lighttpd.conf` by `install.sh`, once — the exact same
   non-persistence problem as the systemd units (0.5.17) and apt
   packages (0.5.16), just a different file. Without it, lighttpd
   starts fine but serves Debian's own default site.
2. Regenerating that file (same fix pattern: redo it every boot, from
   the same repo template and fixed substitutions install.sh itself
   uses) uncovered a second, real bug: lighttpd failed to (re)start
   with "Undefined env variable: LANG" / a config parse error, on
   *every* boot — not just while debugging manually. Allsky's own
   `lighttpd.conf.repo` template has `"LANG" => env.LANG` in its
   `setenv.add-environment` block, which lighttpd reads from its own
   process environment at start time. 0.5.17's "ensure core services"
   block ran *before* this add-on's own locale/`LANG` export (which
   only happened later, inside the once-only fresh-install branch) — so
   lighttpd never had `LANG` set when this script (re)started it.

Fix: export `LANG` right after reading this add-on's own options,
before anything that enables or starts a service, on every boot — and
regenerate Allsky's own lighttpd vhost config the same way the systemd
units already get regenerated.

## 0.5.18

**0.5.17 got lighttpd/php-fpm enabled and running, but Allsky's own
capture (`allsky.service`) still never started — a real bug in this
add-on's own `systemctl` shim, not another non-persistence issue.**

`allsky.service`/`allskyperiodic.service`/`allskyserver.service` all
failed immediately on start with `sh: 1: exec: -c: not found`.
Confirmed on real hardware, then reproduced directly against real `su`
in a sandbox: the `systemctl` shim's `run_as()` execs a non-root
`ExecStart` via
`su -s /bin/sh -c "exec \"\$@\"" "$user" -- sh -c "$exec_start"` — but
`su` treats the `--` right after the username as **its own** option
terminator, not as an argument handed to the invoked shell (unlike a
plain `sh -c ... -- ARGS`, where `--` becomes `$0`). So the real `sh`
token silently became `$0` and dropped out of `"$@"`, `-c` became `$1`,
and `exec "$@"` ran `exec -c "$exec_start"` instead of
`exec sh -c "$exec_start"`.

This never showed up on `lighttpd`/`php-fpm`/`rsyslog`, which have no
`User=` in their unit files and so never hit this branch at all —
Allsky's own three units all set `User=allsky`, so capture never got a
chance to start.

Fix: add a dummy placeholder argument right after `--` to absorb `su`'s
own `$0` slot, so `"$@"` inside the `-c` script now correctly holds the
whole real command. Verified directly against real `su` before pushing
(reproduced the exact failure with the old code, confirmed the fix
with the new code, both against an actual Linux user account, not
simulated).

## 0.5.17

**0.5.16 baked the needed packages into the image, but the WebUI still
didn't start — because the "enable" step, and the generated systemd
unit files themselves, are a separate non-persistence problem from the
packages.**

Confirmed on real hardware, after 0.5.16: `lighttpd`/`php8.2-fpm` were
genuinely installed (`dpkg -l` showed them), but `systemctl status`
reported both `inactive`, and manually trying `systemctl start
lighttpd.service` worked — because nothing had ever called `systemctl
enable` on this container. `install.sh` is the only thing that ever
calls `enable`, and it only runs once (gated by this add-on's own
persistent `.ha-install-complete` marker) — on every boot after the
very first, it's skipped entirely, so `enable` is never called again.
On top of that, the "enabled" bookkeeping itself
(`/etc/allsky-ha-enabled.d/`, read by `allsky-ha-watchdog.sh`) lived
under `/etc`, which is just as non-persistent as the apt packages were.

Two fixes:

1. Moved the "enabled" bookkeeping to `/data/allsky-ha-enabled.d`
   (persistent), in both the `systemctl` shim and the watchdog script.
2. `allsky-ha-first-run.sh` now explicitly `enable --now`s the core
   services (`lighttpd`, `php8.2-fpm`, `rsyslog`, `avahi-daemon`,
   `allsky`, `allskyperiodic`, `allskyserver`) on **every** boot,
   unconditionally, not just as a side effect of install.sh's one-time
   run — and, before that, re-runs `config_repo`'s own `make install`
   (idempotent) every boot too, since that's what actually writes the
   `allsky*.service` unit files, the udev rule, and the logrotate/rsyslog
   config in the first place, and those have the exact same
   non-persistence problem as everything else in this history (they
   live under `/etc`, not `/data`).

## 0.5.16

**Install finished successfully for the first time on real hardware (no
segfault, no hang) — but the WebUI never loaded. Root cause: the exact
same non-persistence bug 0.5.9 already fixed for libopencv-dev/libusb-dev,
just for a much bigger list of packages we hadn't baked in yet.**

Confirmed directly on real hardware: right after that successful
`install.sh` run, `lighttpd.service` was genuinely installed and running
(a real PID). After the add-on's next restart, `dpkg -l` showed it (and
every other package `install.sh` installs itself at run time — php-fpm,
avahi-daemon, rsyslog, ffmpeg, the Python packages the venv needs, and
more — see `install.sh`'s `install_webserver_et_al()`,
`install_dependencies_etc()`, `create_allsky_logs()`,
`install_PHP_modules()`, `install_Python()`) was gone entirely, and
`systemctl start lighttpd` failed with "no unit file found".

Mechanism: these packages are installed via `apt-get` inside the
container's own writable layer, which is **not** persistent — only
`/data/allsky` is. Once this add-on's own `.ha-install-complete` marker
(which lives under `/data/allsky`, so it *does* survive) exists,
`allsky-ha-first-run.sh` never runs `install.sh` again on a later
container recreate, so none of these packages — nor the services that
depend on them (the WebUI's lighttpd/php-fpm, logging's rsyslog, image
processing's ffmpeg/imagemagick, etc.) — ever get reinstalled.

Fix: bake the whole list into the Dockerfile image itself, the same way
0.5.9 already did for `libopencv-dev`/`libusb-dev` — `lighttpd`,
`php-fpm`, `php-gd`, `php-sqlite3`, `php-curl`, `php-zip`,
`avahi-daemon`, `hwinfo`, `tree`, `i2c-tools`, `ffmpeg`, `lftp`,
`imagemagick`, `sqlite3`, `bc`, `swig`, `rsyslog`, `libatlas-base-dev`,
`python3-pip`, `python3-full`, `libgfortran5`, `libopenblas0-pthread`,
and (arm64-only, from Raspberry Pi's own apt repo, same as
`rpicam-apps-lite`) `python3-picamera2`. `install.sh`'s own
`run_aptGet()` calls for these at first-run time become harmless no-ops
now that the packages are already present; its own config/start steps
(lighttpd config, PHP module enable, venv creation, etc.) are unaffected
and still run exactly as before.

## 0.5.15

**Segfault is fixed (confirmed by real hardware getting past that step
for the first time) — but install.sh then hung forever at the next
step: the Latitude/Longitude prompt.**

Root cause, traced through Allsky's own source: `install.sh`'s
`get_lat_long()` tries IP-based geolocation first (`wget --spider` +
`curl ipinfo.io`), but `wget` was never installed in this image, so that
check always failed and geolocation was always skipped. With no
geolocated default, the Latitude `whiptail --inputbox` dialog gets an
**empty** default — and this add-on's own `whiptail` shim, when it saw
an empty default, answered with `ALLSKY_HA_DEFAULT_INPUT` (the add-on's
hostname, "allsky") instead. "allsky" obviously isn't a valid
coordinate, `convertLatLong()` rejects it, and `install.sh`'s own
`while :; do ... done` loop around this exact dialog re-prompts forever
with the same (still empty-default) dialog — an infinite loop, which is
exactly what showed up as the install "getting stuck" on real hardware.

Two fixes:

1. Install `wget`, so IP-based geolocation actually gets a chance to
   work when the container has internet access — the common case, which
   answers the prompt with a real coordinate and skips the dialog's
   empty-default path entirely.
2. As a safety net regardless of network access: the `whiptail` shim no
   longer invents a non-empty fallback answer when an inputbox/
   passwordbox dialog has no default of its own. It now answers empty,
   which `install.sh`'s own `prompt_for_lat_long()` already handles as
   "user entered nothing" — a normal, immediate return, not a retry
   loop. Install then finishes successfully; Allsky itself just reminds
   you afterwards to set Latitude/Longitude in the WebUI before capture
   can start. (Checked every other `--inputbox` call this add-on's
   unattended install flow can actually reach: the hostname prompt is
   bypassed entirely in this add-on's setup, and the swap-size prompt
   always supplies a real computed default — so this change has no
   other effect on the installer's current behavior.)

## 0.5.14

**0.5.12's segfault fix didn't actually fix anything on real hardware —
found and fixed properly this time, with the real cause confirmed by
`od -c` on the actual bytes, not by offline simulation on reconstructed
sample text.**

0.5.12 added a filter inside the `rpicam-still`/`libcamera-still` shims
meant to strip libcamera's own INFO/WARN log lines (which Allsky's
`getRPiCameraInfo.sh` + its AWK parser miscount as extra, nonexistent
cameras — see 0.5.12's changelog entry for the full mechanism; that
diagnosis itself was and still is correct). But on real Pi 5 hardware,
the exact same segfault happened again on 0.5.13, identically.

Root cause of *that*: `rpicam-still --verbose` colorizes its severity
labels with ANSI escape codes, even though its output is piped (not a
terminal) in this context. A real captured line is:

```
[3:19:53.990025775] [192]  ␛[1;32mINFO ␛[1;37mCamera ␛[1;34mcamera_manager.cpp:330 ...
```

(confirmed with `od -c` on the actual bytes — "INFO" is preceded by an
`ESC[1;32m` sequence, not the plain whitespace the filter's regex
expected right after `[pid]`). So the severity filter added in 0.5.12
never matched a single real line — it was a complete no-op on actual
hardware, despite passing cleanly in this add-on's own offline
verification (which used manually-reconstructed, uncolored sample
text — a blind spot in that verification, not a flaw in the underlying
diagnosis). The stray INFO/WARN lines kept reaching
`getRPiCameraInfo.sh` unfiltered, `connected_cameras.txt` kept getting
bogus placeholder "camera 1".."camera N" entries exactly as before, and
`capture_RPi` kept segfaulting from the same `MAX_CAMERAS=10` buffer
overflow.

Fix: both shims now strip ANSI CSI escape sequences
(`sed 's/\x1b\[[0-9;]*m//g'`) from the combined output *before* the
severity match, unconditionally, so the filter works regardless of
whether the real binary colorizes its output. Verified directly against
the actual colorized bytes captured from real hardware (not
reconstructed text) before pushing.

## 0.5.13

**Codex review finding on 0.5.12, fixed: don't let the camera shims fail
confusingly on amd64 images.**

The `rpicam-still`/`libcamera-still` shims added in 0.5.12 live in
`rootfs/`, which the Dockerfile's `COPY rootfs/ /` copies onto every
architecture's image unconditionally — but the real binaries they wrap
(from the `rpicam-apps-lite` package) are only ever installed on arm64
(see the Dockerfile's "Raspberry Pi camera probe tools (arm64 only)"
block); amd64 has no CSI camera to probe at all. Before this fix, on an
amd64 image `command -v rpicam-still` would still find the shim file
itself (a real, executable file) and this add-on's own first-run camera
probe would then fail *inside* the shim, trying to exec a
`/usr/bin/rpicam-still` that was never installed — a confusing failure
mode, not a normal "command not found".

Both shims now check `[ -x "$REAL_BIN" ]` before doing anything else, and
if it's missing, print a plain `command not found`-style message and
exit 127, exactly as the shell itself would for a genuinely missing
command. No behavior change on arm64, where the real binary is always
present.

## 0.5.12

**Root cause of the `capture_RPi` segfault, found and fixed — not a guess
this time, reproduced and verified offline against the real data from
0.5.9/0.5.10's hardware logs before writing any code.**

The exact chain, confirmed by re-running Allsky's own unmodified
`scripts/utilities/getRPiCameraInfo.sh` AWK script against the real
`rpicam-still` output captured on this add-on's own Pi 5 + IMX477:

1. That script's `sed` preprocessing strips `[`, `]` and the first `:`
   from every line before parsing, so it can read lines like
   `0 : imx477 [4056x3040 ...]` as `0  imx477 4056x3040 ...`.
2. Its AWK program then treats **any** resulting line starting with a
   digit as a `--list-cameras` summary line, incrementing an internal
   `number_of_cameras` counter once per match — with no other check.
3. libcamera's own internal log lines are timestamped like
   `[6:57:57.337763376] [569]  INFO Camera camera_manager.cpp:330 ...`.
   After the same `sed` preprocessing strips their brackets and first
   colon, **they also start with a digit** — so each one gets miscounted
   as an extra, nonexistent camera too. The real hardware log had 13 such
   INFO/WARN lines (from libcamera's "Camera", "RPI", "V4L2" and
   "IPAProxy" categories) for a single real camera, pushing
   `number_of_cameras` to 14 and making the script emit 13 bogus
   placeholder `camera 1`..`camera 13` entries into Allsky's own
   generated camera-info file, each with empty fields — exactly what the
   real `connected_cameras.txt` pulled from the container showed.
4. Allsky's C++ side (`src/ASI_functions.cpp`) parses that file into
   fixed-size `MAX_CAMERAS == 10` arrays (`connectedCameras[]`, `aci[]`,
   `RPiCameras[]`, `CCs[][]`) with **no bounds check** against that
   limit. 14 entries into a 10-slot array is a real, unconditional
   buffer overflow — not merely cosmetic — which is what actually
   segfaulted `capture_RPi`, not the "Got bad ASI_BOOL/ASI_BAYER_PATTERN"
   warnings themselves (those are just the parser's honest complaints
   about the empty placeholder fields; harmless on their own, but a
   telltale sign the overflow was about to happen).

This fully explains the segfault's apparent randomness across container
restarts too: the number of stray timestamped log lines libcamera emits
on a given run isn't fixed, so whether the total crosses the 10-slot
limit can vary run to run.

Allsky's own code already tries to suppress exactly these lines, via
`LIBCAMERA_LOG_LEVELS=ERROR,FATAL` (set in both
`getRPiCameraInfo.sh` and `capture_RPi.cpp`) — but real hardware testing
proved that doesn't work: the real captured log has those INFO/WARN
lines present despite that export already running. (The documented,
unambiguous libcamera syntax for "every category" is `*:ERROR`, not a
bare `ERROR,FATAL` list — confirmed against libcamera's own
`Documentation/environment_variables.rst` and
`src/libcamera/base/log.cpp`.)

- **New `rpicam-still`/`libcamera-still` shims** (same shadowing pattern
  as the existing `whiptail`/`systemctl`/`udevadm` shims): they export
  the corrected `LIBCAMERA_LOG_LEVELS=*:ERROR` as a first line of
  defense, then exec the real binary and strip any INFO/WARN-severity
  timestamped log line from its combined output as a second,
  unconditional one — independent of whether the env var actually takes
  effect on a given libcamera build. ERROR/FATAL-severity lines are
  deliberately left alone (some callers, e.g.
  `determineCommandToUse()`, scan this same output for specific error
  text like "Device timeout detected").
  Verified end-to-end offline: feeding the real captured hardware output
  through this exact shim logic, then through Allsky's own unmodified
  `sed`+AWK pipeline, now produces exactly one correct `camera 0` entry
  and zero placeholder entries — the buffer overflow condition is gone.
  This also quietens this add-on's own camera diagnostics block and
  `install.sh`'s console output, which were showing the same noisy
  INFO/WARN lines.

## 0.5.11

**Revert 0.5.9's in-process install.sh retry — real hardware testing
showed it made things worse, not better.**

0.5.9 added an automatic 3-attempt retry loop around `install.sh` here,
on the theory that a `capture_RPi` segfault was a transient CSI-camera
open/close race that a fresh `install.sh` run would recover from, the
same way manually restarting the add-on repeatedly had appeared to.

Real Pi 5 + IMX477 testing on 0.5.10 disproved that: the segfault still
happened on attempt 1, and attempts 2 and 3 (retried in-process, 15s
apart) came back *worse* — "No connected cameras were detected" — a
failure mode that had never happened on an actual container restart.
In-process retry evidently leaves the CSI/libcamera stack in a worse
state than a full container restart does; it was a wrong guess that
should have been verified against real hardware before shipping, and it
made every failed install show 3 escalating errors instead of 1.

Back to a single `install.sh` attempt per container start — same
recovery as before 0.5.9 (restart the add-on), while the actual
`capture_RPi` segfault (still unexplained) gets diagnosed properly from
real data instead of another guess.

## 0.5.10

Real Pi 5 + IMX477 hardware testing (on 0.5.9) got past the camera
segfault entirely — confirming the race-condition retry fix works — and
hit a new, unrelated, clearer failure right after:
`/data/allsky/bin/capture_RPi: error while loading shared libraries:
libopencv_imgcodecs.so.406: cannot open shared object file`.

- **Install OpenCV/libusb runtime dev packages (`libopencv-dev`,
  `libusb-dev`, `libusb-1.0-0-dev`) directly in the image**, instead of
  relying on install.sh's own `install_dependencies()` step to apt-get
  them at run time. That step's own apt install happens fine the first
  time, but it breaks across a container recreate: the compiled
  `capture_RPi` binary and install.sh's "dependencies already installed"
  status both live on `/data/allsky` (persistent), while apt-installed
  packages land in the container's writable root filesystem (NOT
  persistent) — so on a fresh container, install.sh sees its saved
  status, skips reinstalling them, and the already-compiled binary then
  fails to even start. Same fix pattern as `build-essential`/`pkg-config`
  (0.5.6): bake the packages into the image so they're always present.
- Also install `liblgpio-dev` (Raspberry-Pi-specific GPIO library,
  packaged only in `archive.raspberrypi.com`, same repo already added for
  `rpicam-apps-lite`) for the same reason — it's one of install.sh's own
  `run_aptGet` dependencies for the compile step too.

## 0.5.9

Real Pi 5 + HQ camera (IMX477) hardware testing hit a new failure:
`capture_RPi` segfaulting (`RET=139`) while install.sh was "Setting up
WebUI options and default settings for RPi cameras" — right after
install.sh's own earlier camera-detection probe (`get_connected_cameras()`)
had just opened and closed that same CSI camera. That's a known class of
race on the Pi's CSI/ISP hardware (opening it again too soon after a
close), not a logic bug in any of our scripts or in Allsky's own
(unmodified) code — and it fits the evidence: simply restarting the
add-on and letting install.sh run again from scratch got further on each
attempt, consistent with a transient, not permanent, failure.

- **Automatically retry `install.sh` in-process, up to 3 attempts with a
  15s pause between them**, instead of requiring the add-on to be
  restarted by hand for every attempt. `install.sh` is explicitly
  designed to be safely re-run until it finishes (it already relies on
  this for its own "Pi needs a reboot" checkpoint on a fresh install —
  see the comment in `allsky-ha-first-run.sh`), so retrying it inside the
  same container boot is no different from what manually restarting the
  add-on was already doing, just without the manual step.

## 0.5.8

A systematic read-through of `install.sh` and its helper scripts (not
triggered by a new hardware failure this time) found and fixed two more
rough edges before the next hardware test, instead of one at a time:

- **Fix `rm: cannot remove '/tmp/allsky-ha-camera-probe.jpg':
  Operation not permitted`** seen in earlier logs (harmless, but
  noisy). `rpicam-still` is setuid root (0.5.3), so the probe file it
  creates is root-owned; `allsky-ha-first-run.sh` runs as the
  unprivileged `allsky` user, and `/tmp`'s sticky bit means only the
  owner (or root) can unlink a file there. Now removed with `sudo rm -f`.
- **Fix the repeated `sudo: unable to resolve host <name>: No address
  associated with hostname`** warning on every `sudo` call throughout
  `install.sh` (harmless — sudo still ran the command either way).
  Docker sets the container's hostname but adds no matching `/etc/hosts`
  entry; `allsky-ha-persist-init.sh` now adds one (the usual Debian
  `127.0.1.1 <hostname>` convention) if missing.

## 0.5.7

- **Fix `install.sh`'s `make install` failing** with "make install
  failed" / "Failed to send reload request: No such file or directory",
  found on real Pi 5 hardware right after 0.5.6 fixed the compile step.
  Allsky's own `config_repo/Makefile` `install` target (upstream,
  unmodified) unconditionally runs `udevadm control -R` then
  `udevadm trigger` after installing a udev rule for ZWO/ASI USB
  cameras, to make a running `udevd` pick it up immediately. This
  container never runs a real `udevd` (0.5.5 replaced that with
  populating `/run/udev/data` directly — see that version's entry), so
  `udevadm` fails outright, and that Makefile rule has no failure
  handling around it, aborting the whole install.
- Fix: a `udevadm` shim (`rootfs/usr/local/bin/udevadm`, same pattern as
  the existing `systemctl`/`whiptail` shims) that no-ops successfully
  for every subcommand instead of calling through to the real binary —
  nothing in this container ever has a real `udevd` to signal anyway.

## 0.5.6

- **Camera detection confirmed working on real Pi 5 + IMX477 hardware**
  after 0.5.5's udev fix (`rpicam-still --list-cameras` and
  `install.sh`'s own probe both found the camera, and a real capture
  succeeded — "Still capture image received").
- **Fix `install.sh`'s `make -C src` step failing with
  "make: command not found".** This image's base
  (`debian:bookworm-slim`) doesn't ship a compiler toolchain by
  default, unlike Raspberry Pi OS, which `install.sh` assumes when it
  compiles Allsky's own `capture_RPi`/`capture_ZWO`/etc. binaries
  (`src/Makefile`). Added `build-essential` (make, g++, binutils) and
  `pkg-config` (which `src/Makefile` shells out to for libusb/opencv
  compile flags) to the Dockerfile.
- Also added `procps`, for the `free` command `install.sh`'s swap-size
  calculation uses — missing before, it silently fell back to a
  default swap size instead of a calculated one (non-fatal, but now
  fixed properly).

## 0.5.5

- **Fix 0.5.4's udev coldplug not actually working in this container.**
  A post-merge review (Codex, on PR #12) correctly pointed out that
  `udevadm trigger` writes to each device's `/sys/.../uevent` attribute
  to ask the kernel to replay its "add" event — and HA Supervisor never
  runs an app in Docker's real `--privileged` mode, `full_access: true`
  (which this add-on does set) included (confirmed in Supervisor's own
  docs: "the Supervisor never runs an app in Docker's privileged mode,
  and full_access only widens device access"). So `/sys` stays
  read-only here regardless of any capability setting, and that write
  would fail with `EROFS`, silently no-op'd behind 0.5.4's own
  `|| echo WARNING` fallback — leaving the udev database empty and
  camera detection still broken.
- Fix, confirmed against systemd's own source
  (`src/libsystemd/sd-device/device-private.c`): the `is_initialized`
  check libcamera relies on is set the moment a device's udev database
  file is successfully read, and a *missing* file is the only thing
  that counts as "not initialized" — the file's contents don't matter.
  So instead of running `udevd` and writing to `/sys`,
  `allsky-ha-persist-init.sh` now just creates an empty
  `/run/udev/data/cMAJOR:MINOR` for every `/dev/media*`, `/dev/video*`
  and `/dev/v4l-subdev*` node already present. `/run` is a tmpfs,
  always writable regardless of `/sys`'s mount mode, so this needs no
  `udevd`, no `udevadm`, and no extra capability. The `udev` package
  added in 0.5.4 is no longer needed and has been dropped from the
  Dockerfile.

## 0.5.4

- **Fix the actual remaining cause of "No cameras available!"** on real
  Pi 5 + IMX477 hardware, after 0.5.3's fix confirmed to work (via a
  `getcap`'d `cat` and, separately, root-level testing showing zero
  dma_heap/permission errors left at all). The real kernel-level media
  graph was always correct (`dmesg`/`media-ctl -p` showed `imx477`
  correctly bound, `rp1-cfe` and `pispbe` media devices present with
  every entity `libcamera`'s `rpi/pisp` pipeline handler requires), yet
  `rpicam-still`/`libcamera-still` still found zero cameras, with no
  related syscall error at all — confirmed via `strace` that
  `libcamera` never even calls `open()` on `/dev/media*`, as root or as
  the `allsky` user.
- Root cause, found in upstream `libcamera`'s own source
  (`device_enumerator_udev.cpp`): this build's device enumerator calls
  `udev_enumerate_add_match_is_initialized()`, which only accepts a
  device udev's own database (`/run/udev/data/cMAJOR:MINOR`) marks as
  initialized — written by a running `udevd` processing device events,
  not just by the device nodes existing in `/dev`. This container never
  ran `udevd`, so that database was always empty, and `libcamera` found
  zero cameras regardless of permissions or capabilities.
  `media-ctl`/`v4l2-ctl` were unaffected by this because they talk to
  device nodes directly and never consult udev's database.
- Fix: install the `udev` package, and run a one-shot `udevd` +
  `udevadm trigger`/`settle` (coldplug) on every container start, in
  `allsky-ha-persist-init.sh` (the init step both `install.sh`'s probe
  and the long-running capture service depend on) — before anything
  camera-related runs.

## 0.5.3

- **Fix the real-hardware follow-up to 0.5.2.** Real Pi 5 + IMX477
  testing confirmed `DAC_READ_SEARCH` alone (0.5.2) was correct but
  incomplete: a `getcap`'d test copy of `cat` proved the "allsky" user
  could now genuinely `open()` `/dev/dma_heap/*` (permission check
  passed; the only failure left was `cat`'s own `read()`, which
  `dma_heap` nodes don't support — expected, not a bug). Yet
  `rpicam-still`/`libcamera-still` still failed with "Could not open
  any dmaHeap device".
- Root cause: that message comes from `rpicam-apps`'s **own** `DmaHeap`
  helper class (`core/dma_heaps.cpp`), which is separate from
  libcamera's internal `DmaBufAllocator` and opens the same dma_heap
  nodes `O_RDWR`, not `O_RDONLY`. `DAC_READ_SEARCH` only bypasses read
  permission checks, so it fixed libcamera's own path but not this one.
  `DAC_OVERRIDE` would cover both read and write, but (per 0.5.2) HA
  Supervisor doesn't accept that capability at all.
- Fix: `chmod u+s` (setuid root) on the same camera binaries the
  Dockerfile already `setcap`s. A setuid-root process gets euid 0,
  which already has full DAC bypass in any container by default
  (`CAP_DAC_OVERRIDE` is one of Docker's baseline capabilities, not
  something that needs requesting via config.yaml's `privileged:`
  list) — sidesteps Supervisor's capability allowlist entirely.
  `DAC_READ_SEARCH`/`setcap` are kept as a fallback for libcamera's own
  path specifically.
- Confirmed (against upstream `AllskyTeam/allsky` source) this also
  covers Allsky's actual nightly capture, not just `install.sh`'s
  one-off probe: `scripts/functions.sh` sets Allsky's camera command to
  `rpicam-still` (falling back to `libcamera-still`), and the compiled
  `capture_RPi` binary just shells out to that same command — it never
  touches `dma_heap` itself, so no separate fix is needed for it.

## 0.5.2

- **Fix a bug introduced in 0.5.0 that would have blocked this add-on
  from installing/updating at all.** `DAC_OVERRIDE`, added to
  config.yaml's `privileged:` list in 0.5.0, is not in HA Supervisor's
  own allowed `Capabilities` list
  (home-assistant/supervisor's `docker/const.py`) — Supervisor rejects
  add-on configs requesting it, so this would have failed to
  install/update entirely. Caught by an automated review on PR #8,
  after 0.5.0 and 0.5.1 had already merged (their Docker image builds
  succeeded, since this is purely a Supervisor-side config check, not
  a build-time one).
- Replaces `DAC_OVERRIDE`/`setcap cap_dac_override+ep` with
  `DAC_READ_SEARCH`/`setcap cap_dac_read_search+ep`, which Supervisor
  does accept. This still fixes `/dev/dma_heap/*` access specifically
  because libcamera's `DmaBufAllocator` opens those nodes `O_RDONLY`
  (confirmed against upstream libcamera source) — a read-only open
  only needs the read permission check `DAC_READ_SEARCH` bypasses, not
  write.
- `/dev/video*`/`/dev/media*` need `O_RDWR`, which `DAC_READ_SEARCH`
  doesn't cover, so those are now fixed separately and more simply:
  the first-run wrapper adds the `allsky` user to a group matching
  `/dev/video0`'s actual (host-dependent, read at container start, not
  hardcoded) GID.

## 0.5.1

- Fix the arm64 image build, broken by 0.5.0: the setcap loop's
  `[ -n "${path}" ] && setcap ...` returns a non-zero exit status under
  `set -e` whenever a binary isn't installed (several of the
  `rpicam-*`/`libcamera-*` names aren't in `rpicam-apps-lite`), which
  aborted the whole `RUN` step and failed the build. Use a proper
  `if`/`fi` instead, which doesn't trip `set -e` when the condition is
  false.

## 0.5.0

- The 0.4.1 diagnostics proved `chmod` can never fix camera device
  permissions in this container: real Pi 5 hardware showed `/dev`
  itself is mounted **read-only** (`chmod: ... Read-only file system`,
  even as root), and `/dev/dma_heap/*` is mode `0600 root:root` (no
  group bits at all, so group membership couldn't have helped either).
  Fix camera access instead with `setcap cap_dac_override+ep` on the
  `rpicam-*`/`libcamera-*` binaries in the Dockerfile — a file
  capability lives on the container's normal (writable) root
  filesystem, not on `/dev`, and lets that specific binary bypass Unix
  file permission checks entirely regardless of the device nodes' own
  permissions. Requires adding `DAC_OVERRIDE` to config.yaml's
  `privileged:` list (a container can only hand a process a file
  capability already in its own bounding set). Drops the now-proven-
  futile `chmod` attempt from the first-run wrapper.
- This fixes `install.sh`'s own camera-detection step (which shells out
  to `rpicam-still`); Allsky's own compiled capture binary (built by
  `install.sh` from source, so it doesn't exist at image-build time)
  may need the same `setcap` treatment once install gets far enough to
  hit it — not yet confirmed either way.

## 0.4.1

- The 0.4.0 `chmod a+rw` camera-device fix still didn't fix
  `/dev/video0` "Permission denied" on real Pi 5 hardware, and its
  errors were silenced (`2>/dev/null`), so the log gave no clue why.
  Stop suppressing chmod's own errors and log before/after `ls -la` on
  the device nodes, so the actual cause (e.g. a read-only `/dev` mount)
  shows up in the add-on's own Supervisor-visible log on the next
  attempt.

## 0.4.0

- Fix "No connected cameras were detected" on real Pi 5 + RPi HQ Camera
  (IMX477) hardware where the sensor WAS correctly bound at the kernel
  level (confirmed via `dmesg`): the new camera diagnostics (0.3.0)
  showed `v4l2-ctl --list-devices` failing to open `/dev/video0`
  ("Permission denied") and `rpicam-still` failing to allocate a buffer
  ("Could not open any dmaHeap device") — plain Unix permission errors,
  not missing devices. `full_access: true` only clears the container's
  cgroup device rules; it doesn't make the unprivileged `allsky` user
  (no supplementary groups) able to open device files owned
  `root:video`/`root:root`. The first-run wrapper now `chmod a+rw`s
  `/dev/video*`, `/dev/media*` and `/dev/dma_heap/*` as root before
  dropping to the `allsky` user, on every container start.

## 0.3.0

- Fix `allsky-ha-first-run.log` being unwritable by the `allsky` user:
  confirmed on real hardware, `tee` couldn't create the file since
  first-run's own log redirection runs as `allsky` (not via `sudo`) and
  `/var/log` is `root:root`. Pre-create the file owned by `allsky`.
- Log camera `/dev/video*`/`/dev/media*` state, `v4l2-ctl --list-devices`,
  and a direct `rpicam-still --list-cameras` / `--timeout 1 --nopreview`
  probe unconditionally on every first-run attempt. install.sh's own
  camera probe runs with errors ignored, so its real failure reason
  never reached this add-on's Supervisor-visible log before — useful
  for diagnosing a "No connected cameras were detected" failure without
  needing any exec/terminal access into the container or host. Added
  `v4l-utils` to the image for this.

## 0.2.0

- Document that the two GHCR packages this workflow pushes to
  (`allsky-ha-aarch64`, `allsky-ha-amd64`) are created **private** by
  GHCR on their first push, and that there's no API/workflow way to
  flip that — only a one-time, manual, repo-owner-only step in each
  package's own Settings page does it (see `DOCS.md`). Without it,
  Supervisor (no GHCR credentials) can't pull the image at all.
- Document the Raspberry Pi CSI camera's host-level `config.txt`
  device-tree-overlay prerequisite: it's below Supervisor/add-on level
  entirely, so nothing in this add-on's own config — `full_access`,
  `privileged`, device passthrough — can substitute for it or detect
  it's missing beyond failing camera detection the same way a bare Pi
  with no camera would. (Later scoped the "missing device" wording to
  the CSI sensor/`unicam`/CFE nodes specifically, after a Codex review
  noted `bcm2835-codec`/`bcm2835-isp` can register other `/dev/video*`
  nodes independently of any camera overlay.)
- **Replaced systemd-as-PID-1 with s6-overlay**, confirmed necessary on
  real hardware: the container crashed (exit code 255, zero log output)
  within about a second of every start. Checked against HA Supervisor's
  own source: `full_access`/`privileged:` never translate to real
  Docker `--privileged`, and Supervisor sets no cgroup namespace or
  `/sys/fs/cgroup` mount for add-ons — systemd can't initialize as an
  init system without that, and failed before it could even log why.
  Replaced with:
  - `s6-overlay` (v3.2.3.2, the standard init for HA add-ons) as PID 1.
  - A new `systemctl` shim (`rootfs/usr/local/bin/systemctl`) that
    reads the same unit files install.sh/Allsky write and runs each
    service as a plain supervised background process — no cgroups, no
    unit ordering, no socket activation; see its own comments for
    exactly what it supports (`ExecStart`/`ExecStartPre`/`User`/
    `Group`/`WorkingDirectory`/`Environment`/`EnvironmentFile`/
    `PIDFile`, the last needed because `lighttpd`'s `Type=forking`
    daemonizes itself and rewrites its own PID file).
  - A new `allsky-ha-watchdog` background loop that restarts any
    service marked "enabled" (via the shim) that isn't running — doing
    the job systemd's `multi-user.target` + `Restart=` used to.
  - `allsky-ha-persist-init.sh` and `allsky-ha-first-run.sh` are now
    invoked as s6 oneshots instead of systemd units (`first-run` drops
    from root to the `allsky` user itself via a new
    `allsky-ha-first-run-wrapper.sh`, since s6 oneshots run as root by
    default and install.sh expects a non-root user).
  - `sudo hostnamectl`/`sudo timedatectl` calls, which needed systemd's
    `dbus`, are gone: hostname falls back to plain `hostname` (already
    handled before this change); timezone now uses the plain Debian
    `/etc/localtime` symlink + `/etc/timezone` instead.
  - Dropped the `systemd`/`systemd-sysv`/`dbus` packages and the unit-
    graph-trimming step entirely; added `xz-utils`/`tzdata`.
  This is a from-scratch rewrite of the add-on's whole init/service
  layer and is **not yet confirmed working end-to-end on real
  hardware** — see DOCS.md's "Architecture risk" and "Known
  limitations".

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

  (This original `privileged`/`apparmor` grant and the systemd-as-PID-1
  design it supported were replaced in 0.2.0 — see below.)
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
