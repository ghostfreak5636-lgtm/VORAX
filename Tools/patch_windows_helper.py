#!/usr/bin/env python3
"""Patch the user's existing VISION windows_helper.py with session-scoped APIs.

Run beside windows_helper.py: python patch_windows_helper.py
Creates windows_helper.py.bak before changing anything. The patch is deliberately
anchor-checked and refuses to modify an unfamiliar helper version.
"""
from pathlib import Path
import shutil

TARGET = Path(__file__).with_name('windows_helper.py')
if not TARGET.exists():
    raise SystemExit('Place this patcher beside your existing windows_helper.py, then run it again.')
src = TARGET.read_text(encoding='utf-8')
if 'VISION_MULTIAGENT_SESSIONS_V1' in src:
    raise SystemExit('Multi-agent session support is already installed.')

anchor = 'FAILS = {}     # ip -> list of timestamps\n'
if src.count(anchor) != 1:
    raise SystemExit('Unrecognised helper version: expected FAILS anchor exactly once. No changes made.')

state = r'''

# VISION_MULTIAGENT_SESSIONS_V1
# Sessions isolate agent identity, request ownership, and approval queues.
# The Windows desktop itself remains shared: physical mouse/keyboard operations
# are serialized and are NOT independent OS desktops or simultaneous cursors.
SESSIONS = {}  # session_id -> {agent, cursor_id, created, last_seen, active}
SESSION_LOCK = threading.Lock()
MAX_SESSIONS = 8


def session_public(sid, s):
    return {"session_id": sid, "agent": s["agent"], "cursor_id": s["cursor_id"],
            "status": "active" if s["active"] else "closed", "created": s["created"]}


def session_for_request(rid):
    with LOCK:
        r = REQUESTS.get(rid)
        return r.get("session_id") if r else None
'''
src = src.replace(anchor, anchor + state)

get_anchor = '        with LOCK:\n            sweep()\n            if self.path == "/ping":\n'
get_insert = r'''        if self.path == "/capabilities":
            return self._send(200, {"ok": True, "name": "vision-helper", "protocol": 1,
                "features": ["session_scoped_requests", "virtual_cursor_ids", "owner_approval", "shared_physical_desktop"],
                "limitations": ["one physical Windows desktop", "mouse and keyboard actions are serialized", "no isolated VM/RDP desktop sessions"]})
        if self.path.startswith("/sessions/") and self.path.endswith("/result/"):
            return self._send(404, {"error": "use /sessions/{session_id}/result/{request_id}"})
        parts = self.path.strip("/").split("/")
        if len(parts) == 4 and parts[0] == "sessions" and parts[2] == "result":
            sid, rid = parts[1], parts[3]
            with SESSION_LOCK:
                s = SESSIONS.get(sid)
            if not s:
                return self._send(404, {"error": "unknown session"})
            with LOCK:
                r = REQUESTS.get(rid)
                if not r or r.get("session_id") != sid:
                    return self._send(404, {"error": "unknown request for this session"})
                return self._send(200, {"status": r["status"], "result": r.get("result")})
'''
if src.count(get_anchor) != 1:
    raise SystemExit('Unrecognised do_GET structure. No changes made.')
src = src.replace(get_anchor, '        with LOCK:\n            sweep()\n' + get_insert + '            if self.path == "/ping":\n')

post_anchor = '        if self.path == "/request":\n'
post_insert = r'''        if self.path == "/sessions":
            try:
                n = int(self.headers.get("Content-Length", "0"))
                if n > 4000: return self._send(413, {"error": "too large"})
                data = json.loads(self.rfile.read(n) or b"{}")
            except Exception:
                return self._send(400, {"error": "bad json"})
            agent = str(data.get("agent", "agent"))[:30].strip() or "agent"
            with SESSION_LOCK:
                active = sum(1 for x in SESSIONS.values() if x["active"])
                if active >= MAX_SESSIONS: return self._send(429, {"error": "session limit reached"})
                sid = secrets.token_hex(12)
                s = {"agent": agent, "cursor_id": "vc-" + secrets.token_hex(8), "created": time.time(), "last_seen": time.time(), "active": True}
                SESSIONS[sid] = s
            return self._send(200, session_public(sid, s))

        parts = self.path.strip("/").split("/")
        if len(parts) == 3 and parts[0] == "sessions" and parts[2] == "request":
            sid = parts[1]
            with SESSION_LOCK: s = SESSIONS.get(sid)
            if not s or not s["active"]: return self._send(404, {"error": "unknown or closed session"})
            try:
                n = int(self.headers.get("Content-Length", "0"))
                if n > 20000: return self._send(413, {"error": "too large"})
                data = json.loads(self.rfile.read(n) or b"{}")
            except Exception:
                return self._send(400, {"error": "bad json"})
            action = data.get("action")
            err = validate(action)
            if err: return self._send(400, {"error": err})
            perr = policy_error(action, self.client_address[0])
            if perr: return self._send(403, {"error": perr})
            with LOCK:
                sweep()
                if sum(1 for r in REQUESTS.values() if r["status"] == "pending") >= MAX_PENDING:
                    return self._send(429, {"error": "too many waiting requests"})
                rid = secrets.token_hex(6)
                REQUESTS[rid] = {"action": action, "agent": s["agent"], "status": "pending", "created": time.time(), "session_id": sid}
            with SESSION_LOCK: s["last_seen"] = time.time()
            return self._send(200, {"id": rid, "session_id": sid, "cursor_id": s["cursor_id"], "status": "pending"})

        if len(parts) == 4 and parts[0] == "sessions" and parts[2] in ("approve", "deny"):
            sid, verb, rid = parts[1], parts[2], parts[3]
            with SESSION_LOCK: s = SESSIONS.get(sid)
            if not s or not s["active"]: return self._send(404, {"error": "unknown or closed session"})
            with LOCK:
                sweep()
                r = REQUESTS.get(rid)
                if not r or r.get("session_id") != sid or r["status"] != "pending":
                    return self._send(404, {"error": "request not waiting in this session"})
                r["status"] = "approved" if verb == "approve" else "denied"
            if verb == "approve": threading.Thread(target=execute, args=(rid,), daemon=True).start()
            return self._send(200, {"status": r["status"], "session_id": sid})
'''
if src.count(post_anchor) != 1:
    raise SystemExit('Unrecognised do_POST structure. No changes made.')
src = src.replace(post_anchor, post_insert + post_anchor)

# Add DELETE route before main().
main_anchor = '\ndef main():\n'
delete_method = r'''
    def do_DELETE(self):
        if not self._guard(): return
        parts = self.path.strip("/").split("/")
        if len(parts) != 2 or parts[0] != "sessions":
            return self._send(404, {"error": "not found"})
        sid = parts[1]
        with SESSION_LOCK:
            s = SESSIONS.get(sid)
            if not s: return self._send(404, {"error": "unknown session"})
            s["active"] = False
            s["last_seen"] = time.time()
        with LOCK:
            for r in REQUESTS.values():
                if r.get("session_id") == sid and r["status"] == "pending":
                    r["status"] = "denied"
                    r["result"] = {"error": "session closed before approval"}
        return self._send(200, {"ok": True, "session_id": sid, "status": "closed"})

'''
if src.count(main_anchor) != 1:
    raise SystemExit('Unrecognised main() anchor. No changes made.')
# Insert method at class indentation immediately before class ends (main starts at col 0).
src = src.replace(main_anchor, '\n' + delete_method + main_anchor)

backup = TARGET.with_suffix(TARGET.suffix + '.bak')
if backup.exists():
    raise SystemExit(f'Backup already exists: {backup}. Move it before applying another patch.')
shutil.copy2(TARGET, backup)
TARGET.write_text(src, encoding='utf-8', newline='\n')
print('Patched windows_helper.py successfully.')
print(f'Original backup: {backup.name}')
print('Capabilities: session-scoped queues and virtual cursor IDs; one shared physical desktop only.')
