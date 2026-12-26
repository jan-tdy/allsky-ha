#!/bin/bash
# Runs inside the add-on image, as user "allsky", with the repo's tests/unattended
# mounted at /t (read-only) and an output dir at /out.
# usage: run.sh <label>   (FAKE_CAMERA=1 puts a pretend Pi camera on PATH)
set -u
label="${1:?label}"
mkdir -p /out
ALLSKY_HOME=/home/allsky/allsky
cp -a /home/allsky/allsky-image-seed "${ALLSKY_HOME}"
cd "${ALLSKY_HOME}" || exit 1

diff -u install.sh /t/install.sh > "/out/${label}-install.sh.diff"
diff -u scripts/installUpgradeFunctions.sh /t/installUpgradeFunctions.sh > "/out/${label}-installUpgradeFunctions.sh.diff"
cp /t/install.sh install.sh
cp /t/installUpgradeFunctions.sh scripts/installUpgradeFunctions.sh

# Settings suited to the add-on (Eric's file has test values for these).
sed -e 's/^UNATTENDED_PROMPT_FOR_HOSTNAME=.*/UNATTENDED_PROMPT_FOR_HOSTNAME="allsky"/' \
    -e 's/^UNATTENDED_GET_DESIRED_LOCALE=.*/UNATTENDED_GET_DESIRED_LOCALE="en_US.UTF-8"/' \
    -e "s/^UNATTENDED_PROMPT_FOR_latitude=.*/UNATTENDED_PROMPT_FOR_latitude=\"${LAT:-auto}\"/" \
    -e "s/^UNATTENDED_PROMPT_FOR_longitude=.*/UNATTENDED_PROMPT_FOR_longitude=\"${LON:-auto}\"/" \
    /t/unattended.txt > /home/allsky/unattended.txt
cp /home/allsky/unattended.txt "/out/${label}-unattended.txt"

if [ "${FAKE_CAMERA:-0}" = "1" ]; then
    sudo install -m 0755 /t/fake-rpicam-still /usr/local/bin/rpicam-still
    sudo install -m 0755 /t/fake-rpicam-still /usr/local/bin/libcamera-still
fi

export DEBIAN_FRONTEND=noninteractive
export PATH="/usr/local/bin:${PATH}"
stamp=/tmp/stamp.$$
touch "${stamp}"; sleep 1

timeout 1800 ./install.sh --unattended /home/allsky/unattended.txt </dev/null > "/out/${label}.log" 2>&1
rc=$?
echo "rc=${rc}" > "/out/${label}.rc"

# On failure with the pretend camera, re-run the step that failed with tracing.
if [ "${rc}" -ne 0 ] && [ "${FAKE_CAMERA:-0}" = "1" ]; then
    ( cd "${ALLSKY_HOME}" && . ./variables.sh 2>/dev/null; \
      bash -x scripts/makeChanges.sh --force --cameraTypeOnly --from install --addNewSettings camerainfo 'Camera' '' 'RPi;0;Module 3 Wide NoIR' \
      > "/out/${label}-makeChanges-trace.log" 2>&1; echo "makeChanges rc=$?" >> "/out/${label}-makeChanges-trace.log" )
fi

# Everything the run wrote outside ALLSKY_HOME (what a container recreate would lose).
sudo find / -xdev -newer "${stamp}" -type f \
    -not -path "${ALLSKY_HOME}/*" -not -path '/out/*' -not -path '/tmp/*' \
    -not -path '/proc/*' -not -path '/sys/*' -not -path '/var/lib/apt/*' \
    -not -path '/var/cache/*' -not -path '/var/lib/dpkg/*' -not -path '/var/log/apt/*' \
    2>/dev/null | sort > "/out/${label}-outside-allsky-home.txt"
sudo cp -a "${ALLSKY_HOME}/logs" "/out/${label}-allsky-logs" 2>/dev/null
sudo cp -a "${ALLSKY_HOME}/config/logs" "/out/${label}-allsky-config-logs" 2>/dev/null
sudo chmod -R a+rX /out
