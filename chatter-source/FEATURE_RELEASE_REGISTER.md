# Mickey Chatbox — Feature and Release Register

**Audit date:** 2026-12-16 (group-management integration and database deployment)  
**Source of truth:** private repository `mickeychatbox-oss/Chatter`, branch `main`  
**Release/build repository:** public `mickeychatbox-oss/Chatter-Android-Build`  
**Latest audited private main before this register update:** `be66620da35e1b574088647a7f1a90c5019bd6c1`

This register is the release checklist. A feature is never marked complete merely because code exists on a branch. Track four separate gates: **Source** (implemented in source), **Integration** (merged to private main), **Build** (included in a successful public-repo build), and **Device** (verified in real usage on supported devices). Unknown means not verified; it must not be treated as complete.

## Release-blocking defects and reliability

| Feature / defect | Source | Integration | Build | Device / evidence |
|---|---|---|---|---|
| Secure direct-message encryption and key exchange | Present in `lib/message_crypto.dart` | Main | Previous build only; not this revision | **Failing in user's current app:** secure messaging remains connecting |
| Secure chat connection lifecycle and retry | Present, but connection can fail during asynchronous startup | Main; corrective work in PR below | Pending | Must test cold start, reconnect, timeout, key unavailable and retry |
| Attachment send waits for secure session | Implemented in `lib/chatter_shell.dart` | Merged via PR #25 | Public-runner build in progress | Must test immediately after opening chat, after reconnect, and with multiple files; this patch alone does not verify the full secure messaging lifecycle |
| Offline encrypted message queue | Present in `lib/offline_delivery_service.dart` and `lib/live_chat_session.dart` | Main | Previous build only; not this revision | Must verify recipient offline, reconnect, durable local save, retry and acknowledgement |
| Text send duplicate prevention / draft preservation | Implemented | Merged via PR #23 (`77d8458`) | Web deployment #90 succeeded; Android release build #67 is running | Device tests still required |
| Sent / delivered / read receipts | Implemented in live chat and receipt migration | Main | Previous build only; not this revision | User previously observed receipts stuck; two-account/two-device test required |
| Encrypted cloud attachments | Present in `lib/cloud_attachment_service.dart` | Main | Previous build only; not this revision | Current screenshot shows send failure; re-test upload, download, decrypt, retry |
| Direct device-to-device file transfer | Present in `lib/direct_file_transfer.dart` | Main | Previous build only; not this revision | Test same-network and mobile-network cases; do not assume offline P2P works |
| Offline attachment delivery / retry | Cloud and local components exist; complete retry lifecycle not verified | Partial | Pending | Must remain queued and retry without duplicate bubbles |
| Message delivery to offline recipients | Server envelope queue and push integration exist | Main | Previous build only; not this revision | Must verify recipient does not need app open, and receives after reconnect |
| Notifications and background delivery | Push functions and call push integration exist | Main | Previous build only; not this revision | Verify terminated/background app on physical Android devices |

## Calling

| Feature | Source | Integration | Build | Device / evidence |
|---|---|---|---|---|
| Audio/video calling | Present | Main | Previous build only; not this revision | Real-device calls pending |
| Incoming/background calls | Android integration and push function present | Main | Previous build only; not this revision | Verify locked screen, background and terminated app |
| Microphone mute / unmute | Present in `lib/mickey_call_screen.dart` | Main | Previous build only; not this revision | Device test pending |
| Mute remote caller audio | Present | Main | Previous build only; not this revision | Device test pending |
| Speaker / earpiece toggle | Present | Main | Previous build only; not this revision | Device test pending |
| Consent-based call recording | Present; Android-only control in current UI | Main | Previous build only; not this revision | Verify consent from every participant, both audio tracks, stop/share, and no recording without consent |
| Group audio/video calls | Group call foundation present | Main | Previous build only; not this revision | Multi-device test pending |
| Cloudflare TURN | Explicitly deferred by user | Excluded | Excluded | Do not add or make payment setup a release dependency |

## Groups and social messaging

| Feature | Source | Integration | Build | Device / evidence |
|---|---|---|---|---|
| Group chat foundation and encrypted group messages | Present | Main | Previous build only; not this revision | Multi-member test pending |
| Group member list, roles and admin controls | Implemented in PR #24 | Merged to main (`7875da6`) | Web deployment #90 succeeded; Android release build #67 is running | Device test pending |
| Group rename, nicknames, add/remove members, leave group | Implemented in PR #24 | Merged to main (`7875da6`) | Web deployment #90 succeeded; Android release build #67 is running | Owner/admin/regular-member authorization tested in rollback transaction; device test pending |
| Group ownership transfer | Implemented in PR #24 | Merged to main | Web deployment #90 succeeded; Android release build #67 is running | Transfer and former-owner leave tested transactionally; device test pending |
| Shared group attachments / shared files | Implemented in PR #24 | Merged to main | Web deployment #90 succeeded; Android release build #67 is running | Storage path/RLS reviewed; end-to-end device test pending |
| Group reactions and pinned messages | Implemented in PR #24 | Merged to main | Web deployment #90 succeeded; Android release build #67 is running | Sender reaction and receipt RLS smoke-tested; realtime/device test pending |
| Message reactions | Present in source | Main | Previous build only; not this revision | Two-account test pending |
| Message search | Present in source | Main | Previous build only; not this revision | Verify search semantics and privacy |
| Reply / forwarding | Reply exists; forwarding must be separately verified | Partial / audit required | Pending | Verify forwarding retains correct encryption and recipient scope |
| Disappearing messages | Expiry metadata and cleanup paths present | Main | Previous build only; not this revision | Verify sender/recipient expiry and offline expiry |
| QR contact discovery | Previously requested; source and end-to-end behavior require verification | Audit required | Pending | Do not mark complete without scan/add tests |
| Media folders / Mickey folders | Previously requested; implementation and UX require verification | Audit required | Pending | Verify save, browse, download, share and storage permissions |

## Account, security and platform

| Feature | Source | Integration | Build | Device / evidence |
|---|---|---|---|---|
| Change-password show/hide controls | Present in `lib/chatter_shell.dart` | Main | Previous build only; not this revision | Verify all three fields on Android |
| Password reset show/hide controls | Present in `lib/auth_gate.dart` | Main | Previous build only; not this revision | Verify reset and confirmation fields |
| Password field typing/visibility defect | Visibility controls exist; original reported regression still requires device test | Main | Pending | Confirm keyboard input remains visible and toggles do not reset text |
| Database authorization / push replay hardening | Five security migrations reconciled into source; push Edge Function already in main/deployed | Integrated; production migration history reconciled | Live database confirmed; group RPCs moved behind private-schema SECURITY DEFINER functions with public invoker wrappers | Public SECURITY DEFINER warnings reduced to zero by moving privileged RPC implementations into the unexposed private schema behind public SECURITY INVOKER wrappers. Three RLS-no-policy INFO findings remain for profiles, push_dispatches and user_contacts (no direct client access is intended); leaked-password protection is still disabled; the Supabase project is on the Free tier, while Supabase documents this Auth control as Pro-and-above. It cannot be enabled through SQL migrations. |
| Account deletion and privacy controls | Source and Edge Function exist | Main | Previous build only; not this revision | Verify deletion and storage cleanup |
| On-device message translation | Separate translation branch / PR #2 | Not merged into current main | Pending | Reconcile stale branch; test supported platforms and offline behavior |
| iPhone/iPad browser app | Web app source and public Pages workflow exist | Main | Prior Pages deployment exists | Verify current web build after source integration |
| Android APK | Public workflow exists | Build process established | Latest known APK predates this audit's pending changes | Install and test new APK before release sign-off |
| Signed Google Play AAB / iOS IPA | Release work remains outstanding | Not complete | Not complete | Store signing and distribution verification required |

## Open integration work

- **PR #23 — duplicate-send prevention:** https://github.com/mickeychatbox-oss/Chatter/pull/23. Merged to private main as `77d8458ca1ee420cbeb41108265ca8a1ffa26919`.
- **PR #24 — group management and shared attachments:** https://github.com/mickeychatbox-oss/Chatter/pull/24. Merged to private main as `7875da656882104d808b22988be9af97e9b1c6b0`. Five group feature migrations plus two RPC-hardening migrations applied and verified in Supabase; five earlier security migrations reconciled into source history. Group RPCs moved to private schema behind invoker wrappers.
- **PR #25 — secure-session attachment readiness and feature register:** merged to private main as `bb3f5c57981dfab0634948421dd0a4c178e69004`. Public-runner analysis/build and physical-device regression tests remain required.
- **Translation:** branch/PR #2 remains unmerged and stale relative to main; selectively port/rebase after file-by-file review.
- **Security hardening:** Five PR #8 migrations were already present in production and are now reconciled into source history. The deployed `send-message-push` function is present in main. Public SECURITY DEFINER warnings are now zero; the only remaining Auth warning is leaked-password protection, which requires a Pro plan and an Auth Dashboard setting change.
- **TURN:** explicitly excluded.

## Mandatory release test matrix

A release candidate cannot be called ready until the following pass:

1. Two separate accounts on two physical devices: text send, receive, delivery receipt and read receipt.
2. Recipient offline / app backgrounded / app terminated: sender queues encrypted message; recipient receives after reconnect without opening the sender's chat.
3. Cold app start: secure identity initialization, key publication, chat subscription and send readiness; no indefinite “connecting” state.
4. Network interruption during send: retry without duplicate message, preserve draft on failure, do not clear text typed after send began.
5. Attachments: image, video and document; send immediately after opening chat; multiple attachments; interrupted upload; retry; recipient offline; download/decrypt; no duplicate bubbles.
6. Call: incoming call while foreground, background, locked and terminated; mute, remote-audio mute, speaker/earpiece, camera, end call.
7. Recording: Android only; all participants explicitly consent; decline prevents recording; start/stop and saved tracks verified.
8. Groups: add/remove member, admin/owner permissions, ownership transfer, nickname, shared files, reactions, pins, leave group; verify removed members lose access.
9. Account: password change and reset visibility toggles, keyboard entry, validation, session behavior.
10. Regression: QR contacts, search, reactions, replies/forwarding, disappearing messages, media folders, backups, permissions, web app and existing chat history.

## Build and repository rules

- All app source, tests, migrations and this register stay in private `Chatter`.
- Build Android APK and iPhone/iPad web app independently on **public** `Chatter-Android-Build` GitHub runners, using the exact validated private source SHA.
- Do not depend on private repository runners.
- Archive the verified APK privately; keep only website/release assets/workflows in the public repository.
- Do not start release builds from an unreviewed or unvalidated feature branch.
- Update this register in every feature integration/release change. Keep source, integration, build and device statuses separate.


## Cross-platform shell unification — active work (2026-12-16)

| Migration slice | Source | Integration | Build | Device / evidence |
|---|---|---|---|---|
| Shared authentication, terms acceptance and account gate | Implemented in `lib/main_web.dart` using the native `AuthGate` | Draft PR #26; not merged | Parity validation run [#49932012385](https://github.com/mickeychatbox-oss/Chatter-Android-Build/actions/runs/49932012385) passed all stages: Android analysis/tests/debug APK compilation and web analysis/tests/release compilation | Browser runtime and real-device validation pending |
| Shared `ChatStore` contract | Extracted to `lib/chat_store.dart` | Draft PR #26; not merged | Included in successful web analysis, tests and release build run #49932012385 | Browser persistence/reload test pending |
| Browser encrypted store adapter | Implemented in `lib/web_chat_store_adapter.dart`, backed by existing `WebChatStore` encryption | Draft PR #26; not merged | Included in successful web compile and test run #2 | IndexedDB persistence, key-loss behavior and quota handling need browser tests |
| Shared `ChatterShell` entry point | Browser entry now routes through the same `ChatterShell` used by Android | Draft PR #26; not merged | Web analysis, tests and release compilation passed in run #49932012385 | Runtime workflows and feature-by-feature parity are not yet verified |
| Native iOS compile validation | Public macOS runner scaffolds iOS when needed, resolves pods, runs analysis/tests and builds unsigned iOS release app | Draft PR #26; not merged | Run [#49932815411](https://github.com/mickeychatbox-oss/Chatter-Android-Build/actions/runs/49932815411) pending | Unsigned compile only; no signed IPA, simulator runtime or physical iPhone test |
| Browser encrypted attachment vault, byte upload, local persistence, image/video preview, download/export, encrypted forwarding and failed-send retry | Implemented in `lib/web_attachment_vault.dart`, `lib/cloud_attachment_service.dart` and `lib/chatter_shell.dart` | Draft PR #26; not merged | Run [#49932012385](https://github.com/mickeychatbox-oss/Chatter-Android-Build/actions/runs/49932012385) passed web analysis/tests/release build and Android analysis/tests/debug APK compilation | 100 MB limits now enforced for browser cloud/P2P transfers and encrypted vault writes; browser runtime, browser-to-browser P2P transfer, incoming cloud attachment decryption and two-account tests still pending |
| Browser incoming calls, recording, camera/QR, permissions and notifications | In-browser foreground incoming-call accept/decline dialog and opt-in browser Notification API for incoming calls, messages and attachments added. Consent-based browser recording now captures separate microphone and participant audio tracks. iOS/iPadOS browser recording uses the shared web MediaRecorder path and needs Safari runtime tests; native iOS recording and service-worker/background push notifications remain outstanding | Draft PR #26; not merged | Run [#49932815411](https://github.com/mickeychatbox-oss/Chatter-Android-Build/actions/runs/49932815411): browser analysis/tests/release build passed with notification support; Android analysis/tests/debug APK compilation passed; unsigned iOS build queued. Browser recording is included in run [#49933817383](https://github.com/mickeychatbox-oss/Chatter-Android-Build/actions/runs/49933817383), which also uploads the debug APK for device testing if compilation succeeds | Two-browser incoming/outgoing calls, recording alternative, QR camera, site permission and background notification tests |


| Browser permission settings, profile-photo selection and foreground notifications | Browser path uses browser-managed site permissions, file picker, and explicit opt-in to show message/attachment notifications when the tab is hidden; native permission_handler calls are skipped on web | Draft PR #26; not merged | Browser/Android analysis and tests passed in run #49932012385; browser release build passed; Android APK compile still running. New notification changes await run #49932815411 | Browser permission prompts and profile-photo upload require runtime verification |
| Browser call controls and incoming calls | Shared WebRTC call screen plus browser foreground incoming-call accept/decline dialog; native CallKit remains Android/iOS-only | Draft PR #26; not merged | Validation run #49932815411 is in progress | Two-browser call, microphone/camera permission prompts, reconnect, and incoming-call tests pending; call recording is available on Android and in supported browsers; native iOS recording remains outstanding; iPhone/iPad browser recording uses the web path |

**Current status:** this is an initial migration slice, not full cross-platform parity. Do not deploy PR #26 to the live website or mark the website identical to Android until browser-only storage/device operations are adapted and the complete browser workflow matrix passes. Run #49932012385 passed browser analysis/tests/release compilation and Android analysis/tests/debug APK compilation. Run #49932815411 adds opt-in browser notifications and unsigned native iOS compilation. The PR remains a draft, is 55 commits ahead and 20 behind main, and has not been deployed. No browser runtime, iOS simulator, or physical-device tests have been claimed.


## Validation addendum — 2026-12-17

This dated addendum supersedes earlier pending-status notes above for workflow run [#49935126392](https://github.com/mickeychatbox-oss/Chatter-Android-Build/actions/runs/49935126392).

| Platform/check | Result | Evidence / limitation |
|---|---|---|
| Web source checkout | Passed | Runner checked out private source commit `adfcc8d6f415e986d19f2be11f171131f5948e42`. |
| Web Flutter analysis | Passed | Run #49935126392, `validate-web`. |
| Web automated tests | Passed | 36 tests passed. |
| Web release compilation | Passed | `flutter build web --release` completed and produced `build/web`. |
| Android source checkout | Passed | Private parity branch fetched successfully. |
| Android Flutter analysis | Passed | Run #49935126392, `validate-android`. |
| Android automated tests | Passed | Run #49935126392, `validate-android`. |
| Android debug APK compilation | In progress at audit | Do not distribute or claim an APK until the build and artifact-upload steps both succeed. |
| Android APK artifact | Not yet available | Upload step has not completed; run #49933817383's artifact predates the latest retry and 100 MB hardening changes. |
| Native iOS compile | Queued | No iOS compile result is available from run #49935126392. Earlier iOS jobs in runs #49932599164, #49932815411 and #49933817383 were cancelled before a compile result. |
| Browser/Safari runtime and physical-device tests | Not run | Automated compilation/tests do not establish browser runtime, Safari, or two-account/device behavior. |

**Release gate remains open.** PR #26 is draft, not merged, and not deployed. The successful web build validates compilation only; it is not a live website deployment or proof of feature parity. The Android APK and iOS compile gates remain unresolved as stated above.
