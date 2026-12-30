-- Accurate call outcomes and connected-time duration for Messenger-style history.
ALTER TABLE public.call_participants
  ADD COLUMN IF NOT EXISTS connected_at timestamptz;
ALTER TABLE public.call_rooms
  ADD COLUMN IF NOT EXISTS ended_reason text;

CREATE OR REPLACE FUNCTION public.mark_call_connected(p_room_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE current_user_id uuid:=auth.uid();
BEGIN
  IF current_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING errcode='42501';
  END IF;
  UPDATE public.call_participants p
  SET connected_at=COALESCE(p.connected_at,now())
  FROM public.call_rooms r
  WHERE p.room_id=p_room_id AND p.user_id=current_user_id
    AND p.left_at IS NULL AND r.id=p.room_id AND r.status='active';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active call participation required' USING errcode='42501';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.decline_call_room(p_room_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE current_user_id uuid:=auth.uid(); room_creator uuid; room_peer uuid; room_status text;
BEGIN
  IF current_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING errcode='42501';
  END IF;
  SELECT r.created_by,r.direct_peer_id,r.status INTO room_creator,room_peer,room_status
  FROM public.call_rooms r
  WHERE r.id=p_room_id AND EXISTS (
    SELECT 1 FROM public.call_participants p
    WHERE p.room_id=r.id AND p.user_id=current_user_id AND p.left_at IS NULL
  ) FOR UPDATE;
  IF NOT FOUND OR room_creator=current_user_id OR room_peer IS DISTINCT FROM current_user_id OR room_status<>'ringing' THEN
    RAISE EXCEPTION 'This incoming call cannot be declined.' USING errcode='42501';
  END IF;
  UPDATE public.call_rooms
  SET status='ended',ended_at=now(),ended_reason='declined'
  WHERE id=p_room_id;
  UPDATE public.call_participants
  SET left_at=COALESCE(left_at,now())
  WHERE room_id=p_room_id;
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
   UPDATE public.call_rooms
   SET status='ended',ended_at=now(),
       ended_reason=CASE WHEN room_status='active' THEN 'completed' ELSE 'no_answer' END
   WHERE id=p_room_id;
   UPDATE public.call_participants SET left_at=COALESCE(left_at,now()) WHERE room_id=p_room_id;
 ELSE
   UPDATE public.call_participants SET left_at=now()
   WHERE room_id=p_room_id AND user_id=current_user_id AND left_at IS NULL;
   SELECT count(*) INTO remaining FROM public.call_participants WHERE room_id=p_room_id AND left_at IS NULL;
   IF remaining=0 THEN
     UPDATE public.call_rooms
     SET status='ended',ended_at=now(),
         ended_reason=CASE WHEN room_status='active' THEN 'completed' ELSE 'no_answer' END
     WHERE id=p_room_id;
   END IF;
 END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.mark_call_connected(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.decline_call_room(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.mark_call_connected(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.decline_call_room(uuid) TO authenticated;
