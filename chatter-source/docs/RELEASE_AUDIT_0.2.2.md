# Mickey Chatbox release audit — 0.2.2

Audit baseline: last verified production APK source commit `a7770597faaf33f0a0df5ff3ae04876316453fda` (version 0.2.1, versionCode 3).

This ledger records only the source changes after that production baseline. It deliberately distinguishes source changes, deployed backend changes, and items that still require device verification.

## Release delta since 0.2.1

### Messaging, inbox, and attachment reliability
- Corrected retry handling so background recovery retries queued messages but does not silently retry user-marked failed messages.
- Added a user-controlled retry path for failed attachment sends.
- Updated conversation activity ordering so recently active chats move to the top.
- Updated inbox ordering after synced incoming messages.
- Cleaned up deleted/failed pending attachments from message history and encrypted local storage.
- Improved browser inbox previews and new-message display.
- Kept the selected attachment/message in the conversation before network setup so transient setup failure does not make it disappear.

### Message and call notifications
- Added generic push dispatch for encrypted Message Transport V2 messages; notification payloads do not contain message plaintext.
- Added idempotent per-message V2 push dispatch tracking and partial-failure retry metadata.
- Extended the message-push Edge Function to support both legacy envelopes and V2 messages.
- Added browser notifications for incoming messages, attachments, and calls.
- Added a browser notification permission control.
- Updated Android message and incoming-call notification sound handling.
- Added an original short Mickey notification chime and a dedicated Android message notification channel.
- Updated push notification source to use the Mickey sound where the platform supports it.

### Mickey identity and shared UI
- Replaced the three-circle receipt mark with a joined Mickey silhouette, larger smile, smaller ears, and eyes for seen receipts.
- Applied matching receipt artwork on Android and web.
- Added a faint black-and-white Mickey wallpaper to chat conversations.
- Updated the shared Flutter theme to black and white with restrained blue and golden-ratio-based proportions.
- Rebuilt the public website CSS in the same palette and updated the monochrome brand icon.
- Added cache-busting references to the website's shared CSS pages.

### Connection and conversation usability
- Reduced foreground durable-message synchronization from 10 seconds to 4 seconds.
- Cached successful contact-permission checks briefly to reduce repeated backend requests.
- Made Realtime subscription status non-blocking and simplified user-facing connection messages.
- Removed compact missed-call history from individual Android and web conversations; full call history remains in the Calls area.
- Enabled keyboard-aware resizing and drag-to-dismiss scrolling behavior in Android and web conversations.
- Changed Android incoming attachment recovery to decrypt authenticated bytes and save directly into the encrypted local vault, avoiding the temporary-file handoff.

### Call reliability — additional fix in this release candidate
- Confirmed from Supabase records that a recent call had both participants joined but no stored SDP answer and no connected timestamp.
- Confirmed from call polling request logs that the signal query was ordered by descending ID even though the client cursor logic requires ascending order. This caused the cursor to jump to the newest signal and skip the earlier offer.
- Changed call signal polling to explicitly use ascending ID order.
- Serialized incoming WebRTC signal processing so offers and ICE candidates are applied in order.
- Added in-flight peer-connection creation sharing so concurrent signals cannot create competing peer connections for the same peer.
- Added bounded retries for failed signal application and made answer creation safe to retry.
- Changed the post-acceptance signal from `ringing` to `accepted`; the caller now transitions to Connecting rather than incorrectly reverting to Ringing.
- Marked a call connected from either the WebRTC peer-connection connected state or ICE connected/completed state.

## Backend deployment ledger

| Item | State |
|---|---|
| `message_transport_v2_push_dispatches` migration | Applied to Supabase project on 2026-12-22; RLS enabled and verified |
| `send-message-push` Edge Function | Deployed version 12 |
| `send-call-push` Edge Function | Deployed version 3 |
| `turn-credentials` Edge Function | Existing version 5; currently returns HTTP 503 because Cloudflare TURN credentials are not configured |

## Build and verification state

- Last production APK remains version 0.2.1 / versionCode 3 from the baseline commit above.
- This release candidate is version 0.2.2 / versionCode 4.
- All application-source changes in this ledger are committed in the private source branch but are not yet included in a production APK or deployed web app.
- The Supabase migration and two push Edge Functions are deployed independently of the app build.
- The call-signaling root cause is identified and corrected in source, but must still be verified with real Android-to-Android and Android-to-web calls.
- Calls across restrictive carrier/NAT networks may still fail until TURN credentials are configured. Do not label call reliability fully verified before relay connectivity is available and tested.
- No private-repository build or validation is permitted. The final build and validation must run only in the public build repository against this exact private source revision.

## Required release acceptance checks

1. Android-to-Android audio call: accept, negotiate answer, ICE connect, stable timer, two-way audio.
2. Android-to-web audio call: same acceptance checks.
3. Android-to-Android and Android-to-web video calls.
4. Incoming-call notification while app is backgrounded/closed, acceptance, decline, and missed-call handling.
5. Android and web message/attachment notifications.
6. Android-to-Android photo/video receiving and Android/web cross-platform attachment transfers.
7. Keyboard/composer position and conversation scrolling on both platforms.
8. No call-history records occupying conversation space; full history remains in Calls.
9. Mickey receipts, wallpaper, chime, and black/white/blue theme on both clients and website.
10. Verify APK signature and install-over-existing behavior before release.

## Audit rule

Every future entry must identify its baseline, source commit, build status, deployment status, and real-device verification status. Existing production features must not be relabelled as new work.
