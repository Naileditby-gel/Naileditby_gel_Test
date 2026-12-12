-- The social appointment form can run in a browser that already has an
-- authenticated Supabase session (for example, Gel's admin tab shares storage).
-- Keep the narrow SECURITY DEFINER RPC available to both public visitors and
-- authenticated clients; the function still performs all validation,
-- collision checks, blocked-time checks, and inserts only a scheduled social row.
grant execute on function public.create_social_scheduled_appointment(text,text,text,text,date,text)
to anon, authenticated;
