-- Restore the safety RPCs and close active-call/message authorization gaps.
-- This migration is additive and preserves existing user data.

CREATE OR REPLACE FUNCTION private.is_call_member(p_room_id uuid, p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.call_participants p
    JOIN public.call_rooms r ON r.id = p.room_id
    WHERE p.room_id = p_room_id
      AND p.user_id = p_user_id
      AND p.left_at IS NULL
      AND r.status <> 'ended'
  );
$$;

CREATE OR REPLACE FUNCTION private.is_call_participant(p_room_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT private.is_call_member(p_room_id, (SELECT auth.uid()));
$$;

CREATE OR REPLACE FUNCTION private.can_use_dm_topic()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  topic_value text := realtime.topic();
  first_id uuid;
  second_id uuid;
  current_id uuid := auth.uid();
  peer_id uuid;
BEGIN
  IF current_id IS NULL
     OR topic_value !~ '^dm:[0-9a-fA-F-]{36}:[0-9a-fA-F-]{36}$' THEN
    RETURN false;
  END IF;

  first_id := split_part(topic_value, ':', 2)::uuid;
  second_id := split_part(topic_value, ':', 3)::uuid;
  IF current_id <> first_id AND current_id <> second_id THEN
    RETURN false;
  END IF;
  peer_id := CASE WHEN current_id = first_id THEN second_id ELSE first_id END;

  RETURN EXISTS (
    SELECT 1
    FROM public.user_contacts uc
    WHERE (uc.owner_id = first_id AND uc.contact_id = second_id)
       OR (uc.owner_id = second_id AND uc.contact_id = first_id)
  ) AND COALESCE(public.can_message_user(peer_id), false);
END;
$$;

CREATE OR REPLACE FUNCTION private.enqueue_message_envelope(
  target_recipient_id uuid,
  target_client_message_id uuid,
  target_ciphertext text,
  target_nonce text,
  target_protocol_version smallint
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  sender uuid := auth.uid();
  inserted_id uuid;
BEGIN
  IF sender IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING errcode = '42501';
  END IF;
  IF target_recipient_id IS NULL OR target_recipient_id = sender THEN
    RAISE EXCEPTION 'invalid recipient' USING errcode = '22023';
  END IF;
  IF NOT COALESCE(public.can_message_user(target_recipient_id), false) THEN
    RAISE EXCEPTION 'recipient is blocked or is not an approved contact' USING errcode = '42501';
  END IF;
  IF target_client_message_id IS NULL THEN
    RAISE EXCEPTION 'client message id is required' USING errcode = '22023';
  END IF;
  IF target_ciphertext IS NULL OR octet_length(target_ciphertext) < 1
     OR octet_length(target_ciphertext) > 65536 THEN
    RAISE EXCEPTION 'invalid encrypted payload size' USING errcode = '22023';
  END IF;
  IF target_nonce IS NULL OR char_length(target_nonce) < 16
     OR char_length(target_nonce) > 128 THEN
    RAISE EXCEPTION 'invalid nonce length' USING errcode = '22023';
  END IF;
  IF target_protocol_version IS NULL OR target_protocol_version < 1 THEN
    RAISE EXCEPTION 'invalid protocol version' USING errcode = '22023';
  END IF;

  INSERT INTO public.message_envelopes (
    sender_id, recipient_id, client_message_id, ciphertext, nonce, protocol_version
  ) VALUES (
    sender, target_recipient_id, target_client_message_id,
    target_ciphertext, target_nonce, target_protocol_version
  )
  RETURNING id INTO inserted_id;
  RETURN inserted_id;
END;
$$;

DROP POLICY IF EXISTS message_envelopes_insert_contact_only ON public.message_envelopes;
CREATE POLICY message_envelopes_insert_contact_only
ON public.message_envelopes
FOR INSERT TO authenticated
WITH CHECK (
  sender_id = (SELECT auth.uid())
  AND COALESCE(public.can_message_user(recipient_id), false)
  AND created_at >= now() - interval '1 minute'
  AND created_at <= now() + interval '1 minute'
  AND expires_at > now()
  AND expires_at <= created_at + interval '7 days'
);

DROP POLICY IF EXISTS call_signals_participant_select ON public.call_signals;
CREATE POLICY call_signals_participant_select
ON public.call_signals
FOR SELECT TO authenticated
USING (
  private.is_call_member(room_id, (SELECT auth.uid()))
  AND (recipient_id = (SELECT auth.uid()) OR sender_id = (SELECT auth.uid()))
);

-- Keep the existing participant RLS policy; grant only the two state columns
-- the client changes. The existing RLS UPDATE policy remains the row gate.
GRANT UPDATE (status, ended_at) ON public.call_rooms TO authenticated;

-- Blocks are private to their creator. The client can add/remove only its own rows.
DROP POLICY IF EXISTS "Users can create their own blocks" ON public.user_blocks;
CREATE POLICY "Users can create their own blocks"
ON public.user_blocks FOR INSERT TO authenticated
WITH CHECK (
  blocker_id = (SELECT auth.uid())
  AND blocked_id <> (SELECT auth.uid())
);

DROP POLICY IF EXISTS "Users can remove their own blocks" ON public.user_blocks;
CREATE POLICY "Users can remove their own blocks"
ON public.user_blocks FOR DELETE TO authenticated
USING (blocker_id = (SELECT auth.uid()));

CREATE OR REPLACE FUNCTION public.block_user(target_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  owner_id uuid := auth.uid();
BEGIN
  IF owner_id IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING errcode = '42501';
  END IF;
  IF target_user_id IS NULL OR target_user_id = owner_id THEN
    RAISE EXCEPTION 'invalid user to block' USING errcode = '22023';
  END IF;
  INSERT INTO public.user_blocks(blocker_id, blocked_id)
  VALUES (owner_id, target_user_id)
  ON CONFLICT (blocker_id, blocked_id) DO NOTHING;
END;
$$;

CREATE OR REPLACE FUNCTION public.unblock_user(target_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  owner_id uuid := auth.uid();
BEGIN
  IF owner_id IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING errcode = '42501';
  END IF;
  DELETE FROM public.user_blocks
  WHERE blocker_id = owner_id AND blocked_id = target_user_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.block_user(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.unblock_user(uuid) TO authenticated;

CREATE TABLE IF NOT EXISTS public.user_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reporter_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  reported_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  reason text NOT NULL CHECK (reason IN ('spam','harassment','impersonation','inappropriate_content','other')),
  details text NOT NULL DEFAULT '' CHECK (char_length(details) <= 1000),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','reviewing','resolved','dismissed')),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT user_reports_not_self CHECK (reporter_id <> reported_user_id)
);
ALTER TABLE public.user_reports ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.user_reports FROM anon, authenticated;
GRANT INSERT ON TABLE public.user_reports TO authenticated;
DROP POLICY IF EXISTS user_reports_submit_own ON public.user_reports;
CREATE POLICY user_reports_submit_own
ON public.user_reports FOR INSERT TO authenticated
WITH CHECK (reporter_id = (SELECT auth.uid()));

-- Indexes for the foreign keys reported by the live database advisor.
CREATE INDEX IF NOT EXISTS call_participants_user_id_idx ON public.call_participants(user_id);
CREATE INDEX IF NOT EXISTS call_rooms_created_by_idx ON public.call_rooms(created_by);
CREATE INDEX IF NOT EXISTS call_rooms_direct_peer_id_idx ON public.call_rooms(direct_peer_id);
CREATE INDEX IF NOT EXISTS call_signals_room_id_idx ON public.call_signals(room_id);
CREATE INDEX IF NOT EXISTS call_signals_sender_id_idx ON public.call_signals(sender_id);
CREATE INDEX IF NOT EXISTS chat_group_key_envelopes_recipient_id_idx ON public.chat_group_key_envelopes(recipient_id);
CREATE INDEX IF NOT EXISTS chat_group_key_envelopes_sender_id_idx ON public.chat_group_key_envelopes(sender_id);
CREATE INDEX IF NOT EXISTS chat_group_message_receipts_user_id_idx ON public.chat_group_message_receipts(user_id);
CREATE INDEX IF NOT EXISTS chat_group_messages_sender_id_idx ON public.chat_group_messages(sender_id);
CREATE INDEX IF NOT EXISTS chat_groups_created_by_idx ON public.chat_groups(created_by);
CREATE INDEX IF NOT EXISTS push_dispatches_sender_id_idx ON public.push_dispatches(sender_id);

-- Push retry state: record exactly which devices need retrying.
ALTER TABLE public.push_dispatches
  ADD COLUMN IF NOT EXISTS failed_device_ids uuid[] NOT NULL DEFAULT '{}';
