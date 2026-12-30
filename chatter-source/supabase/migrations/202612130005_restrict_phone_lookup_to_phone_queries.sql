create or replace function private.search_users(search_query text)
returns table(
  id uuid, display_name text, username text, avatar_url text, bio text,
  city text, country text, website text, public_token text,
  email_display text, phone_display text, match_type text
)
language plpgsql security definer set search_path = ''
as $function$
declare q text := btrim(coalesce(search_query, ''));
declare phone_query boolean := q ~ '^[+0-9() .-]{7,}$';
declare q_phone text := case when phone_query then regexp_replace(q, '[^0-9+]', '', 'g') else '' end;
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if length(q) < 3 then return; end if;
  return query
  select p.id,p.display_name,p.username,p.avatar_url,p.bio,p.city,p.country,p.website,p.public_token,
    case when p.email_normalized is not null then '******' else null end,
    case when nullif(btrim(coalesce(p.phone_number,'')), '') is not null then '******' else null end,
    case
      when p.public_token = upper(regexp_replace(q, '[^A-Za-z0-9]', '', 'g')) then 'token'
      when p.username is not null and lower(p.username) = lower(q) then 'username'
      when p.email_normalized = lower(q) then 'email'
      when phone_query and q_phone <> '' and regexp_replace(coalesce(p.phone_number,''), '[^0-9+]', '', 'g') = q_phone then 'phone'
      else 'username'
    end
  from public.profiles p
  where p.id <> auth.uid()
    and (
      p.public_token = upper(regexp_replace(q, '[^A-Za-z0-9]', '', 'g'))
      or (p.username is not null and lower(p.username) like lower(q) || '%')
      or p.email_normalized = lower(q)
      or (phone_query and q_phone <> '' and regexp_replace(coalesce(p.phone_number,''), '[^0-9+]', '', 'g') = q_phone)
    )
  order by case when p.username is not null and lower(p.username)=lower(q) then 0 else 1 end, p.display_name
  limit 20;
end;
$function$;
revoke all on function private.search_users(text) from public,anon;
grant execute on function private.search_users(text) to authenticated;
