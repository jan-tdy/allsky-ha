# allsky-ha

An **unofficial** Home Assistant add-on that runs the unmodified
[AllskyTeam/allsky](https://github.com/AllskyTeam/allsky) software inside
a Debian + s6-overlay container, shown in the HA sidebar via Ingress.

Born out of
[AllskyTeam/allsky discussion #5717](https://github.com/AllskyTeam/allsky/discussions/5717),
where the approach (a container running the real `install.sh`, device
passthrough for cameras/GPIO) was worked out with the Allsky maintainers.
An earlier version ran systemd as PID 1 instead of s6-overlay; that was
tried on real hardware and failed (see
[Architecture risk](allsky/DOCS.md#architecture-risk-please-read)) —
this is a from-scratch replacement, itself not yet confirmed working
end-to-end.

Not affiliated with or endorsed by the Allsky Team. Allsky itself is
MIT-licensed (originally by Thomas Jacquin, now maintained by the Allsky
Team); this repository's own code (Dockerfile, scripts, HA manifests) is
separately MIT-licensed — see [`LICENSE`](LICENSE) and
[`allsky/DOCS.md`](allsky/DOCS.md#attribution--licensing).

> ⚠️ This add-on's `systemctl` shim and service-supervision code are
> new and **not yet confirmed working end-to-end on real HAOS
> hardware** (the systemd-as-PID-1 approach they replaced was tried and
> failed). See [Architecture risk](allsky/DOCS.md#architecture-risk-please-read)
> before installing.

> ⚠️ A Raspberry Pi CSI camera also needs its device tree overlay
> enabled in the **host's** `config.txt` first — this is below
> Supervisor/add-on level and this add-on can't do it for you. See
> [Host camera prerequisite](allsky/DOCS.md#host-camera-prerequisite-not-something-this-add-on-can-do-for-you).

## Install

> If this is the very first time this repo's image was built: the GHCR
> packages start out **private** and need a one-time, manual,
> repo-owner step to make public before anyone can pull them — see
> [`allsky/DOCS.md`](allsky/DOCS.md#publishing-the-image-public-ghcr-packages).

1. In Home Assistant: **Settings → Add-ons → Add-on Store → ⋮ → Repositories**,
   add `https://github.com/jan-tdy/allsky-ha`.
2. Install the **"Allsky (unofficial)"** add-on, set your options.
3. **Turn off Protection Mode** for this add-on (Info tab) — required,
   see [`allsky/DOCS.md`](allsky/DOCS.md#protection-mode-required--easy-to-miss) —
   then start it.
4. Open it from the HA sidebar (Ingress) — or `http://<ha-host>:8092/` as a
   fallback.

Full details, options, device-passthrough rationale, and **known
limitations of the unattended first-run install** (please read these
before filing an issue) are in [`allsky/DOCS.md`](allsky/DOCS.md).
