create or replace function public.timeout_direct_call_room(p_room_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  current_user_id uuid := auth.uid();
  room_creator uuid;
  room_peer uuid;
  room_status text;
begin
  if current_user_id is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  select r.created_by, r.direct_peer_id, r.status
    into room_creator, room_peer, room_status
  from public.call_rooms r
  where r.id = p_room_id
    and exists (
      select 1 from public.call_participants p
      where p.room_id = r.id
        and p.user_id = current_user_id
        and p.left_at is null
    )
  for update;

  if not found
     or room_creator = current_user_id
     or room_peer is distinct from current_user_id
     or room_status <> 'ringing' then
    raise exception 'This incoming call cannot be timed out.' using errcode = '42501';
  end if;

  update public.call_rooms
  set status = 'ended', ended_at = now(), ended_reason = 'no_answer'
  where id = p_room_id;

  update public.call_participants
  set left_at = coalesce(left_at, now())
  where room_id = p_room_id;
end;
$function$;

revoke all on function public.timeout_direct_call_room(uuid) from public, anon;
grant execute on function public.timeout_direct_call_room(uuid) to authenticated;
