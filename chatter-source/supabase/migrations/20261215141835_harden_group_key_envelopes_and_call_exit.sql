DROP POLICY IF EXISTS chat_group_key_owner_insert ON public.chat_group_key_envelopes;
CREATE POLICY chat_group_key_owner_insert
ON public.chat_group_key_envelopes
FOR INSERT TO authenticated
WITH CHECK (
  sender_id = (SELECT auth.uid())
  AND EXISTS (
    SELECT 1 FROM public.chat_groups g
    WHERE g.id = chat_group_key_envelopes.group_id
      AND g.created_by = (SELECT auth.uid())
  )
  AND EXISTS (
    SELECT 1 FROM public.chat_group_members owner_member
    WHERE owner_member.group_id = chat_group_key_envelopes.group_id
      AND owner_member.user_id = (SELECT auth.uid())
      AND owner_member.role = 'owner'
      AND owner_member.left_at IS NULL
  )
  AND EXISTS (
    SELECT 1 FROM public.chat_group_members recipient_member
    WHERE recipient_member.group_id = chat_group_key_envelopes.group_id
      AND recipient_member.user_id = chat_group_key_envelopes.recipient_id
      AND recipient_member.left_at IS NULL
  )
);

CREATE OR REPLACE FUNCTION public.leave_call_room(p_room_id uuid,p_end_for_all boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE current_user_id uuid:=auth.uid(); room_creator uuid; room_status text; remaining bigint;
BEGIN
 IF current_user_id IS NULL THEN RAISE EXCEPTION 'Authentication required' USING errcode='42501'; END IF;
 SELECT r.created_by,r.status INTO room_creator,room_status
 FROM public.call_rooms r WHERE r.id=p_room_id AND EXISTS (
  SELECT 1 FROM public.call_participants p
  WHERE p.room_id=r.id AND p.user_id=current_user_id AND p.left_at IS NULL
 ) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Active call participation required' USING errcode='42501'; END IF;
 IF room_status='ended' THEN RAISE EXCEPTION 'This call has already ended.' USING errcode='55000'; END IF;
 IF p_end_for_all AND room_creator<>current_user_id THEN
  RAISE EXCEPTION 'Only the call creator can end the call for everyone.' USING errcode='42501';
 END IF;
 IF p_end_for_all OR room_creator=current_user_id THEN
  UPDATE public.call_rooms SET status='ended',ended_at=now() WHERE id=p_room_id;
  UPDATE public.call_participants SET left_at=COALESCE(left_at,now()) WHERE room_id=p_room_id;
  RETURN;
 END IF;
 UPDATE public.call_participants SET left_at=now()
 WHERE room_id=p_room_id AND user_id=current_user_id AND left_at IS NULL;
 SELECT count(*) INTO remaining FROM public.call_participants
 WHERE room_id=p_room_id AND left_at IS NULL;
 IF remaining=0 THEN
  UPDATE public.call_rooms SET status='ended',ended_at=now() WHERE id=p_room_id;
 END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.leave_call_room(uuid,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.leave_call_room(uuid,boolean) TO authenticated;
