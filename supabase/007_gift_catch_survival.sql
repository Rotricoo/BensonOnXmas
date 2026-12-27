-- Run once after 006_gift_catch.sql. Timed rounds created before this
-- migration remain playable; new Gift Catch rounds use survival rules.
begin;

-- Remove only the original 45-item and 20-second limits.
do $$
declare
  constraint_name text;
  removed integer := 0;
begin
  for constraint_name in
    select conname from pg_constraint
    where conrelid = 'public.gift_catch_items'::regclass and contype = 'c'
      and (pg_get_constraintdef(oid) like '%45%' or pg_get_constraintdef(oid) like '%20000%')
  loop
    execute format('alter table public.gift_catch_items drop constraint %I', constraint_name);
    removed := removed + 1;
  end loop;
  if removed <> 2 then raise exception 'Unexpected existing Gift Catch item constraints'; end if;
end;
$$;

alter table public.gift_catch_items
  add constraint gift_catch_item_number_positive check (item_number > 0),
  add constraint gift_catch_fall_duration_positive check (fall_ms > 0);

create table public.gift_catch_contestants (
  round_id uuid not null references public.game_rounds(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  eliminated_at timestamptz,
  primary key (round_id, player_id)
);

alter table public.gift_catch_contestants enable row level security;
revoke all on public.gift_catch_contestants from anon, authenticated;

-- Keep a rolling schedule 12 seconds ahead of the server clock. Missed gifts
-- do not eliminate anyone, so after a long disconnect we can safely skip
-- generating historical items instead of filling the database with them.
-- Avoid the previous two lanes to prevent overlapping items at higher speed.
create function public.ensure_survival_gift_items(p_round_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  game public.game_rounds;
  item_number integer;
  previous_spawn integer;
  elapsed integer;
  next_spawn integer;
  spawn_gap integer;
  fall_duration integer;
  selected_lane integer;
  selected_kind text;
  probability_coal double precision;
  kind_roll double precision;
begin
  select * into game from public.game_rounds where id = p_round_id;
  if not found or game.status <> 'playing' or game.game_key <> 'gift_catch' then return; end if;
  if not exists (select 1 from public.gift_catch_contestants where round_id = game.id) then return; end if;

  elapsed := greatest(0, floor(extract(epoch from (clock_timestamp() - game.starts_at))*1000)::integer);
  select item.item_number, item.spawn_ms into item_number, previous_spawn
    from public.gift_catch_items item where item.round_id = game.id order by item.item_number desc limit 1;
  if not found then
    item_number := 1;
    next_spawn := 250;
  else
    item_number := item_number + 1;
    next_spawn := previous_spawn + greatest(300, 700 - floor(previous_spawn / 1000.0)::integer * 6);
  end if;

  if next_spawn < elapsed - 4000 then next_spawn := elapsed + 250; end if;

  while next_spawn <= elapsed + 12000 loop
    spawn_gap := greatest(300, 700 - floor(next_spawn / 1000.0)::integer * 6);
    fall_duration := greatest(800, least(2350 - floor(next_spawn / 1000.0)::integer * 14, 3 * spawn_gap - 50));
    select available.lane into selected_lane
      from generate_series(0,3) as available(lane)
      where available.lane not in (
        select previous.lane from public.gift_catch_items previous
        where previous.round_id = game.id order by previous.item_number desc limit 2
      )
      order by random() limit 1;

    probability_coal := least(0.42, 0.18 + (next_spawn / 1000.0) * 0.003);
    kind_roll := random();
    selected_kind := case
      when kind_roll < probability_coal then 'coal'
      when kind_roll < probability_coal + 0.15 then 'gold'
      else 'normal'
    end;

    insert into public.gift_catch_items (round_id, item_number, lane, kind, spawn_ms, fall_ms)
      values (game.id, item_number, selected_lane, selected_kind, next_spawn, fall_duration);

    item_number := item_number + 1;
    next_spawn := next_spawn + spawn_gap;
  end loop;
end;
$$;
revoke all on function public.ensure_survival_gift_items(uuid) from public, anon, authenticated;

create or replace function public.start_gift_catch(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  game public.game_rounds;
begin
  select * into game from public.game_rounds where id = p_round_id for update;
  if not found or game.game_key <> 'gift_catch' then raise exception 'Gift Catch round not found'; end if;

  insert into public.gift_catch_contestants (round_id, player_id)
    select game.id, owner_player_id from public.room_gifts
    where room_id = game.room_id and owner_player_id is not null;

  update public.game_rounds set status = 'playing',
    starts_at = clock_timestamp() + interval '3 seconds',
    ends_at = null
    where id = game.id returning * into game;

  perform public.ensure_survival_gift_items(game.id);
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;

-- Any room member can request more future items. No manual game result or
-- player elimination can be requested via this function.
create function public.advance_gift_catch(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id
    where g.id = p_round_id for update of r;
  if not found or not public.is_room_member(target_room.id) then raise exception 'Room access required'; end if;
  select * into game from public.game_rounds where id = p_round_id;
  perform public.ensure_survival_gift_items(game.id);
  return game;
end;
$$;
revoke all on function public.advance_gift_catch(uuid) from public, anon;
grant execute on function public.advance_gift_catch(uuid) to authenticated;

-- Finish survival when exactly one player remains. The previous timed
-- version still calculates its high-score winner normally.
create or replace function public.complete_gift_catch(p_round_id uuid)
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
  survival boolean;
  survivors integer;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id
    where g.id = p_round_id for update of r;
  if not found then raise exception 'Gift Catch round not found'; end if;
  select * into game from public.game_rounds where id = p_round_id for update;
  if game.status <> 'playing' or game.game_key <> 'gift_catch' then return game; end if;

  survival := exists (select 1 from public.gift_catch_contestants where round_id = game.id);
  if survival then
    select count(*) into survivors from public.gift_catch_contestants
      where round_id = game.id and eliminated_at is null;
    if survivors > 1 then return game; end if;
    select player_id into winner_id from public.gift_catch_contestants
      where round_id = game.id and eliminated_at is null;
    select scores.score into winner_score from public.gift_catch_scores(game.id) scores
      where scores.player_id = winner_id;
  else
    if clock_timestamp() < game.ends_at then return game; end if;
    select scores.player_id, scores.score into winner_id, winner_score
      from public.gift_catch_scores(game.id) scores where scores.hits > 0
      order by scores.score desc, scores.positive_hits desc, scores.last_hit_at, scores.player_id limit 1;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'player_id', scores.player_id, 'score', scores.score, 'hits', scores.hits,
    'positive_hits', scores.positive_hits, 'eliminated', contestant.eliminated_at is not null
  ) order by contestant.eliminated_at is null desc, scores.score desc, scores.positive_hits desc,
      scores.last_hit_at nulls last, scores.player_id), '[]'::jsonb)
  into results from public.gift_catch_scores(game.id) scores
  left join public.gift_catch_contestants contestant
    on contestant.round_id = game.id and contestant.player_id = scores.player_id;

  update public.game_rounds set status = 'completed', completed_at = clock_timestamp(),
    winner_player_id = winner_id,
    result = jsonb_build_object('winner_score', winner_score, 'survival', survival, 'scores', results)
    where id = game.id returning * into game;

  if winner_id is not null then
    perform public.award_gift_reward(target_room.code, winner_id, gen_random_uuid());
  end if;
  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return game;
end;
$$;

create or replace function public.catch_gift_item(p_round_id uuid, p_item_number integer)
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

  if exists (select 1 from public.gift_catch_contestants
    where round_id = game.id and player_id = guest_id and eliminated_at is not null) then
    raise exception 'You have been eliminated';
  end if;

  if game.game_key <> 'gift_catch' or game.status <> 'playing' then
    raise exception 'This game is not accepting catches';
  end if;
  select * into item from public.gift_catch_items where round_id = game.id and item_number = p_item_number;
  if not found then raise exception 'Item not found'; end if;

  hit_time := clock_timestamp();
  if hit_time < game.starts_at + item.spawn_ms * interval '1 millisecond' then
    raise exception 'That item has not started falling yet';
  end if;
  if (game.ends_at is not null and hit_time >= game.ends_at) or
    hit_time > game.starts_at + (item.spawn_ms + item.fall_ms + 300) * interval '1 millisecond' then
    raise exception 'That item is no longer available';
  end if;

  item_points := case item.kind when 'gold' then 3 when 'coal' then -2 else 1 end;
  insert into public.gift_catch_hits (round_id, item_number, player_id, points, hit_at)
    values (game.id, item.item_number, guest_id, item_points, hit_time)
    returning * into saved_hit;
  if item.kind = 'coal' and exists (
    select 1 from public.gift_catch_contestants where round_id = game.id and player_id = guest_id
  ) then
    update public.gift_catch_contestants set eliminated_at = hit_time
      where round_id = game.id and player_id = guest_id and eliminated_at is null;
    update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
    perform public.complete_gift_catch(game.id);
  end if;
  return saved_hit;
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



commit;
