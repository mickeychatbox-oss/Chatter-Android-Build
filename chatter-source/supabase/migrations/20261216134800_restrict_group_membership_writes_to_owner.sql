-- Membership changes must go through guarded RPCs so every change triggers
-- the group-key rotation flow and contact eligibility checks.
DROP POLICY IF EXISTS chat_group_members_insert ON public.chat_group_members;
DROP POLICY IF EXISTS chat_group_members_update ON public.chat_group_members;
REVOKE INSERT, UPDATE ON public.chat_group_members FROM authenticated;

CREATE OR REPLACE FUNCTION public.add_chat_group_members(
  p_group_id uuid,
  p_member_ids uuid[]
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=''
AS $$
DECLARE
  v_user uuid := auth.uid();
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING errcode='42501';
  END IF;

  PERFORM 1
  FROM public.chat_groups g
  JOIN public.chat_group_members admin_member
    ON admin_member.group_id=g.id
   AND admin_member.user_id=v_user
   AND admin_member.role IN ('owner','admin')
   AND admin_member.left_at IS NULL
  WHERE g.id=p_group_id
    AND EXISTS (
      SELECT 1 FROM public.chat_group_members active_owner
      WHERE active_owner.group_id=g.id
        AND active_owner.user_id=g.created_by
        AND active_owner.role='owner'
        AND active_owner.left_at IS NULL
    )
  FOR UPDATE OF g;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Only an active group owner or admin can add members' USING errcode='42501';
  END IF;

  IF (
    SELECT count(*)
    FROM public.chat_group_members
    WHERE group_id=p_group_id AND left_at IS NULL
  ) + (
    SELECT count(DISTINCT member_id)
    FROM unnest(coalesce(p_member_ids,'{}'::uuid[])) member_id
    WHERE member_id IS NOT NULL
      AND member_id<>v_user
      AND NOT EXISTS (
        SELECT 1 FROM public.chat_group_members active
        WHERE active.group_id=p_group_id
          AND active.user_id=member_id
          AND active.left_at IS NULL
      )
  ) > 100 THEN
    RAISE EXCEPTION 'A group can contain at most 100 active members';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM unnest(coalesce(p_member_ids,'{}'::uuid[])) member_id
    WHERE member_id IS NOT NULL
      AND member_id<>v_user
      AND (
        NOT coalesce(private.is_contact_pair(member_id),false)
        OR NOT coalesce(public.can_message_user(member_id),false)
      )
  ) THEN
    RAISE EXCEPTION 'Every new group member must be an eligible contact' USING errcode='42501';
  END IF;

  INSERT INTO public.chat_group_members(group_id,user_id,role,left_at)
  SELECT p_group_id,member_id,'member',NULL
  FROM (
    SELECT DISTINCT unnest(coalesce(p_member_ids,'{}'::uuid[])) AS member_id
  ) selected
  WHERE member_id IS NOT NULL
    AND member_id<>v_user
  ON CONFLICT(group_id,user_id) DO UPDATE
    SET left_at=NULL, joined_at=now()
    WHERE public.chat_group_members.left_at IS NOT NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.add_chat_group_members(uuid,uuid[]) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.add_chat_group_members(uuid,uuid[]) TO authenticated;

-- Serialize leaving with ownership transfer and prevent orphaning a group.
CREATE OR REPLACE FUNCTION public.leave_chat_group(p_group_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=''
AS $$
DECLARE
  v_user uuid := auth.uid();
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING errcode='42501';
  END IF;

  PERFORM 1 FROM public.chat_groups WHERE id=p_group_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Group not found';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.chat_group_members
    WHERE group_id=p_group_id
      AND user_id=v_user
      AND role='owner'
      AND left_at IS NULL
  ) THEN
    RAISE EXCEPTION 'Transfer ownership before leaving the group' USING errcode='42501';
  END IF;

  UPDATE public.chat_group_members
  SET left_at=now()
  WHERE group_id=p_group_id
    AND user_id=v_user
    AND left_at IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active group membership not found';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.leave_chat_group(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.leave_chat_group(uuid) TO authenticated;

-- Message senders must be able to read receipts for their own group messages.
-- The original helper intentionally excludes the sender for receipt insertion,
-- so use group membership directly for receipt visibility.
DROP POLICY IF EXISTS chat_group_receipts_member_select ON public.chat_group_message_receipts;
CREATE POLICY chat_group_receipts_member_select ON public.chat_group_message_receipts
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.chat_group_messages msg
    WHERE msg.id=chat_group_message_receipts.message_id
      AND private.is_group_member(msg.group_id)
  )
);
