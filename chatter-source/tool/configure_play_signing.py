#!/usr/bin/env python3
"""Configure ephemeral Android upload-key signing from GitHub Actions secrets."""
from __future__ import annotations
import base64
import os
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "android" / "app"

def required(name: str) -> str:
    value = os.environ.get(name, "")
    if not value:
        raise SystemExit(f"Missing required GitHub Actions secret: {name}")
    return value

def main() -> None:
    encoded = required("ANDROID_KEYSTORE_BASE64")
    required("ANDROID_KEY_ALIAS")
    required("ANDROID_KEY_PASSWORD")
    required("ANDROID_KEYSTORE_PASSWORD")
    try:
        raw = base64.b64decode(encoded, validate=True)
    except Exception as exc:
        raise SystemExit("ANDROID_KEYSTORE_BASE64 is not valid base64") from exc
    if len(raw) < 1024:
        raise SystemExit("Upload keystore looks unexpectedly small; refusing to sign.")
    APP.mkdir(parents=True, exist_ok=True)
    keystore_path = APP / "upload-keystore.jks"
    keystore_path.write_bytes(raw)
    os.chmod(keystore_path, 0o600)
    kotlin, groovy = APP / "build.gradle.kts", APP / "build.gradle"
    if kotlin.exists():
        path = kotlin
        text = path.read_text(encoding="utf-8")
        block = '''
    signingConfigs {
        create("release") {
            keyAlias = System.getenv("ANDROID_KEY_ALIAS")
            keyPassword = System.getenv("ANDROID_KEY_PASSWORD")
            storeFile = file("upload-keystore.jks")
            storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
        }
    }
'''
        if 'create("release")' not in text:
            if "    buildTypes {" not in text: raise SystemExit("Could not locate buildTypes block.")
            text = text.replace("    buildTypes {", block + "    buildTypes {", 1)
        text, count = re.subn(r'signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)', 'signingConfig = signingConfigs.getByName("release")', text, count=1)
    elif groovy.exists():
        path = groovy
        text = path.read_text(encoding="utf-8")
        block = '''
    signingConfigs {
        release {
            keyAlias System.getenv("ANDROID_KEY_ALIAS")
            keyPassword System.getenv("ANDROID_KEY_PASSWORD")
            storeFile file("upload-keystore.jks")
            storePassword System.getenv("ANDROID_KEYSTORE_PASSWORD")
        }
    }
'''
        if "signingConfigs {" not in text:
            if "    buildTypes {" not in text: raise SystemExit("Could not locate buildTypes block.")
            text = text.replace("    buildTypes {", block + "    buildTypes {", 1)
        text, count = re.subn(r"signingConfig\s+signingConfigs\.debug", "signingConfig signingConfigs.release", text, count=1)
    else:
        raise SystemExit("Android app Gradle file was not found.")
    if count != 1: raise SystemExit("Could not replace debug signing with release upload signing.")
    path.write_text(text, encoding="utf-8")
    print("Play upload signing configured for this ephemeral CI job; keystore is not committed.")

if __name__ == "__main__":
    main()
