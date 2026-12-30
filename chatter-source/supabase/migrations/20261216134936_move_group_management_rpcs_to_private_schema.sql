ALTER FUNCTION public.add_chat_group_members(uuid,uuid[]) SET SCHEMA private;
ALTER FUNCTION public.leave_chat_group(uuid) SET SCHEMA private;
ALTER FUNCTION public.list_chat_group_members(uuid) SET SCHEMA private;
ALTER FUNCTION public.remove_chat_group_member(uuid,uuid) SET SCHEMA private;
ALTER FUNCTION public.set_chat_group_admin(uuid,uuid,boolean) SET SCHEMA private;
ALTER FUNCTION public.set_group_member_nickname(uuid,text) SET SCHEMA private;
ALTER FUNCTION public.transfer_chat_group_ownership(uuid,uuid) SET SCHEMA private;
ALTER FUNCTION public.update_chat_group_title(uuid,text) SET SCHEMA private;

GRANT USAGE ON SCHEMA private TO authenticated;
REVOKE ALL ON FUNCTION private.add_chat_group_members(uuid,uuid[]) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.leave_chat_group(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.list_chat_group_members(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.remove_chat_group_member(uuid,uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.set_chat_group_admin(uuid,uuid,boolean) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.set_group_member_nickname(uuid,text) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.transfer_chat_group_ownership(uuid,uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.update_chat_group_title(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private.add_chat_group_members(uuid,uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION private.leave_chat_group(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.list_chat_group_members(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.remove_chat_group_member(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.set_chat_group_admin(uuid,uuid,boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION private.set_group_member_nickname(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION private.transfer_chat_group_ownership(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.update_chat_group_title(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.add_chat_group_members(p_group_id uuid,p_member_ids uuid[])
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.add_chat_group_members(p_group_id,p_member_ids); $$;
CREATE OR REPLACE FUNCTION public.leave_chat_group(p_group_id uuid)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.leave_chat_group(p_group_id); $$;
CREATE OR REPLACE FUNCTION public.list_chat_group_members(p_group_id uuid)
RETURNS TABLE(user_id uuid,role text,nickname text,joined_at timestamptz,display_name text,avatar_url text)
LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT * FROM private.list_chat_group_members(p_group_id); $$;
CREATE OR REPLACE FUNCTION public.remove_chat_group_member(p_group_id uuid,p_member_id uuid)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.remove_chat_group_member(p_group_id,p_member_id); $$;
CREATE OR REPLACE FUNCTION public.set_chat_group_admin(p_group_id uuid,p_member_id uuid,p_make_admin boolean)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.set_chat_group_admin(p_group_id,p_member_id,p_make_admin); $$;
CREATE OR REPLACE FUNCTION public.set_group_member_nickname(p_group_id uuid,p_nickname text)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.set_group_member_nickname(p_group_id,p_nickname); $$;
CREATE OR REPLACE FUNCTION public.transfer_chat_group_ownership(p_group_id uuid,p_new_owner uuid)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.transfer_chat_group_ownership(p_group_id,p_new_owner); $$;
CREATE OR REPLACE FUNCTION public.update_chat_group_title(p_group_id uuid,p_title text)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.update_chat_group_title(p_group_id,p_title); $$;

REVOKE ALL ON FUNCTION public.add_chat_group_members(uuid,uuid[]) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.leave_chat_group(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.list_chat_group_members(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.remove_chat_group_member(uuid,uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.set_chat_group_admin(uuid,uuid,boolean) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.set_group_member_nickname(uuid,text) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.transfer_chat_group_ownership(uuid,uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.update_chat_group_title(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.add_chat_group_members(uuid,uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.leave_chat_group(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_chat_group_members(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.remove_chat_group_member(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_chat_group_admin(uuid,uuid,boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_group_member_nickname(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.transfer_chat_group_ownership(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_chat_group_title(uuid,text) TO authenticated;
