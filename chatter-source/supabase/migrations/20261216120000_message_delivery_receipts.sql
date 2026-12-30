create table if not exists public.message_delivery_receipts (
  message_id uuid primary key,
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  status text not null check (status in ('delivered', 'read')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint message_delivery_receipts_distinct_users check (sender_id <> recipient_id)
);

create index if not exists message_delivery_receipts_sender_recipient_idx
  on public.message_delivery_receipts (sender_id, recipient_id);

alter table public.message_delivery_receipts enable row level security;

drop policy if exists "conversation participants can view message receipts" on public.message_delivery_receipts;
create policy "conversation participants can view message receipts"
on public.message_delivery_receipts for select to authenticated
using (auth.uid() = sender_id or auth.uid() = recipient_id);

drop policy if exists "recipients can create message receipts" on public.message_delivery_receipts;
create policy "recipients can create message receipts"
on public.message_delivery_receipts for insert to authenticated
with check (auth.uid() = recipient_id and coalesce(public.can_message_user(sender_id), false));

drop policy if exists "recipients can update message receipts" on public.message_delivery_receipts;
create policy "recipients can update message receipts"
on public.message_delivery_receipts for update to authenticated
using (auth.uid() = recipient_id)
with check (auth.uid() = recipient_id and coalesce(public.can_message_user(sender_id), false));

create or replace function public.record_message_receipt(
  target_sender_id uuid,
  target_message_id uuid,
  target_status text
)
returns void
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  current_user_id uuid := auth.uid();
begin
  if current_user_id is null then
    raise exception 'Authentication required';
  end if;
  if target_sender_id is null or target_sender_id = current_user_id then
    raise exception 'Invalid receipt sender';
  end if;
  if target_message_id is null or target_status not in ('delivered', 'read') then
    raise exception 'Invalid receipt';
  end if;
  if not coalesce(public.can_message_user(target_sender_id), false) then
    raise exception 'Conversation is not available';
  end if;

  insert into public.message_delivery_receipts (
    message_id, sender_id, recipient_id, status
  ) values (
    target_message_id, target_sender_id, current_user_id, target_status
  )
  on conflict (message_id) do update
    set status = case
      when public.message_delivery_receipts.status = 'read' then 'read'
      when excluded.status = 'read' then 'read'
      else 'delivered'
    end,
    updated_at = now()
    where public.message_delivery_receipts.sender_id = excluded.sender_id
      and public.message_delivery_receipts.recipient_id = excluded.recipient_id;
end;
$function$;

revoke all on function public.record_message_receipt(uuid, uuid, text) from public, anon;
grant execute on function public.record_message_receipt(uuid, uuid, text) to authenticated;
grant select, insert, update on public.message_delivery_receipts to authenticated;

do $publication$
begin
  if not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'message_delivery_receipts'
  ) then
    alter publication supabase_realtime add table public.message_delivery_receipts;
  end if;
end
$publication$;
