create or replace function private.add_contact_by_id(target_user_id uuid)
returns table(id uuid, display_name text, public_token text)
language plpgsql security definer set search_path = ''
as $function$
declare owner uuid := auth.uid(); matched public.profiles%rowtype;
begin
  if owner is null then raise exception 'authentication required'; end if;
  select * into matched from public.profiles p where p.id=target_user_id limit 1;
  if matched.id is null then return; end if;
  if matched.id=owner then raise exception 'cannot add your own account'; end if;
  insert into public.user_contacts(owner_id,contact_id) values(owner,matched.id) on conflict do nothing;
  return query select matched.id,matched.display_name,matched.public_token;
end;
$function$;
revoke all on function private.add_contact_by_id(uuid) from public,anon;
grant execute on function private.add_contact_by_id(uuid) to authenticated;
create or replace function public.add_contact_by_id(target_user_id uuid)
returns table(id uuid, display_name text, public_token text)
language sql security invoker set search_path = ''
as $function$ select * from private.add_contact_by_id(target_user_id); $function$;
revoke all on function public.add_contact_by_id(uuid) from public,anon;
grant execute on function public.add_contact_by_id(uuid) to authenticated;
