#!/bin/bash
# Boots the add-on image against a persistent /data volume, destroys the
# container, boots a new one on the same volume and checks that everything
# still works. No camera is needed: the install-complete marker is pre-seeded.
set -u
IMAGE="${IMAGE:?set IMAGE to the built image}"
PORT="${PORT:-8092}"
vol="allsky-ha-test-$$"
name="allsky-ha-test-$$"
rc=0

cleanup() {
    docker rm -f "$name" >/dev/null 2>&1
    docker volume rm "$vol" >/dev/null 2>&1
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; rc=1; }

dump_logs() {
    echo "----- docker logs ($name) -----"
    docker logs "$name" 2>&1 | tail -n 150
    echo "----- processes -----"
    docker exec "$name" ps -eo pid,ppid,pgid,stat,args 2>&1 | cut -c1-200
    echo "----- service logs -----"
    docker exec "$name" sh -c 'tail -n 30 /var/log/allsky-ha-services/*.log 2>/dev/null' 2>&1
}

wait_for_webui() {
    local i code
    for i in $(seq 1 90); do
        code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/" || true)"
        case "$code" in 200|301|302|303|307|308) echo "WebUI answered ${code} after ~$((i*2))s"; return 0 ;; esac
        docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null | grep -q true || { echo "container exited"; return 1; }
        sleep 2
    done
    echo "WebUI never answered (last code: ${code})"
    return 1
}

boot() {
    docker run -d --name "$name" -v "${vol}:/data" -p "${PORT}:80" "$IMAGE" >/dev/null
    if ! wait_for_webui; then
        fail "$1: WebUI not reachable"
        dump_logs
        return 1
    fi
    sleep 15
}

check_api() {
    local phase="$1" tok code state svc
    tok="$(docker exec "$name" cat /data/allsky-ha-api-token 2>/dev/null)"
    [ -n "$tok" ] || { fail "${phase}: API token missing"; return; }
    if [ -z "${API_TOKEN:-}" ]; then API_TOKEN="$tok"; fi
    [ "$tok" = "$API_TOKEN" ] || fail "${phase}: API token changed across recreate"
    code="$(docker exec "$name" curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8099/api/v1/state)"
    [ "$code" = "401" ] || fail "${phase}: API answered ${code} without token, expected 401"
    state="$(docker exec "$name" curl -s -H "Authorization: Bearer ${tok}" http://127.0.0.1:8099/api/v1/state)"
    echo "$state" | jq -e '.api_version == 1 and (.variables | type == "object")' >/dev/null \
        || fail "${phase}: API state invalid: ${state:0:300}"
    svc="$(echo "$state" | jq -r '.allsky.service')"
    case "$svc" in active|inactive|failed) ;; *) fail "${phase}: API cannot query the allsky service (got '${svc}')" ;; esac
    docker exec "$name" pgrep -u allsky -f allsky-ha-api.py >/dev/null || fail "${phase}: API is not running as allsky"
}

check_state() {
    local phase="$1" out
    out="$(docker exec "$name" readlink /home/allsky/allsky)"
    [ "$out" = "/data/allsky" ] || fail "${phase}: /home/allsky/allsky -> '${out}', expected /data/allsky"

    out="$(docker exec "$name" cat /etc/timezone 2>/dev/null)"
    [ "$out" = "Europe/Madrid" ] || fail "${phase}: timezone is '${out}', expected Europe/Madrid"
    out="$(docker exec "$name" date +%Z)"
    case "$out" in CET|CEST) ;; *) fail "${phase}: date reports ${out}, expected CET/CEST" ;; esac

    docker exec "$name" test -e /data/allsky-ha-enabled.d/lighttpd.service \
        || fail "${phase}: lighttpd.service is not marked enabled"
    docker exec "$name" /usr/local/bin/systemctl is-active lighttpd.service php8.2-fpm.service >/dev/null \
        || fail "${phase}: lighttpd/php-fpm not active"
    if ! docker exec "$name" /usr/local/bin/systemctl restart php8.2-fpm.service >/dev/null 2>&1; then
        fail "${phase}: 'systemctl restart php8.2-fpm' failed"
        docker exec "$name" sh -c 'echo "--- pidfiles"; cat /run/allsky-ha-services/php8.2-fpm.pid /run/php/php8.2-fpm.pid; ps -eo pid,ppid,pgid,sid,stat,args | grep -i fpm; echo "--- retry with trace"; bash -x /usr/local/bin/systemctl restart php8.2-fpm.service 2>&1 | tail -60' 2>&1 | cut -c1-220
    fi
    for p in /usr/bin/systemctl /bin/systemctl /usr/local/bin/systemctl; do
        out="$(docker exec "$name" readlink -f "$p")"
        [ "$out" = "/usr/local/bin/systemctl" ] || fail "${phase}: ${p} resolves to '${out}', not the shim"
    done
    out="$(docker exec -u allsky "$name" sudo /bin/systemctl is-active lighttpd.service 2>&1)"
    case "$out" in *"not been booted"*|*"Failed to connect"*) fail "${phase}: real systemctl reached: ${out}" ;; esac
    db=/home/allsky/allsky/config/myFiles/allsky.db
    docker exec -u allsky "$name" sqlite3 "$db" "insert into t values(1);" \
        || fail "${phase}: allsky.db not writable by allsky after boot"
    docker exec "$name" sh -c "chown www-data:www-data $db; chmod 644 $db; /usr/local/bin/allsky-ha-fix-perms.sh"
    docker exec -u allsky "$name" sqlite3 "$db" "insert into t values(2);" \
        || fail "${phase}: allsky-ha-fix-perms.sh did not make allsky.db writable"
    docker exec "$name" test -f /etc/sudoers.d/allsky || fail "${phase}: /etc/sudoers.d/allsky missing"
    docker exec "$name" sh -c 'ls /etc/systemd/system/allsky*.service >/dev/null 2>&1' \
        || fail "${phase}: Allsky systemd units were not regenerated"
    docker exec "$name" test -f /home/allsky/allsky/.ha-install-complete \
        || fail "${phase}: install-complete marker lost"
    check_api "$phase"
    docker exec "$name" test ! -s /home/allsky/allsky/tmp/saveImage-pid.txt \
        || docker exec "$name" test ! -e /home/allsky/allsky/tmp/saveImage-pid.txt \
        || fail "${phase}: stale saveImage lock present"
    docker exec "$name" sh -c '! ls /home/allsky/allsky/tmp/SaveImage-website-pid.txt /home/allsky/allsky/tmp/timelapse-pid.txt >/dev/null 2>&1' \
        || fail "${phase}: stale upload/timelapse lock present"
}

docker volume create "$vol" >/dev/null

# Seed /data the way a first boot would, then pretend install.sh already ran.
docker run --rm -v "${vol}:/data" --entrypoint /bin/bash "$IMAGE" -c '
    set -e
    cat > /data/options.json <<JSON
{"hostname":"allsky","locale":"en_US.UTF-8","timezone":"Europe/Madrid","camera_type":"RPi","log_level":"info","watchdog":true}
JSON
    /usr/local/bin/allsky-ha-persist-init.sh
    touch /data/allsky/.ha-install-complete
    mkdir -p /data/allsky/config/myFiles
    sqlite3 /data/allsky/config/myFiles/allsky.db "create table t(x);"
    chown allsky:www-data /data/allsky/config/myFiles
    chown www-data:www-data /data/allsky/config/myFiles/allsky.db
    chmod 644 /data/allsky/config/myFiles/allsky.db
    chown allsky:allsky /data/allsky/.ha-install-complete
'
[ $? -eq 0 ] || { echo "FAIL: could not seed /data"; exit 1; }

echo "=== boot 1 ==="
boot "boot 1" && {
    check_state "boot 1"
    docker exec "$name" sh -c 'apt-get update -qq && apt-get install -y -qq --no-install-recommends figlet >/dev/null && /usr/local/bin/allsky-ha-apt-persist.sh save' \
        || fail "boot 1: could not install test package"
    docker exec "$name" grep -qx figlet /data/allsky-ha-apt-extra.txt \
        || fail "boot 1: figlet was not recorded for persistence"
    # The real systemd package ships /usr/bin/systemctl; it must not replace the shim.
    docker exec "$name" sh -c 'apt-get install -y -qq --no-install-recommends systemd >/dev/null && /usr/local/bin/allsky-ha-apt-persist.sh save' \
        || fail "boot 1: could not install systemd"
    check_state "boot 1 (after installing systemd)"
}
[ $rc -ne 0 ] && dump_logs

echo "=== runtime: empty lock is cleared by the watchdog ==="
docker exec "$name" sh -c 'mkdir -p /home/allsky/allsky/tmp && cd /home/allsky/allsky/tmp && : > SaveImage-website-pid.txt && touch -d "2 minutes ago" SaveImage-website-pid.txt' \
    || fail "boot 1: could not plant empty lock"
sleep 25
docker exec "$name" test ! -e /home/allsky/allsky/tmp/SaveImage-website-pid.txt \
    || fail "boot 1: watchdog left an empty upload lock"

echo "=== destroy container, keep /data ==="
docker rm -f "$name" >/dev/null
# Locks left behind by the dead container: empty one and one pointing at PID 1.
docker run --rm -v "${vol}:/data" --entrypoint /bin/bash "$IMAGE" -c '
    mkdir -p /data/allsky/tmp && cd /data/allsky/tmp && : > SaveImage-website-pid.txt && echo 1 > timelapse-pid.txt
'

echo "=== boot 2 (recreated container) ==="
boot "boot 2" && {
    check_state "boot 2"
    docker exec "$name" sh -c 'command -v figlet >/dev/null' \
        || fail "boot 2: figlet was not reinstalled after recreate"
}
[ $rc -ne 0 ] && dump_logs

[ $rc -eq 0 ] && echo "recreate test passed"
exit $rc
