# Mickey Chatbox — Google Play launch checklist

## Preparation verified on 13 December 2026
- [x] Public landing page and latest-APK download link.
- [x] Privacy policy published and linked in app.
- [x] External account deletion page published and linked in app.
- [x] Supabase deletion function v4 deployed; profile-photo cleanup runs before Auth deletion.
- [x] Android configuration enforces target API 36; build #172 passed this step.
- [x] Play icon (512×512 PNG with alpha) and feature graphic (1024×500 RGB) generated in build #172.
- [x] Dart analysis and automated tests passed in build #172.
- [x] Release APK built and published in build #172.
- [x] Latest APK copied into private Chatter repo and device agent reported copying it to Android/Download/Mickey-Chatbox.apk. Installation and real-device behavior are not yet verified.
- [x] Client message enqueue path uses authenticated enqueue_message_envelope RPC; a database-level authenticated-role test passed and was rolled back; real two-account delivery test is still pending.
- [x] Added contact_id index and recorded migration in Supabase.

Build #172: https://github.com/satishsapkota111-stack/Chatter-Android-Build/actions/runs/49074552595

## Still required before Play submission
- [x] Confirm final Google Play app name: Mickey Chatbox. Android launcher label is already configured as Mickey Chatbox.
- [ ] Provide a working public support email and confirm publisher/developer display name.
- [ ] Complete real two-account/device messaging test, including offline queue and reconnect; confirm the old RLS insert error is gone.
- [ ] Test signup, OTP across external email providers, password recovery and change-password.
- [ ] Test in-app and external account deletion with a real account, including profile-photo cleanup.
- [ ] Decide whether to retain the public-read profile-photo bucket or move to private storage with signed URLs.
- [ ] Keep strong password requirements enforced. Supabase's HaveIBeenPwned leaked-password check is a Pro-plan-and-above feature; it is optional and not a reason to upgrade solely for this launch.
- [ ] Complete independent review of custom message-encryption design; do not claim audited E2EE or forward secrecy.
- [ ] Configure Firebase/FCM and test notifications, or disable/omit notification claims for first release.
- [ ] Test direct file transfer across Wi-Fi/mobile networks and NAT; configure TURN if required.
- [ ] Capture at least two genuine screenshots from the tested app.
- [ ] Finalize Data Safety, privacy disclosures, content rating, target audience, ads and app-access declarations.
- [ ] Generate and back up upload keystore; add GitHub Actions secrets: ANDROID_KEYSTORE_BASE64, ANDROID_KEY_ALIAS, ANDROID_KEY_PASSWORD, ANDROID_KEYSTORE_PASSWORD.
- [ ] Build and verify signed AAB, package ID and versionCode; test the Play-delivered AAB on Internal testing.
- [ ] Complete the testing-track requirement shown by Play Console.

**Current status: Not Play-ready.** Build and artwork preparation are complete, but signed AAB, live functional testing, real screenshots, support contact, and several security/privacy checks remain.
