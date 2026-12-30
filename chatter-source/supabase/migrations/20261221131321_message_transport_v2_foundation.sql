-- Durable Transport v2: additive schema. Existing v1 tables and RPCs remain untouched
-- until both clients pass the v2 cutover acceptance suite.
create table if not exists public.message_transport_devices (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references auth.users(id) on delete cascade,
 device_id text not null,
 platform text not null check(platform in ('android','ios','web','other')),
 public_key text not null,
 key_version integer not null default 2 check(key_version >= 2),
 active boolean not null default true,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(user_id,device_id)
);
create index if not exists message_transport_devices_user_active_idx on public.message_transport_devices(user_id) where active;
alter table public.message_transport_devices enable row level security;
drop policy if exists "users read active transport device keys" on public.message_transport_devices;
create policy "users read active transport device keys" on public.message_transport_devices for select to authenticated using(auth.uid()=user_id or coalesce(public.can_message_user(user_id),false));
revoke insert,update,delete on public.message_transport_devices from anon,authenticated;
grant select on public.message_transport_devices to authenticated;

create table if not exists public.message_transport_v2 (
 id uuid primary key default gen_random_uuid(),
 sender_id uuid not null references auth.users(id) on delete cascade,
 recipient_id uuid not null references auth.users(id) on delete cascade,
 client_message_id uuid not null,
 protocol_version smallint not null default 2 check(protocol_version=2),
 ciphertext text not null check(octet_length(ciphertext) between 1 and 262144),
 nonce text not null check(char_length(nonce) between 16 and 128),
 recipient_device_id text not null,
 created_at timestamptz not null default now(),
 expires_at timestamptz not null default(now()+interval '30 days'),
 claimed_by text,
 claim_until timestamptz,
 acknowledged_at timestamptz,
 unique(sender_id,recipient_id,client_message_id,recipient_device_id)
);
create index if not exists message_transport_v2_inbox_idx on public.message_transport_v2(recipient_id,created_at,id) where acknowledged_at is null;
alter table public.message_transport_v2 enable row level security;
revoke all on public.message_transport_v2 from anon,authenticated;

create table if not exists public.message_transport_v2_receipts (
 message_id uuid not null,
 recipient_device_id text not null,
 sender_id uuid not null references auth.users(id) on delete cascade,
 recipient_id uuid not null references auth.users(id) on delete cascade,
 status text not null check(status in ('delivered','read')),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 primary key(sender_id,recipient_id,message_id,recipient_device_id)
);
alter table public.message_transport_v2_receipts enable row level security;
create index if not exists message_transport_v2_receipts_sender_idx on public.message_transport_v2_receipts(sender_id,recipient_id);
drop policy if exists "v2 participants read receipts" on public.message_transport_v2_receipts;
create policy "v2 participants read receipts" on public.message_transport_v2_receipts for select to authenticated using(auth.uid()=sender_id or auth.uid()=recipient_id);
revoke insert,update,delete on public.message_transport_v2_receipts from anon,authenticated;
grant select on public.message_transport_v2_receipts to authenticated;

create or replace function public.v2_register_transport_device(target_device_id text,target_platform text,target_public_key text)
returns void language plpgsql security definer set search_path=''
as $$
declare uid uuid:=auth.uid();
begin
 if uid is null then raise exception 'authentication required' using errcode='42501'; end if;
 if target_device_id is null or length(target_device_id)<8 or length(target_device_id)>128 or target_platform is null or target_platform not in('android','ios','web','other') or target_public_key is null or length(target_public_key)<32 or length(target_public_key)>512 then
  raise exception 'invalid device identity' using errcode='22023';
 end if;
 insert into public.message_transport_devices(user_id,device_id,platform,public_key,key_version,active,updated_at)
 values(uid,target_device_id,target_platform,target_public_key,2,true,now())
 on conflict(user_id,device_id) do update set platform=excluded.platform,public_key=excluded.public_key,key_version=2,active=true,updated_at=now();
end $$;

create or replace function public.v2_enqueue_message(target_recipient_id uuid,target_client_message_id uuid,target_ciphertext text,target_nonce text,target_recipient_device_id text)
returns uuid language plpgsql security definer set search_path=''
as $$
declare uid uuid:=auth.uid(); new_id uuid; prior public.message_transport_v2%rowtype;
begin
 if uid is null then raise exception 'authentication required' using errcode='42501'; end if;
 if target_recipient_id is null or target_recipient_id=uid or not coalesce(public.can_message_user(target_recipient_id),false) then raise exception 'recipient is not an approved contact' using errcode='42501'; end if;
 if target_client_message_id is null or target_ciphertext is null or octet_length(target_ciphertext) not between 1 and 262144 or target_nonce is null or char_length(target_nonce) not between 16 and 128 or target_recipient_device_id is null then raise exception 'invalid encrypted envelope' using errcode='22023'; end if;
 if not exists(select 1 from public.message_transport_devices d where d.user_id=target_recipient_id and d.device_id=target_recipient_device_id and d.active) then raise exception 'recipient device is not registered' using errcode='42501'; end if;
 insert into public.message_transport_v2(sender_id,recipient_id,client_message_id,ciphertext,nonce,recipient_device_id)
 values(uid,target_recipient_id,target_client_message_id,target_ciphertext,target_nonce,target_recipient_device_id)
 on conflict(sender_id,recipient_id,client_message_id,recipient_device_id) do nothing returning id into new_id;
 if new_id is not null then return new_id; end if;
 select * into prior from public.message_transport_v2 where sender_id=uid and client_message_id=target_client_message_id and recipient_device_id=target_recipient_device_id;
 if not found or prior.recipient_id is distinct from target_recipient_id or prior.ciphertext is distinct from target_ciphertext or prior.nonce is distinct from target_nonce or prior.recipient_device_id is distinct from target_recipient_device_id then raise exception 'message id collision or enqueue conflict' using errcode='23505'; end if;
 return prior.id;
end $$;

create or replace function public.v2_claim_inbox(target_device_id text,target_after timestamptz default null,target_limit integer default 100)
returns setof public.message_transport_v2 language plpgsql security definer set search_path=''
as $$
declare uid uuid:=auth.uid();
begin
 if uid is null then raise exception 'authentication required' using errcode='42501'; end if;
 if target_device_id is null or length(target_device_id)<8 or target_limit not between 1 and 100 then raise exception 'invalid inbox cursor or limit' using errcode='22023'; end if;
 if not exists(select 1 from public.message_transport_devices d where d.user_id=uid and d.device_id=target_device_id and d.active) then raise exception 'device is not registered' using errcode='42501'; end if;
 return query
 with picked as (
  select m.id from public.message_transport_v2 m where m.recipient_id=uid and m.acknowledged_at is null and m.expires_at>now()
   and (target_after is null or m.created_at>target_after) and m.recipient_device_id=target_device_id and (m.claim_until is null or m.claim_until<now())
  order by m.created_at,m.id limit target_limit for update skip locked
 )
 update public.message_transport_v2 m set claimed_by=target_device_id,claim_until=now()+interval '2 minutes' from picked where m.id=picked.id returning m.*;
end $$;

create or replace function public.v2_acknowledge_message(target_envelope_id uuid,target_sender_id uuid,target_client_message_id uuid,target_device_id text,target_status text default 'delivered')
returns void language plpgsql security definer set search_path=''
as $$
declare uid uuid:=auth.uid(); owner uuid;
begin
 if uid is null then raise exception 'authentication required' using errcode='42501'; end if;
 if target_device_id is null or target_status is null or target_status not in('delivered','read') then raise exception 'invalid receipt status' using errcode='22023'; end if;
 select m.sender_id into owner from public.message_transport_v2 m where m.id=target_envelope_id and m.client_message_id=target_client_message_id and m.recipient_id=uid and m.sender_id=target_sender_id and m.recipient_device_id=target_device_id;
 if owner is null then raise exception 'message not found for recipient' using errcode='42501'; end if;
 insert into public.message_transport_v2_receipts(message_id,recipient_device_id,sender_id,recipient_id,status) values(target_client_message_id,target_device_id,target_sender_id,uid,target_status)
 on conflict(sender_id,recipient_id,message_id,recipient_device_id) do update set status=case when public.message_transport_v2_receipts.status='read' or excluded.status='read' then 'read' else 'delivered' end,updated_at=now()
 where public.message_transport_v2_receipts.sender_id=excluded.sender_id and public.message_transport_v2_receipts.recipient_id=excluded.recipient_id;
 update public.message_transport_v2 set acknowledged_at=coalesce(acknowledged_at,now()),claim_until=null where id=target_envelope_id and recipient_id=uid;
end $$;


create or replace function public.v2_mark_message_read(target_sender_id uuid,target_client_message_id uuid,target_device_id text)
returns void language plpgsql security definer set search_path=''
as $$
declare uid uuid:=auth.uid();
begin
 if uid is null then raise exception 'authentication required' using errcode='42501'; end if;
 if target_sender_id is null or target_client_message_id is null or target_device_id is null then raise exception 'invalid read receipt' using errcode='22023'; end if;
 if not exists(select 1 from public.message_transport_v2 m where m.sender_id=target_sender_id and m.recipient_id=uid and m.client_message_id=target_client_message_id and m.recipient_device_id=target_device_id) then
  raise exception 'message not found for recipient' using errcode='42501';
 end if;
 insert into public.message_transport_v2_receipts(message_id,recipient_device_id,sender_id,recipient_id,status)
 values(target_client_message_id,target_device_id,target_sender_id,uid,'read')
 on conflict(sender_id,recipient_id,message_id,recipient_device_id) do update set status='read',updated_at=now()
 where public.message_transport_v2_receipts.sender_id=excluded.sender_id
   and public.message_transport_v2_receipts.recipient_id=excluded.recipient_id;
end $$;

revoke all on function public.v2_mark_message_read(uuid,uuid,text) from public,anon;
grant execute on function public.v2_mark_message_read(uuid,uuid,text) to authenticated;

revoke all on function public.v2_register_transport_device(text,text,text) from public,anon;
revoke all on function public.v2_enqueue_message(uuid,uuid,text,text,text) from public,anon;
revoke all on function public.v2_claim_inbox(text,timestamptz,integer) from public,anon;
revoke all on function public.v2_acknowledge_message(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.v2_register_transport_device(text,text,text) to authenticated;
grant execute on function public.v2_enqueue_message(uuid,uuid,text,text,text) to authenticated;
grant execute on function public.v2_claim_inbox(text,timestamptz,integer) to authenticated;
grant execute on function public.v2_acknowledge_message(uuid,uuid,uuid,text,text) to authenticated;
