# allsky-ha

An **unofficial** Home Assistant add-on that runs the unmodified
[AllskyTeam/allsky](https://github.com/AllskyTeam/allsky) software inside
a Debian + s6-overlay container, shown in the HA sidebar via Ingress.

Not affiliated with or endorsed by the Allsky Team. Allsky itself is
MIT-licensed (originally by Thomas Jacquin, now maintained by the Allsky
Team); this repository's own code (Dockerfile, scripts, HA manifests) is
separately MIT-licensed — see [`LICENSE`](LICENSE) and
[`allsky/DOCS.md`](allsky/DOCS.md#attribution--licensing).

## Install

1. In Home Assistant: **Settings → Add-ons → Add-on Store → ⋮ → Repositories**,
   add `https://github.com/jan-tdy/allsky-ha`.
2. Install the **"Allsky (unofficial)"** add-on, set your options.
3. **Turn off Protection Mode** for this add-on (Info tab) — required,
   see [`allsky/DOCS.md`](allsky/DOCS.md#protection-mode-required--easy-to-miss) —
   then start it.
4. Open it from the HA sidebar (Ingress) — or `http://<ha-host>:8092/` as a
   fallback.

## Allsky on a Raspberry Pi instead of an add-on

Already running Allsky on Raspberry Pi OS and Home Assistant on another
machine? The API and Home Assistant integration work without the add-on, see
[`standalone/`](standalone/README.md).

Full details, options, device-passthrough rationale, and **known
limitations of the unattended first-run install** (please read these
before filing an issue) are in [`allsky/DOCS.md`](allsky/DOCS.md).

## FAQ / troubleshooting
My RPi Camera is not found: follow [Host camera prerequisite](allsky/DOCS.md#host-camera-prerequisite-not-something-this-add-on-can-do-for-you) - it's needed probably for older RPis.
