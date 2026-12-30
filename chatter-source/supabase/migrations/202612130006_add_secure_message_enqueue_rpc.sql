-- Route encrypted message inserts through a narrowly scoped authenticated RPC.
-- The table remains RLS-protected; the function validates caller and contact pair.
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
  if not private.is_contact_pair(target_recipient_id) then
    raise exception 'recipient is not an approved contact' using errcode = '42501';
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

create or replace function public.enqueue_message_envelope(
  target_recipient_id uuid,
  target_client_message_id uuid,
  target_ciphertext text,
  target_nonce text,
  target_protocol_version smallint
)
returns uuid
language sql
security invoker
set search_path = ''
as $function$
  select private.enqueue_message_envelope(
    target_recipient_id,
    target_client_message_id,
    target_ciphertext,
    target_nonce,
    target_protocol_version
  );
$function$;

revoke all on function public.enqueue_message_envelope(uuid, uuid, text, text, smallint) from public, anon;
grant execute on function public.enqueue_message_envelope(uuid, uuid, text, text, smallint) to authenticated;
