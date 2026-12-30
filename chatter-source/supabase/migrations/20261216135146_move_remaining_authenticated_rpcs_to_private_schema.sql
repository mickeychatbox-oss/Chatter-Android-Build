ALTER FUNCTION public.activate_call_room(uuid) SET SCHEMA private;
ALTER FUNCTION public.can_message_user(uuid) SET SCHEMA private;
ALTER FUNCTION public.complete_group_key_rotation(uuid,integer) SET SCHEMA private;
ALTER FUNCTION public.create_chat_group(text,uuid[]) SET SCHEMA private;
ALTER FUNCTION public.create_direct_call(uuid,text) SET SCHEMA private;
ALTER FUNCTION public.decline_call_room(uuid) SET SCHEMA private;
ALTER FUNCTION public.get_contact_profile(uuid) SET SCHEMA private;
ALTER FUNCTION public.leave_call_room(uuid,boolean) SET SCHEMA private;
ALTER FUNCTION public.mark_call_connected(uuid) SET SCHEMA private;
ALTER FUNCTION public.timeout_direct_call_room(uuid) SET SCHEMA private;

GRANT USAGE ON SCHEMA private TO authenticated;
REVOKE ALL ON FUNCTION private.activate_call_room(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.can_message_user(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.complete_group_key_rotation(uuid,integer) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.create_chat_group(text,uuid[]) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.create_direct_call(uuid,text) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.decline_call_room(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.get_contact_profile(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.leave_call_room(uuid,boolean) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.mark_call_connected(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.timeout_direct_call_room(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private.activate_call_room(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_message_user(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.complete_group_key_rotation(uuid,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION private.create_chat_group(text,uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION private.create_direct_call(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION private.decline_call_room(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.get_contact_profile(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.leave_call_room(uuid,boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION private.mark_call_connected(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.timeout_direct_call_room(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.activate_call_room(p_room_id uuid)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.activate_call_room(p_room_id); $$;
CREATE OR REPLACE FUNCTION public.can_message_user(target_user_id uuid)
RETURNS boolean LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.can_message_user(target_user_id); $$;
CREATE OR REPLACE FUNCTION public.complete_group_key_rotation(p_group_id uuid,p_key_version integer)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.complete_group_key_rotation(p_group_id,p_key_version); $$;
CREATE OR REPLACE FUNCTION public.create_chat_group(p_title text,p_member_ids uuid[])
RETURNS uuid LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.create_chat_group(p_title,p_member_ids); $$;
CREATE OR REPLACE FUNCTION public.create_direct_call(p_peer_id uuid,p_media_type text)
RETURNS uuid LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.create_direct_call(p_peer_id,p_media_type); $$;
CREATE OR REPLACE FUNCTION public.decline_call_room(p_room_id uuid)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.decline_call_room(p_room_id); $$;
CREATE OR REPLACE FUNCTION public.get_contact_profile(p_user_id uuid)
RETURNS TABLE(id uuid,display_name text,avatar_url text)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $$ SELECT * FROM private.get_contact_profile(p_user_id); $$;
CREATE OR REPLACE FUNCTION public.leave_call_room(p_room_id uuid,p_end_for_all boolean DEFAULT false)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.leave_call_room(p_room_id,p_end_for_all); $$;
CREATE OR REPLACE FUNCTION public.mark_call_connected(p_room_id uuid)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.mark_call_connected(p_room_id); $$;
CREATE OR REPLACE FUNCTION public.timeout_direct_call_room(p_room_id uuid)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$ SELECT private.timeout_direct_call_room(p_room_id); $$;

REVOKE ALL ON FUNCTION public.activate_call_room(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.can_message_user(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.complete_group_key_rotation(uuid,integer) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.create_chat_group(text,uuid[]) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.create_direct_call(uuid,text) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.decline_call_room(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.get_contact_profile(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.leave_call_room(uuid,boolean) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.mark_call_connected(uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.timeout_direct_call_room(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.activate_call_room(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_message_user(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.complete_group_key_rotation(uuid,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_chat_group(text,uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_direct_call(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.decline_call_room(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_contact_profile(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.leave_call_room(uuid,boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.mark_call_connected(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.timeout_direct_call_room(uuid) TO authenticated;
