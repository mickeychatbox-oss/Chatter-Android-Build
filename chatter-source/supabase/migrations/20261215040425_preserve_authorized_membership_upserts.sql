-- Preserve the app's participant upsert workflow while constraining the target room.
GRANT UPDATE ON public.call_participants TO authenticated;
DROP POLICY IF EXISTS call_participants_update ON public.call_participants;
CREATE POLICY call_participants_update
ON public.call_participants
FOR UPDATE TO authenticated
USING (user_id = (SELECT auth.uid()))
WITH CHECK (
  user_id = (SELECT auth.uid())
  AND EXISTS (
    SELECT 1
    FROM public.call_rooms r
    WHERE r.id = room_id
      AND (
        (r.direct_peer_id = (SELECT auth.uid()))
        OR (
          r.group_id IS NOT NULL
          AND private.is_group_member(r.group_id)
          AND EXISTS (
            SELECT 1 FROM public.chat_group_members gm
            WHERE gm.group_id = r.group_id
              AND gm.user_id = (SELECT auth.uid())
              AND gm.left_at IS NULL
          )
        )
        OR (
          r.created_by = (SELECT auth.uid())
          AND r.direct_peer_id IS NOT NULL
          AND COALESCE(private.is_call_member_by_contact(r.direct_peer_id), false)
        )
      )
  )
);

-- Group member upsert relies on table-level UPDATE for conflict resolution.
GRANT UPDATE ON public.chat_group_members TO authenticated;
