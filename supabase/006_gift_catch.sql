-- Run once after 005_roulette_retries.sql.
begin;

create table public.gift_catch_items (
  round_id uuid not null references public.game_rounds(id) on delete cascade,
  item_number integer not null check (item_number between 1 and 45),
  lane integer not null check (lane between 0 and 3),
  kind text not null check (kind in ('normal', 'gold', 'coal')),
  spawn_ms integer not null check (spawn_ms >= 0),
  fall_ms integer not null check (fall_ms > 0 and spawn_ms + fall_ms <= 20000),
  primary key (round_id, item_number)
);

create table public.gift_catch_hits (
  round_id uuid not null,
  item_number integer not null,
  player_id uuid not null references public.players(id) on delete cascade,
  points integer not null check (points in (-2, 1, 3)),
  hit_at timestamptz not null,
  primary key (round_id, player_id, item_number),
  foreign key (round_id, item_number) references public.gift_catch_items(round_id, item_number) on delete cascade
);

alter table public.gift_catch_items enable row level security;
alter table public.gift_catch_hits enable row level security;
revoke all on public.gift_catch_items, public.gift_catch_hits from anon, authenticated;

-- All players see the same server-generated sequence of falling items.
-- The spawn intervals and fall durations decrease as the game progresses.
create function public.start_gift_catch(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  game public.game_rounds;
  start_time timestamptz;
begin
  select * into game from public.game_rounds where id = p_round_id for update;
  if not found or game.game_key <> 'gift_catch' then raise exception 'Gift Catch round not found'; end if;

  with items as materialized (
    select n, floor(random()*4)::integer as lane, random() as kind_roll,
      (250 + (n - 1) * 570 - floor((n - 1) * (n - 1) * 3.3))::integer as spawn_ms,
      (1850 - (n - 1) * 19)::integer as fall_ms
    from generate_series(1, 45) as n
  )
  insert into public.gift_catch_items (round_id, item_number, lane, kind, spawn_ms, fall_ms)
    select game.id, n, lane,
      case when kind_roll < 0.15 then 'gold' when kind_roll < 0.32 then 'coal' else 'normal' end,
      spawn_ms, least(fall_ms, 20000 - spawn_ms)
    from items;

  start_time := clock_timestamp() + interval '3 seconds';
  update public.game_rounds set status = 'playing', starts_at = start_time,
    ends_at = start_time + interval '20 seconds'
    where id = game.id returning * into game;

  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;
revoke all on function public.start_gift_catch(uuid) from public, anon, authenticated;

-- A catch is accepted once per item per player, within the server's falling
-- time window. The modest 300ms grace allows time for a mobile request to arrive.
-- Points are derived from the item on the server, not a client-provided score.
create function public.catch_gift_item(p_round_id uuid, p_item_number integer)
returns public.gift_catch_hits
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  guest_id uuid;
  item public.gift_catch_items;
  saved_hit public.gift_catch_hits;
  hit_time timestamptz;
  item_points integer;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id where g.id = p_round_id for update of r;
  if not found then raise exception 'Gift Catch round not found'; end if;
  select * into game from public.game_rounds where id = p_round_id;

  select player.id into guest_id from public.players player
    join public.room_gifts gift on gift.owner_player_id = player.id and gift.room_id = player.room_id
    where player.room_id = target_room.id and player.user_id = auth.uid();
  if not found then raise exception 'Only players can catch gifts'; end if;

  select * into saved_hit from public.gift_catch_hits
    where round_id = game.id and player_id = guest_id and item_number = p_item_number;
  if found then return saved_hit; end if;

  if game.game_key <> 'gift_catch' or game.status <> 'playing' then
    raise exception 'This game is not accepting catches';
  end if;
  select * into item from public.gift_catch_items where round_id = game.id and item_number = p_item_number;
  if not found then raise exception 'Item not found'; end if;

  hit_time := clock_timestamp();
  if hit_time < game.starts_at + item.spawn_ms * interval '1 millisecond' then
    raise exception 'That item has not started falling yet';
  end if;
  if hit_time >= game.ends_at or
    hit_time > game.starts_at + (item.spawn_ms + item.fall_ms + 300) * interval '1 millisecond' then
    raise exception 'That item is no longer available';
  end if;

  item_points := case item.kind when 'gold' then 3 when 'coal' then -2 else 1 end;
  insert into public.gift_catch_hits (round_id, item_number, player_id, points, hit_at)
    values (game.id, item.item_number, guest_id, item_points, hit_time)
    returning * into saved_hit;
  return saved_hit;
end;
$$;
revoke all on function public.catch_gift_item(uuid, integer) from public, anon;
grant execute on function public.catch_gift_item(uuid, integer) to authenticated;

-- Common server-authoritative scoreboard used during and after the game.
create function public.gift_catch_scores(p_round_id uuid)
returns table (player_id uuid, score integer, hits integer, positive_hits integer, last_hit_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select gift.owner_player_id,
    coalesce(sum(hit.points), 0)::integer,
    count(hit.item_number)::integer,
    (count(hit.item_number) filter (where hit.points > 0))::integer,
    max(hit.hit_at)
  from public.game_rounds game
  join public.room_gifts gift on gift.room_id = game.room_id and gift.owner_player_id is not null
  left join public.gift_catch_hits hit on hit.round_id = game.id and hit.player_id = gift.owner_player_id
  where game.id = p_round_id
  group by gift.owner_player_id;
$$;
revoke all on function public.gift_catch_scores(uuid) from public, anon, authenticated;

create function public.complete_gift_catch(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  winner_id uuid;
  winner_score integer;
  results jsonb;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id
    where g.id = p_round_id for update of r;
  if not found then raise exception 'Gift Catch round not found'; end if;
  select * into game from public.game_rounds where id = p_round_id for update;
  if game.status <> 'playing' or game.game_key <> 'gift_catch' then return game; end if;
  if clock_timestamp() < game.ends_at then return game; end if;

  -- No taps means no participation. Highest positive or negative total wins
  -- among participants; ties favor more gifts caught, then earlier last catch.
  select scores.player_id, scores.score into winner_id, winner_score
    from public.gift_catch_scores(game.id) scores
    where scores.hits > 0
    order by scores.score desc, scores.positive_hits desc, scores.last_hit_at, scores.player_id
    limit 1;
  select coalesce(jsonb_agg(jsonb_build_object(
    'player_id', scores.player_id, 'score', scores.score, 'hits', scores.hits, 'positive_hits', scores.positive_hits
  ) order by scores.score desc, scores.positive_hits desc, scores.last_hit_at nulls last, scores.player_id), '[]'::jsonb)
  into results from public.gift_catch_scores(game.id) scores;

  update public.game_rounds set status = 'completed', completed_at = clock_timestamp(),
    winner_player_id = winner_id,
    result = jsonb_build_object('winner_score', winner_score, 'scores', results)
    where id = game.id returning * into game;

  if winner_id is not null then
    perform public.award_gift_reward(target_room.code, winner_id, gen_random_uuid());
  end if;
  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return game;
end;
$$;
revoke all on function public.complete_gift_catch(uuid) from public, anon, authenticated;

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
    'gift_catch', case when current_game.game_key = 'gift_catch' and current_game.status <> 'roulette' then jsonb_build_object(
      'items', coalesce((select jsonb_agg(jsonb_build_object(
        'number', item.item_number, 'lane', item.lane, 'kind', item.kind,
        'spawn_ms', item.spawn_ms, 'fall_ms', item.fall_ms
      ) order by item.item_number) from public.gift_catch_items item
      where item.round_id = current_game.id and current_game.status = 'playing'), '[]'::jsonb),
      'scores', coalesce((select jsonb_agg(jsonb_build_object(
        'player_id', scores.player_id, 'score', scores.score, 'hits', scores.hits, 'positive_hits', scores.positive_hits
      ) order by scores.score desc, scores.positive_hits desc, scores.last_hit_at nulls last, scores.player_id)
      from public.gift_catch_scores(current_game.id) scores), '[]'::jsonb),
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


update public.game_catalog set enabled = true where key = 'gift_catch';

commit;
