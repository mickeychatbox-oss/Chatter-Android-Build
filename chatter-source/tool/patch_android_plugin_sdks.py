#!/usr/bin/env python3
"""Raise the legacy media_store_plus Android library compile SDK for current AndroidX metadata."""
from __future__ import annotations

import os
import re
from pathlib import Path

cache = Path(os.environ.get("PUB_CACHE", Path.home() / ".pub-cache"))
matches = sorted((cache / "hosted" / "pub.dev").glob("media_store_plus-*/android/build.gradle"))
if not matches:
    raise SystemExit("media_store_plus Android Gradle file was not found after flutter pub get.")

for path in matches:
    text = path.read_text(encoding="utf-8")
    updated, count = re.subn(r"(?m)^(\s*compileSdkVersion\s+)33(\s*)$", r"\g<1>37\2", text)
    if count == 0:
        if re.search(r"(?m)^\s*compileSdkVersion\s+([3-9][4-9]|[4-9][0-9])\s*$", text):
            print(f"media_store_plus already uses a supported compile SDK: {path}")
            continue
        raise SystemExit(f"Unexpected media_store_plus compileSdk declaration; refusing a blind patch: {path}")
    path.write_text(updated, encoding="utf-8")
    print(f"Patched media_store_plus compileSdkVersion 33 -> 37: {path}")
