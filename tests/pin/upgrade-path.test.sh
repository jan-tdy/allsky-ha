#!/bin/bash
# What happens to an existing /data (created by the OLD image) when the add-on
# image is replaced by the NEW one?  usage: OLD_IMAGE=.. NEW_IMAGE=.. upgrade-path.test.sh
set -u
OLD_IMAGE="${OLD_IMAGE:?}"; NEW_IMAGE="${NEW_IMAGE:?}"
PORT="${PORT:-8093}"
vol="allsky-pin-$$"; name="allsky-pin-$$"; rc=0
trap 'docker rm -f "$name" >/dev/null 2>&1; docker volume rm "$vol" >/dev/null 2>&1' EXIT
fail() { echo "FAIL: $*" >&2; rc=1; }
ver() { docker run --rm -v "${vol}:/data" --entrypoint cat "$1" /data/allsky/version 2>&1 | head -n1; }
seedver() { docker run --rm --entrypoint cat "$1" /home/allsky/allsky-image-seed/version 2>&1 | head -n1; }

echo "old image seed version: $(seedver "$OLD_IMAGE")"
echo "new image seed version: $(seedver "$NEW_IMAGE")"

docker volume create "$vol" >/dev/null
docker run --rm -v "${vol}:/data" --entrypoint /bin/bash "$OLD_IMAGE" -c '
    set -e
    echo "{\"hostname\":\"allsky\",\"locale\":\"en_US.UTF-8\",\"timezone\":\"Europe/Madrid\",\"camera_type\":\"RPi\",\"log_level\":\"info\",\"watchdog\":true}" > /data/options.json
    /usr/local/bin/allsky-ha-persist-init.sh
    touch /data/allsky/.ha-install-complete
    mkdir -p /data/allsky/config/myFiles /data/allsky/images/20261225 /data/allsky/config/remoteWebsiteSettings
    echo SENTINEL-SETTINGS > /data/allsky/config/settings_RPi.json
    echo SENTINEL-IMAGE > /data/allsky/images/20261225/image.jpg
    echo SENTINEL-REMOTE > /data/allsky/config/remoteWebsiteSettings/remote.json
    chown -R allsky:allsky /data/allsky'
before="$(ver "$OLD_IMAGE")"; echo "Allsky version in /data before: $before"

docker run -d --name "$name" -v "${vol}:/data" -p "${PORT}:80" "$NEW_IMAGE" >/dev/null
code=000
for i in $(seq 1 90); do
    code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/" || true)"
    case "$code" in 200|301|302|303|307|308) break ;; esac
    sleep 2
done
echo "WebUI on new image with old /data answered: $code"
case "$code" in 200|301|302|303|307|308) ;; *) fail "WebUI did not answer"; docker logs "$name" 2>&1 | tail -n 80 ;; esac
sleep 10
after="$(docker exec "$name" cat /data/allsky/version 2>&1 | head -n1)"
echo "Allsky version in /data after boot on new image: $after"
for f in config/settings_RPi.json images/20261225/image.jpg config/remoteWebsiteSettings/remote.json; do
    docker exec "$name" grep -q SENTINEL "/data/allsky/$f" || fail "$f lost"
done
[ "$before" != "$after" ] && echo "RESULT: version in /data CHANGED" || echo "RESULT: version in /data UNCHANGED (add-on does not upgrade an existing /data tree)"
exit $rc
