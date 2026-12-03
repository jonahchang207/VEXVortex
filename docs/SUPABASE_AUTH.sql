-- !! SUPERSEDED (session 24) — written for the retired CLOUD Supabase project.
-- !! Do NOT run against the MacServer: use docs/SUPABASE_MACSERVER.sql instead.
-- !! (This file grants anon WRITE access, which the MacServer API — publicly
-- !!  reachable via Tailscale Funnel — must never allow.)

-- VEX Vortex — accounts + per-user saved teams/events.
-- Run once in the Supabase SQL editor. Idempotent — safe to re-run.
--
-- Auth itself is built into Supabase (Authentication tab). Recommended
-- dashboard settings for a small private team app:
--   Authentication → Sign In / Up → Email: enabled.
--   Authentication → Sign In / Up → "Confirm email": OFF for instant login
--     (or leave ON and teammates confirm once via the email link).

create table if not exists public.user_favorites (
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in ('team', 'event')),
  ref_id integer not null,
  data jsonb not null default '{}'::jsonb,
  created_at timestamp with time zone not null default now(),
  primary key (user_id, kind, ref_id)
);

alter table public.user_favorites enable row level security;

-- Each user can only see and manage their own saved rows.
drop policy if exists "own favorites select" on public.user_favorites;
create policy "own favorites select" on public.user_favorites
  for select using (auth.uid() = user_id);

drop policy if exists "own favorites insert" on public.user_favorites;
create policy "own favorites insert" on public.user_favorites
  for insert with check (auth.uid() = user_id);

drop policy if exists "own favorites update" on public.user_favorites;
create policy "own favorites update" on public.user_favorites
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists "own favorites delete" on public.user_favorites;
create policy "own favorites delete" on public.user_favorites
  for delete using (auth.uid() = user_id);
