-- Minimal stand-in for the Supabase schema (roles, auth.uid(), rr_ tables
-- and helpers) so migration-008 can be tested on a plain local Postgres.
-- See migrations/tests/README.md.
do $$ begin create role anon nologin; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated nologin; exception when duplicate_object then null; end $$;
create schema auth;
create table auth.users (id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated;
grant usage on schema public to anon, authenticated;
create table rr_players (id uuid primary key default gen_random_uuid(), full_name text not null);
create table rr_events (id uuid primary key default gen_random_uuid(), name text, sport text, mode text, status text, scoring_template jsonb);
create table rr_matches (id uuid primary key default gen_random_uuid(), event_id uuid references rr_events(id), stage text default 'group_rr', round int, court int,
  side_a_player_ids uuid[], side_b_player_ids uuid[], status text not null default 'scheduled', winner_side text, scores jsonb,
  scheduled_at timestamptz, completed_at timestamptz, created_at timestamptz default now(), updated_at timestamptz default now());
create table rr_memberships (user_id uuid, role text);
create table rr_event_collaborators (user_id uuid, event_id uuid);
create function rr_is_admin() returns boolean language sql stable as $$ select exists (select 1 from rr_memberships where user_id = auth.uid() and role='admin') $$;
create function rr_can_score(_event_id uuid) returns boolean language sql stable as $$ select rr_is_admin() or exists (select 1 from rr_event_collaborators ec join rr_memberships m on m.user_id=ec.user_id where ec.user_id=auth.uid() and ec.event_id=_event_id and m.role='organizer') $$;
alter table rr_matches enable row level security;
create policy s on rr_matches for select using (rr_is_admin());
create policy u on rr_matches for update using (rr_can_score(event_id)) with check (rr_can_score(event_id));
grant select, update on rr_matches to authenticated;
grant select, update on all tables in schema public to authenticated;
