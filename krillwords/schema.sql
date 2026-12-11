-- Krillwords database setup (safe to run again).
-- Supabase: SQL Editor > New query > paste all > Run

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text not null check (username ~ '^[A-Za-z0-9_]{3,20}$'),
  created_at timestamptz not null default now()
);
create unique index if not exists profiles_username_key on public.profiles (lower(username));
alter table public.profiles enable row level security;
drop policy if exists "anyone can read profiles" on public.profiles;
create policy "anyone can read profiles" on public.profiles for select using (true);

create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, username)
  values (new.id, coalesce(new.raw_user_meta_data->>'username', 'player' || substr(new.id::text, 1, 6)));
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

create table if not exists public.scores (
  ticket text not null,
  player_id uuid not null default auth.uid(),
  nickname text not null check (char_length(nickname) between 1 and 20),
  best int not null check (best >= 0 and best < 5000),
  words text not null default '',
  plays int not null default 1,
  first_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (ticket, player_id)
);
alter table public.scores enable row level security;
drop policy if exists "anyone can read scores" on public.scores;
drop policy if exists "players add their own score" on public.scores;
drop policy if exists "players update their own score" on public.scores;
create policy "anyone can read scores" on public.scores for select using (true);
create policy "players add their own score" on public.scores for insert to authenticated
  with check (auth.uid() = player_id and nickname = (select username from public.profiles where id = auth.uid()));
create policy "players update their own score" on public.scores for update to authenticated
  using (auth.uid() = player_id)
  with check (auth.uid() = player_id and nickname = (select username from public.profiles where id = auth.uid()));

-- Totals across all tickets (used by the leaderboard "Total score" view)
create or replace view public.player_totals with (security_invoker = true) as
select player_id, max(nickname) as nickname, sum(best)::int as total, count(*)::int as tickets
from public.scores group by player_id;
grant select on public.player_totals to anon, authenticated;

-- Part 2: score checks, rarity lookup, profile columns
alter table public.scores
  add column if not exists rarest text,
  add column if not exists rarest_pct int,
  add column if not exists bonus int not null default 0;

create or replace function public.check_score() returns trigger
language plpgsql as $$
declare ws text[]; w text; rem text; ch text; i int;
begin
  if new.ticket !~ '^[a-z]{7}$' then raise exception 'bad ticket'; end if;
  ws := case when new.words = '' then '{}'::text[] else string_to_array(new.words, ',') end;
  if cardinality(ws) > 250 then raise exception 'too many words'; end if;
  foreach w in array ws loop
    if w !~ '^[a-z]{3,7}$' then raise exception 'bad word'; end if;
    rem := new.ticket;
    for i in 1..length(w) loop
      ch := substr(w, i, 1);
      if position(ch in rem) = 0 then raise exception 'word not on ticket'; end if;
      rem := overlay(rem placing '' from position(ch in rem) for 1);
    end loop;
  end loop;
  if new.rarest is not null and not (new.rarest = any(ws)) then raise exception 'bad rarest'; end if;
  if new.bonus < 0 or new.bonus > 100 then raise exception 'bad bonus'; end if;
  if new.best < 0 or new.best > cardinality(ws) * 300 + 100 then raise exception 'score too high'; end if;
  return new;
end $$;
drop trigger if exists check_score on public.scores;
create trigger check_score before insert or update on public.scores
  for each row execute function public.check_score();

create or replace function public.word_rarity(t text, w text)
returns table(players int, finders int) language sql stable as $$
  select count(*)::int, (count(*) filter (where w = any(string_to_array(words, ','))))::int
  from public.scores where ticket = t and player_id <> auth.uid()
$$;
grant execute on function public.word_rarity(text, text) to authenticated;
