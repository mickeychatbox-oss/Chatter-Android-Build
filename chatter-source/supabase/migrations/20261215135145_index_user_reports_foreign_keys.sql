CREATE INDEX IF NOT EXISTS user_reports_reported_user_id_idx ON public.user_reports(reported_user_id);
CREATE INDEX IF NOT EXISTS user_reports_reporter_id_idx ON public.user_reports(reporter_id);
