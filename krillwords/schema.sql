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
