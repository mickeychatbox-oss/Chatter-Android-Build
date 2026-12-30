# Mickey Chatbox — Apple App Store release preparation

**Status: preparation in progress; not submitted to Apple.**

## App identity

- Product name: Mickey Chatbox
- Proposed iOS bundle identifier: `app.chatter.mobile.chatter` (confirm this exact identifier in the Apple Developer account before creating the App ID).
- Proposed primary category: Social Networking (confirm against the actual feature set and Apple's category definitions).
- Distribution: iPhone and iPad, App Store; use TestFlight for pre-release testing.
- Current CI output: unsigned `Runner.app` only. It is not an installable, signed IPA and cannot be uploaded to App Store Connect as-is.

## Work already verified

- [x] Native iOS release compilation succeeds on GitHub Actions.
- [x] Firebase iOS configuration is supplied to CI through the `GOOGLE_SERVICE_INFO_PLIST_BASE64` secret.
- [x] iOS permission usage descriptions are added for camera, microphone, photo library and photo-library saving.
- [x] Shared Dart analysis, automated tests and iPhone/iPad web build pass in CI.
- [x] Public privacy policy, terms, support and account-deletion pages exist.
- [ ] Native iOS physical-device QA and signed distribution build.

## Apple account and signing — required

- [ ] Enrol the publisher in the Apple Developer Program (individual or organization; choose the correct legal seller identity).
- [ ] Confirm the legal seller/developer display name and account-holder details.
- [ ] Register the explicit App ID `app.chatter.mobile.chatter` in Certificates, Identifiers & Profiles.
- [ ] Enable Push Notifications for the App ID if push is part of the submitted release.
- [ ] Create an Apple Distribution certificate and App Store provisioning profile.
- [ ] Store signing material securely in GitHub Actions secrets (for example, distribution certificate/P12, certificate password, provisioning profile, and App Store Connect API key). Never commit private keys, certificates with passwords, or profiles to source control.
- [ ] Add a dedicated signed IPA/App Store Connect workflow. Keep iOS and Android jobs independent so one platform's failure never blocks the other.
- [ ] Verify the signed archive's bundle ID, version, build number, entitlements, embedded provisioning profile and signature.
- [ ] Upload the first signed build to App Store Connect and confirm processing completes.

## App Store Connect listing

- [ ] Create the app record using the exact bundle ID and SKU.
- [ ] Confirm the public app name and subtitle availability.
- [ ] Write final description, keywords, promotional text and support URL.
- [ ] Supply a working private support contact email and publisher identity; the current support page explicitly says a dedicated email is still pending.
- [ ] Supply a public privacy-policy URL: https://mickeychatbox-oss.github.io/Chatter-Android-Build/privacy.html
- [ ] Supply the account-deletion URL: https://mickeychatbox-oss.github.io/Chatter-Android-Build/delete-account.html
- [ ] Prepare genuine screenshots from the release candidate on supported iPhone and iPad display sizes. Do not use mockups that imply unavailable features.
- [ ] Prepare an app icon in the required App Store asset format and verify it is present in the signed archive.
- [ ] Complete age rating, content-rights, export-compliance/encryption, availability, pricing and review-contact sections.
- [ ] Provide App Review with working test credentials and clear steps to reach messaging, contacts, calls and account deletion. Keep the test account available during review.
- [ ] Add App Store privacy details (privacy nutrition labels) based on the actual shipped binary, SDK inventory, network traffic and provider settings. Do not copy Android Data Safety answers without validating Apple's categories.
- [ ] Confirm whether any third-party SDK or feature triggers Apple's tracking/ATT requirements. Do not request tracking permission unless tracking actually occurs.
- [ ] If third-party social login is added later, re-evaluate Apple's Sign in with Apple requirement. Current email-based authentication alone does not by itself require Sign in with Apple.

## Native iOS privacy and permission review

The current public privacy policy contains a detailed section for the iPhone/iPad **browser edition**, but it does not yet adequately document a native iOS app. Before submission:

- [ ] Rewrite the iOS-specific privacy disclosures to describe native iOS local storage, Keychain use, notification tokens, camera/microphone/photo access, logs and any background behavior accurately.
- [ ] Verify every permission prompt is shown only when the user invokes the related feature and explains its purpose.
- [ ] Verify account creation, email verification, sign-in, password recovery and account deletion on a real iPhone.
- [ ] Confirm the in-app account deletion path is discoverable and permanently deletes the account, not merely disables it.
- [ ] Inventory all SDKs and data flows, including Supabase, Firebase Messaging, WebRTC and translation/language libraries. Confirm what data each processes and for what purpose.
- [ ] Verify the profile-photo bucket's public-read behavior is clearly disclosed or change it to private storage before release.
- [ ] Review the custom encryption design independently. Do not claim audited, industry-standard or forward-secret end-to-end encryption: the current static X25519/HKDF design is not a reviewed ratcheting protocol.
- [ ] Confirm the encryption export-compliance answers with Apple's current App Store Connect questions and, if needed, obtain specialist advice.

## TestFlight and release QA

- [ ] Install the signed TestFlight build on at least two real iPhones/iPads using separate accounts.
- [ ] Test account lifecycle: signup, OTP, recovery, sign-out, account deletion and reinstall.
- [ ] Test one-to-one messages, delivery status, offline queue, reconnect, duplicate prevention and blocking.
- [ ] Test groups, membership changes, key rotation and historical-message decryption.
- [ ] Test voice/video calls, interruption recovery, audio route changes, camera/microphone permissions and calls over Wi-Fi and cellular.
- [ ] Test attachments, photo selection, file transfer, save/export, large files and memory pressure.
- [ ] Test push notifications when app is foregrounded, backgrounded and terminated; verify APNs/FCM delivery and notification privacy.
- [ ] Test dark mode, dynamic text, VoiceOver, iPad layouts, orientation, low connectivity and app lifecycle interruptions.
- [ ] Check crash logs, performance, battery use and server-side error logs.
- [ ] Record test results and fix all crashes, data-loss issues, broken account deletion and privacy/security blockers before review.

## Proposed listing copy — draft only

**Name:** Mickey Chatbox

**Subtitle:** Private messaging and calls

**Description:**
Mickey Chatbox brings conversations and contact management together. Create an account, connect with people using a shareable account ID, and chat across supported devices.

The app is in early release preparation. Availability and reliability of messaging, group conversations, file transfers, voice/video calls and notifications must be confirmed on the final iOS release candidate before these features are advertised.

**Support URL:** https://mickeychatbox-oss.github.io/Chatter-Android-Build/support.html

**Privacy URL:** https://mickeychatbox-oss.github.io/Chatter-Android-Build/privacy.html

Do not submit this copy until feature claims are checked against the exact TestFlight build.

## Current external dependencies / owner actions

The publisher must complete Apple Developer Program enrolment and provide Apple signing/App Store Connect credentials through GitHub's secure Actions secrets. Those account enrolment, legal identity, payment and agreement steps cannot be completed by source-code changes. No signing secrets should be sent in chat or committed to GitHub.

## Release gate

**Do not submit to App Review** until signing, native privacy disclosures, real-device QA, working support contact, App Store metadata, reviewer access, privacy labels and account-deletion verification are complete.
