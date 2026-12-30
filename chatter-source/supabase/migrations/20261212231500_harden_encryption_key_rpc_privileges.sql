create or replace function private.set_my_encryption_public_key(target_public_key text)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if target_public_key is null or target_public_key !~ '^[A-Za-z0-9_-]{43,44}$' then
    raise exception 'invalid encryption public key';
  end if;
  update public.profiles set encryption_public_key = target_public_key
   where id = auth.uid();
  if not found then raise exception 'profile not found'; end if;
end;
$function$;

create or replace function private.get_contact_encryption_public_key(target_user_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $function$
declare result_key text;
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if target_user_id is null or not private.is_contact_pair(target_user_id) then
    raise exception 'not an approved contact';
  end if;
  select p.encryption_public_key into result_key
    from public.profiles p where p.id = target_user_id;
  return result_key;
end;
$function$;

create or replace function public.set_my_encryption_public_key(target_public_key text)
returns void
language sql
security invoker
set search_path = ''
as $function$
  select private.set_my_encryption_public_key(target_public_key);
$function$;

create or replace function public.get_contact_encryption_public_key(target_user_id uuid)
returns text
language sql
security invoker
set search_path = ''
as $function$
  select private.get_contact_encryption_public_key(target_user_id);
$function$;

grant usage on schema private to authenticated;
revoke all on function private.set_my_encryption_public_key(text) from public, anon;
revoke all on function private.get_contact_encryption_public_key(uuid) from public, anon;
grant execute on function private.set_my_encryption_public_key(text) to authenticated;
grant execute on function private.get_contact_encryption_public_key(uuid) to authenticated;
revoke all on function public.set_my_encryption_public_key(text) from public, anon;
revoke all on function public.get_contact_encryption_public_key(uuid) from public, anon;
grant execute on function public.set_my_encryption_public_key(text) to authenticated;
grant execute on function public.get_contact_encryption_public_key(uuid) to authenticated;
