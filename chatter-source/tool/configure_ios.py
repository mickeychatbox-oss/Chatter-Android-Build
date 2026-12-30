#!/usr/bin/env python3
"""Configure the iOS Firebase app and APNs entitlement for Mickey Chatbox."""
from __future__ import annotations

import base64
import os
import plistlib
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUNDLE_ID = "app.chatter.mobile.chatter"
BUILD_FILE_ID = "A10000000000000000000001"
FILE_REF_ID = "A10000000000000000000002"


def main() -> None:
    encoded = os.environ.get("GOOGLE_SERVICE_INFO_PLIST_BASE64", "").strip()
    if not encoded:
        raise SystemExit(
            "GOOGLE_SERVICE_INFO_PLIST_BASE64 is required for iOS push notifications. "
            "Register the iOS app in Firebase and store its GoogleService-Info.plist as a base64 GitHub secret."
        )
    try:
        raw = base64.b64decode(encoded, validate=True)
        config = plistlib.loads(raw)
    except Exception as exc:
        raise SystemExit("GOOGLE_SERVICE_INFO_PLIST_BASE64 is not valid base64-encoded plist data") from exc

    if config.get("BUNDLE_ID") != BUNDLE_ID:
        raise SystemExit(
            f"Firebase iOS plist bundle ID must be {BUNDLE_ID}; found {config.get('BUNDLE_ID')!r}."
        )
    for key in ("API_KEY", "GCM_SENDER_ID", "PROJECT_ID", "GOOGLE_APP_ID"):
        if not config.get(key):
            raise SystemExit(f"Firebase iOS plist is missing required field {key}.")

    runner = ROOT / "ios/Runner"
    runner.mkdir(parents=True, exist_ok=True)
    (runner / "GoogleService-Info.plist").write_bytes(raw)

    # Xcode merges this entitlement with the App Store provisioning profile at signing time.
    entitlements = {"aps-environment": "production"}
    (runner / "Runner.entitlements").write_bytes(
        plistlib.dumps(entitlements, fmt=plistlib.FMT_XML, sort_keys=True)
    )

    project = ROOT / "ios/Runner.xcodeproj/project.pbxproj"
    text = project.read_text(encoding="utf-8")

    if BUILD_FILE_ID not in text:
        build_file = (
            f"\t\t{BUILD_FILE_ID} /* GoogleService-Info.plist in Resources */ = "
            f"{{isa = PBXBuildFile; fileRef = {FILE_REF_ID} /* GoogleService-Info.plist */; }};\n"
        )
        marker = "/* End PBXBuildFile section */"
        if marker not in text:
            raise SystemExit("Could not locate PBXBuildFile section in iOS project.")
        text = text.replace(marker, build_file + marker, 1)

    if FILE_REF_ID not in text:
        file_ref = (
            f"\t\t{FILE_REF_ID} /* GoogleService-Info.plist */ = "
            "{isa = PBXFileReference; lastKnownFileType = text.plist.xml; "
            'path = "GoogleService-Info.plist"; sourceTree = "<group>"; };\n'
        )
        marker = "/* End PBXFileReference section */"
        if marker not in text:
            raise SystemExit("Could not locate PBXFileReference section in iOS project.")
        text = text.replace(marker, file_ref + marker, 1)

    if f"{FILE_REF_ID} /* GoogleService-Info.plist */," not in text:
        runner_group = re.search(
            r"(\/\* Runner \*/ = \{\s*isa = PBXGroup;\s*children = \(\s*)",
            text,
        )
        if not runner_group:
            raise SystemExit("Could not locate the Runner file group in iOS project.")
        text = text[:runner_group.end()] + (
            f"{FILE_REF_ID} /* GoogleService-Info.plist */,\n"
        ) + text[runner_group.end():]

    if f"{BUILD_FILE_ID} /* GoogleService-Info.plist in Resources */," not in text:
        resources = re.search(
            r"(\/\* Begin PBXResourcesBuildPhase section \*/)(.*?)(\/\* End PBXResourcesBuildPhase section \*/)",
            text,
            re.S,
        )
        if not resources:
            raise SystemExit("Could not locate PBXResourcesBuildPhase in iOS project.")
        body = resources.group(2)
        files_list = re.search(r"(files = \(\s*)", body)
        if not files_list:
            raise SystemExit("Could not locate resource files list in iOS project.")
        body = body[:files_list.end()] + (
            f"{BUILD_FILE_ID} /* GoogleService-Info.plist in Resources */,\n"
        ) + body[files_list.end():]
        text = text[:resources.start(2)] + body + text[resources.end(2):]

    if "CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements;" not in text:
        needle = f"PRODUCT_BUNDLE_IDENTIFIER = {BUNDLE_ID};"
        if needle not in text:
            raise SystemExit("Could not locate the expected iOS bundle identifier in Xcode project.")
        text = text.replace(
            needle,
            f"CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements;\n\t\t\t\t{needle}",
        )

    project.write_text(text, encoding="utf-8")

    info = runner / "Info.plist"
    info_data = plistlib.loads(info.read_bytes())
    modes = info_data.setdefault("UIBackgroundModes", [])
    if "remote-notification" not in modes:
        modes.append("remote-notification")
    info.write_bytes(plistlib.dumps(info_data, fmt=plistlib.FMT_XML, sort_keys=False))
    print("Configured Firebase iOS app, APNs entitlement and background remote notifications.")


if __name__ == "__main__":
    main()
