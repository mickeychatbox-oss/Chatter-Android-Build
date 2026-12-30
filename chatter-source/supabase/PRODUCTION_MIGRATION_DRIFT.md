# Production migration history reconciliation

**Status: unresolved; do not reset or recreate the production database from this repository.**

The live Supabase project `visodbhjpxwhmwufyspx` reports applied migration records that are not represented by SQL files in this repository. Several earlier source migrations also use different version timestamps from the live records. A green application build cannot validate this database history.

## Live applied migrations missing from the source tree

- `20261215040212_harden_public_schema_default_privileges`
- `20261215040313_harden_group_and_call_authorization`
- `20261215040425_preserve_authorized_membership_upserts`
- `20261215040447_add_push_dispatch_idempotency`
- `20261215040554_prevent_group_membership_identity_reassignment`
- `20261215082356_private_encrypted_chat_attachments`
- `20261215083229_secure_offline_attachments_and_repair_call_participant_rls`

The repository also has earlier migration files whose timestamps do not match the live migration records. Do not rename or fabricate historical migration files to make the lists appear equal.

## Repair migrations added during the current audit

The following migrations were applied to the live project and added to this repair branch with matching version filenames:

- `20261215134315_repair_call_safety_and_message_authorization.sql`
- `20261215134559_add_group_key_rotation_on_membership_changes.sql`
- `20261215135023_allow_participant_call_termination.sql`
- `20261215135145_index_user_reports_foreign_keys.sql`
- `20261215135237_add_user_notification_preferences.sql`
- `20261215135852_secure_call_state_transitions_with_rpc.sql`
- `20261215135939_restrict_block_rpc_execution.sql`
- `20261215140710_prevent_group_key_version_downgrade.sql`
- `20261215141835_harden_group_key_envelopes_and_call_exit.sql`

## Required before production source promotion

1. Obtain an authoritative schema/migration dump from the live project using the Supabase CLI or database connection with appropriate project-owner credentials.
2. Restore the missing historical SQL from the original authoring source, or create a documented baseline for a fresh environment without altering production migration records.
3. Compare tables, functions, triggers, grants, RLS policies, storage policies and bucket settings against the live project.
4. Verify a clean, separate staging database can be built from the reconciled repository.
5. Only then promote the repair branch and run the single release build.

Until that work is complete, this branch must not be treated as a reproducible database bootstrap. Production data and migration history must be preserved.
