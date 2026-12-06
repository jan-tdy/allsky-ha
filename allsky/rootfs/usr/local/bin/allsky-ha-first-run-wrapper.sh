#!/bin/sh
# s6 oneshot "up" target for allsky-ha-first-run. Runs as root by
# default (s6-rc oneshots do), but install.sh and allsky-ha-first-run.sh
# assume a normal, non-root user with passwordless sudo for the specific
# commands that need root (the usual Raspberry Pi OS setup) — some
# installers also just refuse to run at all as root. `su -l` drops to
# the allsky user with a proper login environment (HOME, etc.) before
# handing off to the real first-run script.
exec su -s /bin/sh -l allsky -c /usr/local/bin/allsky-ha-first-run.sh
