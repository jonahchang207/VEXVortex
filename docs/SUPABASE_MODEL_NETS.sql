-- !! SUPERSEDED (session 24) — written for the retired CLOUD Supabase project.
-- !! Do NOT run against the MacServer: use docs/SUPABASE_MACSERVER.sql instead.
-- !! (This file grants anon WRITE access, which the MacServer API — publicly
-- !!  reachable via Tailscale Funnel — must never allow.)

-- VEX Vortex — shared prediction-model weights (cross-device learning).
-- Run once in the Supabase SQL editor. Idempotent — safe to re-run.
--
-- Each device trains the match-outcome net (lib/utils/nn.dart) on the match
-- corpus it has seen and publishes the result here. Other devices pull these
-- rows, re-score every candidate on their OWN held-out matches, and adopt a
-- net only if it genuinely beats what they already had. Nobody's
-- self-reported score is trusted, which is what keeps this table from being
-- a way to degrade everyone else's predictions.
--
-- What a row contains: ~90 floating-point weights fitted to public VEX match
-- results, plus a random per-install id. No account id, no match history, no
-- location, nothing personal. `device_id` is deliberately NOT auth.uid() —
-- linking model artefacts to accounts would quietly turn this into a record
-- of which user attended which competition.

create table if not exists public.model_nets (
  season_id integer not null,
  device_id text not null,
  weights text not null,
  samples integer not null default 0,
  held_out_loss double precision,
  updated_at timestamp with time zone not null default now(),
  primary key (season_id, device_id),
  -- A serialized net is a fixed-size comma-separated list; anything wildly
  -- off is not a net. Cheap guard against the table being used as storage.
  constraint model_nets_weights_len check (char_length(weights) between 40 and 4000)
);

create index if not exists model_nets_season_updated_idx
  on public.model_nets (season_id, updated_at desc);

alter table public.model_nets enable row level security;

drop policy if exists "read shared nets" on public.model_nets;
create policy "read shared nets" on public.model_nets
  for select using (true);

-- Writes are restricted to signed-in users. Reading a net is harmless (the
-- client re-scores it anyway), but publishing is how a row gets in front of
-- teammates, so it should at least require an account — the anon key ships
-- extractably inside the IPA. See docs/SECURITY_REVIEW.md §A.
drop policy if exists "publish own net" on public.model_nets;
create policy "publish own net" on public.model_nets
  for insert to authenticated with check (true);

drop policy if exists "update own net" on public.model_nets;
create policy "update own net" on public.model_nets
  for update to authenticated using (true) with check (true);
