CREATE OR REPLACE FUNCTION private.is_call_participant(p_room_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.call_participants p
    WHERE p.room_id = p_room_id
      AND p.user_id = (SELECT auth.uid())
      AND p.left_at IS NULL
  );
$$;
