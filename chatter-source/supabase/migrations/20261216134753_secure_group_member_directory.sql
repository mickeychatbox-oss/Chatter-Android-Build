CREATE OR REPLACE FUNCTION public.list_chat_group_members(p_group_id uuid)
RETURNS TABLE(user_id uuid,role text,nickname text,joined_at timestamptz,display_name text,avatar_url text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'authentication required' USING errcode='42501'; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.chat_group_members m WHERE m.group_id=p_group_id AND m.user_id=auth.uid() AND m.left_at IS NULL) THEN
    RAISE EXCEPTION 'Active group membership required' USING errcode='42501';
  END IF;
  RETURN QUERY
  SELECT m.user_id,m.role,m.nickname,m.joined_at,coalesce(p.display_name,'Mickey user'),p.avatar_url
  FROM public.chat_group_members m
  LEFT JOIN public.profiles p ON p.id=m.user_id
  WHERE m.group_id=p_group_id AND m.left_at IS NULL
  ORDER BY m.joined_at;
END;
$$;
REVOKE ALL ON FUNCTION public.list_chat_group_members(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_chat_group_members(uuid) TO authenticated;
