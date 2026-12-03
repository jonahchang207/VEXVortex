-- VEX Vortex server feed (MacServer). Idempotent.
--
-- The apps never call the VEX API. The server's sync daemon
-- (tool/predict_service.dart) is the only API client: it keeps api_cache
-- current -- events running today every minute, anything clients read every
-- 5 minutes, finished events never again -- and fills misses that clients
-- queue in api_requests. Keys are lib/services/feed_key.dart's feedKey().

create table if not exists public.api_cache (
  key text primary key,
  body jsonb not null,
  status integer not null default 200,
  fetched_at timestamptz not null default now()
);

create table if not exists public.api_requests (
  key text primary key
    check (length(key) <= 300
       and key ~ '^/(events|teams|seasons|programs)[A-Za-z0-9_\[\]=&?/.,: -]*$'),
  priority smallint not null default 1 check (priority between 0 and 2),
  requested_at timestamptz not null default now()
);

alter table public.api_cache enable row level security;
alter table public.api_requests enable row level security;

revoke all on public.api_cache from anon, authenticated;
grant select on public.api_cache to anon, authenticated;
grant all on public.api_cache to service_role;
drop policy if exists "read api_cache" on public.api_cache;
create policy "read api_cache" on public.api_cache
  for select to anon, authenticated using (true);

-- Clients may only ASK (insert); they can't read, change or delete the queue.
revoke all on public.api_requests from anon, authenticated;
grant insert on public.api_requests to anon, authenticated;
grant all on public.api_requests to service_role;
drop policy if exists "queue api_requests" on public.api_requests;
create policy "queue api_requests" on public.api_requests
  for insert to anon, authenticated with check (true);

notify pgrst, 'reload schema';
