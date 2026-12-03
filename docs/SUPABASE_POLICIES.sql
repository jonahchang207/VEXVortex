-- !! SUPERSEDED (session 24) — written for the retired CLOUD Supabase project.
-- !! Do NOT run against the MacServer: use docs/SUPABASE_MACSERVER.sql instead.
-- !! (This file grants anon WRITE access, which the MacServer API — publicly
-- !!  reachable via Tailscale Funnel — must never allow.)

-- VEX Vortex — required RLS policies for the anon (publishable) key.
--
-- The app reads AND writes the cache tables with the anon key. If Row Level
-- Security is enabled on these tables without the policies below, cache
-- write-through fails silently (the app logs a warning and keeps working
-- from the API only, and the offline fallback never has data).
--
-- Run this in the Supabase SQL editor. Idempotent — safe to re-run.
-- Adjust to taste — e.g. restrict writes to authenticated users if you
-- later add sign-in.

-- Generic JSON cache (main offline-fallback store).
alter table public.robotevents_cache enable row level security;
drop policy if exists "anon read cache" on public.robotevents_cache;
create policy "anon read cache" on public.robotevents_cache
  for select using (true);
drop policy if exists "anon upsert cache" on public.robotevents_cache;
create policy "anon upsert cache" on public.robotevents_cache
  for insert with check (true);
drop policy if exists "anon update cache" on public.robotevents_cache;
create policy "anon update cache" on public.robotevents_cache
  for update using (true) with check (true);

-- Typed mirror tables (fuzzy search + season leaderboards).
alter table public.events enable row level security;
drop policy if exists "anon read events" on public.events;
create policy "anon read events" on public.events for select using (true);
drop policy if exists "anon insert events" on public.events;
create policy "anon insert events" on public.events for insert with check (true);
drop policy if exists "anon update events" on public.events;
create policy "anon update events" on public.events for update using (true) with check (true);

alter table public.teams enable row level security;
drop policy if exists "anon read teams" on public.teams;
create policy "anon read teams" on public.teams for select using (true);
drop policy if exists "anon insert teams" on public.teams;
create policy "anon insert teams" on public.teams for insert with check (true);
drop policy if exists "anon update teams" on public.teams;
create policy "anon update teams" on public.teams for update using (true) with check (true);

alter table public.team_skills enable row level security;
drop policy if exists "anon read team_skills" on public.team_skills;
create policy "anon read team_skills" on public.team_skills for select using (true);
drop policy if exists "anon insert team_skills" on public.team_skills;
create policy "anon insert team_skills" on public.team_skills for insert with check (true);
drop policy if exists "anon update team_skills" on public.team_skills;
create policy "anon update team_skills" on public.team_skills for update using (true) with check (true);

alter table public.event_matches enable row level security;
drop policy if exists "anon read event_matches" on public.event_matches;
create policy "anon read event_matches" on public.event_matches for select using (true);
drop policy if exists "anon insert event_matches" on public.event_matches;
create policy "anon insert event_matches" on public.event_matches for insert with check (true);
drop policy if exists "anon update event_matches" on public.event_matches;
create policy "anon update event_matches" on public.event_matches for update using (true) with check (true);

-- Seasons: the app syncs the season list from the VEX API on launch.
alter table public.seasons enable row level security;
drop policy if exists "anon read seasons" on public.seasons;
create policy "anon read seasons" on public.seasons for select using (true);
drop policy if exists "anon insert seasons" on public.seasons;
create policy "anon insert seasons" on public.seasons for insert with check (true);
drop policy if exists "anon update seasons" on public.seasons;
create policy "anon update seasons" on public.seasons for update using (true) with check (true);

-- Read-only for the rest (the app never writes these).
alter table public.event_awards enable row level security;
drop policy if exists "anon read event_awards" on public.event_awards;
create policy "anon read event_awards" on public.event_awards for select using (true);
