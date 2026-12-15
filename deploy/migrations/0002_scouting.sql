-- Shared scouting notes. A team's scouts form a group (one creates it and
-- shares its join code); every member sees and adds notes on any VEX team:
-- free text, quick tags, a 1-5 rating, and the event where it was seen.
--
-- Everything is members-only through row-level security. Membership checks go
-- through a security-definer helper so the policies don't recurse, and groups
-- are created and joined only through the two RPCs below, so a join code is
-- never readable by someone outside the group.

create table if not exists public.scout_groups (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 60),
  join_code text not null unique,
  created_by uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.scout_group_members (
  group_id uuid not null references public.scout_groups (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (group_id, user_id)
);

create table if not exists public.scout_notes (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.scout_groups (id) on delete cascade,
  team_id integer not null,
  team_number text,
  event_id integer,
  author uuid not null default auth.uid() references auth.users (id) on delete cascade,
  author_name text check (char_length(author_name) <= 60),
  body text not null default '' check (char_length(body) <= 2000),
  tags text[] not null default '{}' check (cardinality(tags) <= 12),
  rating smallint check (rating between 1 and 5),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists scout_notes_group_team_idx
  on public.scout_notes (group_id, team_id, updated_at desc);

create or replace function public.is_scout_member(g uuid)
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.scout_group_members
    where group_id = g and user_id = auth.uid());
$$;

-- Creates a group with the caller as its first member.
create or replace function public.create_scout_group(p_name text)
returns table (id uuid, name text, join_code text)
language plpgsql security definer set search_path = public
as $$
declare
  g uuid;
  code text;
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  loop
    -- 10 characters from a v4 uuid's random hex: 40 bits.
    code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
    exit when not exists (select 1 from public.scout_groups s where s.join_code = code);
  end loop;
  insert into public.scout_groups (name, join_code, created_by)
    values (left(trim(p_name), 60), code, auth.uid())
    returning scout_groups.id into g;
  insert into public.scout_group_members (group_id, user_id) values (g, auth.uid());
  return query select s.id, s.name, s.join_code from public.scout_groups s where s.id = g;
end;
$$;

-- Joins the group with this code (case-insensitive); joining twice is fine.
create or replace function public.join_scout_group(p_code text)
returns table (id uuid, name text, join_code text)
language plpgsql security definer set search_path = public
as $$
declare
  g uuid;
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  select s.id into g from public.scout_groups s
    where s.join_code = upper(trim(p_code));
  if g is null then raise exception 'no group with that code'; end if;
  insert into public.scout_group_members (group_id, user_id)
    values (g, auth.uid()) on conflict do nothing;
  return query select s.id, s.name, s.join_code from public.scout_groups s where s.id = g;
end;
$$;

alter table public.scout_groups enable row level security;
alter table public.scout_group_members enable row level security;
alter table public.scout_notes enable row level security;

revoke all on public.scout_groups, public.scout_group_members, public.scout_notes
  from anon, authenticated;
grant select on public.scout_groups to authenticated;
grant select, delete on public.scout_group_members to authenticated;
grant select, insert, update, delete on public.scout_notes to authenticated;
grant all on public.scout_groups, public.scout_group_members, public.scout_notes
  to service_role;

revoke all on function public.is_scout_member(uuid) from public, anon;
revoke all on function public.create_scout_group(text) from public, anon;
revoke all on function public.join_scout_group(text) from public, anon;
grant execute on function public.is_scout_member(uuid) to authenticated;
grant execute on function public.create_scout_group(text) to authenticated;
grant execute on function public.join_scout_group(text) to authenticated;

drop policy if exists "members read their groups" on public.scout_groups;
create policy "members read their groups" on public.scout_groups
  for select to authenticated using (public.is_scout_member(id));

drop policy if exists "members read members" on public.scout_group_members;
create policy "members read members" on public.scout_group_members
  for select to authenticated using (public.is_scout_member(group_id));
drop policy if exists "leave a group" on public.scout_group_members;
create policy "leave a group" on public.scout_group_members
  for delete to authenticated using (user_id = auth.uid());

drop policy if exists "members read notes" on public.scout_notes;
create policy "members read notes" on public.scout_notes
  for select to authenticated using (public.is_scout_member(group_id));
drop policy if exists "members add notes" on public.scout_notes;
create policy "members add notes" on public.scout_notes
  for insert to authenticated
  with check (public.is_scout_member(group_id) and author = auth.uid());
drop policy if exists "authors edit notes" on public.scout_notes;
create policy "authors edit notes" on public.scout_notes
  for update to authenticated
  using (author = auth.uid() and public.is_scout_member(group_id))
  with check (author = auth.uid() and public.is_scout_member(group_id));
drop policy if exists "authors delete notes" on public.scout_notes;
create policy "authors delete notes" on public.scout_notes
  for delete to authenticated using (author = auth.uid());
