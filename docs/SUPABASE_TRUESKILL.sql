-- !! SUPERSEDED (session 24) — written for the retired CLOUD Supabase project.
-- !! Do NOT run against the MacServer: use docs/SUPABASE_MACSERVER.sql instead.
-- !! (This file grants anon WRITE access, which the MacServer API — publicly
-- !!  reachable via Tailscale Funnel — must never allow.)

-- VEX Vortex — precomputed TrueSkill ratings.
-- Run once in the Supabase SQL editor. Idempotent — safe to re-run.
--
-- Populated by `dart run tool/push_trueskill.dart` (computes Microsoft
-- TrueSkill over every match of the season and upserts here). The app reads
-- this table first and only falls back to on-device computation when a
-- season has no precomputed rows.

create table if not exists public.trueskill_ratings (
  season_id integer not null,
  team_id integer not null,
  team_number text not null,
  mu double precision not null,
  sigma double precision not null,
  played integer not null default 0,
  updated_at timestamp with time zone not null default now(),
  primary key (season_id, team_id)
);

-- The board ranks teams by the conservative score (mu - 3*sigma), but the
-- app can only fetch a top-N slice of a 12k-row season. Materialise the
-- ranking key so the slice is cut by the same number it's sorted by —
-- ordering by `mu` dropped high-sigma teams that belonged on the board.
alter table public.trueskill_ratings
  add column if not exists conservative double precision
  generated always as (mu - 3 * sigma) stored;

create index if not exists trueskill_ratings_season_conservative_idx
  on public.trueskill_ratings (season_id, conservative desc);

alter table public.trueskill_ratings enable row level security;

drop policy if exists "anon read trueskill" on public.trueskill_ratings;
create policy "anon read trueskill" on public.trueskill_ratings
  for select using (true);
drop policy if exists "anon insert trueskill" on public.trueskill_ratings;
create policy "anon insert trueskill" on public.trueskill_ratings
  for insert with check (true);
drop policy if exists "anon update trueskill" on public.trueskill_ratings;
create policy "anon update trueskill" on public.trueskill_ratings
  for update using (true) with check (true);
