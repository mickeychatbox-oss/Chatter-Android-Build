CREATE OR REPLACE FUNCTION private.guard_group_member_identity()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NEW.group_id IS DISTINCT FROM OLD.group_id
     OR NEW.user_id IS DISTINCT FROM OLD.user_id THEN
    RAISE EXCEPTION 'Group membership identity cannot be changed.'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.guard_group_member_identity() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS guard_group_member_identity ON public.chat_group_members;
CREATE TRIGGER guard_group_member_identity
BEFORE UPDATE ON public.chat_group_members
FOR EACH ROW
EXECUTE FUNCTION private.guard_group_member_identity();
