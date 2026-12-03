-- !! SUPERSEDED (session 24) — written for the retired CLOUD Supabase project.
-- !! Do NOT run against the MacServer: use docs/SUPABASE_MACSERVER.sql instead.
-- !! (This file grants anon WRITE access, which the MacServer API — publicly
-- !!  reachable via Tailscale Funnel — must never allow.)

-- Drop the foreign keys on the CACHE tables. Run once in the Supabase SQL
-- editor. Idempotent.
--
-- WHY (session 22): `team_skills` sat at exactly 0 rows for the app's entire
-- life while `events` (3,715), `teams` (1,019) and `event_matches` (300) all
-- filled normally. Sessions 18 and 19 blamed RLS. It was never RLS — every
-- skills write was failing with:
--
--   23503: insert or update on table "team_skills" violates foreign key
--          constraint "team_skills_team_id_fkey"
--          Key is not present in table "teams".
--
-- These tables mirror slices of somebody else's database (RobotEvents). We
-- ingest one event at a time, so a skills row routinely references a team or
-- season this database has never seen — referential integrity is
-- unenforceable here by construction. Worse, PostgREST sends an upsert as ONE
-- statement, so a single unsatisfied reference rejects the whole batch: one
-- unknown team silently discarded up to 500 good rows.
--
-- `event_matches` only escaped because its lone FK points at `events`, which
-- the app always writes first.
--
-- The referenced ids are still stored — they just stop being enforced, which
-- is the correct trade for a cache. Real integrity still applies to
-- user-owned data (`profiles`, `user_favorites`); nothing here touches those.

alter table public.team_skills
  drop constraint if exists team_skills_team_id_fkey,
  drop constraint if exists team_skills_season_id_fkey,
  drop constraint if exists team_skills_event_id_fkey;

alter table public.event_matches
  drop constraint if exists event_matches_event_id_fkey;

-- Not currently written by the app, but carries the same latent trap for
-- whenever awards caching is added.
alter table public.event_awards
  drop constraint if exists event_awards_event_id_fkey,
  drop constraint if exists event_awards_team_id_fkey;

-- Verify: expect zero rows back.
select conname, conrelid::regclass as tbl
from pg_constraint
where contype = 'f'
  and conrelid::regclass::text in
      ('team_skills', 'event_matches', 'event_awards');
