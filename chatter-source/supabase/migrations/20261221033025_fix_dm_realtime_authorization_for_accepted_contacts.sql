-- Accepted contact requests are the canonical authorization source.
-- Do not additionally require a legacy user_contacts row: new contact
-- requests are not mirrored into that deprecated table.
CREATE OR REPLACE FUNCTION private.can_use_dm_topic()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  topic_value text := realtime.topic();
  first_id uuid;
  second_id uuid;
  current_id uuid := auth.uid();
  peer_id uuid;
BEGIN
  IF current_id IS NULL
     OR topic_value !~ '^dm:[0-9a-fA-F-]{36}:[0-9a-fA-F-]{36}$' THEN
    RETURN false;
  END IF;

  first_id := split_part(topic_value, ':', 2)::uuid;
  second_id := split_part(topic_value, ':', 3)::uuid;

  IF current_id <> first_id AND current_id <> second_id THEN
    RETURN false;
  END IF;

  peer_id := CASE
    WHEN current_id = first_id THEN second_id
    ELSE first_id
  END;

  -- This checks an accepted contact request and rejects blocks in
  -- either direction. It is the same gate used by durable messaging.
  RETURN COALESCE(public.can_message_user(peer_id), false);
END;
$function$;
