-- Run once after 008_pass_the_bomb.sql.
begin;

create table public.santa_contestants (
  round_id uuid not null references public.game_rounds(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  active boolean not null default true,
  primary key (round_id, player_id)
);

create table public.santa_commands (
  round_id uuid not null references public.game_rounds(id) on delete cascade,
  command_number integer not null,
  symbol text not null check (symbol in ('tree', 'gift', 'bell', 'star')),
  obey boolean not null,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  primary key (round_id, command_number)
);

create table public.santa_answers (
  round_id uuid not null,
  command_number integer not null,
  player_id uuid not null,
  symbol text not null check (symbol in ('tree', 'gift', 'bell', 'star')),
  submitted_at timestamptz not null,
  primary key (round_id, command_number, player_id),
  foreign key (round_id, command_number) references public.santa_commands(round_id, command_number) on delete cascade,
  foreign key (round_id, player_id) references public.santa_contestants(round_id, player_id) on delete cascade
);

alter table public.santa_contestants enable row level security;
alter table public.santa_commands enable row level security;
alter table public.santa_answers enable row level security;
revoke all on public.santa_contestants, public.santa_commands, public.santa_answers from public, anon, authenticated;

-- A new command starts after a short pause. The answer window shrinks from
-- five seconds to two seconds as the game progresses.
create function public.start_santa_command(p_round_id uuid, p_number integer)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  game public.game_rounds;
  command_start timestamptz;
  command_end timestamptz;
begin
  select * into game from public.game_rounds where id = p_round_id;
  if not found or game.game_key <> 'santa_says' then raise exception 'Santa Says round not found'; end if;

  command_start := clock_timestamp() + (case when p_number = 1 then 3 else 2 end) * interval '1 second';
  command_end := command_start + greatest(2, 5 - (p_number - 1) * 0.35) * interval '1 second';
  insert into public.santa_commands (round_id, command_number, symbol, obey, starts_at, ends_at)
    values (game.id, p_number, (array['tree','gift','bell','star'])[1 + floor(random()*4)::integer],
      p_number = 1 or random() < 0.65, command_start, command_end);

  update public.game_rounds set status = 'playing', starts_at = command_start, ends_at = command_end
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;
revoke all on function public.start_santa_command(uuid, integer) from public, anon, authenticated;

create function public.complete_santa_command(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  command public.santa_commands;
  correct_players uuid[];
  survivors integer;
  winner_id uuid;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id
    where g.id = p_round_id for update of r;
  if not found then raise exception 'Santa Says round not found'; end if;
  select * into game from public.game_rounds where id = p_round_id;
  if game.game_key <> 'santa_says' or game.status <> 'playing' then return game; end if;
  select * into command from public.santa_commands
    where round_id = game.id order by command_number desc limit 1;
  if clock_timestamp() < command.ends_at then return game; end if;

  select coalesce(array_agg(c.player_id), array[]::uuid[]) into correct_players
    from public.santa_contestants c
    left join public.santa_answers a on a.round_id = c.round_id and a.player_id = c.player_id
      and a.command_number = command.command_number
    where c.round_id = game.id and c.active
      and ((command.obey and a.symbol = command.symbol) or (not command.obey and a.player_id is null));

  -- A command that everyone fails is replayed with a new random command.
  -- This keeps at least one player in the running.
  if cardinality(correct_players) > 0 then
    update public.santa_contestants set active = false
      where round_id = game.id and active and not (player_id = any(correct_players));
  end if;

  select count(*) into survivors from public.santa_contestants where round_id = game.id and active;
  if survivors > 1 and command.command_number < 12 then
    return public.start_santa_command(game.id, command.command_number + 1);
  end if;

  if survivors = 1 then
    select player_id into winner_id from public.santa_contestants where round_id = game.id and active;
  else
    -- At the final command, rank remaining players by successful taps and
    -- total reaction time. If nobody ever tapped correctly, there is no winner.
    select a.player_id into winner_id
      from public.santa_answers a
      join public.santa_commands s on s.round_id = a.round_id and s.command_number = a.command_number
      join public.santa_contestants c on c.round_id = a.round_id and c.player_id = a.player_id
      where a.round_id = game.id and c.active and s.obey and a.symbol = s.symbol
      group by a.player_id
      order by count(*) desc, sum(extract(epoch from a.submitted_at - s.starts_at)),
        min(a.submitted_at), a.player_id limit 1;
  end if;

  update public.game_rounds set status = 'completed', completed_at = clock_timestamp(),
    winner_player_id = winner_id, result = jsonb_build_object('santa_commands', command.command_number)
    where id = game.id returning * into game;
  if winner_id is not null then
    perform public.award_gift_reward(target_room.code, winner_id, gen_random_uuid());
  end if;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;
revoke all on function public.complete_santa_command(uuid) from public, anon, authenticated;

create function public.submit_santa_answer(p_round_id uuid, p_command_number integer, p_symbol text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  command public.santa_commands;
  guest_id uuid;
  submitted timestamptz;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id
    where g.id = p_round_id for update of r;
  if not found then raise exception 'Santa Says round not found'; end if;
  select * into game from public.game_rounds where id = p_round_id;
  if game.game_key <> 'santa_says' or game.status <> 'playing' then return false; end if;
  select p.id into guest_id from public.santa_contestants c join public.players p on p.id = c.player_id
    where c.round_id = game.id and c.active and p.user_id = auth.uid();
  if not found then raise exception 'Only active players can answer'; end if;

  select * into command from public.santa_commands where round_id = game.id order by command_number desc limit 1;
  submitted := clock_timestamp();
  if p_command_number is distinct from command.command_number or
    submitted < command.starts_at or submitted >= command.ends_at then return false; end if;
  if p_symbol is null or p_symbol not in ('tree', 'gift', 'bell', 'star') then raise exception 'Choose a Christmas symbol'; end if;

  insert into public.santa_answers (round_id, command_number, player_id, symbol, submitted_at)
    values (game.id, command.command_number, guest_id, p_symbol, submitted)
    on conflict (round_id, command_number, player_id) do nothing;
  return true;
end;
$$;
revoke all on function public.submit_santa_answer(uuid, integer, text) from public, anon;
grant execute on function public.submit_santa_answer(uuid, integer, text) to authenticated;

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
  if game.game_key = 'santa_says' then
    insert into public.santa_contestants (round_id, player_id)
      select game.id, owner_player_id from public.room_gifts
      where room_id = game.room_id and owner_player_id is not null;
    return public.start_santa_command(game.id, 1);
  end if;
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
  if game.game_key = 'santa_says' then return public.complete_santa_command(p_round_id); end if;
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
    'santa', case when current_command.command_number is not null then jsonb_build_object(
      'number', current_command.command_number,
      'symbol', case when r.host_id = auth.uid() then current_command.symbol else null end,
      'obey', case when r.host_id = auth.uid() then current_command.obey else null end,
      'starts_at', current_command.starts_at,
      'ends_at', current_command.ends_at,
      'active_count', (select count(*) from public.santa_contestants c where c.round_id = current_game.id and c.active),
      'own_active', exists (select 1 from public.santa_contestants c join public.players p on p.id = c.player_id
        where c.round_id = current_game.id and c.active and p.user_id = auth.uid()),
      'own_answer', (select a.symbol from public.santa_answers a join public.players p on p.id = a.player_id
        where a.round_id = current_game.id and a.command_number = current_command.command_number and p.user_id = auth.uid())
    ) else null end,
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
  left join lateral (
    select * from public.santa_commands s where s.round_id = current_game.id order by s.command_number desc limit 1
  ) current_command on true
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

update public.game_catalog set enabled = true where key = 'santa_says';

commit;
