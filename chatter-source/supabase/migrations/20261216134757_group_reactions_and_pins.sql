-- Group message reactions and admin-managed pinned messages.
CREATE TABLE IF NOT EXISTS public.chat_group_message_reactions (
  message_id uuid NOT NULL REFERENCES public.chat_group_messages(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  emoji text NOT NULL CHECK (length(emoji) BETWEEN 1 AND 16),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(message_id,user_id,emoji)
);
ALTER TABLE public.chat_group_message_reactions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS group_reactions_member_read ON public.chat_group_message_reactions;
CREATE POLICY group_reactions_member_read ON public.chat_group_message_reactions
 FOR SELECT TO authenticated USING(EXISTS(
   SELECT 1 FROM public.chat_group_messages msg
   WHERE msg.id=chat_group_message_reactions.message_id
     AND private.is_group_member(msg.group_id)
 ));
DROP POLICY IF EXISTS group_reactions_self_insert ON public.chat_group_message_reactions;
CREATE POLICY group_reactions_self_insert ON public.chat_group_message_reactions
 FOR INSERT TO authenticated WITH CHECK(user_id=(SELECT auth.uid()) AND EXISTS(
   SELECT 1 FROM public.chat_group_messages msg
   WHERE msg.id=chat_group_message_reactions.message_id
     AND private.is_group_member(msg.group_id)
 ));
DROP POLICY IF EXISTS group_reactions_self_delete ON public.chat_group_message_reactions;
CREATE POLICY group_reactions_self_delete ON public.chat_group_message_reactions
 FOR DELETE TO authenticated USING(user_id=(SELECT auth.uid()) AND EXISTS(
   SELECT 1 FROM public.chat_group_messages msg
   WHERE msg.id=chat_group_message_reactions.message_id
     AND private.is_group_member(msg.group_id)
 ));
GRANT SELECT,INSERT,DELETE ON public.chat_group_message_reactions TO authenticated;

CREATE TABLE IF NOT EXISTS public.chat_group_pins (
  group_id uuid NOT NULL REFERENCES public.chat_groups(id) ON DELETE CASCADE,
  message_id uuid NOT NULL REFERENCES public.chat_group_messages(id) ON DELETE CASCADE,
  pinned_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(group_id,message_id)
);
ALTER TABLE public.chat_group_pins ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS group_pins_member_read ON public.chat_group_pins;
CREATE POLICY group_pins_member_read ON public.chat_group_pins
 FOR SELECT TO authenticated USING(private.is_group_member(group_id));
DROP POLICY IF EXISTS group_pins_admin_insert ON public.chat_group_pins;
CREATE POLICY group_pins_admin_insert ON public.chat_group_pins
 FOR INSERT TO authenticated WITH CHECK(
   pinned_by=(SELECT auth.uid()) AND private.is_group_admin(group_id)
   AND EXISTS(SELECT 1 FROM public.chat_group_messages msg WHERE msg.id=message_id AND msg.group_id=chat_group_pins.group_id)
 );
DROP POLICY IF EXISTS group_pins_admin_delete ON public.chat_group_pins;
CREATE POLICY group_pins_admin_delete ON public.chat_group_pins
 FOR DELETE TO authenticated USING(private.is_group_admin(group_id));
GRANT SELECT,INSERT,DELETE ON public.chat_group_pins TO authenticated;

DO $publication$
BEGIN
 IF EXISTS(SELECT 1 FROM pg_publication WHERE pubname='supabase_realtime') THEN
  IF NOT EXISTS(SELECT 1 FROM pg_publication_tables WHERE pubname='supabase_realtime' AND schemaname='public' AND tablename='chat_group_message_reactions') THEN
   ALTER PUBLICATION supabase_realtime ADD TABLE public.chat_group_message_reactions;
  END IF;
  IF NOT EXISTS(SELECT 1 FROM pg_publication_tables WHERE pubname='supabase_realtime' AND schemaname='public' AND tablename='chat_group_pins') THEN
   ALTER PUBLICATION supabase_realtime ADD TABLE public.chat_group_pins;
  END IF;
 END IF;
END;
$publication$;
