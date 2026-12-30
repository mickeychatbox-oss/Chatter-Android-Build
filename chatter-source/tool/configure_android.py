#!/usr/bin/env python3
"""Apply Chatter's Android identity and optional Firebase Messaging setup."""
from __future__ import annotations

import base64
import json
import os
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP_ID = "app.chatter.mobile.chatter"


def write(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


def configure_google_services() -> None:
    encoded = os.environ.get("GOOGLE_SERVICES_JSON_BASE64")
    target = ROOT / "android/app/google-services.json"
    if encoded:
        try:
            raw = base64.b64decode(encoded, validate=True)
            config = json.loads(raw)
        except Exception as exc:
            raise SystemExit("GOOGLE_SERVICES_JSON_BASE64 is not valid base64 JSON") from exc
        packages = {
            item.get("client_info", {}).get("android_client_info", {}).get("package_name")
            for item in config.get("client", [])
        }
        if APP_ID not in packages:
            raise SystemExit(f"Firebase config does not contain Android package {APP_ID}")
        write(target, raw.decode("utf-8"))
    if target.exists():
        config = json.loads(target.read_text(encoding="utf-8"))
        packages = {
            item.get("client_info", {}).get("android_client_info", {}).get("package_name")
            for item in config.get("client", [])
        }
        if APP_ID not in packages:
            raise SystemExit(f"android/app/google-services.json must contain package {APP_ID}")
    if os.environ.get("REQUIRE_FIREBASE_MESSAGING") == "1" and not target.exists():
        raise SystemExit(
            "Firebase Messaging is required for this Android release. "
            "Configure GOOGLE_SERVICES_JSON_BASE64 in the build repository."
        )


def add_plugin_to_settings(path: Path, kotlin: bool) -> None:
    text = path.read_text(encoding="utf-8")
    if "com.google.gms.google-services" in text:
        return
    block = re.search(r"plugins\s*\{", text)
    if not block:
        raise SystemExit(f"Cannot locate plugins block in {path}")
    insert = block.end()
    declaration = (
        '\n    id("com.google.gms.google-services") version "4.4.4" apply false'
        if kotlin else
        "\n    id 'com.google.gms.google-services' version '4.4.4' apply false"
    )
    write(path, text[:insert] + declaration + text[insert:])


def apply_google_plugin(path: Path, kotlin: bool) -> None:
    text = path.read_text(encoding="utf-8")
    id_match = re.search(r"""applicationId\s*=?\s*["']([^"']+)["']""", text)
    if not id_match or id_match.group(1) != APP_ID:
        raise SystemExit(
            f"Android applicationId must remain {APP_ID}; refusing to alter package identity."
        )
    if "com.google.gms.google-services" not in text:
        snippet = (
            '\nif (file("google-services.json").exists()) {\n'
            '    apply(plugin = "com.google.gms.google-services")\n}\n'
            if kotlin else
            "\nif (file('google-services.json').exists()) {\n"
            "    apply plugin: 'com.google.gms.google-services'\n}\n"
        )
        text += snippet
    if kotlin:
        text = re.sub(r"compileSdk\s*=\s*flutter\.compileSdkVersion", "compileSdk = 37", text)
        # Flutter templates may express minSdk as flutter.minSdkVersion or maxOf(...).
        # Pin the complete assignment so the generated manifest cannot drift to API 24.
        text, min_sdk_count = re.subn(r"(?m)^(\s*minSdk\s*=).*$", r"\1 24", text)
        if min_sdk_count != 1:
            raise SystemExit("Could not pin exactly one Kotlin minSdk assignment to API 24.")

        text = re.sub(r"targetSdk\s*=\s*flutter\.targetSdkVersion", "targetSdk = 36", text)
        if not re.search(r"targetSdk\s*=\s*36", text):
            raise SystemExit("Android target SDK was not set to API 36.")
    else:
        text = re.sub(r"compileSdkVersion\s+flutter\.compileSdkVersion", "compileSdkVersion 37", text)
        text = re.sub(r"compileSdk\s*=\s*flutter\.compileSdkVersion", "compileSdk = 37", text)
        text, kotlin_min_sdk_count = re.subn(r"(?m)^(\s*minSdk\s*=).*$", r"\1 24", text)
        text, groovy_min_sdk_count = re.subn(r"(?m)^(\s*minSdkVersion\s+).*$", r"\g<1>24", text)
        if kotlin_min_sdk_count + groovy_min_sdk_count != 1:
            raise SystemExit("Could not pin exactly one Groovy/Kotlin minSdk assignment to API 24.")
        text = re.sub(r"targetSdkVersion\s+flutter\.targetSdkVersion", "targetSdkVersion 36", text)
        text = re.sub(r"targetSdk\s*=\s*flutter\.targetSdkVersion", "targetSdk = 36", text)
        if not re.search(r"(targetSdkVersion\s+36|targetSdk\s*=\s*36)", text):
            raise SystemExit("Android target SDK was not set to API 36.")
    write(path, text)


def enable_core_library_desugaring(path: Path, kotlin: bool) -> None:
    """Enable the Java APIs required by flutter_local_notifications."""
    text = path.read_text(encoding="utf-8")
    if kotlin:
        if "isCoreLibraryDesugaringEnabled = true" not in text:
            pattern = r"(?m)^(\s*)compileOptions\s*\{"
            match = re.search(pattern, text)
            if not match:
                raise SystemExit("Could not locate Kotlin compileOptions for core library desugaring.")
            insert_at = match.end()
            text = text[:insert_at] + "\n" + match.group(1) + "    isCoreLibraryDesugaringEnabled = true" + text[insert_at:]
        dependency = 'coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")'
        if dependency not in text:
            match = re.search(r"(?m)^\s*dependencies\s*\{", text)
            if match:
                indent = re.match(r"\s*", match.group(0)).group(0)
                text = text[:match.end()] + "\n" + indent + "    " + dependency + text[match.end():]
            else:
                text += "\ndependencies {\n    " + dependency + "\n}\n"
    else:
        if "coreLibraryDesugaringEnabled true" not in text:
            pattern = r"(?m)^(\s*)compileOptions\s*\{"
            match = re.search(pattern, text)
            if not match:
                raise SystemExit("Could not locate Groovy compileOptions for core library desugaring.")
            insert_at = match.end()
            text = text[:insert_at] + "\n" + match.group(1) + "    coreLibraryDesugaringEnabled true" + text[insert_at:]
        dependency = "coreLibraryDesugaring 'com.android.tools:desugar_jdk_libs:2.1.4'"
        if dependency not in text:
            match = re.search(r"(?m)^\s*dependencies\s*\{", text)
            if match:
                indent = re.match(r"\s*", match.group(0)).group(0)
                text = text[:match.end()] + "\n" + indent + "    " + dependency + text[match.end():]
            else:
                text += "\ndependencies {\n    " + dependency + "\n}\n"
    path.write_text(text, encoding="utf-8")


def configure_manifest(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    permission_lines = [
        '    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />',
        '    <uses-permission android:name="android.permission.USE_FULL_SCREEN_INTENT" />',
        '    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />',
        '    <uses-permission android:name="android.permission.WAKE_LOCK" />',
        '    <uses-permission android:name="android.permission.CAMERA" />',
        '    <uses-permission android:name="android.permission.RECORD_AUDIO" />',
        '    <uses-permission android:name="android.permission.READ_MEDIA_IMAGES" />',
        '    <uses-permission android:name="android.permission.READ_MEDIA_VIDEO" />',
        '    <uses-permission android:name="android.permission.READ_MEDIA_AUDIO" />',
        '    <uses-permission android:name="android.permission.READ_MEDIA_VISUAL_USER_SELECTED" />',
        '    <uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32" />',
    ]
    for permission_line in permission_lines:
        permission_name = re.search(r'android:name="([^"]+)"', permission_line).group(1)
        if permission_name not in text:
            text = text.replace("<application", permission_line + "\n    <application", 1)
    if 'android:allowBackup=' in text:
        text = re.sub(r'android:allowBackup="[^"]*"', 'android:allowBackup="false"', text, count=1)
    else:
        text = text.replace("<application", '<application\n        android:allowBackup="false"', 1)
    if 'android:label=' in text:
        text = re.sub(r'android:label="[^"]*"', 'android:label="Mickey Chatbox"', text, count=1)
    else:
        text = text.replace("<application", '<application android:label="Mickey Chatbox"', 1)
    # flutter_callkit_incoming requires a dedicated task for native incoming-call UI.
    if 'android:name=".MainActivity"' in text or 'android:name="app.chatter.mobile.chatter.MainActivity"' in text:
        activity_pattern = r'(<activity\b(?=[^>]*android:name="(?:\.MainActivity|app\.chatter\.mobile\.chatter\.MainActivity)")[^>]*)(>)'
        match = re.search(activity_pattern, text, flags=re.DOTALL)
        if not match:
            raise SystemExit("Could not locate the generated MainActivity declaration for CallKit.")
        activity = match.group(1)
        if "android:launchMode=" in activity:
            activity = re.sub(r'android:launchMode="[^"]*"', 'android:launchMode="singleInstance"', activity, count=1)
        else:
            activity += ' android:launchMode="singleInstance"'
        text = text[:match.start(1)] + activity + text[match.end(1):]
    if "com.google.firebase.messaging.default_notification_channel_id" not in text:
        metadata = (
            '        <meta-data\n'
            '            android:name="com.google.firebase.messaging.default_notification_channel_id"\n'
            '            android:value="messages" />\n'
        )
        text = text.replace("</application>", metadata + "    </application>", 1)
    write(path, text)


def configure_main_activity(path: Path) -> None:
    content = """package app.chatter.mobile.chatter

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                "messages",
                "Messages",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "New message alerts"
            }
            val silentChannel = NotificationChannel(
                "messages_silent",
                "Silent messages",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "New message alerts without sound"
                setSound(null, null)
                enableVibration(false)
            }
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.createNotificationChannel(channel)
            manager.createNotificationChannel(silentChannel)
        }
        super.onCreate(savedInstanceState)
    }
}
"""
    if path.exists():
        existing = path.read_text(encoding="utf-8")
        if "NotificationChannel" in existing and '"messages"' in existing:
            return
        # Flutter's freshly generated default activity is safe to upgrade.
        # Any customized/unrecognized native activity remains protected.
        normalized = re.sub(r"\s+", " ", existing).strip()
        default_activity = (
            "package app.chatter.mobile.chatter "
            "import io.flutter.embedding.android.FlutterActivity "
            "class MainActivity : FlutterActivity()"
        )
        if normalized != default_activity:
            raise SystemExit(
                f"Unexpected existing MainActivity; refusing to overwrite {path}"
            )
    write(path, content)


def configure_release_signing(android: Path) -> None:
    """Configure the persistent release key and overwrite Flutter's placeholder release config."""
    encoded = os.environ.get("ANDROID_KEYSTORE_BASE64", "")
    store_password = os.environ.get("ANDROID_KEYSTORE_PASSWORD", "")
    key_alias = os.environ.get("ANDROID_KEY_ALIAS", "")
    key_password = os.environ.get("ANDROID_KEY_PASSWORD", "")
    if not all((encoded, store_password, key_alias, key_password)):
        raise SystemExit(
            "Android release signing secrets are missing. Configure "
            "ANDROID_KEYSTORE_BASE64, ANDROID_KEYSTORE_PASSWORD, "
            "ANDROID_KEY_ALIAS and ANDROID_KEY_PASSWORD in the build repository."
        )
    try:
        keystore = base64.b64decode(encoded, validate=True)
    except Exception as exc:
        raise SystemExit("ANDROID_KEYSTORE_BASE64 is not valid base64.") from exc
    if not keystore:
        raise SystemExit("The Android upload keystore is empty.")

    key_file = android / "app/upload-keystore.jks"
    key_file.write_bytes(keystore)

    app_gradle_kts = android / "app/build.gradle.kts"
    app_gradle = android / "app/build.gradle"
    if app_gradle_kts.exists():
        path = app_gradle_kts
        text = path.read_text(encoding="utf-8")
        signing_block = '''
    signingConfigs {
        create("release") {
            storeFile = file("upload-keystore.jks")
            storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
            keyAlias = System.getenv("ANDROID_KEY_ALIAS")
            keyPassword = System.getenv("ANDROID_KEY_PASSWORD")
        }
    }
'''
        pattern = r'(?s)^[ \t]*signingConfigs\s*\{\s*create\("release"\)\s*\{.*?^[ \t]*\}\s*\}'
        if re.search(pattern, text, re.MULTILINE):
            text = re.sub(pattern, signing_block.rstrip(), text, count=1, flags=re.MULTILINE)
        elif re.search(r'(?m)^\s*signingConfigs\s*\{', text):
            raise SystemExit("Unrecognized Kotlin signingConfigs block; refusing an unsafe signing edit.")
        else:
            text = re.sub(r"(?m)^\s*buildTypes\s*\{", signing_block + "    buildTypes {", text, count=1)
        text, count = re.subn(
            r'signingConfig\s*=\s*signingConfigs\.(?:getByName\("debug"\)|debug)',
            'signingConfig = signingConfigs.getByName("release")',
            text,
        )
        if count == 0 and 'signingConfig = signingConfigs.getByName("release")' not in text:
            text, count = re.subn(
                r'(?m)(buildTypes\s*\{\s*release\s*\{)',
                r'\1\n            signingConfig = signingConfigs.getByName("release")',
                text, count=1,
            )
        if 'signingConfig = signingConfigs.getByName("release")' not in text:
            raise SystemExit("Could not bind Kotlin release build type to the persistent signing config.")
    elif app_gradle.exists():
        path = app_gradle
        text = path.read_text(encoding="utf-8")
        signing_block = """
    signingConfigs {
        release {
            storeFile file('upload-keystore.jks')
            storePassword System.getenv('ANDROID_KEYSTORE_PASSWORD')
            keyAlias System.getenv('ANDROID_KEY_ALIAS')
            keyPassword System.getenv('ANDROID_KEY_PASSWORD')
        }
    }
"""
        pattern = r"(?s)^[ \t]*signingConfigs\s*\{\s*release\s*\{.*?^[ \t]*\}\s*\}"
        if re.search(pattern, text, re.MULTILINE):
            text = re.sub(pattern, signing_block.rstrip(), text, count=1, flags=re.MULTILINE)
        elif re.search(r"(?m)^\s*signingConfigs\s*\{", text):
            raise SystemExit("Unrecognized Groovy signingConfigs block; refusing an unsafe signing edit.")
        else:
            text = re.sub(r"(?m)^\s*buildTypes\s*\{", signing_block + "    buildTypes {", text, count=1)
        text, count = re.subn(
            r"signingConfig\s+signingConfigs\.(?:debug|release)",
            "signingConfig signingConfigs.release",
            text,
        )
        if count == 0 and "signingConfig signingConfigs.release" not in text:
            text, count = re.subn(
                r"(?m)(buildTypes\s*\{\s*release\s*\{)",
                r"\1\n            signingConfig signingConfigs.release",
                text, count=1,
            )
        if "signingConfig signingConfigs.release" not in text:
            raise SystemExit("Could not bind Groovy release build type to the persistent signing config.")
    else:
        raise SystemExit("Android app Gradle file not found for release signing.")

    path.write_text(text, encoding="utf-8")
    print("Persistent Android release signing config explicitly populated.")

def main() -> None:
    android = ROOT / "android"
    if not android.is_dir():
        raise SystemExit("Android scaffold is missing. Run flutter create --platforms=android first.")
    configure_google_services()
    if os.environ.get('ANDROID_SKIP_RELEASE_SIGNING') == '1':
        print('Validation mode: persistent release signing is configured only in the public release workflow.')
    else:
        configure_release_signing(android)

    settings_kts = android / "settings.gradle.kts"
    settings_groovy = android / "settings.gradle"
    if settings_kts.exists():
        add_plugin_to_settings(settings_kts, True)
    elif settings_groovy.exists():
        add_plugin_to_settings(settings_groovy, False)
    else:
        raise SystemExit("Flutter Android settings.gradle file not found.")

    app_kts = android / "app/build.gradle.kts"
    app_groovy = android / "app/build.gradle"
    if app_kts.exists():
        apply_google_plugin(app_kts, True)
        enable_core_library_desugaring(app_kts, True)
    elif app_groovy.exists():
        apply_google_plugin(app_groovy, False)
        enable_core_library_desugaring(app_groovy, False)
    else:
        raise SystemExit("Android app Gradle file not found.")

    manifest = android / "app/src/main/AndroidManifest.xml"
    if not manifest.exists():
        raise SystemExit("AndroidManifest.xml not found.")
    configure_manifest(manifest)

    kotlin = android / "app/src/main/kotlin/app/chatter/mobile/chatter/MainActivity.kt"
    configure_main_activity(kotlin)
    print("Android identity and notification channel configured.")
    if (android / "app/google-services.json").exists():
        print("Firebase Android configuration found; Google Services plugin enabled.")
    else:
        print("Firebase config not present; app builds without push activation.")


if __name__ == "__main__":
    main()
