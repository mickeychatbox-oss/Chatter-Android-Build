-- Messenger-style group controls and private group attachment paths.
ALTER TABLE public.chat_group_members
  ADD COLUMN IF NOT EXISTS nickname text;

CREATE OR REPLACE FUNCTION public.set_group_member_nickname(p_group_id uuid,p_nickname text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE v_user uuid:=auth.uid(); v_value text:=nullif(btrim(coalesce(p_nickname,'')),'');
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'authentication required' USING errcode='42501'; END IF;
  IF length(coalesce(v_value,''))>40 THEN RAISE EXCEPTION 'Nickname must be 40 characters or fewer'; END IF;
  UPDATE public.chat_group_members SET nickname=v_value
   WHERE group_id=p_group_id AND user_id=v_user AND left_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Active group membership required' USING errcode='42501'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.update_chat_group_title(p_group_id uuid,p_title text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE v_user uuid:=auth.uid(); v_title text:=btrim(coalesce(p_title,''));
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'authentication required' USING errcode='42501'; END IF;
  PERFORM 1 FROM public.chat_groups WHERE id=p_group_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Group not found'; END IF;
  IF length(v_title) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Group name must contain 1-80 characters'; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.chat_group_members WHERE group_id=p_group_id AND user_id=v_user AND left_at IS NULL AND role IN ('owner','admin')) THEN
    RAISE EXCEPTION 'Only group admins can rename this group' USING errcode='42501';
  END IF;
  UPDATE public.chat_groups SET title=v_title WHERE id=p_group_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Group not found'; END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.remove_chat_group_member(p_group_id uuid,p_member_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE v_user uuid:=auth.uid(); v_actor_role text; v_target_role text;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'authentication required' USING errcode='42501'; END IF;
  PERFORM 1 FROM public.chat_groups WHERE id=p_group_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Group not found'; END IF;
  SELECT role INTO v_actor_role FROM public.chat_group_members
   WHERE group_id=p_group_id AND user_id=v_user AND left_at IS NULL;
  SELECT role INTO v_target_role FROM public.chat_group_members
   WHERE group_id=p_group_id AND user_id=p_member_id AND left_at IS NULL;
  IF v_actor_role IS NULL OR v_target_role IS NULL THEN RAISE EXCEPTION 'Active group members required'; END IF;
  IF v_actor_role NOT IN ('owner','admin') THEN RAISE EXCEPTION 'Only admins can remove members' USING errcode='42501'; END IF;
  IF v_target_role='owner' THEN RAISE EXCEPTION 'The group owner cannot be removed' USING errcode='42501'; END IF;
  IF v_actor_role='admin' AND v_target_role='admin' THEN RAISE EXCEPTION 'Admins cannot remove another admin' USING errcode='42501'; END IF;
  UPDATE public.chat_group_members SET left_at=now()
   WHERE group_id=p_group_id AND user_id=p_member_id AND left_at IS NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_chat_group_admin(p_group_id uuid,p_member_id uuid,p_make_admin boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE v_user uuid:=auth.uid();
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'authentication required' USING errcode='42501'; END IF;
  PERFORM 1 FROM public.chat_groups WHERE id=p_group_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Group not found'; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.chat_group_members WHERE group_id=p_group_id AND user_id=v_user AND left_at IS NULL AND role='owner') THEN
    RAISE EXCEPTION 'Only the group owner can change admin roles' USING errcode='42501';
  END IF;
  UPDATE public.chat_group_members SET role=CASE WHEN p_make_admin THEN 'admin' ELSE 'member' END
   WHERE group_id=p_group_id AND user_id=p_member_id AND left_at IS NULL AND role<>'owner';
  IF NOT FOUND THEN RAISE EXCEPTION 'Active non-owner member not found'; END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.set_group_member_nickname(uuid,text) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.update_chat_group_title(uuid,text) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.remove_chat_group_member(uuid,uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.set_chat_group_admin(uuid,uuid,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.set_group_member_nickname(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_chat_group_title(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.remove_chat_group_member(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_chat_group_admin(uuid,uuid,boolean) TO authenticated;

-- Group attachment objects use sender/group/object paths and remain private.
DROP POLICY IF EXISTS "Group members upload encrypted attachments" ON storage.objects;
CREATE POLICY "Group members upload encrypted attachments" ON storage.objects
FOR INSERT TO authenticated WITH CHECK (
  bucket_id='chat-attachments'
  AND array_length(storage.foldername(name),1)=2
  AND name LIKE '%.mcbx'
  AND (storage.foldername(name))[1]=(SELECT auth.uid())::text
  AND EXISTS (
    SELECT 1 FROM public.chat_group_members m
    WHERE m.group_id::text=(storage.foldername(name))[2]
      AND m.user_id=(SELECT auth.uid()) AND m.left_at IS NULL
  )
);
DROP POLICY IF EXISTS "Group members read encrypted attachments" ON storage.objects;
CREATE POLICY "Group members read encrypted attachments" ON storage.objects
FOR SELECT TO authenticated USING (
  bucket_id='chat-attachments'
  AND array_length(storage.foldername(name),1)=2
  AND name LIKE '%.mcbx'
  AND EXISTS (
    SELECT 1 FROM public.chat_group_members m
    WHERE m.group_id::text=(storage.foldername(name))[2]
      AND m.user_id=(SELECT auth.uid()) AND m.left_at IS NULL
  )
);
DROP POLICY IF EXISTS "Group senders delete encrypted attachments" ON storage.objects;
CREATE POLICY "Group senders delete encrypted attachments" ON storage.objects
FOR DELETE TO authenticated USING (
  bucket_id='chat-attachments'
  AND array_length(storage.foldername(name),1)=2
  AND (storage.foldername(name))[1]=(SELECT auth.uid())::text
  AND EXISTS (
    SELECT 1 FROM public.chat_group_members m
    WHERE m.group_id::text=(storage.foldername(name))[2]
      AND m.user_id=(SELECT auth.uid()) AND m.left_at IS NULL
  )
);
