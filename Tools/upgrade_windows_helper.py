#!/usr/bin/env python3
"""Safely add read-only capability/health endpoints to an existing Vision helper.

Usage: place this file beside windows_helper.py and run:
    python upgrade_windows_helper.py

This does not change approval rules, action execution, keys, or network policy.
It intentionally does not claim to create isolated Windows desktops.
"""
from pathlib import Path
import shutil
import sys

TARGET = Path(__file__).with_name("windows_helper.py")
MARKER = "# VISION_HELPER_DIAGNOSTICS_V1"
ANCHOR = '''        if not self._guard():
            return
        with LOCK:
            sweep()
'''
INSERT = '''        if not self._guard():
            return
        # VISION_HELPER_DIAGNOSTICS_V1
        # Keep these routes outside LOCK: they are read-only and must not
        # acquire nested locks or interfere with the existing request queue.
        if self.path in ("/capabilities", "/v2/capabilities"):
            return self._send(200, {
                "ok": True,
                "name": "vision-helper",
                "protocol": "vision-helper/1",
                "features": ["legacy_computer_actions", "owner_approval", "visionwork_files"],
                "virtual_cursors": False,
                "desktop_sessions": False,
                "limitations": [
                    "one shared physical Windows desktop",
                    "mouse and keyboard operations are not independent cursors",
                    "isolated VM/RDP sessions are not provided by this helper"
                ]
            })
        if self.path in ("/v2/health", "/health"):
            return self._send(200, {
                "ok": True, "name": "vision-helper", "platform": sys.platform
            })
        with LOCK:
            sweep()
'''


def main():
    if not TARGET.is_file():
        raise SystemExit("ERROR: windows_helper.py must be in the same folder as this patcher.")
    source = TARGET.read_text(encoding="utf-8")
    if MARKER in source:
        print("Already upgraded: diagnostics endpoints are present. No changes made.")
        return
    if source.count(ANCHOR) != 1:
        raise SystemExit(
            "ERROR: helper source does not match the expected original structure. "
            "No changes made; keep your original file and send the error for review."
        )
    backup = TARGET.with_name("windows_helper.py.pre_vision_upgrade.bak")
    if backup.exists():
        raise SystemExit(f"ERROR: backup already exists: {backup.name}. No changes made.")
    updated = source.replace(ANCHOR, INSERT, 1)
    # Syntax-check the exact text before touching the original.
    compile(updated, str(TARGET), "exec")
    shutil.copy2(TARGET, backup)
    TARGET.write_text(updated, encoding="utf-8", newline="\n")
    print("SUCCESS: added /capabilities, /v2/capabilities and /v2/health.")
    print(f"Backup: {backup.name}")
    print("Existing /ping, approval queue, action allow-list and helper key are unchanged.")
    print("This exposes diagnostics only; it does not add independent desktop sessions.")


if __name__ == "__main__":
    try:
        main()
    except OSError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        raise SystemExit(1)
