-- Run once after 002_gifts.sql. Existing rooms, gifts and players are preserved.
begin;

alter table public.rooms add column game_revision integer not null default 0;

create table public.game_catalog (
  key text primary key,
  enabled boolean not null default false,
  position integer not null unique
);

insert into public.game_catalog (key, enabled, position) values
  ('santa_says', false, 1),
  ('christmas_quiz', false, 2),
  ('gift_catch', false, 3),
  ('mystery_number', true, 4),
  ('christmas_memory', false, 5),
  ('pass_the_bomb', false, 6);

create table public.game_rounds (
  id uuid primary key,
  room_id uuid not null references public.rooms(id) on delete cascade,
  round_number integer not null check (round_number > 0),
  game_key text not null references public.game_catalog(key),
  status text not null default 'roulette' check (status in ('roulette', 'playing', 'completed')),
  reveal_at timestamptz not null,
  starts_at timestamptz,
  ends_at timestamptz,
  winner_player_id uuid,
  result jsonb,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  unique (room_id, round_number),
  unique (room_id, game_key),
  foreign key (room_id, winner_player_id) references public.players(room_id, id) on delete set null (winner_player_id)
);

create unique index one_open_game_per_room on public.game_rounds(room_id)
  where status in ('roulette', 'playing');

-- Never include this table in public reads or Realtime events.
create table public.game_round_secrets (
  round_id uuid primary key references public.game_rounds(id) on delete cascade,
  secret_number integer not null check (secret_number between 1 and 100)
);

create table public.game_round_entries (
  round_id uuid not null references public.game_rounds(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  guess integer not null check (guess between 1 and 100),
  submitted_at timestamptz not null,
  primary key (round_id, player_id)
);

alter table public.game_catalog enable row level security;
alter table public.game_rounds enable row level security;
alter table public.game_round_secrets enable row level security;
alter table public.game_round_entries enable row level security;

revoke all on public.game_catalog, public.game_rounds, public.game_round_secrets, public.game_round_entries from anon, authenticated;

-- The old manual winner operation is now an internal function. Only a game
-- completion may invoke it; neither a host nor a guest can award a mission.
create or replace function public.award_gift_reward(p_code text, p_winner_player_id uuid, p_request_id uuid)
returns public.gift_rewards
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  winner_gift public.room_gifts;
  latest_reward public.gift_rewards;
  eligible_types text[];
  chosen_type text;
  player_count integer;
begin
  select * into target_room from public.rooms
    where code = upper(trim(p_code)) for update;
  if not found then raise exception 'Room not found'; end if;
  if target_room.gifts_drawn_at is null then raise exception 'Draw the gifts first'; end if;

  select * into latest_reward from public.gift_rewards where id = p_request_id and room_id = target_room.id;
  if found then return latest_reward; end if;
  if exists (select 1 from public.gift_rewards where room_id = target_room.id and status in ('pending', 'revealed')) then
    raise exception 'Finish the current mission first';
  end if;

  select * into winner_gift from public.room_gifts
    where room_id = target_room.id and owner_player_id = p_winner_player_id;
  if not found then raise exception 'Select a player who has a gift'; end if;
  select count(*) into player_count from public.room_gifts
    where room_id = target_room.id and owner_player_id is not null;
  if player_count < 2 then raise exception 'At least two players are required for a gift mission'; end if;

  eligible_types := array['gift_swap', 'santas_peek', 'steal_reveal', 'christmas_chaos'];
  if player_count >= 3 then eligible_types := array_append(eligible_types, 'double_trouble'); end if;
  if not winner_gift.shielded then eligible_types := array_append(eligible_types, 'christmas_shield'); end if;

  select mission into chosen_type
    from unnest(eligible_types) as mission
    where not exists (
      select 1 from public.gift_rewards r
      where r.room_id = target_room.id and r.reward_type = mission
    )
    order by random() limit 1;
  if chosen_type is null then
    select mission into chosen_type from unnest(eligible_types) as mission order by random() limit 1;
  end if;

  insert into public.gift_rewards (id, room_id, winner_player_id, reward_type)
    values (p_request_id, target_room.id, p_winner_player_id, chosen_type)
    returning * into latest_reward;
  update public.rooms set gift_revision = gift_revision + 1 where id = target_room.id;
  return latest_reward;
end;
$$;

revoke all on function public.award_gift_reward(text, uuid, uuid) from public, anon, authenticated;

create function public.spin_game_roulette(p_code text, p_request_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  selected_round public.game_rounds;
  chosen_game text;
  rounds_played integer;
begin
  select * into target_room from public.rooms
    where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Only the host can spin the roulette'; end if;
  if target_room.gifts_drawn_at is null then raise exception 'Draw the gifts first'; end if;
  if target_room.stage <> 'lounge' then raise exception 'Open the Christmas Lounge first'; end if;
  if (select count(*) from public.room_gifts where room_id = target_room.id and owner_player_id is not null) < 2 then
    raise exception 'At least two players are required';
  end if;

  select * into selected_round from public.game_rounds where id = p_request_id and room_id = target_room.id;
  if found then return selected_round; end if;

  if exists (select 1 from public.game_rounds where room_id = target_room.id and status in ('roulette', 'playing')) then
    raise exception 'Finish the current minigame first';
  end if;
  if exists (select 1 from public.gift_rewards where room_id = target_room.id and status in ('pending', 'revealed')) then
    raise exception 'Finish the current gift mission first';
  end if;

  select count(*) into rounds_played from public.game_rounds where room_id = target_room.id;
  if rounds_played >= target_room.round_count then raise exception 'All configured rounds have been played'; end if;

  select catalog.key into chosen_game from public.game_catalog catalog
    where catalog.enabled and not exists (
      select 1 from public.game_rounds game
      where game.room_id = target_room.id and game.game_key = catalog.key
    )
    order by random() limit 1;
  if chosen_game is null then raise exception 'No more minigames are available yet'; end if;

  insert into public.game_rounds (id, room_id, round_number, game_key, reveal_at)
    values (p_request_id, target_room.id, rounds_played + 1, chosen_game, clock_timestamp() + interval '4 seconds')
    returning * into selected_round;

  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return selected_round;
end;
$$;

create function public.start_game_round(p_code text, p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  start_time timestamptz;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Only the host can start a minigame'; end if;
  select * into game from public.game_rounds where id = p_round_id and room_id = target_room.id for update;
  if not found then raise exception 'Minigame not found'; end if;
  if game.status <> 'roulette' then return game; end if;
  if clock_timestamp() < game.reveal_at then raise exception 'Let the roulette finish first'; end if;
  if game.game_key <> 'mystery_number' then raise exception 'This minigame is not ready yet'; end if;

  start_time := clock_timestamp() + interval '3 seconds';
  insert into public.game_round_secrets (round_id, secret_number)
    values (game.id, (floor(random() * 100) + 1)::integer);
  update public.game_rounds set status = 'playing', starts_at = start_time,
      ends_at = start_time + interval '20 seconds'
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return game;
end;
$$;

-- Only call under the room lock. This is the sole operation which chooses a
-- winner: nearest guess, then fastest submission, then player ID as a stable
-- deterministic tie-breaker if two timestamps are identical.
create function public.complete_game_round(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  secret integer;
  winner_id uuid;
  winner_guess integer;
  participant_count integer;
  answer_count integer;
  results jsonb;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id
    where g.id = p_round_id for update of r;
  if not found then raise exception 'Minigame not found'; end if;
  select * into game from public.game_rounds where id = p_round_id for update;
  if game.status <> 'playing' then return game; end if;

  select count(*) into participant_count from public.room_gifts
    where room_id = target_room.id and owner_player_id is not null;
  select count(*) into answer_count from public.game_round_entries where round_id = game.id;

  if answer_count < participant_count and clock_timestamp() < game.ends_at then
    return game;
  end if;

  select secret_number into secret from public.game_round_secrets where round_id = game.id;
  select entry.player_id, entry.guess into winner_id, winner_guess
    from public.game_round_entries entry where entry.round_id = game.id
    order by abs(entry.guess - secret), entry.submitted_at, entry.player_id limit 1;
  select coalesce(jsonb_agg(jsonb_build_object(
    'player_id', entry.player_id,
    'guess', entry.guess,
    'distance', abs(entry.guess - secret)
  ) order by abs(entry.guess - secret), entry.submitted_at, entry.player_id), '[]'::jsonb)
    into results from public.game_round_entries entry where entry.round_id = game.id;

  update public.game_rounds set status = 'completed', completed_at = clock_timestamp(),
    winner_player_id = winner_id,
    result = jsonb_build_object('secret_number', secret, 'winner_guess', winner_guess, 'entries', results)
    where id = game.id returning * into game;

  if winner_id is not null then
    perform public.award_gift_reward(target_room.code, winner_id, gen_random_uuid());
  end if;

  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return game;
end;
$$;
revoke all on function public.complete_game_round(uuid) from public, anon, authenticated;

create function public.submit_mystery_number(p_round_id uuid, p_guess integer)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  guest_id uuid;
  submitted timestamptz;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id where g.id = p_round_id for update of r;
  if not found then raise exception 'Minigame not found'; end if;
  select * into game from public.game_rounds where id = p_round_id for update;

  select p.id into guest_id from public.players p
    join public.room_gifts gift on gift.owner_player_id = p.id and gift.room_id = p.room_id
    where p.room_id = target_room.id and p.user_id = auth.uid();
  if not found then raise exception 'Only players can submit a guess'; end if;
  if exists (select 1 from public.game_round_entries where round_id = game.id and player_id = guest_id) then
    return game;
  end if;
  if game.game_key <> 'mystery_number' or game.status <> 'playing' then
    raise exception 'This game is not accepting guesses';
  end if;
  submitted := clock_timestamp();
  if submitted < game.starts_at then raise exception 'Wait for the countdown'; end if;
  if submitted >= game.ends_at then raise exception 'Time is up'; end if;
  if p_guess is null or p_guess not between 1 and 100 then raise exception 'Choose a whole number from 1 to 100'; end if;

  insert into public.game_round_entries (round_id, player_id, guess, submitted_at)
    values (game.id, guest_id, p_guess, submitted);
  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;

  return public.complete_game_round(game.id);
end;
$$;

-- Any connected room member can ask the server to finish at the deadline.
-- The server refuses to finish early before every participant has submitted.
create function public.finish_game_round(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  room_id uuid;
begin
  select g.room_id into room_id from public.game_rounds g where g.id = p_round_id;
  if room_id is null or not public.is_room_member(room_id) then raise exception 'Room access required'; end if;
  return public.complete_game_round(p_round_id);
end;
$$;

-- Public room snapshot contains the selected minigame, win counts, progress
-- and only the requesting player's own answer until the round is complete.
create function public.get_game_state(p_room_id uuid)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'server_now', clock_timestamp(),
    'round', (select to_jsonb(g) from public.game_rounds g where g.room_id = r.id order by g.round_number desc limit 1),
    'catalog', (select jsonb_agg(jsonb_build_object(
      'key', c.key, 'enabled', c.enabled,
      'used', exists (select 1 from public.game_rounds g where g.room_id = r.id and g.game_key = c.key)
    ) order by c.position) from public.game_catalog c),
    'wins', coalesce((select jsonb_object_agg(w.player_id, w.win_count)
      from (select g.winner_player_id as player_id, count(*) as win_count
        from public.game_rounds g where g.room_id = r.id and g.status = 'completed' and g.winner_player_id is not null
        group by g.winner_player_id) w), '{}'::jsonb),
    'submitted_count', (select count(*) from public.game_round_entries e
      where e.round_id = (select g.id from public.game_rounds g where g.room_id = r.id order by g.round_number desc limit 1)),
    'participant_count', (select count(*) from public.room_gifts g where g.room_id = r.id and g.owner_player_id is not null),
    'own_guess', (select e.guess from public.game_round_entries e
      join public.players p on p.id = e.player_id where p.user_id = auth.uid() and p.room_id = r.id
      and e.round_id = (select g.id from public.game_rounds g where g.room_id = r.id order by g.round_number desc limit 1))
  )
  from public.rooms r where r.id = p_room_id and public.is_room_member(r.id);
$$;

revoke all on function public.spin_game_roulette(text, uuid) from public, anon;
revoke all on function public.start_game_round(text, uuid) from public, anon;
revoke all on function public.submit_mystery_number(uuid, integer) from public, anon;
revoke all on function public.finish_game_round(uuid) from public, anon;
revoke all on function public.get_game_state(uuid) from public, anon;
grant execute on function public.spin_game_roulette(text, uuid) to authenticated;
grant execute on function public.start_game_round(text, uuid) to authenticated;
grant execute on function public.submit_mystery_number(uuid, integer) to authenticated;
grant execute on function public.finish_game_round(uuid) to authenticated;
grant execute on function public.get_game_state(uuid) to authenticated;

commit;
