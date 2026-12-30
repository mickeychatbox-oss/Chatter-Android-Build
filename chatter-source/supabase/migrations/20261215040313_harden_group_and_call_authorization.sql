-- Group membership writes must preserve contact and block rules.
DROP POLICY IF EXISTS chat_group_members_insert ON public.chat_group_members;
CREATE POLICY chat_group_members_insert
ON public.chat_group_members
FOR INSERT TO authenticated
WITH CHECK (
  private.is_group_admin(group_id)
  AND user_id <> (SELECT auth.uid())
  AND COALESCE(private.is_contact_pair(user_id), false)
  AND COALESCE(public.can_message_user(user_id), false)
);

-- Prevent group admins from changing a membership row's identity or group.
REVOKE UPDATE ON public.chat_group_members FROM authenticated;
GRANT UPDATE (role, left_at) ON public.chat_group_members TO authenticated;

-- Call participants can only be inserted for actual members of the call's group,
-- or for the exact peer of a direct call. This prevents arbitrary user IDs being
-- added to a direct-call participant list by its creator.
DROP POLICY IF EXISTS call_participants_insert ON public.call_participants;
CREATE POLICY call_participants_insert
ON public.call_participants
FOR INSERT TO authenticated
WITH CHECK (
  (
    user_id = (SELECT auth.uid())
    AND EXISTS (
      SELECT 1
      FROM public.call_rooms r
      WHERE r.id = room_id
        AND r.group_id IS NOT NULL
        AND private.is_group_member(r.group_id)
        AND EXISTS (
          SELECT 1 FROM public.chat_group_members gm
          WHERE gm.group_id = r.group_id
            AND gm.user_id = (SELECT auth.uid())
            AND gm.left_at IS NULL
        )
    )
  )
  OR EXISTS (
    SELECT 1
    FROM public.call_rooms r
    WHERE r.id = room_id
      AND r.created_by = (SELECT auth.uid())
      AND (
        (
          r.direct_peer_id IS NOT NULL
          AND user_id = r.direct_peer_id
          AND user_id <> (SELECT auth.uid())
          AND COALESCE(private.is_call_member_by_contact(r.direct_peer_id), false)
        )
        OR (
          r.group_id IS NOT NULL
          AND private.is_group_member(r.group_id)
          AND EXISTS (
            SELECT 1 FROM public.chat_group_members gm
            WHERE gm.group_id = r.group_id
              AND gm.user_id = call_participants.user_id
              AND gm.left_at IS NULL
          )
        )
      )
  )
);

-- Prevent participant updates from moving a user's row to another call room.
REVOKE UPDATE ON public.call_participants FROM authenticated;
GRANT UPDATE (joined_at, left_at) ON public.call_participants TO authenticated;

-- Call participants may update lifecycle fields, not room identity or ownership.
REVOKE UPDATE ON public.call_rooms FROM authenticated;
GRANT UPDATE (status, ended_at) ON public.call_rooms TO authenticated;
