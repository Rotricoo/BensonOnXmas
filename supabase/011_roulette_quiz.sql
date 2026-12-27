-- Run once after 010_christmas_quiz.sql.
begin;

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
  if not exists (
    select 1 from public.game_catalog catalog where catalog.enabled and not exists (
      select 1 from public.game_rounds game
      where game.room_id = target_room.id and game.game_key = catalog.key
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
      select 1 from public.game_rounds game where game.room_id = target_room.id and game.game_key = candidate.key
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
        select 1 from public.game_rounds game where game.room_id = target_room.id and game.game_key = catalog.key
      )
      order by (last_position - catalog.position + catalog_size) % catalog_size
      limit 1;
    attempts := array_append(attempts, chosen_game);
  end if;

  insert into public.game_rounds (id, room_id, round_number, game_key, reveal_at, roulette_attempts)
    values (p_request_id, target_room.id, rounds_played + 1, chosen_game,
      clock_timestamp() + cardinality(attempts) * interval '4 seconds', attempts)
    returning * into selected_round;

  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return selected_round;
end;
$$;

-- Preserve previously played questions; future quizzes use the four themed banks.
alter table public.quiz_question_bank add column category text not null default 'legacy'
  check (category in ('legacy', 'natal', 'pop', 'australia', 'brasil'));

-- Provisional questions for testing. The host will review the final bank.
insert into public.quiz_question_bank (category, question, options, correct_answer) values
  ('natal', 'Quem compôs a música do balé O Quebra-Nozes?', array['Piotr Tchaikovsky', 'Wolfgang Mozart', 'Ludwig van Beethoven', 'Frédéric Chopin'], 'Piotr Tchaikovsky'),
  ('natal', 'Quem escreveu Um Conto de Natal (A Christmas Carol)?', array['Charles Dickens', 'Jane Austen', 'Oscar Wilde', 'J. R. R. Tolkien'], 'Charles Dickens'),
  ('natal', 'Em que língua foi escrito originalmente o clássico natalino Silent Night?', array['Alemão', 'Inglês', 'Latim', 'Francês'], 'Alemão'),
  ('pop', 'Qual banda lançou Bohemian Rhapsody?', array['Queen', 'ABBA', 'Fleetwood Mac', 'The Beatles'], 'Queen'),
  ('pop', 'Quem interpreta Ally no filme Nasce Uma Estrela (2018)?', array['Lady Gaga', 'Beyoncé', 'Adele', 'Rihanna'], 'Lady Gaga'),
  ('pop', 'Qual artista lançou o álbum Thriller?', array['Michael Jackson', 'Prince', 'David Bowie', 'Elton John'], 'Michael Jackson'),
  ('australia', 'Em qual estado australiano fica a Grande Barreira de Corais?', array['Queensland', 'Victoria', 'Tasmania', 'South Australia'], 'Queensland'),
  ('australia', 'Qual cidade australiana sediou os Jogos Olímpicos de 2000?', array['Sydney', 'Melbourne', 'Brisbane', 'Perth'], 'Sydney'),
  ('australia', 'Qual é a capital da Austrália?', array['Canberra', 'Sydney', 'Melbourne', 'Adelaide'], 'Canberra'),
  ('brasil', 'Qual era a capital do Brasil imediatamente antes de Brasília?', array['Rio de Janeiro', 'Salvador', 'São Paulo', 'Belo Horizonte'], 'Rio de Janeiro'),
  ('brasil', 'A qual estado pertence o arquipélago de Fernando de Noronha?', array['Pernambuco', 'Ceará', 'Bahia', 'Rio Grande do Norte'], 'Pernambuco'),
  ('brasil', 'Qual artista brasileiro pintou Abaporu?', array['Tarsila do Amaral', 'Candido Portinari', 'Anita Malfatti', 'Di Cavalcanti'], 'Tarsila do Amaral');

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
begin
  select * into game from public.game_rounds where id = p_round_id;
  if not found or game.game_key <> 'christmas_quiz' then raise exception 'Quiz round not found'; end if;

  select bank.* into selected from public.quiz_question_bank bank
    where bank.category = (array['natal','pop','australia','brasil'])[1 + (p_number - 1) / 2]
      and not exists (select 1 from public.quiz_questions q
      where q.round_id = game.id and q.question_id = bank.id)
    order by random() limit 1;
  if not found then raise exception 'No quiz questions remaining'; end if;

  select array_agg(choice order by random()) into shuffled_options from unnest(selected.options) as choice;
  question_start := clock_timestamp() + interval '3 seconds';
  question_end := question_start + interval '12 seconds';

  insert into public.quiz_questions (round_id, question_number, question_id, options, correct_option, starts_at, answer_ends_at)
    values (game.id, p_number, selected.id, shuffled_options,
      array_position(shuffled_options, selected.correct_answer), question_start, question_end);

  update public.game_rounds set status = 'playing', starts_at = question_start, ends_at = question_end
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;
revoke all on function public.start_quiz_question(uuid, integer) from public, anon, authenticated;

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
    'quiz', case when current_quiz.question_number is not null then jsonb_build_object(
      'number', current_quiz.question_number,
      'total', 8,
      'question', quiz_bank.question,
      'category', quiz_bank.category,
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

commit;
