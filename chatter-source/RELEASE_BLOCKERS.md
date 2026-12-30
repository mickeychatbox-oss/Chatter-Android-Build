# Release blockers and verification still required

The cross-platform source repair is being validated for Android, iOS native, and the iPhone/iPad browser client. A successful CI build is not a substitute for store signing or real-device QA.

## External Supabase project settings

The connected Supabase database tools do not expose hosted Auth settings. In the Supabase Dashboard for project `visodbhjpxwhmwufyspx`:

1. Set the production Site URL to `https://mickeychatbox-oss.github.io/Chatter-Android-Build/`.
2. Add `https://mickeychatbox-oss.github.io/Chatter-Android-Build/**` to allowed Auth redirect URLs.
3. Enable leaked-password protection.

These hosted settings have not been changed or verified.

## TURN relay credentials

The app requests short-lived ICE credentials from the authenticated `turn-credentials` Edge Function and falls back to STUN when relay credentials are unavailable. Configure and verify Cloudflare TURN secrets in Supabase Edge Function secrets before claiming reliable calling or file transfer across restrictive networks.

## Cryptographic protocol review

Direct messages still use a static X25519/HKDF-derived conversation key with first-use peer-key pinning. This is not a reviewed Double Ratchet protocol and does not provide forward secrecy. Do not advertise independently audited or production-grade end-to-end encryption. A protocol replacement and independent cryptographic review remain necessary.

## Database migration history

See `PRODUCTION_MIGRATION_DRIFT.md`. The live database contains historical migration records absent from the source tree, and earlier source migration timestamps differ. A full authoritative schema/migration reconciliation and clean staging bootstrap are required before production source promotion.

## iOS Firebase and push-notification setup

The native iOS build now requires the Firebase iOS app configuration as the GitHub Actions secret `GOOGLE_SERVICE_INFO_PLIST_BASE64`. Register bundle ID `app.chatter.mobile.chatter` in the same Firebase project, base64-encode its `GoogleService-Info.plist`, and add it as that repository secret. Upload an APNs authentication key to Firebase Cloud Messaging and enable Push Notifications for the Apple App ID. Without these steps, iOS push delivery cannot work; the workflow intentionally fails instead of silently shipping an iOS build without notifications.

## iOS distribution signing

The workflow now compiles an unsigned native iOS release app on macOS and uploads the .app artifact. Publishing an installable IPA or TestFlight build still requires the Apple Developer Team, signing certificate, provisioning profile, and App Store Connect setup. These credentials are not available to this workflow.

## Runtime verification

Static analysis, automated tests, and CI builds do not replace physical-device QA. Test at least two real Android devices and two iOS devices/accounts for:
- Direct messages, offline queue, duplicate delivery and block enforcement.
- Group membership changes, key rotation and historical-message decryption.
- Call creation, activation, leave/end-for-all and reconnection.
- Attachment upload/download, deletion and large-file memory behaviour.
- Notifications enabled/disabled and sound enabled/disabled.
- Calls and direct transfers behind restrictive NAT with TURN configured.

The current cloud attachment upload encrypts in 64 KiB chunks and uploads a temporary ciphertext file. The Storage download API still returns the encrypted object as a byte buffer, bounded by the configured 100 MB object limit rather than fully streamed.

## Maintainability

The largest application files remain oversized, especially `lib/chatter_shell.dart` and `lib/web_chatter_app.dart`. Feature extraction and broader service-level tests remain future engineering work; they should be separate, testable changes.
