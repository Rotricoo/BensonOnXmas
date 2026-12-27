-- Run once after 007_gift_catch_survival.sql.
begin;

create table public.bomb_contestants (
  round_id uuid not null references public.game_rounds(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  eliminated_at timestamptz,
  primary key (round_id, player_id)
);

-- The fuse must never appear in a client-readable snapshot.
create table public.bomb_rounds (
  round_id uuid primary key references public.game_rounds(id) on delete cascade,
  holder_player_id uuid not null,
  turn_number integer not null default 1,
  ready_at timestamptz not null,
  explodes_at timestamptz not null,
  foreign key (round_id, holder_player_id) references public.bomb_contestants(round_id, player_id)
);

alter table public.bomb_contestants enable row level security;
alter table public.bomb_rounds enable row level security;
revoke all on public.bomb_contestants, public.bomb_rounds from public, anon, authenticated;

create function public.start_bomb_round(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  game public.game_rounds;
  holder uuid;
  ready timestamptz;
begin
  select * into game from public.game_rounds where id = p_round_id for update;
  if not found or game.game_key <> 'pass_the_bomb' then raise exception 'Bomb round not found'; end if;
  if game.status <> 'roulette' then return game; end if;

  insert into public.bomb_contestants (round_id, player_id)
    select game.id, owner_player_id from public.room_gifts
    where room_id = game.room_id and owner_player_id is not null;

  select player_id into holder from public.bomb_contestants
    where round_id = game.id order by random() limit 1;
  ready := clock_timestamp() + interval '3 seconds';
  insert into public.bomb_rounds (round_id, holder_player_id, ready_at, explodes_at)
    values (game.id, holder, ready, ready + (7 + random() * 8) * interval '1 second');

  update public.game_rounds set status = 'playing', starts_at = ready, ends_at = null
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;
revoke all on function public.start_bomb_round(uuid) from public, anon, authenticated;

-- Room locking serializes passes and explosions, so only the current
-- holder at the server deadline is eliminated.
create function public.advance_bomb_round(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  bomb public.bomb_rounds;
  survivors integer;
  next_holder uuid;
  ready timestamptz;
  elimination_order jsonb;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id
    where g.id = p_round_id for update of r;
  if not found then raise exception 'Bomb round not found'; end if;
  select * into game from public.game_rounds where id = p_round_id;
  if game.game_key <> 'pass_the_bomb' or game.status <> 'playing' then return game; end if;
  select * into bomb from public.bomb_rounds where round_id = game.id;
  if clock_timestamp() < bomb.explodes_at then return game; end if;

  update public.bomb_contestants set eliminated_at = clock_timestamp()
    where round_id = game.id and player_id = bomb.holder_player_id and eliminated_at is null;
  select count(*) into survivors from public.bomb_contestants
    where round_id = game.id and eliminated_at is null;
  select player_id into next_holder from public.bomb_contestants
    where round_id = game.id and eliminated_at is null order by random() limit 1;

  if survivors = 1 then
    select jsonb_agg(player_id order by eliminated_at) into elimination_order
      from public.bomb_contestants where round_id = game.id and eliminated_at is not null;
    update public.game_rounds set status = 'completed', completed_at = clock_timestamp(),
      winner_player_id = next_holder,
      result = jsonb_build_object('bomb_eliminations', elimination_order)
      where id = game.id returning * into game;
    perform public.award_gift_reward(target_room.code, next_holder, gen_random_uuid());
  else
    ready := clock_timestamp() + interval '2 seconds';
    update public.bomb_rounds set holder_player_id = next_holder,
      turn_number = turn_number + 1,
      ready_at = ready, explodes_at = ready + (7 + random() * 8) * interval '1 second'
      where round_id = game.id;
  end if;

  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;
revoke all on function public.advance_bomb_round(uuid) from public, anon, authenticated;

create function public.pass_bomb(p_round_id uuid, p_target_player_id uuid, p_turn_number integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  bomb public.bomb_rounds;
  guest_id uuid;
  check_time timestamptz;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id
    where g.id = p_round_id for update of r;
  if not found then raise exception 'Bomb round not found'; end if;

  select p.id into guest_id from public.players p
    join public.bomb_contestants c on c.player_id = p.id and c.round_id = p_round_id
    where p.room_id = target_room.id and p.user_id = auth.uid() and c.eliminated_at is null;
  if not found then raise exception 'Only active players can pass the bomb'; end if;

  select * into game from public.game_rounds where id = p_round_id;
  if game.status <> 'playing' or game.game_key <> 'pass_the_bomb' then return false; end if;
  select * into bomb from public.bomb_rounds where round_id = game.id;

  check_time := clock_timestamp();
  if check_time >= bomb.explodes_at then
    perform public.advance_bomb_round(game.id);
    return false;
  end if;
  if check_time < bomb.ready_at or bomb.holder_player_id <> guest_id
    or bomb.turn_number is distinct from p_turn_number then return false; end if;

  if p_target_player_id is null or p_target_player_id = guest_id or not exists (
    select 1 from public.bomb_contestants where round_id = game.id
      and player_id = p_target_player_id and eliminated_at is null
  ) then raise exception 'Choose another active player'; end if;

  -- Passing never resets the fuse. A turn number prevents delayed requests
  -- from accidentally passing a bomb the player receives again later.
  update public.bomb_rounds set holder_player_id = p_target_player_id,
    turn_number = turn_number + 1 where round_id = game.id;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return true;
end;
$$;
revoke all on function public.pass_bomb(uuid, uuid, integer) from public, anon;
grant execute on function public.pass_bomb(uuid, uuid, integer) to authenticated;

create or replace function public.start_game_round(p_code text, p_round_id uuid)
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

  if game.game_key = 'christmas_memory' then
    insert into public.memory_contestants (round_id, player_id)
      select game.id, owner_player_id from public.room_gifts
      where room_id = target_room.id and owner_player_id is not null;
    return public.start_memory_level(game.id, 1);
  end if;

  if game.game_key = 'gift_catch' then return public.start_gift_catch(game.id); end if;
  if game.game_key = 'pass_the_bomb' then return public.start_bomb_round(game.id); end if;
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

create or replace function public.finish_game_round(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  game public.game_rounds;
begin
  select * into game from public.game_rounds where id = p_round_id;
  if not found or not public.is_room_member(game.room_id) then raise exception 'Room access required'; end if;
  if game.game_key = 'christmas_memory' then return public.complete_memory_level(p_round_id); end if;
  if game.game_key = 'gift_catch' then return public.complete_gift_catch(p_round_id); end if;
  if game.game_key = 'pass_the_bomb' then return public.advance_bomb_round(p_round_id); end if;
  return public.complete_game_round(p_round_id);
end;
$$;

create or replace function public.get_game_state(p_room_id uuid)
returns jsonb
language sql
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'server_now', clock_timestamp(),
    'round', to_jsonb(current_game),
    'catalog', (select jsonb_agg(jsonb_build_object(
      'key', c.key, 'enabled', c.enabled,
      'used', exists (select 1 from public.game_rounds g where g.room_id = r.id and g.game_key = c.key)
    ) order by c.position) from public.game_catalog c),
    'wins', coalesce((select jsonb_object_agg(w.player_id, w.win_count)
      from (select g.winner_player_id as player_id, count(*) as win_count
        from public.game_rounds g where g.room_id = r.id and g.status = 'completed' and g.winner_player_id is not null
        group by g.winner_player_id) w), '{}'::jsonb),
    'submitted_count', case when current_game.game_key = 'christmas_memory' then
      (select count(*) from public.memory_entries e
        join public.memory_contestants c on c.round_id = e.round_id and c.player_id = e.player_id
        where e.round_id = current_game.id and e.level = current_memory.level and c.active)
      else (select count(*) from public.game_round_entries e where e.round_id = current_game.id) end,
    'participant_count', case when current_game.game_key = 'christmas_memory' then
      (select count(*) from public.memory_contestants c where c.round_id = current_game.id and c.active)
      else (select count(*) from public.room_gifts g where g.room_id = r.id and g.owner_player_id is not null) end,
    'own_guess', (select e.guess from public.game_round_entries e
      join public.players p on p.id = e.player_id
      where p.user_id = auth.uid() and p.room_id = r.id and e.round_id = current_game.id),
    'memory', case when current_memory.level is null then null else jsonb_build_object(
      'level', current_memory.level,
      'sequence_length', current_memory.level + 3,
      'study_starts_at', current_memory.study_starts_at,
      'study_ends_at', current_memory.study_ends_at,
      'answer_ends_at', current_memory.answer_ends_at,
      'sequence', case when r.host_id = auth.uid() and current_game.status = 'playing'
        and clock_timestamp() < current_memory.study_ends_at then to_jsonb(current_memory.pattern) else null end,
      'is_active', coalesce(own_contestant.active, false),
      'eliminated_level', own_contestant.eliminated_level,
      'own_answer', to_jsonb(own_memory.answer)
    ) end,
    'bomb', case when current_bomb.round_id is not null then jsonb_build_object(
      'holder_player_id', current_bomb.holder_player_id,
      'turn_number', current_bomb.turn_number,
      'ready_at', current_bomb.ready_at,
      'active_player_ids', coalesce((select jsonb_agg(c.player_id order by c.player_id)
        from public.bomb_contestants c where c.round_id = current_game.id and c.eliminated_at is null), '[]'::jsonb),
      'last_eliminated_player_id', (select c.player_id from public.bomb_contestants c
        where c.round_id = current_game.id and c.eliminated_at is not null
        order by c.eliminated_at desc limit 1)
    ) else null end,
    'gift_catch', case when current_game.game_key = 'gift_catch' and current_game.status <> 'roulette' then jsonb_build_object(
      'survival', exists (select 1 from public.gift_catch_contestants contestant where contestant.round_id = current_game.id),
      'active_count', (select count(*) from public.gift_catch_contestants contestant
        where contestant.round_id = current_game.id and contestant.eliminated_at is null),
      'own_eliminated', exists (select 1 from public.gift_catch_contestants contestant
        join public.players p on p.id = contestant.player_id
        where contestant.round_id = current_game.id and contestant.eliminated_at is not null and p.user_id = auth.uid()),
      'items', coalesce((select jsonb_agg(jsonb_build_object(
        'number', item.item_number, 'lane', item.lane, 'kind', item.kind,
        'spawn_ms', item.spawn_ms, 'fall_ms', item.fall_ms
      ) order by item.item_number) from public.gift_catch_items item
      where item.round_id = current_game.id and current_game.status = 'playing'
        and (current_game.ends_at is not null or current_game.starts_at +
          (item.spawn_ms + item.fall_ms + 1000) * interval '1 millisecond' >= clock_timestamp())), '[]'::jsonb),
      'scores', coalesce((select jsonb_agg(jsonb_build_object(
        'player_id', scores.player_id, 'score', scores.score, 'hits', scores.hits, 'positive_hits', scores.positive_hits,
        'eliminated', contestant.eliminated_at is not null
      ) order by contestant.eliminated_at is null desc, scores.score desc, scores.positive_hits desc,
          scores.last_hit_at nulls last, scores.player_id)
      from public.gift_catch_scores(current_game.id) scores
      left join public.gift_catch_contestants contestant on contestant.round_id = current_game.id
        and contestant.player_id = scores.player_id), '[]'::jsonb),
      'own_hits', coalesce((select jsonb_agg(jsonb_build_object(
        'number', hit.item_number, 'points', hit.points
      )) from public.gift_catch_hits hit join public.players p on p.id = hit.player_id
      where hit.round_id = current_game.id and p.user_id = auth.uid()), '[]'::jsonb)
    ) else null end
  )
  from public.rooms r
  left join lateral (
    select * from public.game_rounds g where g.room_id = r.id order by g.round_number desc limit 1
  ) current_game on true
  left join public.bomb_rounds current_bomb on current_bomb.round_id = current_game.id
  left join lateral (
    select * from public.memory_levels m where m.round_id = current_game.id order by m.level desc limit 1
  ) current_memory on true
  left join lateral (
    select c.* from public.memory_contestants c join public.players p on p.id = c.player_id
      where c.round_id = current_game.id and p.user_id = auth.uid()
  ) own_contestant on true
  left join public.memory_entries own_memory on own_memory.round_id = current_game.id
    and own_memory.level = current_memory.level and own_memory.player_id = own_contestant.player_id
  where r.id = p_room_id and public.is_room_member(r.id);
$$;

update public.game_catalog set enabled = true where key = 'pass_the_bomb';

commit;
