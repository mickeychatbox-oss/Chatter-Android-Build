-- Group conversations, encrypted group envelopes, receipts and authenticated call signalling.
-- Message payloads remain client-encrypted; this schema stores opaque ciphertext only.
create table if not exists public.chat_groups (
  id uuid primary key default gen_random_uuid(),
  title text not null check (length(btrim(title)) between 1 and 80),
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.chat_group_members (
  group_id uuid not null references public.chat_groups(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null default 'member' check (role in ('owner','admin','member')),
  joined_at timestamptz not null default now(),
  left_at timestamptz,
  primary key (group_id,user_id)
);
create index if not exists chat_group_members_user_active_idx on public.chat_group_members(user_id,group_id) where left_at is null;
create table if not exists public.chat_group_messages (
  id uuid primary key,
  group_id uuid not null references public.chat_groups(id) on delete cascade,
  sender_id uuid not null references auth.users(id) on delete cascade,
  encrypted_envelope jsonb not null,
  sent_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
create index if not exists chat_group_messages_group_time_idx on public.chat_group_messages(group_id,sent_at desc);
create table if not exists public.chat_group_message_receipts (
  message_id uuid not null references public.chat_group_messages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  status text not null check (status in ('delivered','read')),
  occurred_at timestamptz not null default now(),
  primary key (message_id,user_id,status)
);
create table if not exists public.call_rooms (
  id uuid primary key default gen_random_uuid(),
  group_id uuid references public.chat_groups(id) on delete cascade,
  direct_peer_id uuid references auth.users(id) on delete cascade,
  created_by uuid not null references auth.users(id) on delete cascade,
  media_type text not null check (media_type in ('audio','video')),
  status text not null default 'ringing' check (status in ('ringing','active','ended')),
  created_at timestamptz not null default now(),
  ended_at timestamptz,
  check ((group_id is not null) <> (direct_peer_id is not null))
);
create index if not exists call_rooms_group_active_idx on public.call_rooms(group_id,created_at desc) where status <> 'ended';
create table if not exists public.call_participants (
  room_id uuid not null references public.call_rooms(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  joined_at timestamptz,
  left_at timestamptz,
  primary key (room_id,user_id)
);
create table if not exists public.call_signals (
  id bigint generated always as identity primary key,
  room_id uuid not null references public.call_rooms(id) on delete cascade,
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  signal jsonb not null,
  created_at timestamptz not null default now(),
  check (sender_id <> recipient_id)
);
create index if not exists call_signals_recipient_idx on public.call_signals(recipient_id,room_id,id);

create schema if not exists private;
create or replace function private.is_group_member(p_group_id uuid)
returns boolean language sql stable security definer set search_path=''
as $func$
 select exists(select 1 from public.chat_group_members m where m.group_id=p_group_id and m.user_id=(select auth.uid()) and m.left_at is null);
$func$;
create or replace function private.is_group_admin(p_group_id uuid)
returns boolean language sql stable security definer set search_path=''
as $func$
 select exists(select 1 from public.chat_group_members m where m.group_id=p_group_id and m.user_id=(select auth.uid()) and m.role in ('owner','admin') and m.left_at is null);
$func$;
create or replace function private.is_call_participant(p_room_id uuid)
returns boolean language sql stable security definer set search_path=''
as $func$
 select exists(select 1 from public.call_participants p where p.room_id=p_room_id and p.user_id=(select auth.uid()));
$func$;
create or replace function private.is_call_member_by_contact(p_peer_id uuid)
returns boolean language sql stable security definer set search_path=''
as $func$
 select coalesce(private.is_contact_pair(p_peer_id),false) and coalesce(public.can_message_user(p_peer_id),true);
$func$;
create or replace function private.is_call_member(p_room_id uuid,p_user_id uuid)
returns boolean language sql stable security definer set search_path=''
as $func$
 select exists(select 1 from public.call_participants p where p.room_id=p_room_id and p.user_id=p_user_id);
$func$;
create or replace function private.can_view_group_message(p_message_id uuid)
returns boolean language sql stable security definer set search_path=''
as $func$
 select exists(select 1 from public.chat_group_messages msg join public.chat_group_members m on m.group_id=msg.group_id where msg.id=p_message_id and m.user_id=(select auth.uid()) and m.left_at is null);
$func$;
create or replace function private.can_read_group_message(p_message_id uuid)
returns boolean language sql stable security definer set search_path=''
as $func$
 select exists(select 1 from public.chat_group_messages msg join public.chat_group_members m on m.group_id=msg.group_id where msg.id=p_message_id and m.user_id=(select auth.uid()) and m.left_at is null and msg.sender_id <> (select auth.uid()));
$func$;
revoke all on function private.is_group_member(uuid),private.is_group_admin(uuid),private.is_call_participant(uuid),private.is_call_member(uuid,uuid),private.is_call_member_by_contact(uuid),private.can_view_group_message(uuid),private.can_read_group_message(uuid) from public,anon;
grant execute on function private.is_group_member(uuid),private.is_group_admin(uuid),private.is_call_participant(uuid),private.is_call_member(uuid,uuid),private.is_call_member_by_contact(uuid),private.can_view_group_message(uuid),private.can_read_group_message(uuid) to authenticated;

create or replace function public.leave_chat_group(p_group_id uuid)
returns void language plpgsql security definer set search_path=''
as $func$
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 update public.chat_group_members set left_at=now()
 where group_id=p_group_id and user_id=auth.uid() and left_at is null;
 if not found then raise exception 'Active group membership not found'; end if;
end;
$func$;
revoke all on function public.leave_chat_group(uuid) from public,anon;
grant execute on function public.leave_chat_group(uuid) to authenticated;

create or replace function public.create_chat_group(p_title text,p_member_ids uuid[])
returns uuid language plpgsql security definer set search_path=''
as $func$
declare v_user uuid := auth.uid(); v_group uuid;
begin
 if v_user is null then raise exception 'Authentication required'; end if;
 if p_title is null or length(btrim(p_title)) not between 1 and 80 then raise exception 'Group title must contain 1-80 characters'; end if;
 if coalesce(cardinality(p_member_ids),0)>99 then raise exception 'A group can contain at most 100 members'; end if;
 if exists (
   select 1 from unnest(coalesce(p_member_ids,'{}'::uuid[])) member_id
   where member_id is not null and member_id<>v_user
     and (not coalesce(private.is_contact_pair(member_id),false) or not coalesce(public.can_message_user(member_id),false))
 ) then raise exception 'Every group member must be an eligible contact'; end if;
 insert into public.chat_groups(title,created_by) values(btrim(p_title),v_user) returning id into v_group;
 insert into public.chat_group_members(group_id,user_id,role) values(v_group,v_user,'owner');
 insert into public.chat_group_members(group_id,user_id,role)
 select v_group,member_id,'member' from (select distinct unnest(coalesce(p_member_ids,'{}'::uuid[])) member_id) ids
 where member_id is not null and member_id<>v_user;
 return v_group;
end;
$func$;
revoke all on function public.create_chat_group(text,uuid[]) from public,anon;
grant execute on function public.create_chat_group(text,uuid[]) to authenticated;

alter table public.chat_groups enable row level security;
alter table public.chat_group_members enable row level security;
alter table public.chat_group_messages enable row level security;
alter table public.chat_group_message_receipts enable row level security;
alter table public.call_rooms enable row level security;
alter table public.call_participants enable row level security;
alter table public.call_signals enable row level security;

drop policy if exists chat_groups_member_select on public.chat_groups;
create policy chat_groups_member_select on public.chat_groups for select to authenticated using(private.is_group_member(id));
drop policy if exists chat_groups_creator_insert on public.chat_groups;
create policy chat_groups_creator_insert on public.chat_groups for insert to authenticated with check(created_by=(select auth.uid()));

drop policy if exists chat_group_members_select on public.chat_group_members;
create policy chat_group_members_select on public.chat_group_members for select to authenticated using(user_id=(select auth.uid()) or private.is_group_member(group_id));
drop policy if exists chat_group_members_insert on public.chat_group_members;
create policy chat_group_members_insert on public.chat_group_members for insert to authenticated with check(private.is_group_admin(group_id));
drop policy if exists chat_group_members_update on public.chat_group_members;
create policy chat_group_members_update on public.chat_group_members for update to authenticated using(private.is_group_admin(group_id)) with check(private.is_group_admin(group_id));

drop policy if exists chat_group_messages_member_select on public.chat_group_messages;
create policy chat_group_messages_member_select on public.chat_group_messages for select to authenticated using(private.is_group_member(group_id));
drop policy if exists chat_group_messages_member_insert on public.chat_group_messages;
create policy chat_group_messages_member_insert on public.chat_group_messages for insert to authenticated with check(sender_id=(select auth.uid()) and private.is_group_member(group_id));

drop policy if exists chat_group_receipts_member_select on public.chat_group_message_receipts;
create policy chat_group_receipts_member_select on public.chat_group_message_receipts for select to authenticated using(private.can_view_group_message(message_id));
drop policy if exists chat_group_receipts_self_insert on public.chat_group_message_receipts;
create policy chat_group_receipts_self_insert on public.chat_group_message_receipts for insert to authenticated with check(user_id=(select auth.uid()) and private.can_read_group_message(message_id));

drop policy if exists call_rooms_participant_select on public.call_rooms;
create policy call_rooms_participant_select on public.call_rooms for select to authenticated using(private.is_call_participant(id) or (group_id is not null and private.is_group_member(group_id)) or direct_peer_id=(select auth.uid()));
drop policy if exists call_rooms_creator_insert on public.call_rooms;
create policy call_rooms_creator_insert on public.call_rooms for insert to authenticated with check(created_by=(select auth.uid()) and ((group_id is not null and private.is_group_member(group_id)) or (direct_peer_id is not null and direct_peer_id<>(select auth.uid()) and private.is_call_member_by_contact(direct_peer_id))));
drop policy if exists call_rooms_participant_update on public.call_rooms;
create policy call_rooms_participant_update on public.call_rooms for update to authenticated using(private.is_call_participant(id)) with check(private.is_call_participant(id));
drop policy if exists call_rooms_creator_delete on public.call_rooms;
create policy call_rooms_creator_delete on public.call_rooms for delete to authenticated using(created_by=(select auth.uid()));

drop policy if exists call_participants_insert on public.call_participants;
create policy call_participants_insert on public.call_participants for insert to authenticated with check(
 (user_id=(select auth.uid()) and exists(select 1 from public.call_rooms r where r.id=room_id and (r.direct_peer_id=(select auth.uid()) or (r.group_id is not null and private.is_group_member(r.group_id)))))
 or exists(select 1 from public.call_rooms r where r.id=room_id and r.created_by=(select auth.uid())
   and ((r.group_id is not null and private.is_group_member(r.group_id)) or (r.direct_peer_id is not null and private.is_call_member_by_contact(r.direct_peer_id))))
);
drop policy if exists call_participants_select on public.call_participants;
create policy call_participants_select on public.call_participants for select to authenticated using(private.is_call_participant(room_id) or exists(select 1 from public.call_rooms r where r.id=room_id and (r.group_id is not null and private.is_group_member(r.group_id) or r.direct_peer_id=(select auth.uid()))));
drop policy if exists call_participants_update on public.call_participants;
create policy call_participants_update on public.call_participants for update to authenticated using(user_id=(select auth.uid())) with check(user_id=(select auth.uid()));

drop policy if exists call_signals_sender_insert on public.call_signals;
create policy call_signals_sender_insert on public.call_signals for insert to authenticated with check(sender_id=(select auth.uid()) and private.is_call_participant(room_id) and private.is_call_member(room_id,recipient_id));
drop policy if exists call_signals_participant_select on public.call_signals;
create policy call_signals_participant_select on public.call_signals for select to authenticated using(recipient_id=(select auth.uid()) or sender_id=(select auth.uid()));

grant select on public.chat_groups to authenticated;
grant select,insert,update on public.chat_group_members to authenticated;
grant select,insert on public.chat_group_messages to authenticated;
grant select,insert on public.chat_group_message_receipts to authenticated;
grant select,insert,update,delete on public.call_rooms to authenticated;
grant select,insert,update on public.call_participants to authenticated;
grant select,insert on public.call_signals to authenticated;
grant usage,select on sequence public.call_signals_id_seq to authenticated;

-- Enable changefeeds for the tables consumed by the client stream APIs when the
-- standard Supabase Realtime publication exists.
do $publication$
declare t text;
begin
 if exists(select 1 from pg_publication where pubname='supabase_realtime') then
  foreach t in array array['chat_group_messages','chat_group_message_receipts','chat_group_members','call_participants','call_signals','call_rooms'] loop
   if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename=t) then
    execute format('alter publication supabase_realtime add table public.%I',t);
   end if;
  end loop;
 end if;
end;
$publication$;

-- Per-recipient wrapped group keys. The server never receives a plaintext group key.
create table if not exists public.chat_group_key_envelopes (
  group_id uuid not null references public.chat_groups(id) on delete cascade,
  key_version integer not null check (key_version > 0),
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  nonce text not null,
  mac text not null,
  ciphertext text not null,
  created_at timestamptz not null default now(),
  primary key (group_id,key_version,recipient_id)
);
alter table public.chat_group_key_envelopes enable row level security;
drop policy if exists chat_group_key_recipient_select on public.chat_group_key_envelopes;
create policy chat_group_key_recipient_select on public.chat_group_key_envelopes
 for select to authenticated using(recipient_id=(select auth.uid()) and private.is_group_member(group_id));
drop policy if exists chat_group_key_owner_insert on public.chat_group_key_envelopes;
create policy chat_group_key_owner_insert on public.chat_group_key_envelopes
 for insert to authenticated with check(sender_id=(select auth.uid()) and private.is_group_admin(group_id) and private.is_group_member(group_id) and exists(select 1 from public.chat_group_members m where m.group_id=chat_group_key_envelopes.group_id and m.user_id=chat_group_key_envelopes.recipient_id and m.left_at is null));
grant select,insert on public.chat_group_key_envelopes to authenticated;
