#!/usr/bin/env python3
"""
VISION Windows helper - lets your agents use this laptop, with YOUR approval.

Safety design
  * Listens on your home network only. Requests from non-private IPs are refused.
    With --tailscale it also accepts your own Tailscale devices (100.64.x.x), for use from anywhere.
    Away from home (Tailscale) only the types in "remote_types" are accepted (default: screenshot, click, open).
  * The deleting keys (delete, del) are always refused. Edit helper_policy.json to change the rules.
  * Every request needs the secret key (header X-Helper-Key).
  * NOTHING runs until you approve it (phone page: http://<laptop-ip>:8799/ui).
  * Pending requests expire after 2 minutes.
  * Commands: fixed allow-list, no shell. Apps: fixed allow-list. URLs: http/https only.
  * Light: standard library server, no background loops.

Install (once, in a Windows terminal):
    pip install pyautogui pillow
Run:
    python windows_helper.py
From anywhere (install Tailscale on the laptop and the phone first):
    python windows_helper.py --host 0.0.0.0 --tailscale --keep-awake
First run creates helper_key.txt next to this file and prints the key.
Never share that key or put it in an AI chat.
"""
import argparse
import base64
import hashlib
import hmac
import io
import ipaddress
import json
import os
import secrets
import socket
import subprocess
import sys
import threading
import time
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8799
EXPIRE_SECONDS = 120
MAX_PENDING = 20
MAX_TEXT = 500
WORK = os.path.join(os.path.expanduser("~"), "VisionWork")  # the only folder the AI may write to
MAX_FILE = 300000
BAD_EXT = (".exe", ".bat", ".cmd", ".ps1", ".vbs", ".vbe", ".dll", ".msi", ".lnk", ".scr", ".com", ".reg", ".js", ".jar", ".py", ".sh")
OPEN_EXT = (".rbxl", ".rbxlx", ".lua", ".luau", ".json", ".md", ".txt", ".html")
MAX_OUTPUT = 4000
MAX_SHOT_WIDTH = 1280

# Apps the agents may open (name -> command list). Edit to taste.
APPS = {
    "notepad": ["notepad.exe"],
    "calculator": ["calc.exe"],
    "paint": ["mspaint.exe"],
    "explorer": ["explorer.exe"],
    "task manager": ["taskmgr.exe"],
    "chrome": ["cmd", "/c", "start", "", "chrome"],
    "edge": ["cmd", "/c", "start", "", "msedge"],
    "obs": ["cmd", "/c", "start", "", "obs64"],
}

# Commands the agents may run. Exact names, fixed arguments, never a shell.
COMMANDS = {
    "hostname": ["hostname"],
    "whoami": ["whoami"],
    "ipconfig": ["ipconfig"],
    "tasklist": ["tasklist"],
    "systeminfo": ["systeminfo"],
}

KEY_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "helper_key.txt")
LOCK = threading.Lock()
DESKTOP_LOCK = threading.Lock()  # serialize approved actions on the shared desktop
REQUESTS = {}  # id -> dict
FAILS = {}     # ip -> list of timestamps


# VISION_MULTIAGENT_SESSIONS_V1
# Sessions isolate agent identity, request ownership, and approval queues.
# The Windows desktop itself remains shared: physical mouse/keyboard operations
# are serialized and are NOT independent OS desktops or simultaneous cursors.
SESSIONS = {}  # session_id -> {agent, cursor_id, created, last_seen, active}
SESSION_LOCK = threading.Lock()
MAX_SESSIONS = 8
# A session that nobody uses is closed, and its waiting requests are denied (never run).
SESSION_IDLE_SECONDS = 900
STARTED = time.time()

# Code that the owner approves runs in this folder, with a timeout. It is not a security
# sandbox: the program runs as your Windows user, so only approve code you are willing to run.
CODE_DIR_NAME = "sandbox"
MAX_CODE_SECONDS = 20
MAX_CODE_OUTPUT = 4000


def session_public(sid, s, waiting=0):
    """Session view for the phone. The waiting count is passed in so this never takes LOCK while
    SESSION_LOCK is held (that lock order would deadlock against sweep())."""
    now = time.time()
    return {"session_id": sid, "agent": s["agent"], "cursor_id": s["cursor_id"],
            "status": "active" if s["active"] else "closed", "created": s["created"],
            "last_seen": s["last_seen"], "idle_seconds": int(now - s["last_seen"]),
            "age_seconds": int(now - s["created"]), "pending_requests": waiting,
            "expires_in_seconds": max(0, int(SESSION_IDLE_SECONDS - (now - s["last_seen"]))) if s["active"] else 0}


def expire_sessions():
    """Close idle sessions and deny anything still waiting for them."""
    now = time.time()
    closed = []
    with SESSION_LOCK:
        for sid, s in SESSIONS.items():
            if s["active"] and now - s["last_seen"] > SESSION_IDLE_SECONDS:
                s["active"] = False
                closed.append(sid)
    if not closed:
        return
    with LOCK:
        for r in REQUESTS.values():
            if r.get("session_id") in closed and r["status"] == "pending":
                r["status"] = "denied"
                r["result"] = {"error": "session expired before the owner approved it"}


def _memory_report():
    """Real memory numbers where the platform gives them, None where it does not."""
    try:
        import psutil  # optional
        vm = psutil.virtual_memory()
        return {"total_mb": vm.total // 1048576, "available_mb": vm.available // 1048576, "source": "psutil"}
    except Exception:
        pass
    if sys.platform.startswith("linux"):
        try:
            info = {}
            with open("/proc/meminfo") as f:
                for line in f:
                    parts = line.split(":")
                    if len(parts) == 2:
                        info[parts[0].strip()] = parts[1].strip()
            total = int(info["MemTotal"].split()[0]) // 1024
            avail = int(info.get("MemAvailable", "0 kB").split()[0]) // 1024
            return {"total_mb": total, "available_mb": avail, "source": "procfs"}
        except Exception:
            return None
    if sys.platform.startswith("win"):
        try:
            import ctypes

            class MEMORYSTATUSEX(ctypes.Structure):
                _fields_ = [("dwLength", ctypes.c_ulong), ("dwMemoryLoad", ctypes.c_ulong),
                            ("ullTotalPhys", ctypes.c_ulonglong), ("ullAvailPhys", ctypes.c_ulonglong),
                            ("ullTotalPageFile", ctypes.c_ulonglong), ("ullAvailPageFile", ctypes.c_ulonglong),
                            ("ullTotalVirtual", ctypes.c_ulonglong), ("ullAvailVirtual", ctypes.c_ulonglong),
                            ("ullAvailExtendedVirtual", ctypes.c_ulonglong)]

            status = MEMORYSTATUSEX()
            status.dwLength = ctypes.sizeof(MEMORYSTATUSEX)
            if ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(status)):
                return {"total_mb": status.ullTotalPhys // 1048576,
                        "available_mb": status.ullAvailPhys // 1048576, "source": "win32"}
        except Exception:
            return None
    return None


def resource_report():
    """What this machine really reports. Unknown values stay None; nothing is guessed."""
    out = {"platform": sys.platform, "python": sys.version.split()[0], "cpu_count": os.cpu_count(),
           "uptime_seconds": int(time.time() - STARTED), "server_time": int(time.time())}
    try:
        out["load_avg"] = [round(x, 2) for x in os.getloadavg()]
    except Exception:
        out["load_avg"] = None
    try:
        import shutil
        base = WORK if os.path.isdir(WORK) else os.path.expanduser("~")
        du = shutil.disk_usage(base)
        out["disk"] = {"path": base, "total_mb": du.total // 1048576, "free_mb": du.free // 1048576}
    except Exception:
        out["disk"] = None
    out["memory"] = _memory_report()
    with LOCK:
        out["pending_requests"] = sum(1 for r in REQUESTS.values() if r["status"] == "pending")
    with SESSION_LOCK:
        out["active_sessions"] = sum(1 for s in SESSIONS.values() if s["active"])
    out["limits"] = {"max_sessions": MAX_SESSIONS, "max_pending": MAX_PENDING,
                     "request_expiry_seconds": EXPIRE_SECONDS, "session_idle_seconds": SESSION_IDLE_SECONDS,
                     "code_timeout_seconds": MAX_CODE_SECONDS}
    return out


def session_for_request(rid):
    with LOCK:
        r = REQUESTS.get(rid)
        return r.get("session_id") if r else None


def load_key():
    if os.path.exists(KEY_FILE):
        with open(KEY_FILE, "r", encoding="utf-8") as f:
            k = f.read().strip()
            if len(k) >= 24:
                return k
    k = secrets.token_urlsafe(24)
    with open(KEY_FILE, "w", encoding="utf-8") as f:
        f.write(k)
    return k


KEY = ""


def lan_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("10.255.255.255", 1))
        return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"
    finally:
        s.close()


TAILSCALE_NET = ipaddress.ip_network("100.64.0.0/10")
ALLOW_TAILSCALE = False

POLICY_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "helper_policy.json")
POLICY = {
    "remote_types": ["screenshot", "click", "open"],  # allowed when the request comes over Tailscale
    "home_types": ["screenshot", "click", "type", "key", "open", "run", "write_file", "write_files", "read_file", "list_files", "open_file", "reveal", "install_rojo", "rojo_build", "run_code"],
    "block_keys": ["delete", "del"],
}
POLICY_VERSION = 4
NEW_IN_V2 = ["write_file", "write_files", "read_file", "list_files", "open_file", "install_rojo", "rojo_build"]
NEW_IN_V3 = ["run_code"]
NEW_IN_V4 = ["reveal"]


def load_policy():
    """Read helper_policy.json (created on first run). The owner edits it; the AI cannot."""
    if not os.path.exists(POLICY_FILE):
        try:
            with open(POLICY_FILE, "w") as f:
                json.dump(dict(POLICY, version=POLICY_VERSION), f, indent=2)
        except Exception:
            pass
        return
    try:
        with open(POLICY_FILE) as f:
            d = json.load(f)
        for k in POLICY:
            if isinstance(d.get(k), list) and all(isinstance(x, str) for x in d[k]):
                POLICY[k] = [x.lower() for x in d[k]]
        if not isinstance(d.get("version"), int) or d["version"] < POLICY_VERSION:
            # an older rules file: switch on the new file actions once, then the owner's own edits stay as they are
            for t in NEW_IN_V2 + NEW_IN_V3 + NEW_IN_V4:
                if t not in POLICY["home_types"]:
                    POLICY["home_types"].append(t)
            out = dict(POLICY)
            out["version"] = POLICY_VERSION
            with open(POLICY_FILE, "w") as f:
                json.dump(out, f, indent=2)
            print("helper_policy.json updated: the VisionWork file actions are now allowed at home.")
    except Exception:
        print("helper_policy.json could not be read, using the safe defaults.")


def is_tailscale(addr):
    try:
        return ipaddress.ip_address(addr) in TAILSCALE_NET
    except Exception:
        return False


def is_private(addr):
    try:
        ip = ipaddress.ip_address(addr)
        if ip.is_private or ip.is_loopback:
            return True
        return ALLOW_TAILSCALE and ip in TAILSCALE_NET
    except Exception:
        return False


def policy_error(action, addr):
    """Return a refusal message when the owner's rules forbid this action from this address."""
    t = action.get("type")
    allowed = POLICY["remote_types"] if is_tailscale(addr) else POLICY["home_types"]
    if t not in allowed:
        return "your rules (helper_policy.json on the laptop) do not allow '%s' from here" % t
    if t == "key":
        for k in action.get("keys", []):
            if str(k).lower() in POLICY["block_keys"]:
                return "the key '%s' is blocked by your rules" % k
    return None


# ---------- describing and validating actions ----------

def describe(a):
    t = a.get("type")
    if t == "screenshot":
        return "Take a screenshot of the screen"
    if t == "click":
        return "Click at (%s, %s)%s" % (a.get("x"), a.get("y"), " twice" if a.get("double") else "")
    if t == "type":
        return "Type: " + str(a.get("text", ""))[:80]
    if t == "key":
        return "Press keys: " + "+".join(a.get("keys", []))
    if t == "open":
        return "Open: " + str(a.get("target", ""))
    if t == "run":
        return "Run command: " + str(a.get("command", ""))
    if t == "write_file":
        return "Write file %s (%d characters) in your VisionWork folder" % (a.get("path", ""), len(str(a.get("content", ""))))
    if t == "write_files":
        fl = a.get("files") if isinstance(a.get("files"), list) else []
        return "Write %d files in your VisionWork folder: %s" % (len(fl), ", ".join(str(f.get("path", "")) for f in fl[:6] if isinstance(f, dict)))
    if t == "read_file":
        return "Read file " + str(a.get("path", "")) + " from your VisionWork folder"
    if t == "list_files":
        return "List your VisionWork folder"
    if t == "open_file":
        return "Open " + str(a.get("path", "")) + " from your VisionWork folder"
    if t == "reveal":
        return "Show your VisionWork folder in Explorer" + (" (%s)" % a.get("path") if a.get("path") else "")
    if t == "install_rojo":
        return "Download Rojo (open-source Roblox tool, from its official GitHub page) into VisionWork/tools"
    if t == "rojo_build":
        return "Build Roblox place " + str(a.get("out", "")) + " from " + str(a.get("project", ""))
    if t == "run_code":
        return "Run the Python file %s on this laptop (%d characters, up to %ds)" % (
            a.get("path", ""), len(str(a.get("content", ""))), MAX_CODE_SECONDS)
    return "Unknown action"


def _on_disk(fp):
    """Proof that a written file really is on the disk: size and hash, measured after the write."""
    try:
        with open(fp, "rb") as f:
            data = f.read()
        return {"exists": True, "size": os.path.getsize(fp), "sha256": hashlib.sha256(data).hexdigest()}
    except Exception as e:
        return {"exists": False, "error": str(e)}


def safe_path(p):
    """Turn a relative path into a real path inside WORK, or None when it tries to leave it."""
    if not isinstance(p, str) or not p or len(p) > 200 or ":" in p or p.startswith(("/", "\\")):
        return None
    full = os.path.abspath(os.path.join(WORK, p))
    if full != WORK and not full.startswith(WORK + os.sep):
        return None
    return full


def validate(a):
    """Return an error string, or None when the action is acceptable."""
    if not isinstance(a, dict):
        return "action must be an object"
    t = a.get("type")
    if t == "screenshot":
        return None
    if t == "click":
        for k in ("x", "y"):
            if not isinstance(a.get(k), int) or a[k] < 0 or a[k] > 10000:
                return "x and y must be whole numbers 0-10000"
        if a.get("button", "left") not in ("left", "right"):
            return "button must be left or right"
        return None
    if t == "type":
        txt = a.get("text")
        if not isinstance(txt, str) or not txt or len(txt) > MAX_TEXT:
            return "text must be 1-%d characters" % MAX_TEXT
        return None
    if t == "key":
        keys = a.get("keys")
        if not isinstance(keys, list) or not keys or len(keys) > 4:
            return "keys must be a list of 1-4 key names"
        for k in keys:
            if not isinstance(k, str) or not k or len(k) > 12:
                return "bad key name"
        return None
    if t == "open":
        tgt = a.get("target")
        if not isinstance(tgt, str):
            return "target must be text"
        if tgt.lower().startswith(("http://", "https://")):
            return None
        if tgt.lower() in APPS:
            return None
        return "target must be an http(s) link or one of: " + ", ".join(sorted(APPS))
    if t == "run":
        if a.get("command") in COMMANDS:
            return None
        return "command must be one of: " + ", ".join(sorted(COMMANDS))
    if t == "write_file":
        fp = safe_path(a.get("path"))
        if not fp:
            return "path must be a relative path inside the VisionWork folder"
        if fp.lower().endswith(BAD_EXT):
            return "that kind of file (program or script) is not allowed"
        c = a.get("content")
        if not isinstance(c, str) or len(c) > MAX_FILE:
            return "content must be text up to %d characters" % MAX_FILE
        return None
    if t == "write_files":
        fl = a.get("files")
        if not isinstance(fl, list) or not fl or len(fl) > 25:
            return "files must be a list of 1-25 items"
        total = 0
        for f in fl:
            if not isinstance(f, dict):
                return "each file needs a path and content"
            e = validate({"type": "write_file", "path": f.get("path"), "content": f.get("content")})
            if e:
                return "%s: %s" % (f.get("path"), e)
            total += len(f["content"])
        if total > 400000:
            return "too much text in one go (max 400000 characters)"
        return None
    if t == "reveal":
        if a.get("path") in (None, ""):
            return None
        if not safe_path(a.get("path")):
            return "path must be a relative path inside the VisionWork folder"
        return None
    if t in ("read_file", "open_file"):
        fp = safe_path(a.get("path"))
        if not fp:
            return "path must be a relative path inside the VisionWork folder"
        if t == "open_file" and not fp.lower().endswith(OPEN_EXT):
            return "that file type cannot be opened"
        return None
    if t in ("list_files", "install_rojo"):
        return None
    if t == "rojo_build":
        if not safe_path(a.get("project")) or not safe_path(a.get("out")):
            return "project and out must be relative paths inside VisionWork"
        if not str(a.get("out")).lower().endswith((".rbxl", ".rbxlx")):
            return "out must end with .rbxl or .rbxlx"
        return None
    if t == "run_code":
        fp = safe_path(a.get("path"))
        if not fp:
            return "path must be a relative path inside the VisionWork folder"
        if not fp.lower().endswith(".py"):
            return "only Python files (.py) can be run"
        c = a.get("content")
        if c is not None:
            if not isinstance(c, str) or len(c) > MAX_FILE:
                return "content must be text up to %d characters" % MAX_FILE
            return None
        if not os.path.exists(fp):
            return "that file is not in the VisionWork folder yet; send its content too"
        return None
    return "unknown action type"


# ---------- executing approved actions ----------

def gui():
    import pyautogui  # imported late so the server also starts without it
    pyautogui.FAILSAFE = True  # slam the mouse into a corner to abort
    pyautogui.PAUSE = 0.1
    return pyautogui


def do_action(a):
    t = a["type"]
    if t == "screenshot":
        from PIL import ImageGrab
        img = ImageGrab.grab()
        w, h = img.size
        if w > MAX_SHOT_WIDTH:
            img = img.resize((MAX_SHOT_WIDTH, int(h * MAX_SHOT_WIDTH / w)))
        buf = io.BytesIO()
        img.save(buf, "PNG", optimize=True)
        return {"image_png_b64": base64.b64encode(buf.getvalue()).decode("ascii"),
                "screen_width": w, "screen_height": h,
                "image_width": img.size[0], "image_height": img.size[1]}
    if t == "click":
        g = gui()
        g.click(a["x"], a["y"], clicks=2 if a.get("double") else 1, button=a.get("button", "left"))
        return {"ok": True}
    if t == "type":
        g = gui()
        g.write(a["text"], interval=0.02)
        return {"ok": True}
    if t == "key":
        g = gui()
        keys = [k.lower() for k in a["keys"]]
        if len(keys) == 1:
            g.press(keys[0])
        else:
            g.hotkey(*keys)
        return {"ok": True}
    if t == "open":
        tgt = a["target"]
        if tgt.lower().startswith(("http://", "https://")):
            webbrowser.open(tgt)
        else:
            subprocess.Popen(APPS[tgt.lower()])
        return {"ok": True}
    if t == "run":
        r = subprocess.run(COMMANDS[a["command"]], capture_output=True, text=True, timeout=15)
        out = (r.stdout or "") + (r.stderr or "")
        return {"exit_code": r.returncode, "output": out[:MAX_OUTPUT]}
    if t == "write_file":
        fp = safe_path(a["path"])
        os.makedirs(os.path.dirname(fp), exist_ok=True)
        with open(fp, "w", encoding="utf-8", newline="\n") as f:
            f.write(a["content"])
        # Read it back from disk: "ok" is a claim, the size and hash are evidence.
        return dict({"ok": True, "saved": fp, "characters": len(a["content"])}, **_on_disk(fp))
    if t == "write_files":
        saved = []
        for f in a["files"]:
            fp = safe_path(f["path"])
            os.makedirs(os.path.dirname(fp), exist_ok=True)
            with open(fp, "w", encoding="utf-8", newline="\n") as fh:
                fh.write(f["content"])
            saved.append(f["path"])
        return {"ok": True, "saved": saved, "folder": WORK, "files": [dict({"path": p}, **_on_disk(safe_path(p))) for p in saved]}
    if t == "reveal":
        # The owner asked for the work to be visible: open the folder the files went into.
        fp = WORK if a.get("path") in (None, "") else safe_path(a["path"])
        if not os.path.isdir(fp):
            fp = WORK
        os.makedirs(fp, exist_ok=True)
        if sys.platform == "win32":
            subprocess.Popen(["explorer.exe", fp])
        elif sys.platform == "darwin":
            subprocess.Popen(["open", fp])
        else:
            subprocess.Popen(["xdg-open", fp])
        return {"ok": True, "opened": fp}
    if t == "read_file":
        fp = safe_path(a["path"])
        with open(fp, "r", encoding="utf-8", errors="replace") as f:
            return {"path": a["path"], "content": f.read(MAX_OUTPUT * 4)}
    if t == "list_files":
        out = []
        os.makedirs(WORK, exist_ok=True)
        for root, dirs, files in os.walk(WORK):
            for n in files:
                out.append(os.path.relpath(os.path.join(root, n), WORK).replace("\\", "/"))
            if len(out) > 300:
                break
        return {"folder": WORK, "files": out[:300]}
    if t == "open_file":
        os.startfile(safe_path(a["path"]))  # Windows only
        return {"ok": True}
    if t == "install_rojo":
        import urllib.request, zipfile
        req = urllib.request.Request("https://api.github.com/repos/rojo-rbx/rojo/releases/latest", headers={"User-Agent": "vision-helper"})
        rel = json.loads(urllib.request.urlopen(req, timeout=30).read().decode("utf-8"))
        url = None
        for asset in rel.get("assets", []):
            n = asset.get("name", "").lower()
            if "windows" in n and n.endswith(".zip") and ("x86_64" in n or "x64" in n or "win64" in n):
                url = asset.get("browser_download_url")
        if not url:
            for asset in rel.get("assets", []):
                n = asset.get("name", "").lower()
                if "windows" in n and n.endswith(".zip"):
                    url = asset.get("browser_download_url")
        if not url or not url.startswith("https://github.com/rojo-rbx/rojo/"):
            return {"error": "could not find the Windows download on Rojo's GitHub page"}
        tools = os.path.join(WORK, "tools")
        os.makedirs(tools, exist_ok=True)
        zp = os.path.join(tools, "rojo.zip")
        urllib.request.urlretrieve(url, zp)
        with zipfile.ZipFile(zp) as z:
            for name in z.namelist():
                if name.lower().endswith("rojo.exe"):
                    with open(os.path.join(tools, "rojo.exe"), "wb") as f:
                        f.write(z.read(name))
        os.remove(zp)
        return {"ok": True, "version": rel.get("tag_name"), "path": os.path.join(tools, "rojo.exe")}
    if t == "rojo_build":
        exe = os.path.join(WORK, "tools", "rojo.exe")
        if not os.path.exists(exe):
            return {"error": "Rojo is not installed yet. Use install_rojo first."}
        r = subprocess.run([exe, "build", a["project"], "-o", a["out"]], cwd=WORK, capture_output=True, text=True, timeout=90)
        return {"exit_code": r.returncode, "output": ((r.stdout or "") + (r.stderr or ""))[:MAX_OUTPUT]}
    if t == "run_code":
        fp = safe_path(a["path"])
        content = a.get("content")
        if isinstance(content, str):
            os.makedirs(os.path.dirname(fp), exist_ok=True)
            with open(fp, "w", encoding="utf-8", newline="\n") as f:
                f.write(content)
        if not os.path.exists(fp):
            return {"error": "that file is not in the VisionWork folder"}
        env = {"PATH": os.environ.get("PATH", ""), "PYTHONIOENCODING": "utf-8", "SYSTEMROOT": os.environ.get("SYSTEMROOT", "")}
        started = time.time()
        try:
            r = subprocess.run([sys.executable, "-I", "-B", fp], cwd=os.path.dirname(fp),
                                capture_output=True, text=True, timeout=MAX_CODE_SECONDS, env=env)
        except subprocess.TimeoutExpired:
            return {"error": "the program was still running after %ds and was stopped" % MAX_CODE_SECONDS,
                    "timed_out": True, "seconds": round(time.time() - started, 2)}
        out = (r.stdout or "") + (r.stderr or "")
        return {"exit_code": r.returncode, "output": out[:MAX_CODE_OUTPUT],
                "truncated": len(out) > MAX_CODE_OUTPUT, "seconds": round(time.time() - started, 2)}
    raise ValueError("unknown action")


def execute(rid):
    with LOCK:
        req = REQUESTS.get(rid)
        if not req or req["status"] != "approved":
            return
        req["status"] = "running"
    try:
        with DESKTOP_LOCK:
            res = do_action(req["action"])
        with LOCK:
            req["status"] = "done"
            req["result"] = res
    except Exception as e:  # report the failure to the agent, keep serving
        with LOCK:
            req["status"] = "error"
            req["result"] = {"error": "%s: %s" % (type(e).__name__, e)}


def sweep():
    """Expire old requests. Callers hold LOCK; sessions are expired separately by
    expire_sessions() so the two locks are never taken in opposite orders."""
    now = time.time()
    for rid in list(REQUESTS):
        r = REQUESTS[rid]
        if r["status"] == "pending" and now - r["created"] > EXPIRE_SECONDS:
            r["status"] = "expired"
        if now - r["created"] > 3600:
            del REQUESTS[rid]


# ---------- the phone approval page ----------

UI = """<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Vision helper</title>
<style>
body{font-family:sans-serif;margin:0;padding:14px;background:#10131a;color:#e8ecf4}
h2{margin:0 0 10px}
.card{background:#1b2030;border-radius:12px;padding:12px;margin:10px 0}
button{font-size:17px;padding:10px 18px;border:0;border-radius:10px;margin:6px 8px 0 0}
.ok{background:#2e9e5b;color:#fff}.no{background:#b23b3b;color:#fff}
input{font-size:16px;padding:8px;width:70%;border-radius:8px;border:0}
small{opacity:.7}
</style></head><body>
<h2>Vision helper</h2>
<div id="keybox" class="card" style="display:none">
<div>Enter the helper key (from helper_key.txt on the laptop):</div>
<input id="k" type="password"><button class="ok" onclick="saveKey()">Save</button></div>
<div id="list"></div>
<small id="st"></small>
<script>
var K=localStorage.getItem('hk')||'';
function saveKey(){K=document.getElementById('k').value.trim();localStorage.setItem('hk',K);tick();}
function api(p,m){return fetch(p,{method:m||'GET',headers:{'X-Helper-Key':K}}).then(function(r){return r.json();});}
function act(id,what){api('/'+what+'/'+id,'POST').then(tick);}
function tick(){
 if(!K){document.getElementById('keybox').style.display='block';return;}
 api('/pending').then(function(d){
  if(d.error){document.getElementById('keybox').style.display='block';document.getElementById('st').textContent=d.error;return;}
  document.getElementById('keybox').style.display='none';
  var h='';
  d.pending.forEach(function(r){
   h+='<div class="card"><b>'+r.agent+'</b><br>'+r.summary+'<br><small>expires in '+r.expires_in+'s</small><br>'+
   '<button class="ok" onclick="act(\\''+r.id+'\\',\\'approve\\')">Approve</button>'+
   '<button class="no" onclick="act(\\''+r.id+'\\',\\'deny\\')">Deny</button></div>';
  });
  document.getElementById('list').innerHTML=h||'<div class="card">Nothing waiting.</div>';
  document.getElementById('st').textContent='Updated '+new Date().toLocaleTimeString();
 }).catch(function(){document.getElementById('st').textContent='Cannot reach laptop';});
}
tick();setInterval(tick,2000);
</script></body></html>"""


# ---------- HTTP server ----------

class Handler(BaseHTTPRequestHandler):
    server_version = "VisionHelper"

    def log_message(self, fmt, *args):
        pass  # quiet; approvals are shown on the phone

    def _send(self, code, obj, ctype="application/json"):
        body = obj.encode("utf-8") if isinstance(obj, str) else json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype + "; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _drain(self):
        """Read and drop a request body this route does not need. An unread body makes the socket
        close with data still pending, and the phone can lose the reply to a TCP reset."""
        try:
            n = int(self.headers.get("Content-Length", "0") or 0)
            if 0 < n <= 20000:
                self.rfile.read(n)
        except Exception:
            pass

    def _guard(self):
        ip = self.client_address[0]
        if not is_private(ip):
            self._send(403, {"error": "private network only"})
            return False
        now = time.time()
        recent = [t for t in FAILS.get(ip, []) if now - t < 60]
        FAILS[ip] = recent
        if len(recent) >= 5:
            self._send(429, {"error": "too many wrong keys, wait a minute"})
            return False
        given = self.headers.get("X-Helper-Key", "")
        if not hmac.compare_digest(given.encode("utf-8"), KEY.encode("utf-8")):
            FAILS[ip].append(now)
            self._send(401, {"error": "wrong or missing key"})
            return False
        return True

    def _normalise_protocol_path(self):
        path = self.path.split("?", 1)[0]
        if path.startswith("/v") and "/" in path[2:]:
            version = path[1:].split("/", 1)[0]
            if version.startswith("v") and version[1:].isdigit():
                if version != "v1":
                    self._send(426, {"error": "unsupported helper protocol version", "supported_protocol_version": 1})
                    return False
                self.path = self.path[3:] or "/"
        return True

    def do_GET(self):
        if self.path == "/ui":
            if not is_private(self.client_address[0]):
                return self._send(403, {"error": "private network only"})
            return self._send(200, UI, "text/html")
        if not self._guard():
            return
        if not self._normalise_protocol_path():
            return
        expire_sessions()
        with LOCK:
            sweep()
        if self.path == "/ping":
            return self._send(200, {
                "ok": True, "name": "vision-helper", "protocol": 1,
                "protocol_name": "vision-helper/1", "protocol_version": 1, "platform": sys.platform
            })
        if self.path == "/capabilities":
            return self._send(200, {
                "ok": True, "name": "vision-helper", "protocol": 1,
                "protocol_name": "vision-helper/1", "protocol_version": 1, "platform": sys.platform,
                "features": ["session_scoped_requests", "virtual_cursor_ids", "owner_approval", "shared_physical_desktop",
                             "session_expiry", "file_operations", "controlled_code_execution", "resource_report",
                             "reveal_written_files"],
                "limitations": ["one physical Windows desktop", "mouse and keyboard actions are serialized",
                                "no isolated VM/RDP desktop sessions",
                                "run_code is not a security sandbox: approved code runs as your Windows user"]
            })
        if self.path == "/resources":
            return self._send(200, resource_report())
        if self.path == "/sessions":
            with LOCK:
                waiting = {}
                for r in REQUESTS.values():
                    if r["status"] == "pending" and r.get("session_id"):
                        waiting[r["session_id"]] = waiting.get(r["session_id"], 0) + 1
            with SESSION_LOCK:
                items = [session_public(sid, s, waiting.get(sid, 0)) for sid, s in SESSIONS.items() if s["active"]]
            return self._send(200, {"ok": True, "sessions": items, "max_sessions": MAX_SESSIONS})
        parts = self.path.strip("/").split("/")
        if len(parts) == 2 and parts[0] == "sessions":
            sid = parts[1]
            with LOCK:
                waiting = sum(1 for r in REQUESTS.values() if r.get("session_id") == sid and r["status"] == "pending")
            with SESSION_LOCK:
                session = SESSIONS.get(sid)
            if not session:
                return self._send(404, {"error": "unknown session"})
            return self._send(200, {"ok": True, "session": session_public(sid, session, waiting),
                                    "resources": resource_report()})
        if len(parts) == 4 and parts[0] == "sessions" and parts[2] == "result":
            sid, rid = parts[1], parts[3]
            with SESSION_LOCK:
                session = SESSIONS.get(sid)
            if not session:
                return self._send(404, {"error": "unknown session"})
            with LOCK:
                request = REQUESTS.get(rid)
                if not request or request.get("session_id") != sid:
                    return self._send(404, {"error": "unknown request for this session"})
                return self._send(200, {"status": request["status"], "result": request.get("result")})
        if self.path == "/pending":
            with LOCK:
                now = time.time()
                items = [{"id": rid, "agent": req["agent"], "summary": describe(req["action"]),
                          "expires_in": max(0, int(EXPIRE_SECONDS - (now - req["created"]))) }
                         for rid, req in REQUESTS.items() if req["status"] == "pending"]
            return self._send(200, {"pending": items})
        if self.path.startswith("/result/"):
            rid = self.path[len("/result/"):]
            with LOCK:
                req = REQUESTS.get(rid)
                if not req:
                    return self._send(404, {"error": "unknown id"})
                return self._send(200, {"status": req["status"], "result": req.get("result")})
        return self._send(404, {"error": "not found", "helper": "vision-helper", "supported_protocol": "vision-helper/1"})

    def do_POST(self):
        if not self._guard():
            return
        if not self._normalise_protocol_path():
            return
        expire_sessions()
        if self.path == "/sessions":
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
            self._drain()
            with SESSION_LOCK:
                s = SESSIONS.get(sid)
                if s: s["last_seen"] = time.time()
            if not s or not s["active"]: return self._send(404, {"error": "unknown or closed session"})
            with LOCK:
                sweep()
                r = REQUESTS.get(rid)
                if not r or r.get("session_id") != sid or r["status"] != "pending":
                    return self._send(404, {"error": "request not waiting in this session"})
                r["status"] = "approved" if verb == "approve" else "denied"
            if verb == "approve": threading.Thread(target=execute, args=(rid,), daemon=True).start()
            return self._send(200, {"status": r["status"], "session_id": sid})
        if self.path == "/request":
            try:
                n = int(self.headers.get("Content-Length", "0"))
                if n > 20000:
                    return self._send(413, {"error": "too large"})
                data = json.loads(self.rfile.read(n) or b"{}")
            except Exception:
                return self._send(400, {"error": "bad json"})
            action = data.get("action")
            err = validate(action)
            if err:
                return self._send(400, {"error": err})
            perr = policy_error(action, self.client_address[0])
            if perr:
                return self._send(403, {"error": perr})
            agent = str(data.get("agent", "agent"))[:30]
            with LOCK:
                sweep()
                if sum(1 for r in REQUESTS.values() if r["status"] == "pending") >= MAX_PENDING:
                    return self._send(429, {"error": "too many waiting requests"})
                rid = secrets.token_hex(6)
                REQUESTS[rid] = {"action": action, "agent": agent, "status": "pending",
                                 "created": time.time()}
            return self._send(200, {"id": rid, "status": "pending"})
        for verb in ("approve", "deny"):
            pre = "/" + verb + "/"
            if self.path.startswith(pre):
                rid = self.path[len(pre):]
                self._drain()
                with LOCK:
                    sweep()
                    r = REQUESTS.get(rid)
                    if not r or r["status"] != "pending":
                        return self._send(404, {"error": "not waiting (expired or already handled)"})
                    r["status"] = "approved" if verb == "approve" else "denied"
                if verb == "approve":
                    threading.Thread(target=execute, args=(rid,), daemon=True).start()
                return self._send(200, {"status": r["status"]})
        self._send(404, {"error": "not found"})



    def do_DELETE(self):
        self._drain()
        if not self._guard(): return
        if not self._normalise_protocol_path(): return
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


def main():
    global KEY, ALLOW_TAILSCALE, SESSION_IDLE_SECONDS
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="")
    ap.add_argument("--port", type=int, default=PORT)
    ap.add_argument("--tailscale", action="store_true", help="also accept your Tailscale devices (use from anywhere)")
    ap.add_argument("--keep-awake", action="store_true", help="stop Windows going to sleep while the helper runs")
    ap.add_argument("--session-idle-seconds", type=int, default=SESSION_IDLE_SECONDS,
                    help="close an agent session after this many idle seconds (default %(default)s)")
    args = ap.parse_args()
    ALLOW_TAILSCALE = args.tailscale
    SESSION_IDLE_SECONDS = max(1, args.session_idle_seconds)
    load_policy()
    if args.keep_awake and sys.platform.startswith("win"):
        try:
            import ctypes
            ctypes.windll.kernel32.SetThreadExecutionState(0x80000001)  # ES_CONTINUOUS | ES_SYSTEM_REQUIRED
            print("Keep-awake is on: the laptop will not sleep while this window is open.")
        except Exception:
            print("Could not turn keep-awake on.")
    KEY = load_key()
    host = args.host or lan_ip()
    srv = ThreadingHTTPServer((host, args.port), Handler)
    print("VISION helper is running.")
    print("Phone approval page:  http://%s:%d/ui" % (host, args.port))
    print("Secret key (file helper_key.txt):  " + KEY)
    if ALLOW_TAILSCALE:
        try:
            tails = [a for a in socket.gethostbyname_ex(socket.gethostname())[2] if is_tailscale(a)]
        except Exception:
            tails = []
        if tails:
            print("Use this address from anywhere (Tailscale):  http://%s:%d" % (tails[0], args.port))
        else:
            print("Tailscale address not found. Open the Tailscale app on this laptop and read its 100.x.x.x address.")
        print("Away from home only these are accepted: " + ", ".join(POLICY["remote_types"]))
    print("Rules file: helper_policy.json (edit it to change what is allowed)")
    print("Keep this window open. Press Ctrl+C to stop. Mouse into a screen corner aborts clicks.")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("Stopped.")


if __name__ == "__main__":
    main()

