#!/usr/bin/env python3
"""Loopback-only protocol smoke tests for a disposable Vision Helper copy.

Usage:
  python windows_helper_protocol_tests.py --helper path/to/windows_helper.py

The test copies the source into a temporary directory so import-time key
creation cannot touch the live helper folder. It never invokes do_action,
opens a GUI, or sends real computer actions.
"""
import argparse
import importlib.util
import json
import shutil
import tempfile
import sys
import time
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path


def request(base, path, key, method="GET", body=None):
    data = None if body is None else json.dumps(body).encode("utf-8")
    headers = {} if key is None else {"X-Helper-Key": key}
    if data is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(base + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=4) as response:
            return response.status, response.headers.get("Content-Type", ""), response.read()
    except urllib.error.HTTPError as error:
        result = (error.code, error.headers.get("Content-Type", ""), error.read())
        error.close()
        return result


class HelperProtocolTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="vision-helper-protocol-")
        helper_copy = Path(cls.temp.name) / "windows_helper.py"
        shutil.copyfile(HELPER_PATH, helper_copy)
        spec = importlib.util.spec_from_file_location("vision_helper_under_test", helper_copy)
        cls.helper = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.helper)
        # Importing the helper does not call main(), so keep authentication
        # enabled with a disposable in-memory key instead of creating a key file.
        cls.helper.KEY = "test-only-vision-helper-key-12345"
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), cls.helper.Handler)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        cls.base = "http://127.0.0.1:%d" % cls.server.server_port

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=2)
        cls.temp.cleanup()

    def get_json(self, path, key=None):
        status, content_type, raw = request(self.base, path, self.helper.KEY if key is None else key)
        try:
            data = json.loads(raw.decode("utf-8"))
        except Exception:
            data = None
        return status, content_type, data

    def test_legacy_ping_has_versioned_identity(self):
        status, content_type, data = self.get_json("/ping")
        self.assertEqual(status, 200)
        self.assertIn("application/json", content_type)
        self.assertEqual(data.get("name"), "vision-helper")
        self.assertEqual(data.get("protocol_version"), 1)
        self.assertTrue(data.get("platform"))

    def test_versioned_ping(self):
        status, _, data = self.get_json("/v1/ping")
        self.assertEqual(status, 200)
        self.assertEqual(data.get("protocol"), 1)
        self.assertEqual(data.get("protocol_name"), "vision-helper/1")

    def test_capabilities_are_truthful(self):
        status, _, data = self.get_json("/v1/capabilities")
        self.assertEqual(status, 200)
        self.assertEqual(data.get("name"), "vision-helper")
        self.assertEqual(data.get("protocol"), 1)
        self.assertEqual(data.get("protocol_version"), 1)
        self.assertIn("shared_physical_desktop", data.get("features", []))

    def test_bad_key_is_rejected(self):
        status, _, data = self.get_json("/ping", key="invalid-test-key")
        self.assertEqual(status, 401)
        self.assertIn("error", data)

    def test_legacy_and_versioned_routes_require_authentication(self):
        status, _, raw = request(self.base, "/pending", None)
        self.assertEqual(status, 401)
        self.assertIn(b"error", raw)
        status, _, raw = request(self.base, "/v1/pending", None)
        self.assertEqual(status, 401)
        self.assertIn(b"error", raw)
        status, _, raw = request(
            self.base, "/v1/request", None, method="POST",
            body={"agent": "protocol-test", "action": {"type": "screenshot"}},
        )
        self.assertEqual(status, 401)
        self.assertIn(b"error", raw)

    def test_unsupported_version_is_explicit(self):
        status, _, data = self.get_json("/v2/ping")
        self.assertEqual(status, 426)
        self.assertEqual(data.get("supported_protocol_version"), 1)

    def test_unknown_route_is_not_health_success(self):
        status, _, data = self.get_json("/not-a-helper-route")
        self.assertEqual(status, 404)
        self.assertIn("error", data)

    def test_legacy_request_stays_pending_until_owner_denies(self):
        status, _, raw = request(
            self.base, "/request", self.helper.KEY, method="POST",
            body={"agent": "protocol-test", "action": {"type": "screenshot"}},
        )
        self.assertEqual(status, 200)
        rid = json.loads(raw.decode("utf-8"))["id"]
        status, _, raw = request(self.base, "/deny/" + rid, self.helper.KEY, method="POST")
        self.assertEqual(status, 200)
        status, _, raw = request(self.base, "/result/" + rid, self.helper.KEY)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(raw.decode("utf-8"))["status"], "denied")

    def test_pending_request_is_listed_for_owner_approval(self):
        status, _, raw = request(
            self.base, "/request", self.helper.KEY, method="POST",
            body={"agent": "protocol-test", "action": {"type": "screenshot"}},
        )
        self.assertEqual(status, 200)
        rid = json.loads(raw.decode("utf-8"))["id"]
        status, _, data = self.get_json("/pending")
        self.assertEqual(status, 200)
        self.assertTrue(any(item.get("id") == rid for item in data.get("pending", [])))
        status, _, raw = request(self.base, "/deny/" + rid, self.helper.KEY, method="POST")
        self.assertEqual(status, 200)

    def test_approved_request_returns_action_result(self):
        original = self.helper.do_action
        self.helper.do_action = lambda action: {"ok": True, "test_action": action["type"]}
        rid = None
        try:
            status, _, raw = request(
                self.base, "/request", self.helper.KEY, method="POST",
                body={"agent": "protocol-test", "action": {"type": "screenshot"}},
            )
            self.assertEqual(status, 200)
            rid = json.loads(raw.decode("utf-8"))["id"]
            status, _, raw = request(self.base, "/approve/" + rid, self.helper.KEY, method="POST")
            self.assertEqual(status, 200)
            deadline = time.time() + 2
            result = None
            while time.time() < deadline:
                status, _, raw = request(self.base, "/result/" + rid, self.helper.KEY)
                self.assertEqual(status, 200)
                result = json.loads(raw.decode("utf-8"))
                if result.get("status") in ("done", "error"):
                    break
                time.sleep(0.01)
            self.assertEqual(result.get("status"), "done")
            self.assertEqual(result.get("result"), {"ok": True, "test_action": "screenshot"})
        finally:
            self.helper.do_action = original
            if rid:
                self.helper.REQUESTS.pop(rid, None)

    def test_expired_request_cannot_be_approved(self):
        old_expiry = self.helper.EXPIRE_SECONDS
        rid = None
        try:
            self.helper.EXPIRE_SECONDS = 0.01
            status, _, raw = request(
                self.base, "/request", self.helper.KEY, method="POST",
                body={"agent": "protocol-test", "action": {"type": "screenshot"}},
            )
            self.assertEqual(status, 200)
            rid = json.loads(raw.decode("utf-8"))["id"]
            time.sleep(0.03)
            status, _, raw = request(self.base, "/result/" + rid, self.helper.KEY)
            self.assertEqual(status, 200)
            self.assertEqual(json.loads(raw.decode("utf-8"))["status"], "expired")
            status, _, raw = request(self.base, "/approve/" + rid, self.helper.KEY, method="POST")
            self.assertEqual(status, 404)
        finally:
            self.helper.EXPIRE_SECONDS = old_expiry
            if rid:
                self.helper.REQUESTS.pop(rid, None)

    def test_versioned_session_request_is_denied_without_execution(self):
        status, _, raw = request(self.base, "/v1/sessions", self.helper.KEY, method="POST", body={"agent": "protocol-test"})
        self.assertEqual(status, 200)
        sid = json.loads(raw.decode("utf-8"))["session_id"]
        status, _, raw = request(
            self.base, "/v1/sessions/" + sid + "/request", self.helper.KEY, method="POST",
            body={"action": {"type": "screenshot"}},
        )
        self.assertEqual(status, 200)
        rid = json.loads(raw.decode("utf-8"))["id"]
        status, _, _ = request(self.base, "/v1/sessions/" + sid + "/deny/" + rid, self.helper.KEY, method="POST")
        self.assertEqual(status, 200)
        status, _, raw = request(self.base, "/v1/sessions/" + sid + "/result/" + rid, self.helper.KEY)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(raw.decode("utf-8"))["status"], "denied")
        status, _, _ = request(self.base, "/v1/sessions/" + sid, self.helper.KEY, method="DELETE")
        self.assertEqual(status, 200)

    def test_approved_actions_are_serialized(self):
        state_lock = threading.Lock()
        active = 0
        peak = 0

        def fake_action(_action):
            nonlocal active, peak
            with state_lock:
                active += 1
                peak = max(peak, active)
            time.sleep(0.05)
            with state_lock:
                active -= 1
            return {"ok": True}

        original = self.helper.do_action
        self.helper.do_action = fake_action
        try:
            for rid in ("protocol-test-a", "protocol-test-b"):
                self.helper.REQUESTS[rid] = {"action": {"type": "test-only"}, "status": "approved", "created": time.time()}
            workers = [threading.Thread(target=self.helper.execute, args=(rid,)) for rid in ("protocol-test-a", "protocol-test-b")]
            for worker in workers:
                worker.start()
            for worker in workers:
                worker.join(timeout=2)
            self.assertTrue(all(not worker.is_alive() for worker in workers))
            self.assertEqual(peak, 1)
        finally:
            self.helper.do_action = original
            self.helper.REQUESTS.pop("protocol-test-a", None)
            self.helper.REQUESTS.pop("protocol-test-b", None)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--helper", required=True)
    args = parser.parse_args()
    HELPER_PATH = args.helper
    unittest.main(argv=[sys.argv[0]])

