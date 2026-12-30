CREATE TABLE IF NOT EXISTS public.push_dispatches (
  envelope_id uuid PRIMARY KEY REFERENCES public.message_envelopes(id) ON DELETE CASCADE,
  sender_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  dispatched_at timestamptz NOT NULL DEFAULT now(),
  sent_count integer NOT NULL DEFAULT 0 CHECK (sent_count >= 0),
  failed_count integer NOT NULL DEFAULT 0 CHECK (failed_count >= 0),
  status text NOT NULL DEFAULT 'claimed' CHECK (status IN ('claimed','sent','partial','failed'))
);
ALTER TABLE public.push_dispatches ENABLE ROW LEVEL SECURITY;
REVOKE ALL PRIVILEGES ON public.push_dispatches FROM anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.push_dispatches TO service_role;
