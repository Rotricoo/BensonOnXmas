-- Run once in the Supabase SQL Editor.
-- Anonymous sign-ins must be enabled under Authentication.

begin;

create table public.rooms (
  id uuid primary key default gen_random_uuid(),
  code text not null unique default upper(left(replace(gen_random_uuid()::text, '-', ''), 12)),
  host_id uuid not null references auth.users(id) on delete cascade,
  name text not null check (char_length(trim(name)) between 1 and 50),
  player_limit integer not null check (player_limit between 1 and 9),
  gift_count integer not null check (gift_count between 1 and 20 and gift_count >= player_limit),
  round_count integer not null check (round_count between 1 and 6),
  stage text not null default 'attention' check (stage in ('attention', 'warning', 'lounge')),
  created_at timestamptz not null default now()
);

create table public.players (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.rooms(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  name text not null check (char_length(trim(name)) between 1 and 24),
  character_id text not null check (character_id in ('santa', 'mrs-claus', 'elf', 'gingerbread')),
  victory_phrase text not null check (char_length(trim(victory_phrase)) between 1 and 80),
  photo text not null check (
    char_length(photo) <= 120000 and photo like 'data:image/jpeg;base64,%'
  ),
  joined_at timestamptz not null default now(),
  unique (room_id, user_id)
);

alter table public.rooms enable row level security;
alter table public.players enable row level security;

-- Membership lookup runs outside the players policy to avoid recursion.
create function public.is_room_member(p_room_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.rooms r
    where r.id = p_room_id and r.host_id = (select auth.uid())
  ) or exists (
    select 1 from public.players p
    where p.room_id = p_room_id and p.user_id = (select auth.uid())
  );
$$;

revoke all on function public.is_room_member(uuid) from public, anon;
grant execute on function public.is_room_member(uuid) to authenticated;

create policy "Room members can read their room" on public.rooms
  for select to authenticated
  using (public.is_room_member(id));

create policy "Room members can read their players" on public.players
  for select to authenticated
  using (public.is_room_member(room_id));

revoke all on public.rooms, public.players from anon, authenticated;
grant select on public.rooms, public.players to authenticated;

create function public.create_room(
  p_name text,
  p_player_limit integer,
  p_gift_count integer,
  p_round_count integer
)
returns public.rooms
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_room public.rooms;
begin
  if auth.uid() is null then
    raise exception 'Sign-in required';
  end if;
  insert into public.rooms (host_id, name, player_limit, gift_count, round_count)
  values (auth.uid(), trim(p_name), p_player_limit, p_gift_count, p_round_count)
  returning * into new_room;
  return new_room;
end;
$$;

-- A guest with the code may read room metadata prior to joining.
-- Player identities and selfies require room membership.
create function public.get_room_info(p_code text)
returns table (
  id uuid, code text, name text, player_limit integer, stage text,
  player_count bigint, is_host boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select r.id, r.code, r.name, r.player_limit, r.stage,
    (select count(*) from public.players p where p.room_id = r.id),
    r.host_id = (select auth.uid())
  from public.rooms r
  where r.code = upper(trim(p_code)) and (select auth.uid()) is not null;
$$;

-- Lock the room during a join so simultaneous players cannot exceed capacity.
-- Returning an existing player makes a retried join idempotent.
create function public.join_room(
  p_code text,
  p_name text,
  p_character_id text,
  p_victory_phrase text,
  p_photo text
)
returns public.players
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  joined_player public.players;
begin
  if auth.uid() is null then
    raise exception 'Sign-in required';
  end if;

  select * into target_room
    from public.rooms
    where code = upper(trim(p_code))
    for update;

  if not found then
    raise exception 'Room not found';
  end if;

  if target_room.host_id = auth.uid() then
    raise exception 'The host does not play as a guest';
  end if;

  select * into joined_player from public.players
    where room_id = target_room.id and user_id = auth.uid();
  if found then
    return joined_player;
  end if;

  if target_room.stage <> 'lounge' then
    raise exception 'Wait for the host to open the Christmas Lounge';
  end if;

  if (select count(*) from public.players where room_id = target_room.id) >= target_room.player_limit then
    raise exception 'This room is full';
  end if;

  insert into public.players (room_id, user_id, name, character_id, victory_phrase, photo)
  values (target_room.id, auth.uid(), trim(p_name), p_character_id, trim(p_victory_phrase), p_photo)
  returning * into joined_player;
  return joined_player;
end;
$$;

create function public.set_room_stage(p_code text, p_stage text)
returns public.rooms
language plpgsql
security definer
set search_path = ''
as $$
declare
  updated_room public.rooms;
begin
  update public.rooms set stage = p_stage
    where code = upper(trim(p_code)) and host_id = auth.uid()
    returning * into updated_room;
  if not found then
    raise exception 'Only the room host can change the stage';
  end if;
  return updated_room;
end;
$$;

revoke all on function public.create_room(text, integer, integer, integer) from public, anon;
revoke all on function public.get_room_info(text) from public, anon;
revoke all on function public.join_room(text, text, text, text, text) from public, anon;
revoke all on function public.set_room_stage(text, text) from public, anon;
grant execute on function public.create_room(text, integer, integer, integer) to authenticated;
grant execute on function public.get_room_info(text) to authenticated;
grant execute on function public.join_room(text, text, text, text, text) to authenticated;
grant execute on function public.set_room_stage(text, text) to authenticated;

alter publication supabase_realtime add table public.rooms, public.players;

commit;
