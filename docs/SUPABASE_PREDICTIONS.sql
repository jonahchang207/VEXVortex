-- VEX Vortex — server-side match & ranking predictions (MacServer).
-- Written by `tool/predict_service.dart` (the "predictor" daemon); read by anyone.
-- Idempotent — safe to re-run:
--   docker exec -i supabase-db psql -U postgres -d postgres -v ON_ERROR_STOP=1 < docs/SUPABASE_PREDICTIONS.sql
--
-- Security: like every cache table, these are READ-ONLY for anon/authenticated
-- (the API is publicly reachable). Only the predictor, which writes straight
-- into Postgres, can change them.

-- One row per match the model has priced.
--   red_win_prob      what to DISPLAY: live for an unplayed match, the frozen
--                     pre-match value once it has been played.
--   pre_red_win_prob  the probability from the FIRST time the match was seen
--                     unplayed ('live') or from a replay that only used
--                     information available before it ('retro'). Never
--                     overwritten — this is what accuracy is scored on.
create table if not exists public.match_predictions (
  match_id integer primary key,
  event_id integer not null,
  division_id integer,
  round integer,
  instance integer,
  matchnum integer,
  red_teams integer[],
  blue_teams integer[],
  red_win_prob double precision,
  pre_red_win_prob double precision,
  pre_source text check (pre_source in ('live', 'retro')),
  pre_predicted_at timestamptz,
  played boolean not null default false,
  red_score integer,
  blue_score integer,
  model_version text,
  predicted_at timestamptz not null default now()
);
create index if not exists match_predictions_event_idx
  on public.match_predictions (event_id, round, matchnum);

-- Projected final qualification rank per team (what the app shows as "↑ proj #4").
create table if not exists public.event_predictions (
  event_id integer not null,
  division_id integer not null,
  team_id integer not null,
  team_number text,
  current_rank integer,
  projected_rank integer,
  rating_mu double precision,
  rating_sigma double precision,
  updated_at timestamptz not null default now(),
  primary key (event_id, division_id, team_id)
);

-- What the predictor is doing per event (monitoring + retro bookkeeping).
create table if not exists public.prediction_status (
  event_id integer primary key,
  state text not null,            -- live | upcoming | past | idle
  matches integer not null default 0,
  played integer not null default 0,
  last_run timestamptz,
  last_error text,
  retro_done boolean not null default false,
  model_version text
);

-- Out-of-sample scorecard: only matches priced BEFORE they were played, only
-- decisive qualification matches. Per season and per prediction source.
create or replace view public.prediction_accuracy as
select
  e.season_id,
  p.pre_source,
  count(*)::int as matches,
  round(avg(case when (p.pre_red_win_prob > 0.5) = (p.red_score > p.blue_score)
                 then 1.0 else 0.0 end)::numeric, 4) as accuracy,
  round(avg(-ln(greatest(least(
        case when p.red_score > p.blue_score then p.pre_red_win_prob
             else 1 - p.pre_red_win_prob end, 0.999999), 0.000001)))::numeric, 4) as log_loss,
  round(avg(power(p.pre_red_win_prob
        - case when p.red_score > p.blue_score then 1.0 else 0.0 end, 2))::numeric, 4) as brier
from public.match_predictions p
join public.events e on e.id = p.event_id
where p.played
  and p.pre_red_win_prob is not null
  and p.round = 2
  and p.red_score is not null and p.blue_score is not null
  and p.red_score <> p.blue_score
group by e.season_id, p.pre_source;

do $$
declare t text;
begin
  foreach t in array array['match_predictions', 'event_predictions', 'prediction_status']
  loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select on public.%I to anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
    execute format('drop policy if exists "read %1$s" on public.%1$I', t);
    execute format('create policy "read %1$s" on public.%1$I for select to anon, authenticated using (true)', t);
  end loop;
end $$;

revoke all on public.prediction_accuracy from anon, authenticated;
grant select on public.prediction_accuracy to anon, authenticated;
grant all on public.prediction_accuracy to service_role;

notify pgrst, 'reload schema';

-- ── Season form carried into each event (written by the predictor) ─────────
-- A team's TrueSkill rating and qualification-match count from this season's
-- events that had already finished, as of this event. The app and website
-- seed their PredictionEngine with these (PredictionEngine.build(priorRatings:,
-- priorPlayed:)); measured on Push Back (91k matches) this lifts accuracy from
-- 74.0 % to 75.4 % and log-loss 0.515 -> 0.505 versus event-only predictions.
-- Past events hold their strictly pre-event values; live/upcoming events hold
-- current form (never including the event's own results).
create table if not exists public.event_priors (
  event_id integer not null,
  team_id integer not null,
  mu double precision not null,
  sigma double precision not null,
  played integer not null default 0,
  updated_at timestamptz not null default now(),
  primary key (event_id, team_id)
);

alter table public.event_priors enable row level security;
revoke all on public.event_priors from anon, authenticated;
grant select on public.event_priors to anon, authenticated;
grant all on public.event_priors to service_role;
drop policy if exists "read event_priors" on public.event_priors;
create policy "read event_priors" on public.event_priors
  for select to anon, authenticated using (true);

notify pgrst, 'reload schema';

-- Every team's season form NOW (TrueSkill from finished events of the current
-- season, prediction-model parameters). Lets the apps forecast an event whose
-- schedule isn't published yet. Written by the predictor; anon read-only.
create table if not exists public.season_form (
  season_id integer not null,
  team_id integer not null,
  mu double precision not null,
  sigma double precision not null,
  played integer not null default 0,
  updated_at timestamptz not null default now(),
  primary key (season_id, team_id)
);

alter table public.season_form enable row level security;
revoke all on public.season_form from anon, authenticated;
grant select on public.season_form to anon, authenticated;
grant all on public.season_form to service_role;
drop policy if exists "read season_form" on public.season_form;
create policy "read season_form" on public.season_form for select using (true);

notify pgrst, 'reload schema';
