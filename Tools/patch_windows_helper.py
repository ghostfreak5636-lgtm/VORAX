#!/usr/bin/env python3
"""Deprecated safety stub for the old route-insertion patcher.

The version of windows_helper.py distributed with Vision is the canonical
implementation. Do not run text insertion patches against an older helper:
they can move routes into a lock or bypass authentication. Install and review
the canonical helper as a whole, then run windows_helper_protocol_tests.py.
"""
from pathlib import Path

TARGET = Path(__file__).with_name("windows_helper.py")


def main():
    if not TARGET.is_file():
        raise SystemExit("No windows_helper.py found beside this file.")
    source = TARGET.read_text(encoding="utf-8")
    if "VISION_MULTIAGENT_SESSIONS_V1" in source:
        print("Canonical helper detected. No changes made.")
        return
    raise SystemExit(
        "Refusing to patch an older helper. No changes made. "
        "Replace it with the reviewed Tools/windows_helper.py and run "
        "Tools/windows_helper_protocol_tests.py."
    )


if __name__ == "__main__":
    main()
