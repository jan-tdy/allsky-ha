#!/bin/bash
# Keeps config/myFiles (allsky.db etc.) read-write for both the allsky user
# (capture/flow runner) and www-data (WebUI). Files created by either side
# with a 022 umask are otherwise read-only to the other one, and sqlite then
# fails with "attempt to write a readonly database", aborting the flow
# (overlay etc.). Run as root. Idempotent; safe to call repeatedly.
DIR="${ALLSKY_HOME:-/home/allsky/allsky}/config/myFiles"
[ -d "$DIR" ] || exit 0
find "$DIR/" ! -group www-data -exec chgrp www-data {} +
find "$DIR/" -type d ! -perm -2070 -exec chmod g+rwxs {} +
find "$DIR/" -type f ! -perm -g+w -exec chmod g+w {} +
exit 0
