-- Run once after 003_mini_games.sql.
begin;

create table public.memory_contestants (
  round_id uuid not null references public.game_rounds(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  active boolean not null default true,
  eliminated_level integer,
  primary key (round_id, player_id)
);

create table public.memory_levels (
  round_id uuid not null references public.game_rounds(id) on delete cascade,
  level integer not null check (level between 1 and 5),
  pattern text[] not null check (
    cardinality(pattern) = level + 3 and
    pattern <@ array['tree','gift','bell','star']::text[]
    and array_position(pattern, null) is null
  ),
  study_starts_at timestamptz not null,
  study_ends_at timestamptz not null,
  answer_ends_at timestamptz not null,
  completed_at timestamptz,
  primary key (round_id, level)
);

create table public.memory_entries (
  round_id uuid not null,
  level integer not null,
  player_id uuid not null,
  answer text[] not null check (
    cardinality(answer) = level + 3 and
    answer <@ array['tree','gift','bell','star']::text[]
    and array_position(answer, null) is null
  ),
  correct_positions integer not null check (correct_positions between 0 and level + 3),
  submitted_at timestamptz not null,
  primary key (round_id, level, player_id),
  foreign key (round_id, level) references public.memory_levels(round_id, level) on delete cascade,
  foreign key (round_id, player_id) references public.memory_contestants(round_id, player_id) on delete cascade
);

alter table public.memory_contestants enable row level security;
alter table public.memory_levels enable row level security;
alter table public.memory_entries enable row level security;
revoke all on public.memory_contestants, public.memory_levels, public.memory_entries from anon, authenticated;

-- This helper is called only under the room lock. Each level gives players
-- three seconds to get ready, one second per symbol to study, and 15 seconds
-- to enter the sequence.
create function public.start_memory_level(p_round_id uuid, p_level integer)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  game public.game_rounds;
  sequence_pattern text[];
  study_start timestamptz;
  study_end timestamptz;
  answer_end timestamptz;
begin
  select * into game from public.game_rounds where id = p_round_id for update;
  if not found or game.game_key <> 'christmas_memory' then raise exception 'Memory game not found'; end if;

  select array_agg(
    (array['tree','gift','bell','star'])[1 + floor(random() * 4)::integer] order by n
  ) into sequence_pattern
    from generate_series(1, p_level + 3) as n;

  study_start := clock_timestamp() + interval '3 seconds';
  study_end := study_start + (p_level + 3) * interval '1 second';
  answer_end := study_end + interval '15 seconds';

  insert into public.memory_levels (round_id, level, pattern, study_starts_at, study_ends_at, answer_ends_at)
    values (p_round_id, p_level, sequence_pattern, study_start, study_end, answer_end);

  update public.game_rounds set status = 'playing', starts_at = study_start, ends_at = answer_end
    where id = p_round_id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;
revoke all on function public.start_memory_level(uuid, integer) from public, anon, authenticated;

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

-- Eliminate incorrect or missing answers at the end of each level. At most
-- five levels are played. If nobody gets the level exactly right, the most
-- correct positions win, with earlier submission breaking ties.
create function public.complete_memory_level(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  current_level public.memory_levels;
  active_count integer;
  answer_count integer;
  correct_count integer;
  winner_id uuid;
  winner_correct integer;
  winner_level integer;
  results jsonb;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id
    where g.id = p_round_id for update of r;
  if not found then raise exception 'Memory game not found'; end if;
  select * into game from public.game_rounds where id = p_round_id for update;
  if game.status <> 'playing' or game.game_key <> 'christmas_memory' then return game; end if;
  select * into current_level from public.memory_levels
    where round_id = game.id order by level desc limit 1;
  if not found or current_level.completed_at is not null then return game; end if;

  select count(*) into active_count from public.memory_contestants
    where round_id = game.id and active;
  select count(*), count(*) filter (where e.correct_positions = current_level.level + 3)
    into answer_count, correct_count
    from public.memory_entries e
    join public.memory_contestants c on c.round_id = e.round_id and c.player_id = e.player_id
    where e.round_id = game.id and e.level = current_level.level and c.active;

  if answer_count < active_count and clock_timestamp() < current_level.answer_ends_at then
    return game;
  end if;

  update public.memory_levels set completed_at = clock_timestamp()
    where round_id = game.id and level = current_level.level;

  if correct_count > 1 and current_level.level < 5 then
    update public.memory_contestants c set active = false, eliminated_level = current_level.level
      where c.round_id = game.id and c.active and not exists (
        select 1 from public.memory_entries e
        where e.round_id = game.id and e.level = current_level.level
          and e.player_id = c.player_id and e.correct_positions = current_level.level + 3
      );
    return public.start_memory_level(game.id, current_level.level + 1);
  end if;

  select e.player_id, e.correct_positions, e.level into winner_id, winner_correct, winner_level
    from public.memory_entries e
    join public.memory_contestants c on c.round_id = e.round_id and c.player_id = e.player_id
    where e.round_id = game.id and e.level = current_level.level and c.active
    order by e.correct_positions desc, e.submitted_at, e.player_id limit 1;

  -- If every remaining player timed out, fall back to their previous correct
  -- submission. At the first level, no submissions means no winner.
  if winner_id is null and current_level.level > 1 then
    select e.player_id, e.correct_positions, e.level into winner_id, winner_correct, winner_level
      from public.memory_entries e
      join public.memory_contestants c on c.round_id = e.round_id and c.player_id = e.player_id
      where e.round_id = game.id and e.level = current_level.level - 1 and c.active
      order by e.submitted_at, e.player_id limit 1;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'player_id', e.player_id, 'correct_positions', e.correct_positions
  ) order by e.correct_positions desc, e.submitted_at, e.player_id), '[]'::jsonb)
  into results from public.memory_entries e
  where e.round_id = game.id and e.level = current_level.level;

  update public.game_rounds set status = 'completed', completed_at = clock_timestamp(),
    winner_player_id = winner_id,
    result = jsonb_build_object(
      'final_level', current_level.level,
      'sequence', current_level.pattern,
      'winner_level', winner_level,
      'winner_correct_positions', winner_correct,
      'entries', results
    )
    where id = game.id returning * into game;

  if winner_id is not null then
    perform public.award_gift_reward(target_room.code, winner_id, gen_random_uuid());
  end if;
  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return game;
end;
$$;
revoke all on function public.complete_memory_level(uuid) from public, anon, authenticated;

create function public.submit_memory_sequence(p_round_id uuid, p_level integer, p_answer text[])
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  current_level public.memory_levels;
  contestant public.memory_contestants;
  submitted timestamptz;
  score integer;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id
    where g.id = p_round_id for update of r;
  if not found then raise exception 'Memory game not found'; end if;
  select * into game from public.game_rounds where id = p_round_id for update;
  select c.* into contestant from public.memory_contestants c
    join public.players p on p.id = c.player_id
    where c.round_id = game.id and p.user_id = auth.uid();
  if not found then raise exception 'Only players can submit a sequence'; end if;

  if exists (select 1 from public.memory_entries
    where round_id = game.id and level = p_level and player_id = contestant.player_id) then
    return game;
  end if;
  if game.game_key <> 'christmas_memory' or game.status <> 'playing' then
    raise exception 'This game is not accepting answers';
  end if;
  if not contestant.active then raise exception 'You are out of this minigame'; end if;

  select * into current_level from public.memory_levels
    where round_id = game.id order by level desc limit 1;
  if p_level <> current_level.level then raise exception 'That memory level has ended'; end if;
  submitted := clock_timestamp();
  if submitted < current_level.study_ends_at then raise exception 'Wait for the sequence to disappear'; end if;
  if submitted >= current_level.answer_ends_at then raise exception 'Time is up'; end if;

  if p_answer is null or cardinality(p_answer) <> current_level.level + 3
    or not (p_answer <@ array['tree','gift','bell','star']::text[]) or array_position(p_answer, null) is not null then
    raise exception 'Submit the complete sequence using the four Christmas symbols';
  end if;

  select count(*) into score from generate_subscripts(current_level.pattern, 1) as i
    where p_answer[i] = current_level.pattern[i];

  insert into public.memory_entries (round_id, level, player_id, answer, correct_positions, submitted_at)
    values (game.id, p_level, contestant.player_id, p_answer, score, submitted);
  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return public.complete_memory_level(game.id);
end;
$$;
revoke all on function public.submit_memory_sequence(uuid, integer, text[]) from public, anon;
grant execute on function public.submit_memory_sequence(uuid, integer, text[]) to authenticated;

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
  return public.complete_game_round(p_round_id);
end;
$$;

-- The sequence is visible to the host TV only during the memorisation window.
-- Guests receive only their own answers, eligibility, and shared progress.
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
    ) end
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

update public.game_catalog set enabled = true where key = 'christmas_memory';

commit;
