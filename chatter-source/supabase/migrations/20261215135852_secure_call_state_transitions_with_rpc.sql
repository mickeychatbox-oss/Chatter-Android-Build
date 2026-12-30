CREATE OR REPLACE FUNCTION private.is_call_participant(p_room_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$ SELECT private.is_call_member(p_room_id,(SELECT auth.uid())); $$;

DROP POLICY IF EXISTS call_rooms_participant_update ON public.call_rooms;
REVOKE UPDATE ON public.call_rooms FROM authenticated;
REVOKE UPDATE(status,ended_at) ON public.call_rooms FROM authenticated;

CREATE OR REPLACE FUNCTION public.activate_call_room(p_room_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE current_user_id uuid:=auth.uid(); current_status text;
BEGIN
 IF current_user_id IS NULL THEN RAISE EXCEPTION 'Authentication required' USING errcode='42501'; END IF;
 SELECT r.status INTO current_status FROM public.call_rooms r
 WHERE r.id=p_room_id AND EXISTS (
   SELECT 1 FROM public.call_participants p
   WHERE p.room_id=r.id AND p.user_id=current_user_id AND p.left_at IS NULL
 ) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Active call participation required' USING errcode='42501'; END IF;
 IF current_status='ringing' THEN
   UPDATE public.call_rooms SET status='active' WHERE id=p_room_id;
 ELSIF current_status<>'active' THEN
   RAISE EXCEPTION 'This call has already ended.' USING errcode='55000';
 END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.leave_call_room(p_room_id uuid,p_end_for_all boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE current_user_id uuid:=auth.uid(); room_creator uuid; room_status text; remaining bigint;
BEGIN
 IF current_user_id IS NULL THEN RAISE EXCEPTION 'Authentication required' USING errcode='42501'; END IF;
 SELECT r.created_by,r.status INTO room_creator,room_status FROM public.call_rooms r
 WHERE r.id=p_room_id AND EXISTS (
   SELECT 1 FROM public.call_participants p
   WHERE p.room_id=r.id AND p.user_id=current_user_id AND p.left_at IS NULL
 ) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Active call participation required' USING errcode='42501'; END IF;
 IF room_status='ended' THEN RAISE EXCEPTION 'This call has already ended.' USING errcode='55000'; END IF;
 IF p_end_for_all THEN
   IF room_creator<>current_user_id THEN RAISE EXCEPTION 'Only the call creator can end the call for everyone.' USING errcode='42501'; END IF;
   UPDATE public.call_rooms SET status='ended',ended_at=now() WHERE id=p_room_id;
   UPDATE public.call_participants SET left_at=COALESCE(left_at,now()) WHERE room_id=p_room_id;
 ELSE
   UPDATE public.call_participants SET left_at=now()
   WHERE room_id=p_room_id AND user_id=current_user_id AND left_at IS NULL;
   SELECT count(*) INTO remaining FROM public.call_participants WHERE room_id=p_room_id AND left_at IS NULL;
   IF remaining=0 THEN UPDATE public.call_rooms SET status='ended',ended_at=now() WHERE id=p_room_id; END IF;
 END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.activate_call_room(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.leave_call_room(uuid,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.activate_call_room(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.leave_call_room(uuid,boolean) TO authenticated;

DROP POLICY IF EXISTS call_participants_update ON public.call_participants;
CREATE POLICY call_participants_update ON public.call_participants
FOR UPDATE TO authenticated
USING(user_id=(SELECT auth.uid()))
WITH CHECK(
 user_id=(SELECT auth.uid()) AND EXISTS(
  SELECT 1 FROM public.call_rooms r
  WHERE r.id=call_participants.room_id AND r.status<>'ended'
  AND (
   r.direct_peer_id=(SELECT auth.uid())
   OR (
    r.group_id IS NOT NULL AND private.is_group_member(r.group_id)
    AND EXISTS(SELECT 1 FROM public.chat_group_members gm
      WHERE gm.group_id=r.group_id AND gm.user_id=(SELECT auth.uid()) AND gm.left_at IS NULL)
   )
   OR (
    r.created_by=(SELECT auth.uid()) AND r.direct_peer_id IS NOT NULL
    AND COALESCE(private.is_call_member_by_contact(r.direct_peer_id),false)
   )
  )
 )
);
