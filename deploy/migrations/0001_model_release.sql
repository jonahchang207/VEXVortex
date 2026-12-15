-- Nets the MacServer's predictor trains on this season's finished events
-- (tool/predict_service.dart, _maybeRetrain). Every attempt is recorded, kept
-- or not, so the model's progress is auditable; the apps and the predictor
-- load the newest row with accepted = true.
--
-- Read-only for everyone (anon included): unlike model_nets, which any
-- signed-in user can write, nothing but the server (direct database access)
-- writes here, so the apps may use these weights without re-scoring them.
create table if not exists public.model_release (
  version text primary key,               -- nn-<fnv of the weights>
  season_id integer not null,
  weights text not null,
  accepted boolean not null,              -- beat the current net and TrueSkill
  finished_events integer not null,       -- season events it learned from
  corpus_matches integer not null,
  train_rows integer not null,
  held_out_rows integer not null,         -- the newest 20 %, never trained on
  candidate_loss double precision not null,
  incumbent_loss double precision not null,
  baseline_loss double precision not null,  -- plain TrueSkill
  candidate_accuracy double precision,
  incumbent_accuracy double precision,
  incumbent_version text,
  trained_at timestamptz not null default now(),
  constraint model_release_weights_len check (char_length(weights) between 40 and 4000)
);

create index if not exists model_release_season_accepted_idx
  on public.model_release (season_id, accepted, trained_at desc);

alter table public.model_release enable row level security;
revoke all on public.model_release from anon, authenticated;
grant select on public.model_release to anon, authenticated;
grant all on public.model_release to service_role;
drop policy if exists "read model releases" on public.model_release;
create policy "read model releases" on public.model_release
  for select using (true);
