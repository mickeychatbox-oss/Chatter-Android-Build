-- User-controlled blocking and abuse reporting for direct conversations.
create table if not exists public.user_blocks (
  blocker_id uuid not null references auth.users(id) on delete cascade,
  blocked_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  constraint user_blocks_no_self_block check (blocker_id <> blocked_id)
);

create index if not exists user_blocks_blocked_lookup_idx
  on public.user_blocks (blocked_id, blocker_id);

alter table public.user_blocks enable row level security;
revoke all on public.user_blocks from public, anon;
grant select on public.user_blocks to authenticated;

drop policy if exists "Users can view blocks they created" on public.user_blocks;
create policy "Users can view blocks they created"
  on public.user_blocks for select to authenticated
  using (blocker_id = (select auth.uid()));

create table if not exists public.user_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references auth.users(id) on delete cascade,
  reported_user_id uuid not null references auth.users(id) on delete cascade,
  reason text not null check (reason in ('spam', 'harassment', 'impersonation', 'inappropriate_content', 'other')),
  details text not null default '',
  created_at timestamptz not null default now(),
  status text not null default 'open' check (status in ('open', 'reviewing', 'resolved', 'dismissed')),
  constraint user_reports_no_self_report check (reporter_id <> reported_user_id),
  constraint user_reports_details_limit check (char_length(details) <= 1000)
);

create index if not exists user_reports_review_queue_idx
  on public.user_reports (status, created_at);

alter table public.user_reports enable row level security;
revoke all on public.user_reports from public, anon;
grant select, insert on public.user_reports to authenticated;

drop policy if exists "Users can submit reports" on public.user_reports;
create policy "Users can submit reports"
  on public.user_reports for insert to authenticated
  with check (reporter_id = (select auth.uid()) and reported_user_id <> (select auth.uid()) and status = 'open');

drop policy if exists "Users can view reports they submitted" on public.user_reports;
create policy "Users can view reports they submitted"
  on public.user_reports for select to authenticated
  using (reporter_id = (select auth.uid()));

create or replace function private.block_user(target_user_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  owner_id uuid := auth.uid();
begin
  if owner_id is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  if target_user_id is null or target_user_id = owner_id then
    raise exception 'invalid user to block' using errcode = '22023';
  end if;

  insert into public.user_blocks (blocker_id, blocked_id)
  values (owner_id, target_user_id)
  on conflict (blocker_id, blocked_id) do nothing;

  -- Remove undelivered encrypted envelopes in both directions.
  delete from public.message_envelopes
   where (sender_id = owner_id and recipient_id = target_user_id)
      or (sender_id = target_user_id and recipient_id = owner_id);
end;
$function$;

create or replace function public.block_user(target_user_id uuid)
returns void
language sql
security invoker
set search_path = ''
as $function$
  select private.block_user(target_user_id);
$function$;

create or replace function private.unblock_user(target_user_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  owner_id uuid := auth.uid();
begin
  if owner_id is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  delete from public.user_blocks
   where blocker_id = owner_id and blocked_id = target_user_id;
end;
$function$;

create or replace function public.unblock_user(target_user_id uuid)
returns void
language sql
security invoker
set search_path = ''
as $function$
  select private.unblock_user(target_user_id);
$function$;

revoke all on function private.block_user(uuid) from public, anon;
revoke all on function private.unblock_user(uuid) from public, anon;
grant execute on function private.block_user(uuid) to authenticated;
grant execute on function private.unblock_user(uuid) to authenticated;
revoke all on function public.block_user(uuid) from public, anon;
revoke all on function public.unblock_user(uuid) from public, anon;
grant execute on function public.block_user(uuid) to authenticated;
grant execute on function public.unblock_user(uuid) to authenticated;

-- A block prevents new encryption sessions and durable message enqueue in either direction.
create or replace function public.get_contact_encryption_public_key(target_user_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $function$
declare
  result_key text;
  owner_id uuid := auth.uid();
begin
  if owner_id is null then
    raise exception 'authentication required';
  end if;
  if target_user_id is null or private.is_contact_pair(target_user_id) is not true then
    raise exception 'not an approved contact';
  end if;
  if exists (
    select 1 from public.user_blocks b
     where (b.blocker_id = owner_id and b.blocked_id = target_user_id)
        or (b.blocker_id = target_user_id and b.blocked_id = owner_id)
  ) then
    raise exception 'this conversation is blocked' using errcode = '42501';
  end if;
  select p.encryption_public_key into result_key
    from public.profiles p
   where p.id = target_user_id;
  return result_key;
end;
$function$;

revoke all on function public.get_contact_encryption_public_key(uuid) from public, anon;
grant execute on function public.get_contact_encryption_public_key(uuid) to authenticated;

create or replace function private.enqueue_message_envelope(
  target_recipient_id uuid,
  target_client_message_id uuid,
  target_ciphertext text,
  target_nonce text,
  target_protocol_version smallint
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  sender uuid := auth.uid();
  inserted_id uuid;
begin
  if sender is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  if target_recipient_id is null or target_recipient_id = sender then
    raise exception 'invalid recipient' using errcode = '22023';
  end if;
  if private.is_contact_pair(target_recipient_id) is not true then
    raise exception 'recipient is not an approved contact' using errcode = '42501';
  end if;
  if exists (
    select 1 from public.user_blocks b
     where (b.blocker_id = sender and b.blocked_id = target_recipient_id)
        or (b.blocker_id = target_recipient_id and b.blocked_id = sender)
  ) then
    raise exception 'this conversation is blocked' using errcode = '42501';
  end if;
  if target_client_message_id is null then
    raise exception 'client message id is required' using errcode = '22023';
  end if;
  if target_ciphertext is null or octet_length(target_ciphertext) < 1
     or octet_length(target_ciphertext) > 65536 then
    raise exception 'invalid encrypted payload size' using errcode = '22023';
  end if;
  if target_nonce is null or char_length(target_nonce) < 16
     or char_length(target_nonce) > 128 then
    raise exception 'invalid nonce length' using errcode = '22023';
  end if;
  if target_protocol_version is null or target_protocol_version < 1 then
    raise exception 'invalid protocol version' using errcode = '22023';
  end if;

  insert into public.message_envelopes (
    sender_id, recipient_id, client_message_id, ciphertext, nonce, protocol_version
  ) values (
    sender, target_recipient_id, target_client_message_id,
    target_ciphertext, target_nonce, target_protocol_version
  )
  returning id into inserted_id;

  return inserted_id;
end;
$function$;

revoke all on function private.enqueue_message_envelope(uuid, uuid, text, text, smallint) from public, anon;
grant execute on function private.enqueue_message_envelope(uuid, uuid, text, text, smallint) to authenticated;


create or replace function public.can_message_user(target_user_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  owner_id uuid := auth.uid();
begin
  if owner_id is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  if target_user_id is null or target_user_id = owner_id then
    return false;
  end if;
  if private.is_contact_pair(target_user_id) is not true then
    return false;
  end if;
  return not exists (
    select 1 from public.user_blocks b
     where (b.blocker_id = owner_id and b.blocked_id = target_user_id)
        or (b.blocker_id = target_user_id and b.blocked_id = owner_id)
  );
end;
$function$;

revoke all on function public.can_message_user(uuid) from public, anon;
grant execute on function public.can_message_user(uuid) to authenticated;
