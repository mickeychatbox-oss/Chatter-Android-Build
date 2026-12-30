# Google Play Data Safety — review worksheet (not a submitted declaration)

Verify against the exact release AAB, Android permission manifest, Play SDK Index, runtime network traffic and provider configuration before answering Play Console. If a feature is disabled in the submitted build, do not report it as collected by that build.

| Category | Data | Collection / sharing | Purpose / notes |
|---|---|---|---|
| Personal info — email | Email and auth identifiers | Supabase Auth; configured email provider processes delivery metadata | Account creation, sign-in, verification, recovery. Passwords are handled by Supabase Auth. |
| Personal info — name | Display name, username | Supabase profile | Profile and contact identification. |
| Personal info — phone | Optional phone number | Supabase profile | Profile/contact discovery; not verified by current form. |
| Personal info — other | Bio, city, country, website, shareable account ID | Supabase profile | User-entered profile fields and exact-ID discovery. |
| Photos | Profile photo | Supabase Storage, public-read bucket | Profile presentation; public URL visibility must be disclosed. |
| Contacts | Account IDs and relationships explicitly added | Supabase | Contact list and routing; device address book is not uploaded. |
| Messages | Chat text stored locally; encrypted payload and routing metadata sent via Supabase Realtime/offline queue | Encrypted payloads and metadata leave device for delivery | Verify actual send path and queue activation in final build. |
| Files and docs | Selected attachments | Local storage and direct peer-to-peer transfer | Verify no fallback upload. |
| Device IDs | FCM token, platform, device label | Supabase only if push is configured/enabled | Declare only if active in final build. |
| Diagnostics/analytics | No first-party Analytics or Crashlytics dependency declared | Recheck transitive SDKs and runtime traffic | Confirm with Play SDK report. |

## Security and deletion
- Supabase APIs and Realtime use TLS; chat payloads are additionally encrypted client-side before relay. Do not overstate the custom key scheme.
- Local chat records/attachments use app-private storage; local database encryption uses a per-install key held by Android secure storage.
- Account deletion has an in-app path and an external OTP-verified page. Server-side profile, contact, push-device, queue rows and profile photos are removed after successful deletion. Local copies and exported backups require user/device action.
- Backups are user-initiated passphrase-encrypted exports; the user chooses the destination.
- No advertising SDK is declared in the current Flutter dependency list; verify the final AAB before declaring no ads.
- Chatter does not sell personal data.

## Confirm before submission
- [ ] FCM token registration and notification behavior in final build.
- [ ] Any transitive SDK diagnostics, analytics, ad IDs or device identifiers.
- [ ] Any plaintext or file-upload fallback.
- [ ] Account deletion removes all server-side data and public profile-photo objects.
- [ ] Provider log retention and deletion disclosures.
- [ ] Privacy and account-deletion URLs load publicly without login/geo restriction.
