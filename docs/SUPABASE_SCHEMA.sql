-- !! SUPERSEDED (session 24) — written for the retired CLOUD Supabase project.
-- !! Do NOT run against the MacServer: use docs/SUPABASE_MACSERVER.sql instead.
-- !! (This file grants anon WRITE access, which the MacServer API — publicly
-- !!  reachable via Tailscale Funnel — must never allow.)

-- VEX Vortex — Supabase Postgres schema (reference copy; already deployed to the cloud project)
-- Project URL: https://tdtvkccdhlqihgenkvri.supabase.co
-- WARNING: This schema is for context only and is not meant to be run.
-- Table order and constraints may not be valid for execution.

CREATE TABLE public.seasons (
  id integer NOT NULL,
  name text NOT NULL,
  program_id integer NOT NULL,
  start timestamp with time zone,
  "end" timestamp with time zone,
  years text,
  updated_at timestamp with time zone DEFAULT now(),
  CONSTRAINT seasons_pkey PRIMARY KEY (id)
);
CREATE TABLE public.teams (
  id integer NOT NULL,
  number text NOT NULL,
  team_name text,
  robot_name text,
  organization text,
  location jsonb DEFAULT '{}'::jsonb,
  grade text,
  registered boolean DEFAULT false,
  program_id integer,
  updated_at timestamp with time zone DEFAULT now(),
  CONSTRAINT teams_pkey PRIMARY KEY (id)
);
CREATE TABLE public.events (
  id integer NOT NULL,
  sku text NOT NULL UNIQUE,
  name text NOT NULL,
  start timestamp with time zone,
  "end" timestamp with time zone,
  season_id integer,
  program_id integer,
  location jsonb DEFAULT '{}'::jsonb,
  divisions jsonb DEFAULT '[]'::jsonb,
  level text,
  ongoing boolean,
  awards_finalized boolean,
  event_type text,
  updated_at timestamp with time zone DEFAULT now(),
  CONSTRAINT events_pkey PRIMARY KEY (id),
  CONSTRAINT events_season_id_fkey FOREIGN KEY (season_id) REFERENCES public.seasons(id)
);
CREATE TABLE public.event_matches (
  id integer NOT NULL,
  event_id integer,
  division_id integer,
  round integer,
  instance integer,
  matchnum integer,
  scheduled timestamp with time zone,
  started timestamp with time zone,
  field text,
  scored boolean,
  name text,
  alliances jsonb NOT NULL,
  updated_at timestamp with time zone DEFAULT now(),
  CONSTRAINT event_matches_pkey PRIMARY KEY (id),
  CONSTRAINT event_matches_event_id_fkey FOREIGN KEY (event_id) REFERENCES public.events(id)
);
CREATE TABLE public.event_awards (
  id integer NOT NULL,
  event_id integer,
  team_id integer,
  name text NOT NULL,
  description text,
  type text,
  award_order integer,
  updated_at timestamp with time zone DEFAULT now(),
  CONSTRAINT event_awards_pkey PRIMARY KEY (id),
  CONSTRAINT event_awards_event_id_fkey FOREIGN KEY (event_id) REFERENCES public.events(id),
  CONSTRAINT event_awards_team_id_fkey FOREIGN KEY (team_id) REFERENCES public.teams(id)
);
CREATE TABLE public.team_skills (
  id integer NOT NULL,
  team_id integer,
  season_id integer,
  event_id integer,
  type text NOT NULL,
  rank integer,
  score integer,
  attempts integer,
  max_attempts integer,
  created_at timestamp with time zone,
  updated_at timestamp with time zone DEFAULT now(),
  CONSTRAINT team_skills_pkey PRIMARY KEY (id),
  CONSTRAINT team_skills_team_id_fkey FOREIGN KEY (team_id) REFERENCES public.teams(id),
  CONSTRAINT team_skills_season_id_fkey FOREIGN KEY (season_id) REFERENCES public.seasons(id),
  CONSTRAINT team_skills_event_id_fkey FOREIGN KEY (event_id) REFERENCES public.events(id)
);
CREATE TABLE public.robotevents_cache (
  id text NOT NULL,
  data jsonb NOT NULL,
  updated_at timestamp with time zone DEFAULT now(),
  expires_at timestamp with time zone NOT NULL,
  CONSTRAINT robotevents_cache_pkey PRIMARY KEY (id)
);
CREATE TABLE public.profiles (
  id uuid NOT NULL,
  username text UNIQUE,
  team_number text,
  full_name text,
  avatar_url text,
  updated_at timestamp with time zone DEFAULT now(),
  email text,
  picklist jsonb DEFAULT '[]'::jsonb,
  region text DEFAULT 'California'::text,
  tournament_mode_enabled boolean DEFAULT false,
  active_tournament_sku text,
  settings jsonb DEFAULT '{}'::jsonb,
  is_admin boolean DEFAULT false,
  CONSTRAINT profiles_pkey PRIMARY KEY (id),
  CONSTRAINT profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id)
);
CREATE TABLE public.groups (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  name text NOT NULL,
  type text DEFAULT 'Mixed'::text,
  items jsonb DEFAULT '[]'::jsonb,
  updated_at timestamp with time zone DEFAULT now(),
  created_at timestamp with time zone DEFAULT now(),
  join_code text UNIQUE,
  CONSTRAINT groups_pkey PRIMARY KEY (id),
  CONSTRAINT groups_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id)
);
CREATE TABLE public.sync_status (
  id text NOT NULL,
  last_page integer DEFAULT 0,
  total_pages integer DEFAULT 1,
  status text DEFAULT 'pending'::text,
  updated_at timestamp with time zone DEFAULT now(),
  CONSTRAINT sync_status_pkey PRIMARY KEY (id)
);
CREATE TABLE public.vda_cache (
  season_id integer NOT NULL,
  data jsonb NOT NULL,
  updated_at timestamp with time zone DEFAULT now(),
  CONSTRAINT vda_cache_pkey PRIMARY KEY (season_id)
);
CREATE TABLE public.group_members (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL,
  user_id uuid NOT NULL,
  role text DEFAULT 'member'::text,
  joined_at timestamp with time zone DEFAULT now(),
  CONSTRAINT group_members_pkey PRIMARY KEY (id),
  CONSTRAINT group_members_group_id_fkey FOREIGN KEY (group_id) REFERENCES public.groups(id),
  CONSTRAINT group_members_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id)
);
