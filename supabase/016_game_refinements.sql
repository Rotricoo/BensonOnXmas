-- Run after 015_reset_game.sql.
begin;

-- Private return names are configured once when the room is created.
create table public.room_return_names (
  room_id uuid not null references public.rooms(id) on delete cascade,
  player_name text not null check (char_length(player_name) between 1 and 24),
  primary key (room_id, player_name)
);
alter table public.room_return_names enable row level security;
revoke all on public.room_return_names from public, anon, authenticated;

create function public.create_configured_room(
  p_name text, p_player_limit integer, p_gift_count integer, p_return_names text[], p_host_photo text
)
returns public.rooms language plpgsql security definer set search_path = ''
as $$
declare
  new_room public.rooms;
  return_count integer;
begin
  if auth.uid() is null then raise exception 'Sessão não encontrada'; end if;
  select count(distinct lower(trim(name))) into return_count
    from unnest(coalesce(p_return_names, array[]::text[])) as name
    where char_length(trim(name)) > 0;
  if return_count >= p_player_limit then raise exception 'Deixe pelo menos um jogador elegível aos presentes'; end if;

  insert into public.rooms (host_id, name, player_limit, gift_count, round_count, host_photo)
    values (auth.uid(), trim(p_name), p_player_limit, p_gift_count, 6, nullif(p_host_photo, ''))
    returning * into new_room;

  insert into public.room_return_names (room_id, player_name)
    select distinct new_room.id, lower(trim(name))
    from unnest(coalesce(p_return_names, array[]::text[])) as name
    where char_length(trim(name)) > 0;
  return new_room;
end;
$$;
revoke all on function public.create_configured_room(text, integer, integer, text[], text) from public, anon;
grant execute on function public.create_configured_room(text, integer, integer, text[], text) to authenticated;

-- A recovery token is random, short-lived, usable only once, and issued only
-- by the host. The player's ID stays the same, preserving gifts and results.
create table public.player_recovery_tokens (
  token uuid primary key default gen_random_uuid(),
  room_id uuid not null,
  player_id uuid not null,
  expires_at timestamptz not null,
  foreign key (room_id, player_id) references public.players(room_id, id) on delete cascade
);
alter table public.player_recovery_tokens enable row level security;
revoke all on public.player_recovery_tokens from public, anon, authenticated;

create function public.issue_player_recovery(p_code text, p_player_id uuid)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  target_room public.rooms;
  recovery_token uuid;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Somente o host pode recuperar um jogador'; end if;
  if not exists (select 1 from public.players where room_id = target_room.id and id = p_player_id) then
    raise exception 'Jogador não encontrado';
  end if;
  delete from public.player_recovery_tokens where room_id = target_room.id and player_id = p_player_id;
  insert into public.player_recovery_tokens (room_id, player_id, expires_at)
    values (target_room.id, p_player_id, clock_timestamp() + interval '10 minutes') returning token into recovery_token;
  return recovery_token;
end;
$$;
revoke all on function public.issue_player_recovery(text, uuid) from public, anon;
grant execute on function public.issue_player_recovery(text, uuid) to authenticated;

create function public.recover_player(p_token uuid)
returns text language plpgsql security definer set search_path = ''
as $$
declare
  recovery public.player_recovery_tokens;
  target_room public.rooms;
begin
  if auth.uid() is null then raise exception 'Sessão não encontrada'; end if;
  select * into recovery from public.player_recovery_tokens where token = p_token;
  if not found then raise exception 'Link de recuperação inválido ou já utilizado'; end if;

  -- Lock the room before the token, matching the order used by issue/reset.
  select * into target_room from public.rooms where id = recovery.room_id for update;
  if not found then raise exception 'Sala não encontrada'; end if;
  select * into recovery from public.player_recovery_tokens where token = p_token for update;
  if not found or recovery.expires_at <= clock_timestamp() then
    raise exception 'Link de recuperação expirado ou já utilizado';
  end if;
  if target_room.host_id = auth.uid() or exists (
    select 1 from public.players where room_id = recovery.room_id and user_id = auth.uid() and id <> recovery.player_id
  ) then
    raise exception 'Abra o link em uma sessão separada do host e dos outros jogadores';
  end if;

  update public.players set user_id = auth.uid() where room_id = recovery.room_id and id = recovery.player_id;
  if not found then raise exception 'Jogador não encontrado'; end if;
  delete from public.player_recovery_tokens where token = p_token;
  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return target_room.code;
end;
$$;
revoke all on function public.recover_player(uuid) from public, anon;
grant execute on function public.recover_player(uuid) to authenticated;

create function public.reset_room_completely(p_code text)
returns public.rooms language plpgsql security definer set search_path = ''
as $$
declare target_room public.rooms;
begin
  -- Reuse the host check and room lock in the ordinary reset.
  target_room := public.reset_room_game(p_code);
  delete from public.players where room_id = target_room.id;
  -- Player deletion cascades private return flags and recovery tokens.
  update public.rooms set gift_revision = gift_revision + 1, game_revision = game_revision + 1
    where id = target_room.id returning * into target_room;
  return target_room;
end;
$$;
revoke all on function public.reset_room_completely(text) from public, anon;
grant execute on function public.reset_room_completely(text) to authenticated;

create or replace function public.draw_room_gifts(p_code text)
returns public.rooms
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  player_count integer;
  missing_names text;
begin
  select * into target_room from public.rooms
    where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Only the room host can draw the gifts'; end if;

  if target_room.gifts_drawn_at is not null then return target_room; end if;
  if target_room.stage <> 'lounge' then raise exception 'Open the Christmas Lounge first'; end if;

  select count(*) into player_count from public.players where room_id = target_room.id;
  if player_count = 0 then raise exception 'At least one player must join before the draw'; end if;
  if player_count > target_room.gift_count then raise exception 'There are not enough gifts'; end if;

  -- Match the private names to actual joined players before the draw.
  -- Do not silently misclassify someone if an expected nickname is absent or ambiguous.
  select string_agg(config.player_name, ', ' order by config.player_name) into missing_names
    from public.room_return_names config
    where config.room_id = target_room.id and (
      select count(*) from public.players p where p.room_id = target_room.id and lower(trim(p.name)) = config.player_name
    ) <> 1;
  if missing_names is not null then
    raise exception 'Confira os nomes configurados para devolver presentes: %', missing_names;
  end if;
  insert into public.room_gift_returns (room_id, player_id)
    select target_room.id, p.id from public.players p join public.room_return_names config
      on config.room_id = p.room_id and config.player_name = lower(trim(p.name))
    where p.room_id = target_room.id on conflict do nothing;

  with shuffled_players as (
    select id, row_number() over (order by random()) as position
    from public.players where room_id = target_room.id
  ), shuffled_gifts as (
    select number, row_number() over (order by random()) as position
    from generate_series(1, target_room.gift_count) as number
  )
  insert into public.room_gifts (room_id, number, owner_player_id)
    select target_room.id, g.number, p.id
    from shuffled_gifts g left join shuffled_players p using (position);

  update public.rooms set gifts_drawn_at = now(), gift_revision = gift_revision + 1
    where id = target_room.id returning * into target_room;

  return target_room;
end;
$$;

create or replace function public.get_gift_state(p_room_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'gifts', coalesce((
      select jsonb_agg(to_jsonb(g) order by g.number)
      from public.room_gifts g where g.room_id = r.id
    ), '[]'::jsonb),
    'latest_reward', (
      select to_jsonb(reward) from public.gift_rewards reward
      where reward.room_id = r.id order by reward.created_at desc, reward.id desc limit 1
    ),
    'return_names', case when r.host_id = auth.uid() then coalesce((
      select jsonb_agg(config.player_name order by config.player_name) from public.room_return_names config where config.room_id = r.id), '[]'::jsonb) else null end,
    'mission_history', case when r.host_id = auth.uid() then coalesce((
      select jsonb_agg(to_jsonb(reward) order by reward.created_at)
        from public.gift_rewards reward where reward.room_id = r.id), '[]'::jsonb) else null end,
    'return_player_ids', case when r.host_id = auth.uid() then coalesce((
      select jsonb_agg(flag.player_id) from public.room_gift_returns flag where flag.room_id = r.id), '[]'::jsonb) else null end,
    'bonus_finalists', coalesce((select jsonb_agg(jsonb_build_object('player_id', f.player_id, 'final_rank', f.final_rank)
      order by f.final_rank nulls last, f.player_id) from public.room_bonus_finalists f where f.room_id = r.id), '[]'::jsonb),
    'bonus_gifts', coalesce((select jsonb_agg(jsonb_build_object('number', g.gift_number, 'owner_player_id', g.player_id)
      order by g.gift_number) from public.room_bonus_gifts g where g.room_id = r.id), '[]'::jsonb),
    'drawn_at', r.gifts_drawn_at,
    'revision', r.gift_revision
  )
  from public.rooms r
  where r.id = p_room_id and public.is_room_member(r.id);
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
      'used', exists (select 1 from public.game_rounds g where g.room_id = r.id and g.game_key = c.key and g.phase = case when r.finale_status = 'bonus' or current_game.phase = 2 then 2 else 1 end)
    ) order by c.position) from public.game_catalog c),
    'wins', coalesce((select jsonb_object_agg(w.player_id, w.win_count)
      from (select g.winner_player_id as player_id, count(*) as win_count
        from public.game_rounds g where g.room_id = r.id and g.phase = 1 and g.status = 'completed' and g.winner_player_id is not null
        group by g.winner_player_id) w), '{}'::jsonb),
    'bonus_wins', coalesce((select jsonb_object_agg(w.player_id, w.win_count)
      from (select g.winner_player_id as player_id, count(*) as win_count
        from public.game_rounds g where g.room_id = r.id and g.phase = 2 and g.status = 'completed' and g.winner_player_id is not null
        group by g.winner_player_id) w), '{}'::jsonb),
    'history', coalesce((select jsonb_agg(jsonb_build_object('game_key', g.game_key, 'phase', g.phase,
      'winner_player_id', g.winner_player_id, 'completed_at', g.completed_at, 'round_number', g.round_number) order by g.round_number)
      from public.game_rounds g where g.room_id = r.id and g.status = 'completed'), '[]'::jsonb),
    'submitted_count', case when current_game.game_key = 'christmas_memory' then
      (select count(*) from public.memory_entries e
        join public.memory_contestants c on c.round_id = e.round_id and c.player_id = e.player_id
        where e.round_id = current_game.id and e.level = current_memory.level and c.active)
      else (select count(*) from public.game_round_entries e where e.round_id = current_game.id) end,
    'participant_count', case when current_game.game_key = 'christmas_memory' then
      (select count(*) from public.memory_contestants c where c.round_id = current_game.id and c.active)
      else (select count(*) from public.round_players(current_game.id)) end,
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
    'quiz', case when current_quiz.question_number is not null then jsonb_build_object(
      'number', current_quiz.question_number,
      'total', 8,
      'question', quiz_bank.question,
      'category', quiz_bank.category,
      'eligible', exists (select 1 from public.round_players(current_game.id) contestant
        join public.players p on p.id = contestant.player_id where p.user_id = auth.uid()),
      'options', to_jsonb(current_quiz.options),
      'starts_at', current_quiz.starts_at,
      'answer_ends_at', current_quiz.answer_ends_at,
      'reveal_ends_at', current_quiz.reveal_ends_at,
      'correct_option', case when current_quiz.reveal_ends_at is not null then current_quiz.correct_option else null end,
      'submitted_count', (select count(*) from public.quiz_answers a where a.round_id = current_game.id
        and a.question_number = current_quiz.question_number),
      'own_answer', (select a.answer_option from public.quiz_answers a join public.players p on p.id = a.player_id
        where a.round_id = current_game.id and a.question_number = current_quiz.question_number and p.user_id = auth.uid()),
      'own_score', coalesce((select s.score from public.quiz_scores(current_game.id) s join public.players p on p.id = s.player_id
        where p.user_id = auth.uid()), 0)
    ) else null end,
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
    select * from public.quiz_questions q where q.round_id = current_game.id order by q.question_number desc limit 1
  ) current_quiz on true
  left join public.quiz_question_bank quiz_bank on quiz_bank.id = current_quiz.question_id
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

create or replace function public.start_quiz_question(p_round_id uuid, p_number integer)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  game public.game_rounds;
  selected public.quiz_question_bank;
  shuffled_options text[];
  question_start timestamptz;
  question_end timestamptz;
  use_approved_bank boolean;
begin
  select * into game from public.game_rounds where id = p_round_id;
  if not found or game.game_key <> 'christmas_quiz' then raise exception 'Quiz round not found'; end if;

  -- A quiz already underway finishes with the same bank it started with.
  select coalesce((
    select bank.approved from public.quiz_questions q
      join public.quiz_question_bank bank on bank.id = q.question_id
      where q.round_id = game.id and q.question_number = 1
  ), true) into use_approved_bank;

  select bank.* into selected from public.quiz_question_bank bank
    where bank.approved = use_approved_bank and bank.difficulty = game.phase
      and bank.category in ('natal','pop','australia','brasil')
      and (select count(*) from public.quiz_questions current_question
        join public.quiz_question_bank previous_bank on previous_bank.id = current_question.question_id
        where current_question.round_id = game.id and previous_bank.category = bank.category) < 2
      and not exists (select 1 from public.quiz_questions q
      join public.game_rounds played on played.id = q.round_id
      where played.room_id = game.room_id and q.question_id = bank.id)
    order by random() limit 1;
  if not found then raise exception 'Não há perguntas suficientes para esta categoria'; end if;

  select array_agg(choice order by random()) into shuffled_options from unnest(selected.options) as choice;
  question_start := clock_timestamp() + interval '3 seconds';
  question_end := question_start + (case when game.phase = 2 then 9 else 12 end) * interval '1 second';

  insert into public.quiz_questions (round_id, question_number, question_id, options, correct_option, starts_at, answer_ends_at)
    values (game.id, p_number, selected.id, shuffled_options,
      array_position(shuffled_options, selected.correct_answer), question_start, question_end);

  update public.game_rounds set status = 'playing', starts_at = question_start, ends_at = question_end
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;

create or replace function public.ensure_survival_gift_items(p_round_id uuid)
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
    next_spawn := previous_spawn + greatest(220, round((case when game.phase = 2 then 540 else 740 end) / (1 + previous_spawn / 50000.0))::integer);
  end if;

  if next_spawn < elapsed - 4000 then next_spawn := elapsed + 250; end if;

  while next_spawn <= elapsed + 12000 loop
    spawn_gap := greatest(220, round((case when game.phase = 2 then 540 else 740 end) / (1 + next_spawn / 50000.0))::integer);
    fall_duration := greatest(600, least(round((case when game.phase = 2 then 1800 else 2450 end) / (1 + next_spawn / 60000.0))::integer, 3 * spawn_gap - 50));
    select available.lane into selected_lane
      from generate_series(0,3) as available(lane)
      where available.lane not in (
        select previous.lane from public.gift_catch_items previous
        where previous.round_id = game.id order by previous.item_number desc limit 2
      )
      order by random() limit 1;

    probability_coal := least(0.42, (case when game.phase = 2 then 0.26 else 0.18 end) + (next_spawn / 1000.0) * 0.003);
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

commit;
