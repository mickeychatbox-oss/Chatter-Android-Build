-- Call lifecycle must be managed through the authorization-checked leave_call_room RPC.
-- Direct row deletion could bypass end-of-call participant cleanup.
DROP POLICY IF EXISTS call_rooms_creator_delete ON public.call_rooms;
REVOKE DELETE ON TABLE public.call_rooms FROM PUBLIC, anon, authenticated;
