ALTER TABLE public.chat_groups
  ADD COLUMN IF NOT EXISTS key_version integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS rekey_required boolean NOT NULL DEFAULT true;

WITH latest AS (
  SELECT group_id, max(key_version) AS version FROM public.chat_group_key_envelopes GROUP BY group_id
), completeness AS (
  SELECT g.id, COALESCE(l.version,0) AS version,
         COUNT(m.user_id) FILTER (WHERE m.left_at IS NULL) AS active_members,
         COUNT(e.recipient_id) FILTER (WHERE m.left_at IS NULL AND e.key_version=l.version) AS covered_members
  FROM public.chat_groups g
  LEFT JOIN latest l ON l.group_id=g.id
  LEFT JOIN public.chat_group_members m ON m.group_id=g.id
  LEFT JOIN public.chat_group_key_envelopes e ON e.group_id=g.id AND e.recipient_id=m.user_id AND e.key_version=l.version
  GROUP BY g.id,l.version
)
UPDATE public.chat_groups g SET key_version=c.version,
  rekey_required=(c.active_members=0 OR c.covered_members<>c.active_members)
FROM completeness c WHERE c.id=g.id;

CREATE OR REPLACE FUNCTION private.mark_group_rekey_required()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
BEGIN
  IF TG_OP='INSERT' OR NEW.left_at IS DISTINCT FROM OLD.left_at THEN
    UPDATE public.chat_groups SET rekey_required=true WHERE id=NEW.group_id;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS chat_group_members_require_rekey ON public.chat_group_members;
CREATE TRIGGER chat_group_members_require_rekey
AFTER INSERT OR UPDATE OF left_at ON public.chat_group_members
FOR EACH ROW EXECUTE FUNCTION private.mark_group_rekey_required();

CREATE OR REPLACE FUNCTION public.complete_group_key_rotation(p_group_id uuid,p_key_version integer)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE current_user_id uuid:=auth.uid(); owner_id uuid; active_count bigint; envelope_count bigint;
BEGIN
  IF current_user_id IS NULL THEN RAISE EXCEPTION 'authentication required' USING errcode='42501'; END IF;
  SELECT created_by INTO owner_id FROM public.chat_groups WHERE id=p_group_id FOR UPDATE;
  IF owner_id IS NULL OR owner_id<>current_user_id THEN RAISE EXCEPTION 'Only the group owner can rotate its encryption key.' USING errcode='42501'; END IF;
  IF p_key_version IS NULL OR p_key_version<1 THEN RAISE EXCEPTION 'Invalid group key version.' USING errcode='22023'; END IF;
  SELECT count(*) INTO active_count FROM public.chat_group_members WHERE group_id=p_group_id AND left_at IS NULL;
  SELECT count(*) INTO envelope_count FROM public.chat_group_key_envelopes e
    JOIN public.chat_group_members m ON m.group_id=e.group_id AND m.user_id=e.recipient_id AND m.left_at IS NULL
    WHERE e.group_id=p_group_id AND e.key_version=p_key_version AND e.sender_id=current_user_id;
  IF active_count=0 OR envelope_count<>active_count THEN
    RAISE EXCEPTION 'A key envelope is required for every active group member.' USING errcode='23514';
  END IF;
  UPDATE public.chat_groups SET key_version=p_key_version,rekey_required=false WHERE id=p_group_id;
END;
$$;
REVOKE ALL ON FUNCTION public.complete_group_key_rotation(uuid,integer) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.complete_group_key_rotation(uuid,integer) TO authenticated;

DROP POLICY IF EXISTS chat_group_messages_member_insert ON public.chat_group_messages;
CREATE POLICY chat_group_messages_member_insert ON public.chat_group_messages
FOR INSERT TO authenticated WITH CHECK (
 sender_id=(SELECT auth.uid()) AND private.is_group_member(group_id)
 AND EXISTS (SELECT 1 FROM public.chat_groups g WHERE g.id=chat_group_messages.group_id
   AND g.rekey_required=false
   AND g.key_version=(chat_group_messages.encrypted_envelope->>'key_version')::integer)
);

CREATE OR REPLACE FUNCTION public.leave_chat_group(p_group_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE current_user_id uuid:=auth.uid(); group_owner uuid; other_active_members bigint;
BEGIN
  IF current_user_id IS NULL THEN RAISE EXCEPTION 'Authentication required' USING errcode='42501'; END IF;
  SELECT created_by INTO group_owner FROM public.chat_groups WHERE id=p_group_id;
  IF group_owner=current_user_id THEN
    SELECT count(*) INTO other_active_members FROM public.chat_group_members
      WHERE group_id=p_group_id AND user_id<>current_user_id AND left_at IS NULL;
    IF other_active_members>0 THEN RAISE EXCEPTION 'Transfer group ownership before leaving.' USING errcode='42501'; END IF;
  END IF;
  UPDATE public.chat_group_members SET left_at=now()
    WHERE group_id=p_group_id AND user_id=current_user_id AND left_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Active group membership not found'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.leave_chat_group(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.leave_chat_group(uuid) TO authenticated;
