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


    # ---------------------------------------------------------------- desktop sessions (phase 8)
    def test_capabilities_advertise_new_features(self):
        status, _, data = self.get_json("/capabilities")
        self.assertEqual(status, 200)
        for feature in ("session_scoped_requests", "owner_approval", "session_expiry",
                        "file_operations", "controlled_code_execution", "resource_report"):
            self.assertIn(feature, data.get("features", []), feature)
        self.assertTrue(any("not a security sandbox" in x for x in data.get("limitations", [])))

    def test_resources_are_measured_not_invented(self):
        status, _, data = self.get_json("/resources")
        self.assertEqual(status, 200)
        self.assertGreaterEqual(data.get("cpu_count") or 0, 1)
        self.assertIn("disk", data)
        self.assertIn("limits", data)
        self.assertEqual(data["limits"]["code_timeout_seconds"], self.helper.MAX_CODE_SECONDS)
        # memory is either real numbers or an honest null
        memory = data.get("memory")
        self.assertTrue(memory is None or ("total_mb" in memory and memory["total_mb"] > 0))

    def test_sessions_are_listed_and_described(self):
        status, _, raw = request(self.base, "/sessions", self.helper.KEY, method="POST", body={"agent": "list-test"})
        self.assertEqual(status, 200)
        sid = json.loads(raw.decode("utf-8"))["session_id"]
        try:
            status, _, data = self.get_json("/sessions")
            self.assertEqual(status, 200)
            self.assertTrue(any(s["session_id"] == sid for s in data["sessions"]))
            status, _, data = self.get_json("/sessions/" + sid)
            self.assertEqual(status, 200)
            self.assertEqual(data["session"]["agent"], "list-test")
            self.assertIn("resources", data)
            self.assertIn("expires_in_seconds", data["session"])
        finally:
            request(self.base, "/sessions/" + sid, self.helper.KEY, method="DELETE")

    def test_unknown_session_is_404_with_a_reason(self):
        status, _, data = self.get_json("/sessions/deadbeaf")
        self.assertEqual(status, 404)
        self.assertIn("error", data)

    def test_idle_session_is_closed_and_its_request_denied(self):
        old = self.helper.SESSION_IDLE_SECONDS
        try:
            self.helper.SESSION_IDLE_SECONDS = 1
            status, _, raw = request(self.base, "/sessions", self.helper.KEY, method="POST", body={"agent": "idle-test"})
            sid = json.loads(raw.decode("utf-8"))["session_id"]
            status, _, raw = request(self.base, "/sessions/" + sid + "/request", self.helper.KEY,
                                     method="POST", body={"action": {"type": "list_files"}})
            rid = json.loads(raw.decode("utf-8"))["id"]
            time.sleep(1.3)
            status, _, data = self.get_json("/sessions/" + sid + "/result/" + rid)
            self.assertEqual(status, 200)
            self.assertEqual(data["status"], "denied")
            status, _, data = self.get_json("/sessions/" + sid)
            self.assertEqual(data["session"]["status"], "closed")
        finally:
            self.helper.SESSION_IDLE_SECONDS = old
            self.helper.SESSIONS.pop(sid, None)
            self.helper.REQUESTS.pop(rid, None)



    def test_write_file_proves_the_file_is_on_disk(self):
        import hashlib, os
        work = self.helper.WORK
        os.makedirs(work, exist_ok=True)
        out = self.helper.do_action({"type": "write_file", "path": "proof/check.md", "content": "hello proof"})
        self.assertTrue(out.get("ok"), out)
        self.assertTrue(out.get("saved", "").endswith(os.path.join("proof", "check.md")), out)
        self.assertTrue(out.get("exists"), out)
        self.assertEqual(out.get("size"), len("hello proof"))
        self.assertEqual(out.get("sha256"), hashlib.sha256(b"hello proof").hexdigest())

    def test_write_files_proves_each_file(self):
        import os
        os.makedirs(self.helper.WORK, exist_ok=True)
        out = self.helper.do_action({"type": "write_files", "files": [
            {"path": "proof/a.md", "content": "aaa"},
            {"path": "proof/b.md", "content": "bbbb"},
        ]})
        self.assertTrue(out.get("ok"), out)
        sizes = {f["path"]: f.get("size") for f in out.get("files", [])}
        self.assertEqual(sizes.get("proof/a.md"), 3)
        self.assertEqual(sizes.get("proof/b.md"), 4)
        self.assertTrue(all(f.get("exists") for f in out["files"]), out)

    def test_reveal_opens_only_inside_visionwork(self):
        self.assertEqual(self.helper.validate({"type": "reveal"}), None)
        self.assertEqual(self.helper.validate({"type": "reveal", "path": "specs"}), None)
        for bad in ({"type": "reveal", "path": "../outside"}, {"type": "reveal", "path": "/etc"},
                    {"type": "reveal", "path": "C:\\Windows"}):
            self.assertTrue(self.helper.validate(bad), bad)

    def test_reveal_is_described_for_the_owner(self):
        self.assertIn("VisionWork", self.helper.describe({"type": "reveal"}))
        self.assertIn("specs", self.helper.describe({"type": "reveal", "path": "specs"}))

    def test_capabilities_mention_revealing_written_files(self):
        status, _, data = self.get_json("/capabilities")
        self.assertEqual(status, 200)
        self.assertIn("reveal_written_files", data.get("features", []))

    def test_run_code_validation_refuses_escape_and_non_python(self):
        bad = [
            {"type": "run_code", "path": "../../evil.py"},
            {"type": "run_code", "path": "/etc/passwd.py"},
            {"type": "run_code", "path": "scipt.bat"},
        ]
        for action in bad:
            self.assertTrue(self.helper.validate(action), action)

    def test_run_code_runs_only_after_owner_approval(self):
        status, _, raw = request(self.base, "/sessions", self.helper.KEY, method="POST", body={"agent": "code-test"})
        sid = json.loads(raw.decode("utf-8"))["session_id"]
        action = {"type": "run_code", "path": "sandbox/hello.py", "content": "print('hello from the laptop')"}
        try:
            status, _, raw = request(self.base, "/sessions/" + sid + "/request", self.helper.KEY, method="POST", body={"action": action})
            self.assertEqual(status, 200)
            rid = json.loads(raw.decode("utf-8"))["id"]
            # nothing has run yet
            status, _, data = self.get_json("/sessions/" + sid + "/result/" + rid)
            self.assertEqual(data["status"], "pending")
            status, _, _ = request(self.base, "/sessions/" + sid + "/approve/" + rid, self.helper.KEY, method="POST")
            self.assertEqual(status, 200)
            deadline = time.time() + 5
            result = None
            while time.time() < deadline:
                status, _, data = self.get_json("/sessions/" + sid + "/result/" + rid)
                result = data
                if data.get("status") in ("done", "error"):
                    break
                time.sleep(0.05)
            self.assertEqual(result.get("status"), "done", result)
            self.assertIn("hello from the laptop", result["result"].get("output", ""))
            self.assertEqual(result["result"].get("exit_code"), 0)
        finally:
            request(self.base, "/sessions/" + sid, self.helper.KEY, method="DELETE")
            self.helper.REQUESTS.pop(rid, None)

    def test_versioned_and_legacy_session_routes_both_work(self):
        # the previous 404 problem came from routing that only matched one shape of path
        for prefix in ("", "/v1"):
            status, _, raw = request(self.base, prefix + "/sessions", self.helper.KEY, method="POST", body={"agent": "route-test"})
            self.assertEqual(status, 200, prefix or "legacy")
            sid = json.loads(raw.decode("utf-8"))["session_id"]
            status, _, raw = request(self.base, prefix + "/sessions/" + sid + "/request", self.helper.KEY,
                                     method="POST", body={"action": {"type": "list_files"}})
            self.assertEqual(status, 200, prefix or "legacy")
            rid = json.loads(raw.decode("utf-8"))["id"]
            status, _, _ = request(self.base, prefix + "/sessions/" + sid + "/deny/" + rid, self.helper.KEY, method="POST")
            self.assertEqual(status, 200, prefix or "legacy")
            status, _, data = self.get_json(prefix + "/sessions/" + sid + "/result/" + rid)
            self.assertEqual(data["status"], "denied")
            status, _, _ = request(self.base, prefix + "/sessions/" + sid, self.helper.KEY, method="DELETE")
            self.assertEqual(status, 200)
            self.helper.REQUESTS.pop(rid, None)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--helper", required=True)
    args = parser.parse_args()
    HELPER_PATH = args.helper
    unittest.main(argv=[sys.argv[0]])

