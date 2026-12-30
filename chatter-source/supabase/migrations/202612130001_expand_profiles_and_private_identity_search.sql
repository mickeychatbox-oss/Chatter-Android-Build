-- Expanded editable profiles with private email/phone lookup and safe public search cards.
alter table public.profiles
  add column if not exists username text,
  add column if not exists phone_number text,
  add column if not exists avatar_url text,
  add column if not exists bio text not null default '',
  add column if not exists city text not null default '',
  add column if not exists country text not null default '',
  add column if not exists website text not null default '';

create unique index if not exists profiles_username_ci_unique
  on public.profiles (lower(username))
  where username is not null and btrim(username) <> '';
create index if not exists profiles_phone_number_lookup_idx
  on public.profiles (regexp_replace(coalesce(phone_number, ''), '[^0-9+]', '', 'g'))
  where phone_number is not null;
create index if not exists profiles_email_normalized_lookup_idx
  on public.profiles (email_normalized);

create or replace function private.save_my_profile(
  p_display_name text,
  p_username text,
  p_phone_number text default null,
  p_avatar_url text default null,
  p_bio text default '',
  p_city text default '',
  p_country text default '',
  p_website text default ''
)
returns table(id uuid, display_name text, username text, phone_number text, avatar_url text, bio text, city text, country text, website text, public_token text, email_normalized text)
language plpgsql security definer set search_path = ''
as $function$
declare
  owner_id uuid := auth.uid();
  normalized_username text := nullif(lower(btrim(coalesce(p_username, ''))), '');
begin
  if owner_id is null then raise exception 'authentication required'; end if;
  if length(btrim(coalesce(p_display_name, ''))) not between 1 and 80 then
    raise exception 'display name must be between 1 and 80 characters';
  end if;
  if normalized_username is not null and normalized_username !~ '^[a-z0-9_]{3,24}$' then
    raise exception 'username must be 3-24 characters using letters, numbers, or underscores';
  end if;
  if length(coalesce(p_bio, '')) > 240 or length(coalesce(p_city, '')) > 80
    or length(coalesce(p_country, '')) > 80 or length(coalesce(p_website, '')) > 200 then
    raise exception 'one or more profile fields are too long';
  end if;
  update public.profiles p set
    display_name = btrim(p_display_name),
    username = normalized_username,
    phone_number = nullif(btrim(coalesce(p_phone_number, '')), ''),
    avatar_url = nullif(btrim(coalesce(p_avatar_url, '')), ''),
    bio = coalesce(p_bio, ''),
    city = coalesce(p_city, ''),
    country = coalesce(p_country, ''),
    website = coalesce(p_website, '')
  where p.id = owner_id;
  return query select p.id,p.display_name,p.username,p.phone_number,p.avatar_url,p.bio,p.city,p.country,p.website,p.public_token,p.email_normalized
    from public.profiles p where p.id=owner_id;
end;
$function$;

create or replace function private.search_users(search_query text)
returns table(
  id uuid, display_name text, username text, avatar_url text, bio text,
  city text, country text, website text, public_token text,
  email_display text, phone_display text, match_type text
)
language plpgsql security definer set search_path = ''
as $function$
declare q text := btrim(coalesce(search_query, ''));
declare q_phone text := regexp_replace(q, '[^0-9+]', '', 'g');
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if length(q) < 3 then return; end if;
  return query
  select p.id,p.display_name,p.username,p.avatar_url,p.bio,p.city,p.country,p.website,p.public_token,
    case when p.email_normalized = lower(q) then '******' else null end,
    case when regexp_replace(coalesce(p.phone_number,''), '[^0-9+]', '', 'g') = q_phone then '******' else null end,
    case
      when p.public_token = upper(regexp_replace(q, '[^A-Za-z0-9]', '', 'g')) then 'token'
      when p.username is not null and lower(p.username) = lower(q) then 'username'
      when p.email_normalized = lower(q) then 'email'
      when q_phone <> '' and regexp_replace(coalesce(p.phone_number,''), '[^0-9+]', '', 'g') = q_phone then 'phone'
      else 'username'
    end
  from public.profiles p
  where p.id <> auth.uid()
    and (
      p.public_token = upper(regexp_replace(q, '[^A-Za-z0-9]', '', 'g'))
      or (p.username is not null and lower(p.username) like lower(q) || '%')
      or p.email_normalized = lower(q)
      or (q_phone <> '' and regexp_replace(coalesce(p.phone_number,''), '[^0-9+]', '', 'g') = q_phone)
    )
  order by case when p.username is not null and lower(p.username)=lower(q) then 0 else 1 end, p.display_name
  limit 20;
end;
$function$;

revoke all on function private.save_my_profile(text,text,text,text,text,text,text,text) from public, anon;
revoke all on function private.search_users(text) from public, anon;
grant usage on schema private to authenticated;
grant execute on function private.save_my_profile(text,text,text,text,text,text,text,text) to authenticated;
grant execute on function private.search_users(text) to authenticated;

create or replace function public.save_my_profile(
  p_display_name text, p_username text, p_phone_number text default null,
  p_avatar_url text default null, p_bio text default '',
  p_city text default '', p_country text default '', p_website text default ''
)
returns table(id uuid, display_name text, username text, phone_number text, avatar_url text, bio text, city text, country text, website text, public_token text, email_normalized text)
language sql security invoker set search_path = ''
as $function$ select * from private.save_my_profile(p_display_name,p_username,p_phone_number,p_avatar_url,p_bio,p_city,p_country,p_website); $function$;

create or replace function public.search_users(search_query text)
returns table(
  id uuid, display_name text, username text, avatar_url text, bio text,
  city text, country text, website text, public_token text,
  email_display text, phone_display text, match_type text
)
language sql security invoker set search_path = ''
as $function$ select * from private.search_users(search_query); $function$;

revoke all on function public.save_my_profile(text,text,text,text,text,text,text,text) from public, anon;
revoke all on function public.search_users(text) from public, anon;
grant execute on function public.save_my_profile(text,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.search_users(text) to authenticated;

insert into storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
values ('profile-photos','profile-photos',true,5242880,array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set public=true,file_size_limit=5242880,allowed_mime_types=array['image/jpeg','image/png','image/webp'];

drop policy if exists "Profile photos are publicly readable" on storage.objects;
create policy "Profile photos are publicly readable" on storage.objects for select to anon, authenticated
using (bucket_id = 'profile-photos');
drop policy if exists "Users upload their own profile photos" on storage.objects;
create policy "Users upload their own profile photos" on storage.objects for insert to authenticated
with check (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists "Users update their own profile photos" on storage.objects;
create policy "Users update their own profile photos" on storage.objects for update to authenticated
using (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = (select auth.uid())::text)
with check (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists "Users delete their own profile photos" on storage.objects;
create policy "Users delete their own profile photos" on storage.objects for delete to authenticated
using (bucket_id = 'profile-photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
