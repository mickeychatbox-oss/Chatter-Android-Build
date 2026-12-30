-- Keep the inbox lease alive long enough to decrypt and persist large
-- attachments. The client claims one envelope at a time to avoid lease expiry
-- for later messages in a large batch.
create or replace function public.v2_claim_inbox(
  target_device_id text,
  target_after timestamptz default null,
  target_limit integer default 100
)
returns setof public.message_transport_v2
language plpgsql
security definer
set search_path=''
as $$
declare
  uid uuid := auth.uid();
begin
  if uid is null then
    raise exception 'authentication required' using errcode='42501';
  end if;
  if target_device_id is null
     or length(target_device_id) < 8
     or target_limit not between 1 and 100 then
    raise exception 'invalid inbox cursor or limit' using errcode='22023';
  end if;
  if not exists (
    select 1
    from public.message_transport_devices d
    where d.user_id = uid
      and d.device_id = target_device_id
      and d.active
  ) then
    raise exception 'device is not registered' using errcode='42501';
  end if;

  return query
  with picked as (
    select m.id
    from public.message_transport_v2 m
    where m.recipient_id = uid
      and m.acknowledged_at is null
      and m.expires_at > now()
      and (target_after is null or m.created_at > target_after)
      and m.recipient_device_id = target_device_id
      and (m.claim_until is null or m.claim_until < now())
    order by m.created_at, m.id
    limit target_limit
    for update skip locked
  )
  update public.message_transport_v2 m
  set claimed_by = target_device_id,
      claim_until = now() + interval '10 minutes'
  from picked
  where m.id = picked.id
  returning m.*;
end;
$$;

revoke all on function public.v2_claim_inbox(text,timestamptz,integer) from public, anon;
grant execute on function public.v2_claim_inbox(text,timestamptz,integer) to authenticated;
