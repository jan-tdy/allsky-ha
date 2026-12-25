#!/bin/bash
# Removes Allsky's one_instance() lock files (${ALLSKY_HOME}/tmp/*-pid.txt:
# saveImage, timelapse and every upload.sh file type).
#
#   (no arg)  boot: remove all of them. Runs as an s6 oneshot before any
#             Allsky service starts; the lock holders belonged to the old
#             container and can't exist anymore, but /data kept the files.
#   empty     remove locks that are empty and older than MIN_AGE seconds.
#             Called by the watchdog.
#
# one_instance() treats an empty lock as held forever (/proc/ always
# exists), so every later saveImage/upload aborts until the file is gone.
# Always exits 0 so it never blocks startup.
set -u

ALLSKY_HOME="${ALLSKY_HOME:-/home/allsky/allsky}"
MIN_AGE="${ALLSKY_HA_LOCK_MIN_AGE:-30}"
mode="${1:-boot}"

shopt -s nullglob
now="$(date +%s)"
for f in "${ALLSKY_HOME}"/tmp/*-pid.txt; do
    [ -f "$f" ] || continue
    if [ "$mode" = "empty" ]; then
        [ -s "$f" ] && continue
        mtime="$(stat -c %Y "$f" 2>/dev/null)" || continue
        [ $((now - mtime)) -ge "$MIN_AGE" ] || continue
        echo "[allsky-ha] Removing empty lock file ${f##*/}."
    fi
    rm -f "$f" 2>/dev/null || true
done

exit 0
