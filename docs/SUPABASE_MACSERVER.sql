-- VEX Vortex — complete schema for the SELF-HOSTED Supabase on the MacServer.
--
-- Replaces running SUPABASE_{POLICIES,AUTH,TRUESKILL,MODEL_NETS,FIX_CACHE_FKS}.sql
-- against the retired cloud project: this one file creates everything the app
-- reads and writes in `public`. Idempotent — safe to re-run.
--
--   docker exec -i supabase-db psql -U postgres -d postgres -v ON_ERROR_STOP=1 \
--     < docs/SUPABASE_MACSERVER.sql
--
-- SECURITY MODEL (differs from the cloud setup on purpose)
--   The Mac's API is reachable by the whole tailnet and through a public
--   Tailscale Funnel route, and the anon key ships inside the app. So:
--     • cache tables  (seasons, events, teams, event_matches, team_skills,
--       event_awards, robotevents_cache, trueskill_ratings): anon/authenticated
--       can only READ. Only service_role writes (the server-side resync).
--       The cloud policies let anon write everything — that was open item A in
--       docs/SECURITY_REVIEW.md, closed here by construction.
--     • user_favorites: each signed-in user sees and edits only their own rows.
--     • model_nets: world-readable; only signed-in users publish (as designed).
--   There are NO foreign keys between cache tables: they mirror slices of
--   RobotEvents, one event at a time, and a single unsatisfied reference used to
--   reject a whole 500-row upsert (the team_skills=0-rows incident).

-- ── cache tables ───────────────────────────────────────────────────────────

create table if not exists public.seasons (
  id integer primary key,
  name text not null,
  program_id integer not null,
  start timestamptz,
  "end" timestamptz,
  years text,
  updated_at timestamptz default now()
);

create table if not exists public.teams (
  id integer primary key,
  number text not null,
  team_name text,
  robot_name text,
  organization text,
  location jsonb default '{}'::jsonb,
  grade text,
  registered boolean default false,
  program_id integer,
  updated_at timestamptz default now()
);
create index if not exists teams_number_idx on public.teams (number);

create table if not exists public.events (
  id integer primary key,
  sku text not null unique,
  name text not null,
  start timestamptz,
  "end" timestamptz,
  season_id integer,
  program_id integer,
  location jsonb default '{}'::jsonb,
  divisions jsonb default '[]'::jsonb,
  level text,
  ongoing boolean,
  awards_finalized boolean,
  event_type text,
  updated_at timestamptz default now()
);
create index if not exists events_season_start_idx on public.events (season_id, start desc);

create table if not exists public.event_matches (
  id integer primary key,
  event_id integer,
  division_id integer,
  round integer,
  instance integer,
  matchnum integer,
  scheduled timestamptz,
  started timestamptz,
  field text,
  scored boolean,
  name text,
  alliances jsonb not null,
  updated_at timestamptz default now()
);
create index if not exists event_matches_event_idx on public.event_matches (event_id);

create table if not exists public.event_awards (
  id integer primary key,
  event_id integer,
  team_id integer,
  name text not null,
  description text,
  type text,
  award_order integer,
  updated_at timestamptz default now()
);
create index if not exists event_awards_event_idx on public.event_awards (event_id);

create table if not exists public.team_skills (
  id integer primary key,
  team_id integer,
  season_id integer,
  event_id integer,
  type text not null,
  rank integer,
  score integer,
  attempts integer,
  max_attempts integer,
  created_at timestamptz,
  updated_at timestamptz default now()
);
create index if not exists team_skills_season_score_idx on public.team_skills (season_id, score desc);
create index if not exists team_skills_event_idx on public.team_skills (event_id);

create table if not exists public.robotevents_cache (
  id text primary key,
  data jsonb not null,
  updated_at timestamptz default now(),
  expires_at timestamptz not null
);

-- Precomputed TrueSkill (tool/push_trueskill.dart). `conservative` = mu-3*sigma
-- is the board's ranking key, materialised so the top-N slice is cut by the
-- same number it is sorted by.
create table if not exists public.trueskill_ratings (
  season_id integer not null,
  team_id integer not null,
  team_number text not null,
  mu double precision not null,
  sigma double precision not null,
  played integer not null default 0,
  updated_at timestamptz not null default now(),
  conservative double precision generated always as (mu - 3 * sigma) stored,
  primary key (season_id, team_id)
);
create index if not exists trueskill_ratings_season_conservative_idx
  on public.trueskill_ratings (season_id, conservative desc);

-- ── user-owned tables ──────────────────────────────────────────────────────

create table if not exists public.user_favorites (
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in ('team', 'event')),
  ref_id integer not null,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  primary key (user_id, kind, ref_id)
);

-- Shared prediction-model weights (see lib/services/model_tuner.dart).
create table if not exists public.model_nets (
  season_id integer not null,
  device_id text not null,
  weights text not null,
  samples integer not null default 0,
  held_out_loss double precision,
  updated_at timestamptz not null default now(),
  primary key (season_id, device_id),
  constraint model_nets_weights_len check (char_length(weights) between 40 and 4000)
);
create index if not exists model_nets_season_updated_idx
  on public.model_nets (season_id, updated_at desc);

-- ── privileges + RLS ───────────────────────────────────────────────────────

do $$
declare t text;
begin
  -- Cache tables: read for everyone, write for service_role only.
  foreach t in array array['seasons','teams','events','event_matches','event_awards',
                           'team_skills','robotevents_cache','trueskill_ratings']
  loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select on public.%I to anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
    execute format('drop policy if exists "read %1$s" on public.%1$I', t);
    execute format('create policy "read %1$s" on public.%1$I for select to anon, authenticated using (true)', t);
  end loop;
end $$;

-- Favorites: own rows only.
alter table public.user_favorites enable row level security;
revoke all on public.user_favorites from anon;
grant select, insert, update, delete on public.user_favorites to authenticated;
grant all on public.user_favorites to service_role;
drop policy if exists "own favorites select" on public.user_favorites;
create policy "own favorites select" on public.user_favorites
  for select to authenticated using (auth.uid() = user_id);
drop policy if exists "own favorites insert" on public.user_favorites;
create policy "own favorites insert" on public.user_favorites
  for insert to authenticated with check (auth.uid() = user_id);
drop policy if exists "own favorites update" on public.user_favorites;
create policy "own favorites update" on public.user_favorites
  for update to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists "own favorites delete" on public.user_favorites;
create policy "own favorites delete" on public.user_favorites
  for delete to authenticated using (auth.uid() = user_id);

-- Model nets: anyone reads, signed-in users publish.
alter table public.model_nets enable row level security;
revoke all on public.model_nets from anon, authenticated;
grant select on public.model_nets to anon, authenticated;
grant insert, update on public.model_nets to authenticated;
grant all on public.model_nets to service_role;
drop policy if exists "read shared nets" on public.model_nets;
create policy "read shared nets" on public.model_nets
  for select to anon, authenticated using (true);
drop policy if exists "publish own net" on public.model_nets;
create policy "publish own net" on public.model_nets
  for insert to authenticated with check (true);
drop policy if exists "update own net" on public.model_nets;
create policy "update own net" on public.model_nets
  for update to authenticated using (true) with check (true);

-- PostgREST caches the schema; tell it about the new tables now.
notify pgrst, 'reload schema';
