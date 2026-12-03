-- !! SUPERSEDED (session 24) — written for the retired CLOUD Supabase project.
-- !! Do NOT run against the MacServer: use docs/SUPABASE_MACSERVER.sql instead.
-- !! (This file grants anon WRITE access, which the MacServer API — publicly
-- !!  reachable via Tailscale Funnel — must never allow.)

-- VEX Vortex — wipe every cached row so the app repopulates from the VEX API.
-- Run in the Supabase SQL editor (runs as table owner, bypasses RLS).
-- Safe to run any time: all of these tables are pure caches/mirrors of the
-- VEX API; the app rebuilds them through normal use.

truncate table
  public.robotevents_cache,
  public.team_skills,
  public.event_matches,
  public.event_awards,
  public.events,
  public.teams,
  public.seasons,
  public.vda_cache
restart identity cascade;
