-- Run after 017_playtest_updates.sql.
begin;

alter table public.game_rounds add column quiz_review_status text
  check (quiz_review_status in ('ready','visible','dismissed'));

create function public.quiz_result_report(p_round_id uuid)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'number', q.question_number, 'question', bank.question,
    'correct_answer', q.options[q.correct_option],
    'answers', coalesce((select jsonb_agg(jsonb_build_object(
      'player_id', a.player_id, 'correct', a.answer_option = q.correct_option,
      'seconds', extract(epoch from a.submitted_at - q.starts_at)))
      from public.quiz_answers a where a.round_id = q.round_id and a.question_number = q.question_number), '[]'::jsonb)
  ) order by q.question_number), '[]'::jsonb)
  from public.quiz_questions q join public.quiz_question_bank bank on bank.id = q.question_id
  where q.round_id = p_round_id;
$$;
revoke all on function public.quiz_result_report(uuid) from public, anon, authenticated;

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
  question_start := clock_timestamp() + (case when p_number = 1 then 3 else 1.5 end) * interval '1 second';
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

create or replace function public.advance_quiz(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  question public.quiz_questions;
  answer_count integer;
  participant_count integer;
  winner_id uuid;
  winning_score integer;
  results jsonb;
  reveal_end timestamptz;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id where g.id = p_round_id for update of r;
  if not found then raise exception 'Quiz round not found'; end if;
  select * into game from public.game_rounds where id = p_round_id;
  if game.game_key <> 'christmas_quiz' or game.status <> 'playing' then return game; end if;
  select * into question from public.quiz_questions where round_id = game.id order by question_number desc limit 1;

  if question.reveal_ends_at is null then
    select count(*) into participant_count from public.round_players(game.id);
    select count(*) into answer_count from public.quiz_answers
      where round_id = game.id and question_number = question.question_number;
    if answer_count < participant_count and clock_timestamp() < question.answer_ends_at then return game; end if;

    reveal_end := clock_timestamp() + interval '3 seconds';
    update public.quiz_questions set reveal_ends_at = reveal_end
      where round_id = game.id and question_number = question.question_number;
    update public.game_rounds set ends_at = reveal_end where id = game.id returning * into game;
    update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
    return game;
  end if;

  if clock_timestamp() < question.reveal_ends_at then return game; end if;
  if question.question_number < 8 then
    return public.start_quiz_question(game.id, question.question_number + 1);
  end if;

  select scores.player_id, scores.score into winner_id, winning_score from public.quiz_scores(game.id) scores
    where scores.score > 0 order by scores.score desc, scores.correct_seconds, scores.player_id limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('player_id', scores.player_id, 'score', scores.score, 'correct_seconds', scores.correct_seconds)
    order by scores.score desc, scores.correct_seconds, scores.player_id), '[]'::jsonb)
    into results from public.quiz_scores(game.id) scores;

  update public.game_rounds set status = 'completed', completed_at = clock_timestamp(),
    winner_player_id = winner_id, quiz_review_status = 'ready',
    result = jsonb_build_object('quiz_questions', question.question_number, 'quiz_winner_score', winning_score, 'quiz_scores', results, 'quiz_report', public.quiz_result_report(game.id))
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;

-- The host controls the shared result screen. The mission is drawn only after closing it.
create function public.set_quiz_review(p_code text, p_round_id uuid, p_status text)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Somente o host pode controlar o resultado'; end if;
  select * into game from public.game_rounds where room_id = target_room.id order by round_number desc limit 1;
  if not found or game.id <> p_round_id or game.game_key <> 'christmas_quiz' or game.status <> 'completed' then
    raise exception 'Resultado do quiz indisponível';
  end if;
  if p_status not in ('visible','dismissed') or p_status is null then raise exception 'Controle inválido'; end if;
  if game.quiz_review_status = p_status then return; end if;
  if (p_status = 'visible' and game.quiz_review_status is distinct from 'ready') or
    (p_status = 'dismissed' and game.quiz_review_status is distinct from 'visible') then
    raise exception 'Mostre a tabela antes de encerrar';
  end if;
  update public.game_rounds set quiz_review_status = p_status where id = game.id;
  if p_status = 'dismissed' and game.winner_player_id is not null and game.phase = 1 then
    perform public.award_gift_reward(target_room.code, game.winner_player_id, gen_random_uuid());
  end if;
  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
end;
$$;
revoke all on function public.set_quiz_review(text, uuid, text) from public, anon;
grant execute on function public.set_quiz_review(text, uuid, text) to authenticated;

create or replace function public.spin_game_roulette(p_code text, p_request_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  selected_round public.game_rounds;
  candidate record;
  last_position integer;
  catalog_size integer;
  chosen_game text;
  attempts text[] := array[]::text[];
  rounds_played integer;
  phase_number integer;
  phase_limit integer;
begin
  select * into target_room from public.rooms
    where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Only the host can spin the roulette'; end if;
  if exists (select 1 from public.game_rounds where room_id = target_room.id and quiz_review_status in ('ready','visible')) then
    raise exception 'Mostre e feche o resultado do quiz primeiro';
  end if;
  if target_room.gifts_drawn_at is null then raise exception 'Draw the gifts first'; end if;
  if target_room.stage <> 'lounge' then raise exception 'Open the Christmas Lounge first'; end if;
  if target_room.finale_status = 'completed' then raise exception 'O jogo já terminou'; end if;
  phase_number := case when target_room.finale_status = 'bonus' then 2 else 1 end;
  phase_limit := case when phase_number = 2 then 6 else target_room.round_count end;
  if (phase_number = 1 and (select count(*) from public.room_gifts where room_id = target_room.id and owner_player_id is not null) < 2)
    or (phase_number = 2 and (select count(*) from public.room_bonus_finalists where room_id = target_room.id) < 2) then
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

  select count(*) into rounds_played from public.game_rounds where room_id = target_room.id and phase = phase_number;
  if rounds_played >= phase_limit then raise exception 'All configured rounds have been played'; end if;
  if not exists (
    select 1 from public.game_catalog catalog where catalog.enabled and not exists (
      select 1 from public.game_rounds game
      where game.room_id = target_room.id and game.phase = phase_number and game.game_key = catalog.key
    )
  ) then
    raise exception 'No more minigames are available yet';
  end if;

  -- At most two random spins. If both are repeats, move clockwise
  -- to the next unplayed segment (catalog order decreases as the wheel rotates).
  for candidate in select catalog.key, catalog.position from public.game_catalog catalog
    where catalog.enabled order by random() limit 2
  loop
    attempts := array_append(attempts, candidate.key);
    last_position := candidate.position;
    if not exists (
      select 1 from public.game_rounds game where game.room_id = target_room.id and game.phase = phase_number and game.game_key = candidate.key
    ) then
      chosen_game := candidate.key;
      exit;
    end if;
  end loop;

  if chosen_game is null then
    select max(position) into catalog_size from public.game_catalog;
    select catalog.key into chosen_game
      from public.game_catalog catalog
      where catalog.enabled and not exists (
        select 1 from public.game_rounds game where game.room_id = target_room.id and game.phase = phase_number and game.game_key = catalog.key
      )
      order by (last_position - catalog.position + catalog_size) % catalog_size
      limit 1;
    attempts := array_append(attempts, chosen_game);
  end if;

  insert into public.game_rounds (id, room_id, round_number, game_key, reveal_at, roulette_attempts, phase)
    values (p_request_id, target_room.id, (select count(*) + 1 from public.game_rounds where room_id = target_room.id), chosen_game,
      clock_timestamp() + cardinality(attempts) * interval '4 seconds', attempts, phase_number)
    returning * into selected_round;

  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return selected_round;
end;
$$;

create or replace function public.start_finale(p_code text)
returns public.rooms language plpgsql security definer set search_path = ''
as $$
declare
  target_room public.rooms;
  extras integer;
  eligible integer;
  finalists integer;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Somente o host pode iniciar a final'; end if;
  if exists (select 1 from public.game_rounds where room_id = target_room.id and quiz_review_status in ('ready','visible')) then
    raise exception 'Mostre e feche o resultado do quiz primeiro';
  end if;
  if target_room.finale_status is not null then return target_room; end if;
  if target_room.gifts_drawn_at is null then raise exception 'Sorteie os presentes primeiro'; end if;
  if (select count(*) from public.game_rounds where room_id = target_room.id and phase = 1 and status = 'completed') < target_room.round_count
    or exists (select 1 from public.gift_rewards where room_id = target_room.id and status in ('pending','revealed')) then
    raise exception 'Termine os minigames e as missões primeiro';
  end if;

  select count(*) into eligible from public.room_gifts gift where gift.room_id = target_room.id
    and gift.owner_player_id is not null and not exists (select 1 from public.room_gift_returns flag
      where flag.room_id = target_room.id and flag.player_id = gift.owner_player_id);
  if eligible = 0 then raise exception 'É necessário pelo menos um jogador elegível aos presentes'; end if;

  update public.room_gifts gift set owner_player_id = null, shielded = false
    where gift.room_id = target_room.id and exists (select 1 from public.room_gift_returns flag
      where flag.room_id = target_room.id and flag.player_id = gift.owner_player_id);
  select count(*) into extras from public.room_gifts where room_id = target_room.id and owner_player_id is null;
  if extras = 0 then
    update public.rooms set finale_status = 'completed', stage = 'lounge', gift_revision = gift_revision + 1
      where id = target_room.id returning * into target_room;
    return target_room;
  end if;

  -- Top N eligible players qualify. All players tied at the cutoff qualify.
  with eligible_players as (
    select gift.owner_player_id as player_id,
      (select count(*) from public.game_rounds game where game.room_id = target_room.id and game.phase = 1
        and game.status = 'completed' and game.winner_player_id = gift.owner_player_id) as wins
    from public.room_gifts gift where gift.room_id = target_room.id and gift.owner_player_id is not null
  ), ranked as (
    select player_id, rank() over (order by wins desc) as position from eligible_players
  )
  insert into public.room_bonus_finalists (room_id, player_id)
    select target_room.id, player_id from ranked where position <= extras;

  select count(*) into finalists from public.room_bonus_finalists where room_id = target_room.id;
  update public.rooms set finale_status = 'bonus', stage = 'lounge', gift_revision = gift_revision + 1,
    game_revision = game_revision + 1 where id = target_room.id;
  if finalists = 1 then perform public.allocate_bonus_gifts(target_room.id); end if;
  select * into target_room from public.rooms where id = target_room.id;
  return target_room;
end;
$$;

create or replace function public.finish_finale(p_code text)
returns public.rooms language plpgsql security definer set search_path = ''
as $$
declare target_room public.rooms;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Somente o host pode encerrar a final'; end if;
  if exists (select 1 from public.game_rounds where room_id = target_room.id and quiz_review_status in ('ready','visible')) then
    raise exception 'Mostre e feche o resultado do quiz primeiro';
  end if;
  if target_room.finale_status = 'completed' then return target_room; end if;
  if target_room.finale_status is distinct from 'bonus' or
    (select count(*) from public.game_rounds where room_id = target_room.id and phase = 2 and status = 'completed') < 6 then
    raise exception 'Termine os seis minigames da disputa extra';
  end if;
  perform public.allocate_bonus_gifts(target_room.id);
  select * into target_room from public.rooms where id = target_room.id;
  return target_room;
end;
$$;

create or replace function public.start_santa_command(p_round_id uuid, p_number integer)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  game public.game_rounds;
  command_start timestamptz;
  command_end timestamptz;
  symbols text[];
begin
  select * into game from public.game_rounds where id = p_round_id;
  if not found or game.game_key <> 'santa_says' then raise exception 'Santa Says round not found'; end if;

  symbols := case when game.phase = 2 then array['tree','gift','bell','star','snowman','candy']
    else array['tree','gift','bell','star'] end;
  command_start := clock_timestamp() + (case when p_number = 1 then 2 else 1.5 end) * interval '1 second';
  command_end := command_start + greatest(case when game.phase = 2 then 1.6 else 2 end, (case when game.phase = 2 then 4 else 5 end) - (p_number - 1) * 0.35) * interval '1 second';
  insert into public.santa_commands (round_id, command_number, symbol, obey, starts_at, ends_at)
    values (game.id, p_number, symbols[1 + floor(random()*cardinality(symbols))::integer],
      p_number = 1 or random() < 0.65, command_start, command_end);

  update public.game_rounds set status = 'playing', starts_at = command_start, ends_at = command_end
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;

create or replace function public.submit_quiz_answer(p_round_id uuid, p_question_number integer, p_option integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  updated_game public.game_rounds;
  question public.quiz_questions;
  guest_id uuid;
  submitted timestamptz;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id where g.id = p_round_id for update of r;
  if not found then raise exception 'Quiz round not found'; end if;
  select * into game from public.game_rounds where id = p_round_id;
  if game.game_key <> 'christmas_quiz' or game.status <> 'playing' then return false; end if;
  select p.id into guest_id from public.players p join public.round_players(game.id) contestant
    on contestant.player_id = p.id
    where p.room_id = game.room_id and p.user_id = auth.uid();
  if not found then raise exception 'Only players can answer the quiz'; end if;

  select * into question from public.quiz_questions where round_id = game.id order by question_number desc limit 1;
  submitted := clock_timestamp();
  if p_question_number is distinct from question.question_number or question.reveal_ends_at is not null
    or submitted < question.starts_at or submitted >= question.answer_ends_at then return false; end if;
  if p_option is null or p_option not between 1 and 4 then raise exception 'Choose one of the four answers'; end if;

  insert into public.quiz_answers (round_id, question_number, player_id, answer_option, submitted_at)
    values (game.id, question.question_number, guest_id, p_option, submitted)
    on conflict (round_id, question_number, player_id) do nothing;
  if not found then return true; end if;
  updated_game := public.advance_quiz(game.id);
  if updated_game.ends_at is not distinct from game.ends_at then
    update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  end if;
  return true;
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
    'round', to_jsonb(current_game) - 'gift_snapshot',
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
      'winner_player_id', g.winner_player_id, 'completed_at', g.completed_at, 'round_number', g.round_number, 'result', case when r.host_id = auth.uid() then g.result else null end,
      'gift_snapshot', case when r.host_id = auth.uid() then g.gift_snapshot else null end,
      'performances', case when r.host_id = auth.uid() then public.game_performances(g.id) else null end,
      'quiz_report', case when r.host_id = auth.uid() and g.game_key = 'christmas_quiz' then coalesce(g.result->'quiz_report', public.quiz_result_report(g.id)) else null end) order by g.round_number)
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
      'answers', case when current_quiz.reveal_ends_at is not null then coalesce((select jsonb_agg(jsonb_build_object(
        'player_id', a.player_id, 'option', a.answer_option))
        from public.quiz_answers a where a.round_id = current_game.id and a.question_number = current_quiz.question_number), '[]'::jsonb) else '[]'::jsonb end,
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
      ) order by scores.score desc, scores.positive_hits desc,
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

commit;
