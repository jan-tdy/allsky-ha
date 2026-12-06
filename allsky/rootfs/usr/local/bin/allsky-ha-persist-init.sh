#!/bin/bash
# Runs as root on EVERY container start, before allsky-ha-first-run.sh,
# via allsky-ha-persist-init.service. Makes sure the live Allsky tree
# (${ALLSKY_LIVE_DIR}, normally /home/allsky/allsky) is a symlink into
# /data/allsky — Home Assistant Supervisor's persistent per-add-on
# storage — instead of a plain directory in the container's writable
# layer, which is discarded whenever the add-on's image is updated or
# the container is otherwise recreated (see DOCS.md: "Persistence").
#
# On the very first start, /data/allsky doesn't exist yet: this seeds it
# from the image's baked-in clone (${ALLSKY_IMAGE_SEED}). On every start
# after that, /data/allsky already holds the real, user-configured
# install, so it's left alone — only the symlink is (re)created, which
# matters after an image update replaces the container and therefore
# replaces ${ALLSKY_LIVE_DIR} with a fresh plain directory again.
set -euo pipefail

DATA_DIR="/data/allsky"
IMAGE_SEED="/home/allsky/allsky-image-seed"
LIVE_DIR="/home/allsky/allsky"

mkdir -p /data

if [ ! -e "$DATA_DIR" ]; then
    echo "[allsky-ha] First start: seeding persistent Allsky tree at ${DATA_DIR}."
    cp -a "$IMAGE_SEED" "$DATA_DIR"
fi
chown -R allsky:allsky "$DATA_DIR"

if [ -L "$LIVE_DIR" ]; then
    if [ "$(readlink "$LIVE_DIR")" != "$DATA_DIR" ]; then
        ln -sfn "$DATA_DIR" "$LIVE_DIR"
    fi
elif [ -e "$LIVE_DIR" ]; then
    echo "[allsky-ha] ${LIVE_DIR} exists as a real directory (fresh image layer); replacing with a symlink to ${DATA_DIR}."
    rm -rf "$LIVE_DIR"
    ln -s "$DATA_DIR" "$LIVE_DIR"
else
    ln -s "$DATA_DIR" "$LIVE_DIR"
fi
chown -h allsky:allsky "$LIVE_DIR"
