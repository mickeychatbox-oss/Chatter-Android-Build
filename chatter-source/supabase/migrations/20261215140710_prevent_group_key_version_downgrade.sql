CREATE OR REPLACE FUNCTION public.complete_group_key_rotation(p_group_id uuid,p_key_version integer)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE current_user_id uuid:=auth.uid(); owner_id uuid; current_version integer; active_count bigint; envelope_count bigint;
BEGIN
 IF current_user_id IS NULL THEN RAISE EXCEPTION 'authentication required' USING errcode='42501'; END IF;
 SELECT created_by,key_version INTO owner_id,current_version
 FROM public.chat_groups WHERE id=p_group_id FOR UPDATE;
 IF owner_id IS NULL OR owner_id<>current_user_id THEN
   RAISE EXCEPTION 'Only the group owner can rotate its encryption key.' USING errcode='42501';
 END IF;
 IF p_key_version IS NULL OR p_key_version<1 OR p_key_version<=current_version THEN
   RAISE EXCEPTION 'Stale or invalid group key version.' USING errcode='22023';
 END IF;
 SELECT count(*) INTO active_count FROM public.chat_group_members
 WHERE group_id=p_group_id AND left_at IS NULL;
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
