#!/usr/bin/env python3
"""Runs allsky-ha-api.py against a fake ALLSKY_HOME and checks its endpoints."""
import json
import os
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "allsky/rootfs/usr/local/bin/allsky-ha-api.py")
TOKEN = "testtoken123"

DEFS = {
    "AS_EXPOSURE_US": {"type": "number", "group": "Image Data", "description": "Exposure in microseconds", "source": "Allsky", "format": ""},
    "AS_AUTOEXPOSURE": {"type": "bool", "group": "Image Data", "description": "Use auto exposure", "source": "Allsky", "format": ""},
    "AS_DAY_OR_NIGHT": {"type": "string", "group": "Image Data", "description": "Time of Day", "source": "Allsky", "format": ""},
}
EXTRA = {
    "AS_CPUTEMP_C": {"type": "temperature", "group": "Pi", "description": "CPU Temperature (In Centigrade)", "source": "allsky_pistatus", "format": "", "value": 43.2},
    "AS_DISKSIZE": {"type": "filesize", "group": "Pi", "description": "Storage size", "value": "128000000000"},
}


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def write(path, content, mode="w"):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, mode) as fh:
        fh.write(content)


class ApiTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        home = os.path.join(cls.tmp.name, "allsky")
        cls.home = home
        bindir = os.path.join(cls.tmp.name, "bin")
        os.makedirs(bindir)
        cls.sudo_log = os.path.join(cls.tmp.name, "sudo.log")
        cls.fail_file = os.path.join(cls.tmp.name, "sudo.fail")
        fake = os.path.join(bindir, "sudo")
        write(fake, '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n[ "$3" = "is-active" ] && echo active\n[ -e "%s" ] && [ "$3" != "is-active" ] && exit 1\nexit 0\n' % (cls.sudo_log, cls.fail_file))
        os.chmod(fake, os.stat(fake).st_mode | stat.S_IEXEC)

        write(os.path.join(home, "version"), "v2026.10.01_01\n")
        write(os.path.join(home, "config/status.json"), json.dumps({"status": "Running", "timestamp": "2026-12-18 20:00:00"}))
        write(os.path.join(home, "config/settings.json"), json.dumps({"filename": "image.jpg", "cameratype": "RPi", "cameramodel": "imx477", "cameranumber": 0}))
        write(os.path.join(home, "config/allskyvariables.json"), json.dumps(DEFS))
        write(os.path.join(home, "tmp/overlaydebug.txt"),
              "HOME".ljust(50) + "/root\n" + "AS_EXPOSURE_US".ljust(50) + "1500000\n" +
              "AS_AUTOEXPOSURE".ljust(50) + "0\n" + "AS_DAY_OR_NIGHT".ljust(50) + "NIGHT\n" +
              "AS_UNKNOWN_THING".ljust(50) + "a b c\n")
        write(os.path.join(home, "tmp/extra/allsky_pistatus.json"), json.dumps(EXTRA))
        write(os.path.join(home, "tmp/extra/legacy.json"), json.dumps({"CUSTOM_VALUE": 7}))
        write(os.path.join(home, "tmp/current_images/image.jpg"), b"\xff\xd8jpeg", "wb")
        write(os.path.join(home, "images/20261217/keogram/keogram-20261217.jpg"), b"old", "wb")
        write(os.path.join(home, "images/20261218/keogram/keogram-20261218.jpg"), b"keo", "wb")
        write(os.path.join(home, "images/20261218/startrails/startrails-20261218.jpg"), b"trails", "wb")

        token_file = os.path.join(cls.tmp.name, "token")
        write(token_file, TOKEN + "\n")
        cls.port = free_port()
        env = dict(os.environ, ALLSKY_HOME=home, ALLSKY_HA_API_TOKEN_FILE=token_file,
                   ALLSKY_HA_PAUSE_FLAG=os.path.join(cls.tmp.name, "run/paused"),
                   ALLSKY_HA_API_PORT=str(cls.port), PATH=bindir + os.pathsep + os.environ["PATH"])
        env.pop("SUPERVISOR_TOKEN", None)
        cls.proc = subprocess.Popen([sys.executable, SCRIPT], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        for _ in range(50):
            try:
                socket.create_connection(("127.0.0.1", cls.port), timeout=0.2).close()
                break
            except OSError:
                time.sleep(0.1)

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        cls.proc.wait(5)
        cls.tmp.cleanup()

    def call(self, path, method="GET", body=None, token=TOKEN, headers=None):
        hdrs = dict(headers or {})
        if token:
            hdrs["Authorization"] = f"Bearer {token}"
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", data=data, method=method, headers=hdrs)
        try:
            with urllib.request.urlopen(req, timeout=10) as resp:
                return resp.status, resp.read(), resp.headers
        except urllib.error.HTTPError as err:
            return err.code, err.read(), err.headers

    def test_requires_token(self):
        self.assertEqual(self.call("/api/v1/state", token=None)[0], 401)
        self.assertEqual(self.call("/api/v1/state", token="wrong")[0], 401)
        self.assertEqual(self.call("/api/v1/media/image", token=None)[0], 401)
        self.assertEqual(self.call("/api/v1/control", "POST", {"action": "stop"}, token=None)[0], 401)

    def test_camera_from_camerainfo(self):
        path = os.path.join(self.home, "config/settings.json")
        with open(path) as fh:
            original = fh.read()
        try:
            for info, expected in (
                ("RPi;0;Module 3 Wide NoIR;imx708_wide_noir", {"type": "RPi", "model": "Module 3 Wide NoIR", "number": 0}),
                ("ZWO;1;ASI178MC", {"type": "ZWO", "model": "ASI178MC", "number": 1}),
                ("RPi", {"type": "RPi", "model": "", "number": None}),
            ):
                # camerainfo wins even if old keys are still present.
                write(path, json.dumps({"camerainfo": info, "cameratype": "old", "cameramodel": "old", "cameranumber": 9}))
                status, body, _ = self.call("/api/v1/state")
                self.assertEqual(status, 200)
                self.assertEqual(json.loads(body)["camera"], expected, info)
            write(path, json.dumps({"camerainfo": ""}))
            self.assertEqual(json.loads(self.call("/api/v1/state")[1])["camera"], {"type": "", "model": "", "number": None})
        finally:
            write(path, original)

    def test_state(self):
        status, body, _ = self.call("/api/v1/state")
        self.assertEqual(status, 200)
        state = json.loads(body)
        self.assertEqual(state["allsky"]["status"], "Running")
        self.assertEqual(state["allsky"]["version"], "v2026.10.01_01")
        self.assertEqual(state["allsky"]["service"], "active")
        self.assertEqual(state["camera"], {"type": "RPi", "model": "imx477", "number": 0})
        self.assertEqual(state["day_night"], "NIGHT")
        self.assertTrue(state["image"]["available"])
        variables = state["variables"]
        self.assertEqual(variables["AS_EXPOSURE_US"]["value"], 1500000)
        self.assertIs(variables["AS_AUTOEXPOSURE"]["value"], False)
        self.assertEqual(variables["AS_UNKNOWN_THING"]["value"], "a b c")
        self.assertEqual(variables["AS_CPUTEMP_C"]["type"], "temperature")
        self.assertEqual(variables["AS_CPUTEMP_C"]["value"], 43.2)
        self.assertEqual(variables["AS_DISKSIZE"]["value"], 128000000000)
        self.assertEqual(variables["CUSTOM_VALUE"]["value"], 7)
        self.assertNotIn("HOME", variables)
        self.assertIn("keogram", state["media"])

    def test_media(self):
        status, body, headers = self.call("/api/v1/media/image")
        self.assertEqual((status, headers["Content-Type"]), (200, "image/jpeg"))
        self.assertEqual(body, b"\xff\xd8jpeg")
        etag = headers["ETag"]
        self.assertEqual(self.call("/api/v1/media/image", headers={"If-None-Match": etag})[0], 304)
        self.assertEqual(self.call("/api/v1/media/keogram")[1], b"keo")
        self.assertEqual(self.call("/api/v1/media/startrails")[1], b"trails")
        self.assertEqual(self.call("/api/v1/media/bogus")[0], 404)

    def test_control(self):
        flag = os.path.join(self.tmp.name, "run/paused")
        status, body, _ = self.call("/api/v1/control", "POST", {"action": "stop"})
        self.assertEqual(status, 200)
        self.assertTrue(os.path.exists(flag))
        self.assertTrue(json.loads(self.call("/api/v1/state")[1])["allsky"]["paused"])
        self.assertEqual(self.call("/api/v1/control", "POST", {"action": "start"})[0], 200)
        self.assertFalse(os.path.exists(flag))
        self.assertEqual(self.call("/api/v1/control", "POST", {"action": "reboot"})[0], 500)
        self.assertEqual(self.call("/api/v1/control", "POST", {"nope": 1})[0], 500)
        with open(self.sudo_log) as fh:
            log = fh.read()
        self.assertIn("-n systemctl stop allsky", log)
        self.assertIn("-n systemctl start allsky", log)
        self.assertNotIn("reboot", log)

    def test_control_failure_keeps_pause_state(self):
        flag = os.path.join(self.tmp.name, "run/paused")
        write(self.fail_file, "")
        try:
            self.assertEqual(self.call("/api/v1/control", "POST", {"action": "stop"})[0], 500)
            self.assertFalse(os.path.exists(flag))
            self.assertFalse(json.loads(self.call("/api/v1/state")[1])["allsky"]["paused"])
            os.remove(self.fail_file)
            self.assertEqual(self.call("/api/v1/control", "POST", {"action": "stop"})[0], 200)
            write(self.fail_file, "")
            self.assertEqual(self.call("/api/v1/control", "POST", {"action": "start"})[0], 500)
            self.assertTrue(os.path.exists(flag))
            self.assertTrue(json.loads(self.call("/api/v1/state")[1])["allsky"]["paused"])
        finally:
            if os.path.exists(self.fail_file):
                os.remove(self.fail_file)
            self.call("/api/v1/control", "POST", {"action": "start"})

    def test_control_flag_oserror_returns_json(self):
        flag_dir = os.path.join(self.tmp.name, "run")
        shutil.rmtree(flag_dir, ignore_errors=True)
        write(flag_dir, "")
        try:
            status, body, _ = self.call("/api/v1/control", "POST", {"action": "stop"})
            self.assertEqual(status, 500)
            self.assertFalse(json.loads(body)["ok"])
        finally:
            os.remove(flag_dir)


class StandaloneTest(unittest.TestCase):
    def test_standalone_env(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = os.path.join(tmp, "allsky")
            write(os.path.join(home, "config/settings.json"), "{}")
            token_file = os.path.join(tmp, "token")
            write(token_file, TOKEN)
            bindir = os.path.join(tmp, "bin")
            fake = os.path.join(bindir, "sudo")
            write(fake, "#!/bin/sh\n[ \"$3\" = is-active ] && echo active\nexit 0\n")
            os.chmod(fake, 0o755)
            port = free_port()
            env = dict(os.environ, ALLSKY_HOME=home, ALLSKY_HA_API_TOKEN_FILE=token_file,
                       ALLSKY_HA_API_PORT=str(port), ALLSKY_HA_API_BIND="127.0.0.1",
                       ALLSKY_HA_STANDALONE="1", ALLSKY_HA_PAUSE_FLAG="",
                       PATH=bindir + os.pathsep + os.environ["PATH"])
            env.pop("SUPERVISOR_TOKEN", None)
            proc = subprocess.Popen([sys.executable, SCRIPT], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                for _ in range(50):
                    try:
                        socket.create_connection(("127.0.0.1", port), timeout=0.2).close()
                        break
                    except OSError:
                        time.sleep(0.1)

                def call(path, method="GET", body=None):
                    req = urllib.request.Request(
                        f"http://127.0.0.1:{port}{path}", method=method,
                        data=json.dumps(body).encode() if body is not None else None,
                        headers={"Authorization": f"Bearer {TOKEN}"})
                    with urllib.request.urlopen(req, timeout=10) as resp:
                        return json.loads(resp.read())

                state = call("/api/v1/state")
                self.assertTrue(state["allsky"]["installed"])
                self.assertFalse(state["allsky"]["paused"])
                self.assertTrue(call("/api/v1/control", "POST", {"action": "stop"})["ok"])
                self.assertFalse(call("/api/v1/state")["allsky"]["paused"])
            finally:
                proc.terminate()
                proc.wait(5)


class DiscoveryTest(unittest.TestCase):
    def test_discovery_payload(self):
        import http.server
        import threading
        received = []

        class Supervisor(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def _reply(self, payload):
                body = json.dumps(payload).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                received.append(("GET", self.path, self.headers.get("Authorization"), None))
                self._reply({"result": "ok", "data": {"hostname": "abc123-allsky"}})

            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                received.append(("POST", self.path, self.headers.get("Authorization"), body))
                self._reply({"result": "ok", "data": {"uuid": "x"}})

        sup = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Supervisor)
        threading.Thread(target=sup.serve_forever, daemon=True).start()
        with tempfile.TemporaryDirectory() as tmp:
            token_file = os.path.join(tmp, "token")
            write(token_file, TOKEN)
            port = free_port()
            env = dict(os.environ, ALLSKY_HOME=tmp, ALLSKY_HA_API_TOKEN_FILE=token_file, ALLSKY_HA_API_PORT=str(port),
                       SUPERVISOR_TOKEN="sup-token", ALLSKY_HA_SUPERVISOR_URL=f"http://127.0.0.1:{sup.server_address[1]}")
            proc = subprocess.Popen([sys.executable, SCRIPT], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                for _ in range(50):
                    if any(r[0] == "POST" for r in received):
                        break
                    time.sleep(0.1)
            finally:
                proc.terminate()
                proc.wait(5)
                sup.shutdown()
        posts = [r for r in received if r[0] == "POST"]
        self.assertEqual(len(posts), 1)
        self.assertEqual(posts[0][1], "/discovery")
        self.assertEqual(posts[0][2], "Bearer sup-token")
        self.assertEqual(posts[0][3], {"service": "allsky", "config": {"host": "abc123-allsky", "port": port, "token": TOKEN}})


if __name__ == "__main__":
    unittest.main()
