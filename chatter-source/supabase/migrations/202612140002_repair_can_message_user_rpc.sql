-- Repair the contact authorization RPC used by live chat, typing, receipts,
-- WebRTC signalling, and attachment transfers.
-- This is intentionally idempotent so it can be safely applied to projects
-- where the original 202612140001 migration was only partially applied.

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
    select 1
      from public.user_blocks b
     where (b.blocker_id = owner_id and b.blocked_id = target_user_id)
        or (b.blocker_id = target_user_id and b.blocked_id = owner_id)
  );
end;
$function$;

revoke all on function public.can_message_user(uuid) from public, anon;
grant execute on function public.can_message_user(uuid) to authenticated;

-- Make PostgREST refresh its function signature cache after this migration.
notify pgrst, 'reload schema';
