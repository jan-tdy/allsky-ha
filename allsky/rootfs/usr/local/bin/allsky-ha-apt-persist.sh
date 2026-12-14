#!/bin/bash
# Keeps apt packages installed after the image was built (by install.sh, or by
# Allsky's own WebUI "Update") across container recreates.
#   save    - add every manually installed package that is not in the image
#             baseline to /data/allsky-ha-apt-extra.txt (union, never removes)
#   restore - reinstall whatever on that list is missing from this container
# Always exits 0: a failed restore must not block the add-on from booting.
# Callers cap the total time of `restore` with timeout(1).
set -u

BASELINE="${ALLSKY_HA_APT_BASELINE:-/usr/share/allsky-ha/apt-baseline.txt}"
EXTRA="${ALLSKY_HA_APT_EXTRA:-/data/allsky-ha-apt-extra.txt}"

save() {
    [ -f "$BASELINE" ] || return 0
    local tmp
    tmp="$(mktemp "${EXTRA}.XXXXXX")" || return 0
    {
        apt-mark showmanual | sort | comm -23 - "$BASELINE"
        [ -f "$EXTRA" ] && cat "$EXTRA"
    } | sort -u > "$tmp"
    if [ -f "$EXTRA" ] && cmp -s "$tmp" "$EXTRA"; then
        rm -f "$tmp"
    else
        mv -f "$tmp" "$EXTRA"
    fi
}

restore() {
    [ -s "$EXTRA" ] || return 0
    local pkg missing=()
    while IFS= read -r pkg; do
        [ -n "$pkg" ] || continue
        [ "$(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null)" = "installed" ] || missing+=("$pkg")
    done < "$EXTRA"
    [ "${#missing[@]}" -gt 0 ] || return 0

    echo "[allsky-ha-apt] Reinstalling ${#missing[@]} package(s) lost to a container recreate: ${missing[*]}"
    local opts=(-o Acquire::Retries=2 -o Acquire::http::Timeout=20 -o Acquire::https::Timeout=20)
    export DEBIAN_FRONTEND=noninteractive
    if ! timeout 120 apt-get "${opts[@]}" update -qq; then
        echo "[allsky-ha-apt] WARN: apt-get update failed (offline?); will retry on next start."
        return 0
    fi
    if ! timeout 240 apt-get "${opts[@]}" install -y --no-install-recommends "${missing[@]}"; then
        echo "[allsky-ha-apt] WARN: bulk install failed, retrying one by one."
        for pkg in "${missing[@]}"; do
            timeout 60 apt-get "${opts[@]}" install -y --no-install-recommends "$pkg" \
                || echo "[allsky-ha-apt] WARN: could not install ${pkg}."
        done
    fi
}

case "${1:-}" in
    save) save ;;
    restore) restore ;;
    *) echo "usage: $0 save|restore" >&2 ;;
esac
exit 0
