# Message transport v2 rebuild

## Replaced direct-message path

The private branch now contains an independent v2 direct-message pipeline. The old `LiveChatSession` DM broadcast/send/receive and v1 offline inbox polling have been removed from active direct-message flow. `LiveChatSession` remains only for typing, receipts compatibility, and RTC/file-transfer signaling.

## V2 protocol implemented in source

- Per-installation X25519 identity stored in secure storage.
- Ephemeral X25519 + HKDF-SHA256 + AES-256-GCM per message and recipient device.
- Recipient public keys are pinned per account/device; unexpected key changes stop sending.
- Each recipient device gets its own encrypted envelope and receipt row. One device cannot overwrite another device's key or decrypt another device's envelope; partial multi-device delivery retries independently.
- Sender encrypted outbox is persisted before the first transport request. Retries reuse the exact original ciphertext and stable message UUID; outbox entries are cleared only after sender state is saved or that device's delivery receipt arrives.
- The sender saves the local message/reaction/attachment state before creating its outbox record. After the server confirms idempotent enqueue, retry recovery clears the exact ciphertext; normal send paths also clear it after their local status update is persisted.
- Server enqueue is idempotent per sender/message/device and rejects ciphertext collisions.
- Inbox claims are per-device, leased, ordered, bounded, and use `FOR UPDATE SKIP LOCKED`.
- Receiver decrypts and persists locally before an atomic durable receipt + server acknowledgement.
- A failed decrypt or local save leaves the envelope unacknowledged for retry.
- Text, reply/reaction metadata, and attachment manifests are carried inside the encrypted message payload. Attachment bytes continue to use the existing chunked encrypted Storage transfer and local preview vault.
- Sender refreshes durable per-device delivered/read receipts from the v2 receipt table. Read status cannot be downgraded by a later delivered receipt. New v2 read receipts are independent of the realtime typing/call-signaling channel; legacy messages retain the compatibility receipt path.
- Stage-specific client failures (outbox enqueue, envelope decode, decrypt, local persistence, durable receipt/ack) are surfaced without logging message content.
- Direct messages and attachment manifests now route through v2 on Android and web; old v1 queue polling is no longer used by the shell.

## Database migration

`supabase/migrations/20261221131321_message_transport_v2_foundation.sql` adds the device directory, v2 envelope queue, leased inbox RPCs, and durable delivered/read receipts. It is additive; no v1 tables or stored messages are deleted.

## Not yet release-verified

- The migration has not been applied to the live Supabase project.
- No CI compile/test run has been started; the final production build is intentionally held until implementation review is complete.
- The new Dart code still needs formatter/analyzer and test validation in the public build workflow.
- End-to-end delivery must be verified with two distinct accounts on Android↔Android, web↔web, and Android↔web, including Realtime disabled, process restart, duplicate retries, multiple recipient devices, and all attachment types.
- Realtime remains for typing and call signaling; direct text, reactions, and attachment manifests use v2. Legacy direct-message/file-transfer receive code is no longer the active delivery path.
