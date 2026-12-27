-- Run once after 009_santa_says.sql.
begin;

create table public.quiz_question_bank (
  id integer generated always as identity primary key,
  question text not null,
  options text[] not null check (cardinality(options) = 4),
  correct_answer text not null check (correct_answer = any(options))
);

insert into public.quiz_question_bank (question, options, correct_answer) values
  ('What date is Christmas Day?', array['December 24', 'December 25', 'December 26', 'January 1'], 'December 25'),
  ('What colour is Rudolph’s nose?', array['Red', 'Blue', 'Green', 'Gold'], 'Red'),
  ('What is the name of the green character who tries to steal Christmas?', array['The Grinch', 'Frosty', 'Scrooge', 'Rudolph'], 'The Grinch'),
  ('What is Frosty made of?', array['Snow', 'Gingerbread', 'Wood', 'Candy'], 'Snow'),
  ('How many days are in an Advent calendar that ends on Christmas Eve?', array['24', '12', '25', '31'], '24'),
  ('Which holiday falls on December 26 in Australia?', array['Boxing Day', 'Australia Day', 'New Year’s Day', 'Labour Day'], 'Boxing Day'),
  ('Which season is it at Christmas in Australia?', array['Summer', 'Winter', 'Spring', 'Autumn'], 'Summer'),
  ('What shape is a traditional candy cane?', array['A hook', 'A circle', 'A triangle', 'A square'], 'A hook'),
  ('What is Santa’s sleigh traditionally pulled by?', array['Reindeer', 'Polar bears', 'Horses', 'Penguins'], 'Reindeer'),
  ('What plant is associated with kissing at Christmas?', array['Mistletoe', 'Lavender', 'Bamboo', 'Cactus'], 'Mistletoe'),
  ('What is the main flavour of gingerbread?', array['Ginger', 'Banana', 'Lemon', 'Mint'], 'Ginger'),
  ('Which ballet is a Christmas classic?', array['The Nutcracker', 'Swan Lake', 'Giselle', 'Sleeping Beauty'], 'The Nutcracker'),
  ('What is the first name of the famous miser Scrooge?', array['Ebenezer', 'Oliver', 'Arthur', 'George'], 'Ebenezer'),
  ('Which month comes immediately after Christmas?', array['January', 'November', 'February', 'October'], 'January'),
  ('Which of these is a Christmas carol?', array['Silent Night', 'Happy Birthday', 'Twinkle Twinkle Little Star', 'Waltzing Matilda'], 'Silent Night'),
  ('What are Christmas stockings traditionally filled with?', array['Small gifts and treats', 'Sand', 'Snow', 'Water'], 'Small gifts and treats'),
  ('Which drink is often made with eggs, milk and sugar at Christmas?', array['Eggnog', 'Lemonade', 'Espresso', 'Ginger beer'], 'Eggnog'),
  ('How many days does the song “The Twelve Days of Christmas” count?', array['12', '7', '24', '30'], '12');

create table public.quiz_questions (
  round_id uuid not null references public.game_rounds(id) on delete cascade,
  question_number integer not null check (question_number between 1 and 8),
  question_id integer not null references public.quiz_question_bank(id),
  options text[] not null check (cardinality(options) = 4),
  correct_option integer not null check (correct_option between 1 and 4),
  starts_at timestamptz not null,
  answer_ends_at timestamptz not null,
  reveal_ends_at timestamptz,
  primary key (round_id, question_number),
  unique (round_id, question_id)
);

create table public.quiz_answers (
  round_id uuid not null,
  question_number integer not null,
  player_id uuid not null references public.players(id) on delete cascade,
  answer_option integer not null check (answer_option between 1 and 4),
  submitted_at timestamptz not null,
  primary key (round_id, question_number, player_id),
  foreign key (round_id, question_number) references public.quiz_questions(round_id, question_number) on delete cascade
);

alter table public.quiz_question_bank enable row level security;
alter table public.quiz_questions enable row level security;
alter table public.quiz_answers enable row level security;
revoke all on public.quiz_question_bank, public.quiz_questions, public.quiz_answers from public, anon, authenticated;

create function public.start_quiz_question(p_round_id uuid, p_number integer)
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
    where not exists (select 1 from public.quiz_questions q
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

-- Only revealed questions contribute to the public scores.
create function public.quiz_scores(p_round_id uuid)
returns table (player_id uuid, score integer, correct_seconds double precision)
language sql
stable
security definer
set search_path = ''
as $$
  select gift.owner_player_id,
    count(a.player_id) filter (where a.answer_option = q.correct_option)::integer,
    coalesce(sum(extract(epoch from a.submitted_at - q.starts_at))
      filter (where a.answer_option = q.correct_option), 0)::double precision
  from public.game_rounds game
  join public.room_gifts gift on gift.room_id = game.room_id and gift.owner_player_id is not null
  left join public.quiz_questions q on q.round_id = game.id and q.reveal_ends_at is not null
  left join public.quiz_answers a on a.round_id = q.round_id and a.question_number = q.question_number
    and a.player_id = gift.owner_player_id
  where game.id = p_round_id group by gift.owner_player_id;
$$;
revoke all on function public.quiz_scores(uuid) from public, anon, authenticated;

create function public.advance_quiz(p_round_id uuid)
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
    select count(*) into participant_count from public.room_gifts where room_id = game.room_id and owner_player_id is not null;
    select count(*) into answer_count from public.quiz_answers
      where round_id = game.id and question_number = question.question_number;
    if answer_count < participant_count and clock_timestamp() < question.answer_ends_at then return game; end if;

    reveal_end := clock_timestamp() + interval '4 seconds';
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
  select coalesce(jsonb_agg(jsonb_build_object('player_id', scores.player_id, 'score', scores.score)
    order by scores.score desc, scores.correct_seconds, scores.player_id), '[]'::jsonb)
    into results from public.quiz_scores(game.id) scores;

  update public.game_rounds set status = 'completed', completed_at = clock_timestamp(),
    winner_player_id = winner_id,
    result = jsonb_build_object('quiz_questions', question.question_number, 'quiz_winner_score', winning_score, 'quiz_scores', results)
    where id = game.id returning * into game;
  if winner_id is not null then
    perform public.award_gift_reward(target_room.code, winner_id, gen_random_uuid());
  end if;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;
revoke all on function public.advance_quiz(uuid) from public, anon, authenticated;

create function public.submit_quiz_answer(p_round_id uuid, p_question_number integer, p_option integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  question public.quiz_questions;
  guest_id uuid;
  submitted timestamptz;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id where g.id = p_round_id for update of r;
  if not found then raise exception 'Quiz round not found'; end if;
  select * into game from public.game_rounds where id = p_round_id;
  if game.game_key <> 'christmas_quiz' or game.status <> 'playing' then return false; end if;
  select p.id into guest_id from public.players p join public.room_gifts gift
    on gift.owner_player_id = p.id and gift.room_id = p.room_id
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
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  perform public.advance_quiz(game.id);
  return true;
end;
$$;
revoke all on function public.submit_quiz_answer(uuid, integer, integer) from public, anon;
grant execute on function public.submit_quiz_answer(uuid, integer, integer) to authenticated;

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
  if game.game_key = 'christmas_quiz' then return public.start_quiz_question(game.id, 1); end if;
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
  if game.game_key = 'christmas_quiz' then return public.advance_quiz(p_round_id); end if;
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
    'quiz', case when current_quiz.question_number is not null then jsonb_build_object(
      'number', current_quiz.question_number,
      'total', 8,
      'question', quiz_bank.question,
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

update public.game_catalog set enabled = true where key = 'christmas_quiz';

commit;
