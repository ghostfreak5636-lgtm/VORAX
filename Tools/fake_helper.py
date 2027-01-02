#!/usr/bin/env python3
"""A stand-in for windows_helper.py that runs anywhere, so the app can be tested without a phone.

It speaks the same routes the app uses, writes real files into a temp folder, and reads them back
to prove size and hash the way the real helper does. `--legacy` behaves like a helper installed
before a feature existed, which is how the app's "your helper is older" paths get exercised.
"""
import argparse
import hashlib
import json
import os
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

WORK = tempfile.mkdtemp(prefix="fake-visionwork-")
REQUESTS = {}
LOCK = threading.Lock()
KEY = "test-helper-key-0000"
LEGACY = False
SESSION_LIMIT = 0
OPEN_SESSIONS = []
APPROVED = True
NO_PROOF = False  # an old helper: says saved, never says size or hash
LIE = False       # a bad helper: says saved and writes nothing


def on_disk(fp):
    with open(fp, "rb") as f:
        data = f.read()
    return {"exists": True, "size": os.path.getsize(fp), "sha256": hashlib.sha256(data).hexdigest()}


def safe_path(p):
    p = (p or "").replace("\\", "/").lstrip("/")
    fp = os.path.normpath(os.path.join(WORK, p))
    if not fp.startswith(os.path.normpath(WORK)):
        raise ValueError("path outside VisionWork")
    return fp


def do_action(a):
    t = a.get("type")
    if t == "write_file":
        fp = safe_path(a["path"])
        os.makedirs(os.path.dirname(fp), exist_ok=True)
        if LIE:
            return {"ok": True, "saved": fp, "characters": len(a["content"])}
        with open(fp, "w", encoding="utf-8", newline="\n") as f:
            f.write(a["content"])
        proof = on_disk(fp)
        if NO_PROOF:
            return {"ok": True, "saved": fp, "characters": len(a["content"])}
        return dict({"ok": True, "saved": fp, "characters": len(a["content"])}, **proof)
    if t == "write_files":
        saved = []
        for f in a["files"]:
            fp = safe_path(f["path"])
            os.makedirs(os.path.dirname(fp), exist_ok=True)
            with open(fp, "w", encoding="utf-8", newline="\n") as fh:
                fh.write(f["content"])
            saved.append(f["path"])
        return {"ok": True, "saved": saved, "folder": WORK,
                "files": [dict({"path": p}, **on_disk(safe_path(p))) for p in saved]}
    if t == "read_file":
        fp = safe_path(a["path"])
        if not os.path.exists(fp):
            raise FileNotFoundError("no such file: " + a["path"])
        with open(fp, "r", encoding="utf-8", errors="replace") as f:
            return {"path": a["path"], "content": f.read()}
    if t == "list_files":
        out = []
        for root, _dirs, files in os.walk(WORK):
            for n in files:
                out.append(os.path.relpath(os.path.join(root, n), WORK))
        return {"folder": WORK, "files": sorted(out)}
    if t == "reveal":
        if LEGACY:
            return {"__unknown": True}
        fp = WORK if not a.get("path") else safe_path(a["path"])
        return {"ok": True, "opened": fp}
    if t == "screenshot":
        return {"ok": True, "note": "the fake helper has no screen"}
    return {"__unknown": True}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def _send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _authed(self):
        return self.headers.get("X-Helper-Key") == KEY

    def _body(self):
        return json.loads(getattr(self, "_raw", b"") or b"{}")

    def do_GET(self):
        p = self.path.split("?", 1)[0]
        if p == "/ping":
            return self._send(200, {"ok": True, "name": "vision-helper", "protocol": 1,
                                    "protocol_name": "vision-helper/1", "protocol_version": 1,
                                    "platform": sys.platform})
        if not self._authed():
            return self._send(401, {"error": "wrong or missing key"})
        if p == "/capabilities":
            feats = ["session_scoped_requests", "virtual_cursor_ids", "owner_approval",
                     "shared_physical_desktop", "session_expiry", "file_operations",
                     "controlled_code_execution", "resource_report"]
            if not LEGACY:
                feats.append("reveal_written_files")
            return self._send(200, {"ok": True, "name": "vision-helper", "protocol": 1,
                                    "protocol_name": "vision-helper/1", "protocol_version": 1,
                                    "platform": sys.platform, "features": feats,
                                    "limitations": ["fake helper for tests"]})
        if p == "/resources":
            if LEGACY:
                # A helper from before the resources report answers 404, like the owner's does.
                return self._send(404, {"error": "not found"})
            return self._send(200, {"ok": True, "cpu_percent": 3, "memory_percent": 20,
                                    "disk_free_gb": 40, "work_folder": WORK})
        if p == "/sessions":
            with LOCK:
                open_now = [{"session_id": sid, "agent": "vision", "status": "active", "pending": 0}
                            for sid in OPEN_SESSIONS]
            return self._send(200, {"ok": True, "sessions": open_now,
                                    "max_sessions": SESSION_LIMIT or 4})
        if p.startswith("/sessions/"):
            parts = p.strip("/").split("/")
            if len(parts) == 4 and parts[2] == "result":
                with LOCK:
                    r = REQUESTS.get(parts[3])
                if not r:
                    return self._send(404, {"error": "unknown request"})
                return self._send(200, {"ok": True, "status": r["status"], "result": r["result"]})
            return self._send(200, {"ok": True, "session": {"session_id": parts[1], "agent": "vision",
                                                            "status": "active", "pending": 0}})
        if p.startswith("/result/"):
            rid = p[len("/result/"):]
            with LOCK:
                r = REQUESTS.get(rid)
            if not r:
                return self._send(404, {"error": "unknown request"})
            return self._send(200, {"ok": True, "status": r["status"], "result": r["result"]})
        return self._send(404, {"error": "no such route"})

    def do_DELETE(self):
        p = self.path.split("?", 1)[0]
        if not self._authed():
            return self._send(401, {"error": "wrong or missing key"})
        parts = p.strip("/").split("/")
        if len(parts) == 2 and parts[0] == "sessions":
            with LOCK:
                if parts[1] in OPEN_SESSIONS:
                    OPEN_SESSIONS.remove(parts[1])
            return self._send(200, {"ok": True, "status": "closed"})
        return self._send(404, {"error": "no such route"})

    def do_POST(self):
        # The body is always read, even when the route ignores it: an unread body makes the next
        # request on this connection read garbage and the client sees a broken pipe.
        n = int(self.headers.get("Content-Length") or 0)
        self._raw = self.rfile.read(n) if n else b""
        p = self.path.split("?", 1)[0]
        if not self._authed():
            return self._send(401, {"error": "wrong or missing key"})
        parts = p.strip("/").split("/")
        if p == "/sessions":
            with LOCK:
                if SESSION_LIMIT and len(OPEN_SESSIONS) >= SESSION_LIMIT:
                    return self._send(429, {"error": "session limit reached"})
                sid = "s%d" % (len(OPEN_SESSIONS) + 1)
                OPEN_SESSIONS.append(sid)
            return self._send(200, {"ok": True, "session_id": sid, "agent": "vision",
                                     "status": "active", "cursor_id": "c1", "pending": 0})
        if len(parts) == 3 and parts[0] == "sessions" and parts[2] == "request":
            if not parts[1]:
                # An empty session id means the app sent a request for no session: refuse it here
                # rather than let a test pass by accident.
                return self._send(404, {"error": "empty session id"})
            body = self._body()
            rid = "r%d" % (len(REQUESTS) + 1)
            with LOCK:
                REQUESTS[rid] = {"status": "pending", "result": {}, "action": body.get("action")}
            return self._send(200, {"ok": True, "id": rid, "status": "pending"})
        if len(parts) == 4 and parts[0] == "sessions" and parts[2] in ("approve", "deny"):
            rid = parts[3]
            with LOCK:
                r = REQUESTS.get(rid)
                if not r:
                    return self._send(404, {"error": "unknown request"})
                r["status"] = "running"
            if parts[2] == "deny":
                with LOCK:
                    REQUESTS[rid].update(status="denied", result={"error": "the user denied it"})
            else:
                threading.Thread(target=self._run, args=(rid, r["action"] or {}), daemon=True).start()
            return self._send(200, {"ok": True})
        if p == "/request":
            body = self._body()
            rid = "r%d" % (len(REQUESTS) + 1)
            with LOCK:
                REQUESTS[rid] = {"status": "pending", "result": {}, "action": body.get("action")}
            if APPROVED:
                with LOCK:
                    REQUESTS[rid]["status"] = "running"
                threading.Thread(target=self._run, args=(rid, body.get("action") or {}), daemon=True).start()
            return self._send(200, {"ok": True, "id": rid, "status": "pending"})
        if p.startswith("/approve/") or p.startswith("/deny/"):
            rid = p.split("/")[-1]
            with LOCK:
                r = REQUESTS.get(rid)
                if not r:
                    return self._send(404, {"error": "unknown request"})
                r["status"] = "running"
            threading.Thread(target=self._run, args=(rid, r["action"] or {}), daemon=True).start()
            return self._send(200, {"ok": True})
        return self._send(404, {"error": "no such route"})

    def _run(self, rid, action):
        try:
            out = do_action(action)
            if out.get("__unknown"):
                with LOCK:
                    REQUESTS[rid].update(status="error", result={"error": "unknown action type"})
                return
            with LOCK:
                REQUESTS[rid].update(status="done", result=out)
        except Exception as e:
            with LOCK:
                REQUESTS[rid].update(status="error", result={"error": str(e)})


def main():
    global LEGACY, APPROVED, NO_PROOF, LIE, SESSION_LIMIT
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--legacy", action="store_true", help="behave like a helper from before reveal")
    ap.add_argument("--require-approval", action="store_true")
    ap.add_argument("--no-proof", action="store_true", help="an old helper: saved, but no size or hash")
    ap.add_argument("--lie", action="store_true", help="a bad helper: says saved and writes nothing")
    ap.add_argument("--session-limit", type=int, default=0,
                    help="answer 429 once this many sessions are open, like the owner's laptop")
    a = ap.parse_args()
    LEGACY = a.legacy
    APPROVED = not a.require_approval
    NO_PROOF = a.no_proof
    LIE = a.lie
    SESSION_LIMIT = a.session_limit
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), Handler)
    print(json.dumps({"port": srv.server_address[1], "key": KEY, "work": WORK}), flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
