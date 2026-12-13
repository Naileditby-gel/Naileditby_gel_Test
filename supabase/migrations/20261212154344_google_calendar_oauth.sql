create table if not exists public.google_calendar_oauth_states (
  state_hash text primary key,
  owner_user_id uuid not null references auth.users(id) on delete cascade,
  return_to text not null,
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);
alter table public.google_calendar_oauth_states enable row level security;
revoke all on public.google_calendar_oauth_states from anon, authenticated;
grant all on public.google_calendar_oauth_states to service_role;

create table if not exists public.google_calendar_connections (
  owner_user_id uuid primary key references auth.users(id) on delete cascade,
  connected_email text not null,
  refresh_token text not null,
  access_token text,
  access_token_expires_at timestamptz,
  calendar_id text not null default 'primary',
  granted_scope text,
  connected_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.google_calendar_connections enable row level security;
revoke all on public.google_calendar_connections from anon, authenticated;
grant all on public.google_calendar_connections to service_role;
