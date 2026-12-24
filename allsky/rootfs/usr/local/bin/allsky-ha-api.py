#!/usr/bin/env python3
"""Read-only state API and small control endpoint for the Allsky HA integration.

Reads Allsky's own files under ALLSKY_HOME and serves them over HTTP. Runs as
an s6 service in the add-on, or as a systemd service next to a stock Allsky
install (see standalone/ in the repository).
"""
import glob
import hmac
import json
import os
import re
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib import request as urlrequest

API_VERSION = 1
ALLSKY_HOME = os.environ.get("ALLSKY_HOME", "/home/allsky/allsky")
TOKEN_FILE = os.environ.get("ALLSKY_HA_API_TOKEN_FILE", "/data/allsky-ha-api-token")
PAUSE_FLAG = os.environ.get("ALLSKY_HA_PAUSE_FLAG", "/run/allsky-ha-api/paused")
BIND = os.environ.get("ALLSKY_HA_API_BIND", "0.0.0.0")
STANDALONE = os.environ.get("ALLSKY_HA_STANDALONE") == "1"
PORT = int(os.environ.get("ALLSKY_HA_API_PORT", "8099"))
SUPERVISOR = os.environ.get("ALLSKY_HA_SUPERVISOR_URL", "http://supervisor")
DISCOVERY_SERVICE = "allsky"
DISCOVERY_REFRESH = 1800
IMAGE_EXTS = ("jpg", "jpeg", "png")
CONTENT_TYPES = {"jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png"}
MAX_BODY = 1024


def _path(*parts):
    return os.path.join(ALLSKY_HOME, *parts)


def _read_json(path):
    try:
        with open(path, "r", encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return None


def _read_text(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            return fh.read().strip()
    except OSError:
        return ""


def _mtime(path):
    try:
        return os.stat(path).st_mtime
    except OSError:
        return None


def _coerce(value, vtype):
    if isinstance(value, (dict, list)) or value is None:
        return value
    if vtype == "bool":
        if isinstance(value, bool):
            return value
        text = str(value).strip().lower()
        if text in ("1", "true", "yes", "on"):
            return True
        if text in ("0", "false", "no", "off", ""):
            return False
        return value
    if vtype in ("number", "int", "temperature", "filesize", "percent", "float"):
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            return value
        text = str(value).strip()
        try:
            return int(text)
        except ValueError:
            try:
                return float(text)
            except ValueError:
                return value
    return value


def _guess_type(value):
    if isinstance(value, bool):
        return "bool"
    if isinstance(value, (int, float)):
        return "number"
    return "string"


def read_debug_values():
    """AS_* values of the last processed image (overlaydebug.txt)."""
    path = _path("tmp", "overlaydebug.txt")
    values = {}
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                parts = line.rstrip("\n").split(None, 1)
                if len(parts) == 2 and parts[0].startswith("AS_"):
                    values[parts[0]] = parts[1].strip()
                elif len(parts) == 1 and parts[0].startswith("AS_"):
                    values[parts[0]] = ""
    except OSError:
        return {}, None
    return values, _mtime(path)


def extra_files():
    dirs = [_path("tmp", "extra"), _path("config", "overlay", "extra")]
    files = []
    for directory in dirs:
        files.extend(sorted(glob.glob(os.path.join(directory, "*.json"))))
    return files


def collect_variables():
    variables = {}

    definitions = _read_json(_path("config", "allskyvariables.json"))
    if not isinstance(definitions, dict):
        definitions = {}
    debug_values, debug_mtime = read_debug_values()
    for key, raw in debug_values.items():
        meta = definitions.get(key) if isinstance(definitions.get(key), dict) else {}
        vtype = meta.get("type") or _guess_type(_coerce(raw, "number"))
        variables[key] = {
            "key": key,
            "value": _coerce(raw, vtype),
            "type": vtype,
            "group": meta.get("group") or "Allsky",
            "description": meta.get("description") or key,
            "source": meta.get("source") or "Allsky",
            "format": meta.get("format") or "",
            "updated": debug_mtime,
        }

    for path in extra_files():
        data = _read_json(path)
        mtime = _mtime(path)
        if not isinstance(data, dict):
            continue
        fallback_source = os.path.splitext(os.path.basename(path))[0]
        for key, entry in data.items():
            if not isinstance(key, str):
                continue
            if isinstance(entry, dict) and "value" in entry:
                vtype = entry.get("type") or _guess_type(entry["value"])
                variables[key] = {
                    "key": key,
                    "value": _coerce(entry["value"], vtype),
                    "type": vtype,
                    "group": entry.get("group") or fallback_source,
                    "description": entry.get("description") or key,
                    "source": entry.get("source") or fallback_source,
                    "format": entry.get("format") or "",
                    "updated": mtime,
                }
            elif not isinstance(entry, (dict, list)):
                vtype = _guess_type(entry)
                variables[key] = {
                    "key": key,
                    "value": entry,
                    "type": vtype,
                    "group": fallback_source,
                    "description": key,
                    "source": fallback_source,
                    "format": "",
                    "updated": mtime,
                }
    return variables


def service_state():
    try:
        out = subprocess.run(
            ["sudo", "-n", "systemctl", "is-active", "allsky"],
            capture_output=True, text=True, timeout=8, check=False,
        )
        return out.stdout.strip() or "unknown"
    except (OSError, subprocess.SubprocessError):
        return "unknown"


def resolve_image_file():
    settings = _read_json(_path("config", "settings.json")) or {}
    filename = settings.get("filename") or "image.jpg"
    for candidate in (
        _path("tmp", "current_images", filename),
        _path("tmp", filename),
        _path("html", "allsky", filename),
    ):
        if os.path.isfile(candidate) and os.path.getsize(candidate) > 0:
            return candidate
    return None


def _latest_dated_file(subdir, prefix):
    images_dir = _path("images")
    try:
        days = sorted((d for d in os.listdir(images_dir) if re.fullmatch(r"\d{8}", d)), reverse=True)
    except OSError:
        return None
    for day in days[:14]:
        for ext in IMAGE_EXTS:
            found = glob.glob(os.path.join(images_dir, day, subdir, f"{prefix}-*.{ext}"))
            found = [f for f in found if os.path.getsize(f) > 0]
            if found:
                return max(found, key=os.path.getmtime)
    return None


def resolve_media(kind):
    if kind == "image":
        return resolve_image_file()
    if kind == "keogram":
        return _latest_dated_file("keogram", "keogram")
    if kind == "startrails":
        return _latest_dated_file("startrails", "startrails")
    return None


def build_state():
    settings = _read_json(_path("config", "settings.json")) or {}
    status = _read_json(_path("config", "status.json")) or {}
    variables = collect_variables()
    active = service_state()
    image = resolve_image_file()
    return {
        "api_version": API_VERSION,
        "time": time.time(),
        "allsky": {
            "version": _read_text(_path("version")),
            "status": status.get("status") or "Unknown",
            "status_timestamp": status.get("timestamp"),
            "service": active,
            "paused": bool(PAUSE_FLAG) and os.path.exists(PAUSE_FLAG),
            "installed": STANDALONE or os.path.exists(_path(".ha-install-complete")),
        },
        "camera": {
            "type": settings.get("cameratype") or "",
            "model": settings.get("cameramodel") or "",
            "number": settings.get("cameranumber"),
        },
        "day_night": (variables.get("AS_DAY_OR_NIGHT") or {}).get("value"),
        "image": {
            "available": image is not None,
            "updated": _mtime(image) if image else None,
        },
        "media": {
            kind: (lambda p: _mtime(p) if p else None)(resolve_media(kind))
            for kind in ("keogram", "startrails")
        },
        "variables": variables,
    }


def control(action):
    if action not in ("start", "stop", "restart"):
        return False, "Invalid action."
    try:
        out = subprocess.run(
            ["sudo", "-n", "systemctl", action, "allsky"],
            capture_output=True, text=True, timeout=60, check=False,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        return False, str(exc)
    if out.returncode != 0:
        return False, (out.stderr or out.stdout or f"systemctl {action} failed").strip()

    if PAUSE_FLAG:
        try:
            os.makedirs(os.path.dirname(PAUSE_FLAG), exist_ok=True)
            if action == "stop":
                open(PAUSE_FLAG, "a").close()
            else:
                try:
                    os.remove(PAUSE_FLAG)
                except OSError:
                    pass
        except OSError as exc:
            return False, str(exc)
    return True, f"Allsky {action} requested."


def load_token():
    token = _read_text(TOKEN_FILE)
    if not token:
        print(f"[allsky-ha-api] token file {TOKEN_FILE} missing or empty", file=sys.stderr, flush=True)
        sys.exit(1)
    return token


class Handler(BaseHTTPRequestHandler):
    server_version = "allsky-ha-api"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def _send(self, status, body=b"", content_type="application/json", headers=None):
        self.send_response(status)
