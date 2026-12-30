-- Make the encrypted message enqueue RPC safe to retry after ambiguous network failures.
-- The existing unique index on (sender_id, client_message_id) is the idempotency key.
CREATE OR REPLACE FUNCTION private.enqueue_message_envelope(
  target_recipient_id uuid,
  target_client_message_id uuid,
  target_ciphertext text,
  target_nonce text,
  target_protocol_version smallint
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  sender uuid := auth.uid();
  inserted_id uuid;
  existing public.message_envelopes%ROWTYPE;
BEGIN
  IF sender IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING errcode = '42501';
  END IF;
  IF target_recipient_id IS NULL OR target_recipient_id = sender THEN
    RAISE EXCEPTION 'invalid recipient' USING errcode = '22023';
  END IF;
  IF NOT COALESCE(public.can_message_user(target_recipient_id), false) THEN
    RAISE EXCEPTION 'recipient is blocked or is not an approved contact' USING errcode = '42501';
  END IF;
  IF target_client_message_id IS NULL THEN
    RAISE EXCEPTION 'client message id is required' USING errcode = '22023';
  END IF;
  IF target_ciphertext IS NULL OR octet_length(target_ciphertext) < 1 OR octet_length(target_ciphertext) > 65536 THEN
    RAISE EXCEPTION 'invalid encrypted payload size' USING errcode = '22023';
  END IF;
  IF target_nonce IS NULL OR char_length(target_nonce) < 16 OR char_length(target_nonce) > 128 THEN
    RAISE EXCEPTION 'invalid nonce length' USING errcode = '22023';
  END IF;
  IF target_protocol_version IS NULL OR target_protocol_version < 1 THEN
    RAISE EXCEPTION 'invalid protocol version' USING errcode = '22023';
  END IF;

  INSERT INTO public.message_envelopes(
    sender_id, recipient_id, client_message_id, ciphertext, nonce, protocol_version
  )
  VALUES (
    sender, target_recipient_id, target_client_message_id,
    target_ciphertext, target_nonce, target_protocol_version
  )
  ON CONFLICT (sender_id, client_message_id) DO NOTHING
  RETURNING id INTO inserted_id;

  IF inserted_id IS NOT NULL THEN
    RETURN inserted_id;
  END IF;

  SELECT * INTO existing
  FROM public.message_envelopes
  WHERE sender_id = sender
    AND client_message_id = target_client_message_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'message enqueue could not be resolved' USING errcode = '40001';
  END IF;

  IF existing.recipient_id IS DISTINCT FROM target_recipient_id
     OR existing.ciphertext IS DISTINCT FROM target_ciphertext
     OR existing.nonce IS DISTINCT FROM target_nonce
     OR existing.protocol_version IS DISTINCT FROM target_protocol_version THEN
    RAISE EXCEPTION 'client message id collision' USING errcode = '23505';
  END IF;

  RETURN existing.id;
END;
$function$;
