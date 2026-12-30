drop function if exists public.get_my_profile();
drop function if exists private.get_my_profile();
create function private.get_my_profile()
returns table(
 id uuid, display_name text, public_token text, username text, phone_number text,
 avatar_url text, bio text, city text, country text, website text, email_normalized text
)
language sql security definer set search_path = ''
as $function$
 select p.id,p.display_name,p.public_token,p.username,p.phone_number,p.avatar_url,
        p.bio,p.city,p.country,p.website,p.email_normalized
 from public.profiles p where auth.uid()=p.id limit 1;
$function$;
revoke all on function private.get_my_profile() from public,anon;
grant execute on function private.get_my_profile() to authenticated;
create function public.get_my_profile()
returns table(
 id uuid, display_name text, public_token text, username text, phone_number text,
 avatar_url text, bio text, city text, country text, website text, email_normalized text
)
language sql security invoker set search_path = ''
as $function$ select * from private.get_my_profile(); $function$;
revoke all on function public.get_my_profile() from public,anon;
grant execute on function public.get_my_profile() to authenticated;
