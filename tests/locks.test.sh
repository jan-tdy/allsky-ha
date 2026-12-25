#!/bin/bash
# Unit test for allsky-ha-lock-cleanup.sh against the real one_instance()
# from the pinned upstream Allsky release (set ALLSKY_FUNCTIONS to a local
# functions.sh to skip the download).
set -u
here="$(cd "$(dirname "$0")" && pwd)"
script="${here}/../allsky/rootfs/usr/local/bin/allsky-ha-lock-cleanup.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
rc=0
fail() { echo "FAIL: $*" >&2; rc=1; }

fn="${ALLSKY_FUNCTIONS:-}"
if [ -z "$fn" ]; then
    ver="$(sed -n 's/^\s*ALLSKY_VERSION: *"\(.*\)"/\1/p' "${here}/../allsky/build.yaml" | head -n1)"
    git clone -q --depth 1 --branch "$ver" https://github.com/AllskyTeam/allsky.git "$work/upstream" \
        || { echo "FAIL: could not fetch upstream ${ver}"; exit 1; }
    fn="$work/upstream/scripts/functions.sh"
fi
eval "$(awk '/^function one_instance\(\)/{p=1} p{print} p&&/^}/{exit}' "$fn")"
type one_instance >/dev/null 2>&1 || { echo "FAIL: one_instance not found in $fn"; exit 1; }

E_() { :; }
ME=locks-test
export ALLSKY_HOME="$work/home"
ALLSKY_TMP="$ALLSKY_HOME/tmp"
ALLSKY_ABORTS_DIR="$ALLSKY_TMP/aborts"
ALLSKY_SCRIPTS="$work/scripts"
mkdir -p "$ALLSKY_TMP" "$ALLSKY_SCRIPTS"
printf '#!/bin/sh\n' > "$ALLSKY_SCRIPTS/addMessage.sh"; chmod +x "$ALLSKY_SCRIPTS/addMessage.sh"

try_lock() {   # $1 = lock file; returns one_instance's status
    one_instance --sleep 0.1s --max-checks 2 --pid-file "$1" --aborted-count-file uploads.txt \
        --aborted-fields x --aborted-msg1 "aborted " --aborted-msg2 uploads >/dev/null 2>&1
}

empty_lock="$ALLSKY_TMP/SaveImage-website-pid.txt"
stale_lock="$ALLSKY_TMP/timelapse-pid.txt"
saveimage_lock="$ALLSKY_TMP/saveImage-pid.txt"

# Premise: upstream really blocks on these.
: > "$empty_lock"
try_lock "$empty_lock" && fail "premise: empty lock should block one_instance"
echo 1 > "$stale_lock"   # PID 1 always exists
try_lock "$stale_lock" && fail "premise: lock held by a live unrelated PID should block"

# Boot cleanup removes every lock and leaves other files alone.
echo 1 > "$saveimage_lock"
echo keep > "$ALLSKY_TMP/other.txt"
echo keep > "$ALLSKY_TMP/uploads-pid.log"
bash "$script" || fail "boot cleanup exited non-zero"
for f in "$empty_lock" "$stale_lock" "$saveimage_lock"; do
    [ -e "$f" ] && fail "boot cleanup left $(basename "$f")"
done
[ -e "$ALLSKY_TMP/other.txt" ] && [ -e "$ALLSKY_TMP/uploads-pid.log" ] || fail "boot cleanup removed an unrelated file"
try_lock "$empty_lock" || fail "upload still blocked after boot cleanup"
rm -f "$empty_lock"

# Runtime cleanup: only empty and old.
: > "$ALLSKY_TMP/fresh-pid.txt"
: > "$ALLSKY_TMP/old-pid.txt"; touch -d '2 minutes ago' "$ALLSKY_TMP/old-pid.txt"
echo "$$" > "$ALLSKY_TMP/live-pid.txt"; touch -d '2 minutes ago' "$ALLSKY_TMP/live-pid.txt"
bash "$script" empty || fail "empty-mode cleanup exited non-zero"
[ -e "$ALLSKY_TMP/old-pid.txt" ] && fail "old empty lock was not removed"
[ -e "$ALLSKY_TMP/fresh-pid.txt" ] || fail "fresh empty lock was removed (could be mid-write)"
[ -e "$ALLSKY_TMP/live-pid.txt" ] || fail "non-empty lock was removed in empty mode"

# No tmp dir: must not fail.
ALLSKY_HOME="$work/nowhere" bash "$script" || fail "missing tmp dir made the script fail"

[ $rc -eq 0 ] && echo "locks test passed"
exit $rc
