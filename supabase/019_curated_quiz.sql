-- Run after 018_quiz_presentation.sql. Keep previous games reproducible.
begin;

alter table public.quiz_question_bank
  add column bank_version integer not null default 0 check (bank_version >= 0),
  add column artwork text check (artwork in ('abaporu'));

-- Approved questions from the previous releases form version 1.
update public.quiz_question_bank set bank_version = 1 where approved;

-- Copy the eighteen retained questions instead of changing historical rows.
with retained(question, difficulty, artwork) as (values
  ('Em qual país existe a tradição de comer KFC no Natal?', 2, null::text),
  ('Em Esqueceram de Mim, para onde viaja a família de Kevin?', 1, null::text),
  ('Em qual país fica Rovaniemi, conhecida como a terra do Papai Noel?', 2, null::text),
  ('Qual é o nome do rato protagonista de Ratatouille?', 1, null::text),
  ('Qual personagem cria os uniformes dos super-heróis em Os Incríveis?', 1, null::text),
  ('Em Monstros S.A., qual é o apelido da menininha?', 1, null::text),
  ('Qual é o nome do colar azul do filme Titanic?', 2, null::text),
  ('Qual espécie de peixe é a Dory?', 2, null::text),
  ('Qual é o nome da cafeteria de Friends?', 2, null::text),
  ('Qual animal aparece ao lado do canguru no brasão australiano?', 1, null::text),
  ('Qual animal australiano faz cocô em formato de cubo?', 1, null::text),
  ('Qual foi a primeira cidade australiana a sediar as Olimpíadas?', 2, null::text),
  ('Qual animal aparece na moeda australiana de cinco centavos?', 2, null::text),
  ('Qual foi a primeira capital do Brasil colonial?', 1, null::text),
  ('Qual destes países não faz fronteira com o Brasil?', 1, null::text),
  ('Quem foi o primeiro astronauta brasileiro?', 1, null::text),
  ('Quem pintou o quadro Abaporu?', 2, 'abaporu'::text),
  ('Quem compôs Garota de Ipanema?', 2, null::text)
)
insert into public.quiz_question_bank (category, question, options, correct_answer, difficulty, approved, bank_version, artwork)
select bank.category, bank.question, bank.options, bank.correct_answer,
  retained.difficulty, true, 2, retained.artwork
from retained join public.quiz_question_bank bank on bank.question = retained.question and bank.bank_version = 1;

insert into public.quiz_question_bank (category, question, options, correct_answer, difficulty, approved, bank_version)
values ('natal', 'Qual destes personagens verdes tem um cachorro chamado Max como melhor amigo?',
  array['Shrek', 'Grinch', 'Hulk', 'Kermit (Caco)'], 'Grinch', 1, true, 2);

update public.quiz_question_bank set approved = false where approved and bank_version <> 2;

-- Two questions per category and round are always available, with no repeats between rounds.
do $$
begin
  if (select count(*) from public.quiz_question_bank where approved and bank_version = 2) <> 19 or exists (
    select 1 from unnest(array['natal','pop','australia','brasil']) as category(name)
    cross join generate_series(1, 2) as phase(number)
    where (select count(*) from public.quiz_question_bank bank
      where bank.approved and bank.bank_version = 2 and bank.category = category.name and bank.difficulty = phase.number) < 2
  ) then raise exception 'O quiz precisa de duas perguntas por categoria e fase'; end if;
end;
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
  selected_version integer;
begin
  select * into game from public.game_rounds where id = p_round_id;
  if not found or game.game_key <> 'christmas_quiz' then raise exception 'Quiz round not found'; end if;

  -- Keep both quiz rounds in an existing room on the same question bank.
  -- A new or reset game begins with the latest approved version.
  select coalesce((
    select bank.bank_version from public.quiz_questions q
      join public.quiz_question_bank bank on bank.id = q.question_id
      join public.game_rounds played on played.id = q.round_id
      where played.room_id = game.room_id
      order by played.round_number, q.question_number limit 1
  ), (select max(bank_version) from public.quiz_question_bank where approved)) into selected_version;

  select bank.* into selected from public.quiz_question_bank bank
    where bank.bank_version = selected_version and bank.difficulty = game.phase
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
      'artwork', quiz_bank.artwork,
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
