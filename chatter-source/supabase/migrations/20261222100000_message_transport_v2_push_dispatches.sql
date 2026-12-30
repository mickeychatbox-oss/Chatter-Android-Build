-- Idempotent, per-logical-message push dispatch tracking for encrypted transport v2.
-- The table contains routing/dispatch metadata only; no message plaintext or ciphertext.
create table if not exists public.message_transport_v2_push_dispatches (
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  client_message_id uuid not null,
  sent_count integer not null default 0 check (sent_count >= 0),
  failed_count integer not null default 0 check (failed_count >= 0),
  status text not null default 'claimed'
    check (status in ('claimed', 'sent', 'partial', 'failed')),
  failed_device_ids uuid[] not null default '{}'::uuid[],
  dispatched_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  primary key (sender_id, client_message_id)
);

alter table public.message_transport_v2_push_dispatches enable row level security;
revoke all on public.message_transport_v2_push_dispatches from public, anon, authenticated;
grant all on public.message_transport_v2_push_dispatches to service_role;
