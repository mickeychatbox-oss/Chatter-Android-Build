-- Harden v2 device identity and delivery acknowledgement.
-- A device key may not silently change under an existing device ID, and only
-- the device holding the active inbox lease may acknowledge its envelope.

create or replace function public.v2_register_transport_device(
  target_device_id text,
  target_platform text,
  target_public_key text
)
returns void
language plpgsql
security definer
set search_path=''
as $$
declare
  uid uuid := auth.uid();
  existing_key text;
begin
  if uid is null then
    raise exception 'authentication required' using errcode='42501';
  end if;
  if target_device_id is null or length(target_device_id)<8 or length(target_device_id)>128
     or target_platform is null or target_platform not in('android','ios','web','other')
     or target_public_key is null or length(target_public_key)<32 or length(target_public_key)>512 then
    raise exception 'invalid device identity' using errcode='22023';
  end if;

  select d.public_key into existing_key
  from public.message_transport_devices d
  where d.user_id=uid and d.device_id=target_device_id
  for update;

  if existing_key is not null and existing_key is distinct from target_public_key then
    raise exception 'device key changed; register a new device identity instead of replacing a pinned key'
      using errcode='23505';
  end if;

  insert into public.message_transport_devices(user_id,device_id,platform,public_key,key_version,active,updated_at)
  values(uid,target_device_id,target_platform,target_public_key,2,true,now())
  on conflict(user_id,device_id) do update
    set platform=excluded.platform,active=true,updated_at=now();
end
$$;

create or replace function public.v2_acknowledge_message(
  target_envelope_id uuid,
  target_sender_id uuid,
  target_client_message_id uuid,
  target_device_id text,
  target_status text default 'delivered'
)
returns void
language plpgsql
security definer
set search_path=''
as $$
declare
  uid uuid := auth.uid();
  owner uuid;
begin
  if uid is null then
    raise exception 'authentication required' using errcode='42501';
  end if;
  if target_device_id is null or target_status is null or target_status not in('delivered','read') then
    raise exception 'invalid receipt status' using errcode='22023';
  end if;
  if not exists (
    select 1 from public.message_transport_devices d
    where d.user_id=uid and d.device_id=target_device_id and d.active
  ) then
    raise exception 'device is not registered' using errcode='42501';
  end if;

  select m.sender_id into owner
  from public.message_transport_v2 m
  where m.id=target_envelope_id
    and m.client_message_id=target_client_message_id
    and m.recipient_id=uid
    and m.sender_id=target_sender_id
    and m.recipient_device_id=target_device_id
    and m.claimed_by=target_device_id
    and m.claim_until>now()
    and m.acknowledged_at is null
  for update;

  if owner is null then
    raise exception 'message is not leased to this device or lease has expired'
      using errcode='42501';
  end if;

  insert into public.message_transport_v2_receipts(
    message_id,recipient_device_id,sender_id,recipient_id,status
  )
  values(target_client_message_id,target_device_id,target_sender_id,uid,target_status)
  on conflict(sender_id,recipient_id,message_id,recipient_device_id)
  do update set
    status=case
      when public.message_transport_v2_receipts.status='read' or excluded.status='read'
      then 'read' else 'delivered' end,
    updated_at=now()
  where public.message_transport_v2_receipts.sender_id=excluded.sender_id
    and public.message_transport_v2_receipts.recipient_id=excluded.recipient_id;

  update public.message_transport_v2
  set acknowledged_at=coalesce(acknowledged_at,now()),claim_until=null
  where id=target_envelope_id and recipient_id=uid;
end
$$;

revoke all on function public.v2_register_transport_device(text,text,text) from public,anon;
revoke all on function public.v2_acknowledge_message(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.v2_register_transport_device(text,text,text) to authenticated;
grant execute on function public.v2_acknowledge_message(uuid,uuid,uuid,text,text) to authenticated;
