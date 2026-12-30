-- Atomic direct-call creation and contact-only profile lookup.
create or replace function public.create_direct_call(p_peer_id uuid, p_media_type text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_room_id uuid;
begin
  if v_user_id is null then
    raise exception 'Sign in before starting a call.' using errcode = '42501';
  end if;
  if p_peer_id is null or p_peer_id = v_user_id then
    raise exception 'Choose another user to call.' using errcode = '22023';
  end if;
  if p_media_type not in ('audio', 'video') then
    raise exception 'Call type must be audio or video.' using errcode = '22023';
  end if;
  if not coalesce(private.is_contact_pair(p_peer_id), false) then
    raise exception 'This person is not an approved contact. Add them as a contact before calling.' using errcode = '42501';
  end if;
  if not coalesce(public.can_message_user(p_peer_id), false) then
    raise exception 'Calling is unavailable because messaging is blocked or not permitted.' using errcode = '42501';
  end if;

  insert into public.call_rooms(direct_peer_id, created_by, media_type, status)
  values (p_peer_id, v_user_id, p_media_type, 'ringing')
  returning id into v_room_id;

  insert into public.call_participants(room_id, user_id)
  values (v_room_id, v_user_id), (v_room_id, p_peer_id);

  return v_room_id;
end;
$function$;

revoke all on function public.create_direct_call(uuid, text) from public, anon;
grant execute on function public.create_direct_call(uuid, text) to authenticated;

create or replace function public.get_contact_profile(p_user_id uuid)
returns table(id uuid, display_name text, avatar_url text)
language plpgsql
stable
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if p_user_id is null or not coalesce(private.is_contact_pair(p_user_id), false) then
    raise exception 'Profile is available to approved contacts only.' using errcode = '42501';
  end if;
  return query
    select p.id, p.display_name, p.avatar_url
    from public.profiles p
    where p.id = p_user_id;
end;
$function$;

revoke all on function public.get_contact_profile(uuid) from public, anon;
grant execute on function public.get_contact_profile(uuid) to authenticated;
