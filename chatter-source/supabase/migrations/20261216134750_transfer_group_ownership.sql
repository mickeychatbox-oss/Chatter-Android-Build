CREATE OR REPLACE FUNCTION public.transfer_chat_group_ownership(p_group_id uuid,p_new_owner uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE v_user uuid:=auth.uid(); v_owner uuid;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'authentication required' USING errcode='42501'; END IF;
  IF p_new_owner=v_user THEN RAISE EXCEPTION 'Select another active member'; END IF;
  SELECT created_by INTO v_owner FROM public.chat_groups WHERE id=p_group_id FOR UPDATE;
  IF v_owner IS NULL OR v_owner<>v_user THEN
    RAISE EXCEPTION 'Only the current owner can transfer ownership' USING errcode='42501';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.chat_group_members
    WHERE group_id=p_group_id AND user_id=v_user
      AND role='owner' AND left_at IS NULL
  ) THEN
    RAISE EXCEPTION 'Active group owner membership required' USING errcode='42501';
  END IF;
  IF NOT EXISTS(SELECT 1 FROM public.chat_group_members WHERE group_id=p_group_id AND user_id=p_new_owner AND left_at IS NULL) THEN
    RAISE EXCEPTION 'New owner must be an active group member';
  END IF;
  UPDATE public.chat_groups SET created_by=p_new_owner WHERE id=p_group_id;
  UPDATE public.chat_group_members SET role=CASE WHEN user_id=p_new_owner THEN 'owner' WHEN user_id=v_user THEN 'admin' ELSE role END
   WHERE group_id=p_group_id AND user_id IN (v_user,p_new_owner);
END;
$$;
REVOKE ALL ON FUNCTION public.transfer_chat_group_ownership(uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.transfer_chat_group_ownership(uuid,uuid) TO authenticated;
