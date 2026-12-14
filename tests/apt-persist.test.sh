#!/bin/bash
# Unit test for allsky-ha-apt-persist.sh using fake apt/dpkg binaries.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
script="${here}/../allsky/rootfs/usr/local/bin/allsky-ha-apt-persist.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

cat > "$work/bin/apt-mark" <<'F'
#!/bin/bash
cat "$FAKE_MANUAL"
F
cat > "$work/bin/dpkg-query" <<'F'
#!/bin/bash
pkg="${@: -1}"
if grep -qx "$pkg" "$FAKE_INSTALLED"; then echo -n installed; else exit 1; fi
F
cat > "$work/bin/apt-get" <<'F'
#!/bin/bash
echo "apt-get $*" >> "$FAKE_LOG"
case " $* " in *" update "*) [ -n "${FAKE_OFFLINE:-}" ] && exit 100; exit 0 ;; esac
for a in "$@"; do case "$a" in -*|install|-o|Acquire::*) ;; *) echo "$a" >> "$FAKE_INSTALLED" ;; esac; done
F
chmod +x "$work"/bin/*

export PATH="$work/bin:$PATH"
export FAKE_MANUAL="$work/manual" FAKE_INSTALLED="$work/installed" FAKE_LOG="$work/log"
export ALLSKY_HA_APT_BASELINE="$work/baseline" ALLSKY_HA_APT_EXTRA="$work/extra"
fail() { echo "FAIL: $*" >&2; exit 1; }

printf 'bash\ncurl\n' > "$work/baseline"
printf 'bash\ncurl\nlibfoo\nlibbar\n' > "$work/manual"
printf 'bash\ncurl\nlibfoo\nlibbar\n' > "$work/installed"
: > "$work/log"

bash "$script" save
[ "$(cat "$work/extra")" = "$(printf 'libbar\nlibfoo')" ] || fail "save should record only non-baseline packages"

bash "$script" restore
[ ! -s "$work/log" ] || fail "restore must not call apt when nothing is missing"

# container recreate: extras gone, manual list back to baseline
printf 'bash\ncurl\n' > "$work/installed"
printf 'bash\ncurl\n' > "$work/manual"
bash "$script" save
[ "$(cat "$work/extra")" = "$(printf 'libbar\nlibfoo')" ] || fail "save must never drop saved packages"

FAKE_OFFLINE=1 bash "$script" restore
grep -q install "$work/log" && fail "must not install when update failed"
: > "$work/log"

bash "$script" restore
grep -q 'install .*libbar' "$work/log" || fail "libbar not reinstalled"
grep -q 'install .*libfoo' "$work/log" || fail "libfoo not reinstalled"
echo "apt-persist tests passed"
