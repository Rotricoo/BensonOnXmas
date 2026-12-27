-- Run once after 011_roulette_quiz.sql. Existing games remain phase one.
begin;

alter table public.rooms
  add column host_photo text check (host_photo is null or (char_length(host_photo) <= 120000 and host_photo like 'data:image/jpeg;base64,%')),
  add column finale_status text check (finale_status in ('bonus', 'completed'));

alter table public.game_rounds add column phase integer not null default 1 check (phase in (1, 2));
alter table public.game_rounds drop constraint game_rounds_room_id_game_key_key;
alter table public.game_rounds add constraint game_rounds_phase_game_unique unique (room_id, phase, game_key);

-- These flags are solely for the host. Players compete normally in phase one.
create table public.room_gift_returns (
  room_id uuid not null references public.rooms(id) on delete cascade,
  player_id uuid not null,
  primary key (room_id, player_id),
  foreign key (room_id, player_id) references public.players(room_id, id) on delete cascade
);

create table public.room_bonus_finalists (
  room_id uuid not null references public.rooms(id) on delete cascade,
  player_id uuid not null,
  final_rank integer,
  primary key (room_id, player_id),
  foreign key (room_id, player_id) references public.players(room_id, id) on delete cascade
);

-- Extra prizes are separate from the first gift, which stays with its owner.
create table public.room_bonus_gifts (
  room_id uuid not null,
  gift_number integer not null,
  player_id uuid not null,
  primary key (room_id, gift_number),
  foreign key (room_id, gift_number) references public.room_gifts(room_id, number) on delete cascade,
  foreign key (room_id, player_id) references public.room_bonus_finalists(room_id, player_id) on delete cascade
);

alter table public.room_gift_returns enable row level security;
alter table public.room_bonus_finalists enable row level security;
alter table public.room_bonus_gifts enable row level security;
revoke all on public.room_gift_returns, public.room_bonus_finalists, public.room_bonus_gifts from public, anon, authenticated;

create function public.set_host_photo(p_code text, p_photo text)
returns public.rooms language plpgsql security definer set search_path = ''
as $$
declare updated_room public.rooms;
begin
  update public.rooms set host_photo = p_photo where code = upper(trim(p_code)) and host_id = auth.uid()
    returning * into updated_room;
  if not found then raise exception 'Somente o host pode atualizar a selfie'; end if;
  return updated_room;
end;
$$;
revoke all on function public.set_host_photo(text, text) from public, anon;
grant execute on function public.set_host_photo(text, text) to authenticated;

create function public.set_gift_return(p_code text, p_player_id uuid, p_returns boolean)
returns void language plpgsql security definer set search_path = ''
as $$
declare target_room public.rooms;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Somente o host pode configurar a final'; end if;
  if target_room.finale_status is not null then raise exception 'A final já começou'; end if;
  if not exists (select 1 from public.players where id = p_player_id and room_id = target_room.id) then
    raise exception 'Jogador não encontrado';
  end if;
  if p_returns then
    insert into public.room_gift_returns (room_id, player_id) values (target_room.id, p_player_id) on conflict do nothing;
  else
    delete from public.room_gift_returns where room_id = target_room.id and player_id = p_player_id;
  end if;
  update public.rooms set gift_revision = gift_revision + 1 where id = target_room.id;
end;
$$;
revoke all on function public.set_gift_return(text, uuid, boolean) from public, anon;
grant execute on function public.set_gift_return(text, uuid, boolean) to authenticated;

-- All games use the same phase-specific participant list.
create function public.round_players(p_round_id uuid)
returns table (player_id uuid) language sql stable security definer set search_path = ''
as $$
  select gift.owner_player_id from public.game_rounds game
    join public.room_gifts gift on gift.room_id = game.room_id and gift.owner_player_id is not null
    where game.id = p_round_id and game.phase = 1
  union all
  select finalist.player_id from public.game_rounds game
    join public.room_bonus_finalists finalist on finalist.room_id = game.room_id
    where game.id = p_round_id and game.phase = 2;
$$;
revoke all on function public.round_players(uuid) from public, anon, authenticated;

-- Each player keeps the original drawn gift. The extras are assigned
-- automatically in ranking order, with a random gift number per position.
-- If there are more gifts than finalists, distribute the next set in order.
create function public.allocate_bonus_gifts(p_room_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare finalist_count integer;
begin
  select count(*) into finalist_count from public.room_bonus_finalists where room_id = p_room_id;
  if finalist_count = 0 then return; end if;

  with rankings as (
    select finalist.player_id, row_number() over (order by
      (select count(*) from public.game_rounds game where game.room_id = p_room_id and game.phase = 2
        and game.winner_player_id = finalist.player_id and game.status = 'completed') desc,
      coalesce((select scores.score from public.game_rounds game cross join lateral public.quiz_scores(game.id) scores
        where game.room_id = p_room_id and game.phase = 2 and game.game_key = 'christmas_quiz'
          and scores.player_id = finalist.player_id), 0) desc,
      coalesce((select scores.correct_seconds from public.game_rounds game cross join lateral public.quiz_scores(game.id) scores
        where game.room_id = p_room_id and game.phase = 2 and game.game_key = 'christmas_quiz'
          and scores.player_id = finalist.player_id), 0),
      random()
    ) as position
    from public.room_bonus_finalists finalist where finalist.room_id = p_room_id
  )
  update public.room_bonus_finalists finalist set final_rank = rankings.position
    from rankings where finalist.room_id = p_room_id and finalist.player_id = rankings.player_id;

  with available as (
    select gift.number, row_number() over (order by random()) as position
    from public.room_gifts gift where gift.room_id = p_room_id and gift.owner_player_id is null
  )
  insert into public.room_bonus_gifts (room_id, gift_number, player_id)
    select p_room_id, available.number, finalist.player_id
    from available join public.room_bonus_finalists finalist
      on finalist.room_id = p_room_id and finalist.final_rank = 1 + ((available.position - 1) % finalist_count)
    on conflict (room_id, gift_number) do nothing;

  update public.rooms set finale_status = 'completed', gift_revision = gift_revision + 1,
    game_revision = game_revision + 1 where id = p_room_id;
end;
$$;
revoke all on function public.allocate_bonus_gifts(uuid) from public, anon, authenticated;

create function public.start_finale(p_code text)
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
revoke all on function public.start_finale(text) from public, anon;
grant execute on function public.start_finale(text) to authenticated;

create function public.finish_finale(p_code text)
returns public.rooms language plpgsql security definer set search_path = ''
as $$
declare target_room public.rooms;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Somente o host pode encerrar a final'; end if;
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
revoke all on function public.finish_finale(text) from public, anon;
grant execute on function public.finish_finale(text) to authenticated;


-- Harder Mystery Number supports a wider range in phase two.
alter table public.game_round_secrets drop constraint game_round_secrets_secret_number_check;
alter table public.game_round_secrets add constraint game_round_secrets_secret_number_check check (secret_number between 1 and 200);
alter table public.game_round_entries drop constraint game_round_entries_guess_check;
alter table public.game_round_entries add constraint game_round_entries_guess_check check (guess between 1 and 200);

alter table public.quiz_question_bank add column difficulty integer not null default 1 check (difficulty in (1,2));
insert into public.quiz_question_bank (category, question, options, correct_answer, difficulty) values
  ('natal', 'Qual autor criou o personagem Grinch?', array['Dr. Seuss', 'Roald Dahl', 'Charles Dickens', 'Lewis Carroll'], 'Dr. Seuss', 2),
  ('natal', 'Qual destas músicas foi lançada pelo grupo Wham!?', array['Last Christmas', 'All I Want for Christmas Is You', 'Santa Tell Me', 'Mistletoe'], 'Last Christmas', 2),
  ('natal', 'Como se chama o protagonista do conto A Christmas Carol?', array['Ebenezer Scrooge', 'Oliver Twist', 'David Copperfield', 'Pip'], 'Ebenezer Scrooge', 2),
  ('pop', 'Qual grupo lançou Dancing Queen?', array['ABBA', 'Bee Gees', 'Queen', 'Spice Girls'], 'ABBA', 2),
  ('pop', 'Qual cantora lançou Bad Romance?', array['Lady Gaga', 'Rihanna', 'Katy Perry', 'Britney Spears'], 'Lady Gaga', 2),
  ('pop', 'Em qual franquia aparece a personagem Katniss Everdeen?', array['Jogos Vorazes', 'Divergente', 'Crepúsculo', 'Maze Runner'], 'Jogos Vorazes', 2),
  ('australia', 'Qual é a capital da Tasmânia?', array['Hobart', 'Darwin', 'Perth', 'Adelaide'], 'Hobart', 2),
  ('australia', 'Qual oceano banha a cidade de Perth?', array['Índico', 'Pacífico', 'Atlântico', 'Ártico'], 'Índico', 2),
  ('australia', 'Em qual território fica Darwin?', array['Northern Territory', 'Australian Capital Territory', 'Queensland', 'New South Wales'], 'Northern Territory', 2),
  ('brasil', 'Qual escritor criou a personagem Capitu?', array['Machado de Assis', 'Jorge Amado', 'Guimarães Rosa', 'José de Alencar'], 'Machado de Assis', 2),
  ('brasil', 'Qual cidade abriga o Pelourinho?', array['Salvador', 'Recife', 'Fortaleza', 'São Luís'], 'Salvador', 2),
  ('brasil', 'Quais dois estados brasileiros abrigam a maior parte do Pantanal?', array['Mato Grosso e Mato Grosso do Sul', 'Goiás e Tocantins', 'Paraná e Santa Catarina', 'Amazonas e Pará'], 'Mato Grosso e Mato Grosso do Sul', 2);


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

create or replace function public.award_gift_reward(p_code text, p_winner_player_id uuid, p_request_id uuid)
returns public.gift_rewards
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  winner_gift public.room_gifts;
  latest_reward public.gift_rewards;
  eligible_types text[];
  chosen_type text;
  player_count integer;
begin
  select * into target_room from public.rooms
    where code = upper(trim(p_code)) for update;
  if not found then raise exception 'Room not found'; end if;
  if target_room.finale_status = 'bonus' then return null; end if;
  if target_room.gifts_drawn_at is null then raise exception 'Draw the gifts first'; end if;

  select * into latest_reward from public.gift_rewards where id = p_request_id and room_id = target_room.id;
  if found then return latest_reward; end if;
  if exists (select 1 from public.gift_rewards where room_id = target_room.id and status in ('pending', 'revealed')) then
    raise exception 'Finish the current mission first';
  end if;

  select * into winner_gift from public.room_gifts
    where room_id = target_room.id and owner_player_id = p_winner_player_id;
  if not found then raise exception 'Select a player who has a gift'; end if;
  select count(*) into player_count from public.room_gifts
    where room_id = target_room.id and owner_player_id is not null;
  if player_count < 2 then raise exception 'At least two players are required for a gift mission'; end if;

  eligible_types := array['gift_swap', 'santas_peek', 'steal_reveal', 'christmas_chaos'];
  if player_count >= 3 then eligible_types := array_append(eligible_types, 'double_trouble'); end if;
  if not winner_gift.shielded then eligible_types := array_append(eligible_types, 'christmas_shield'); end if;

  select mission into chosen_type
    from unnest(eligible_types) as mission
    where not exists (
      select 1 from public.gift_rewards r
      where r.room_id = target_room.id and r.reward_type = mission
    )
    order by random() limit 1;
  if chosen_type is null then
    select mission into chosen_type from unnest(eligible_types) as mission order by random() limit 1;
  end if;

  insert into public.gift_rewards (id, room_id, winner_player_id, reward_type)
    values (p_request_id, target_room.id, p_winner_player_id, chosen_type)
    returning * into latest_reward;
  update public.rooms set gift_revision = gift_revision + 1 where id = target_room.id;
  return latest_reward;
end;
$$;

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
      select game.id, player_id from public.round_players(game.id);
    return public.start_memory_level(game.id, case when game.phase = 2 then 2 else 1 end);
  end if;

  if game.game_key = 'gift_catch' then return public.start_gift_catch(game.id); end if;
  if game.game_key = 'pass_the_bomb' then return public.start_bomb_round(game.id); end if;
  if game.game_key = 'santa_says' then
    insert into public.santa_contestants (round_id, player_id)
      select game.id, player_id from public.round_players(game.id);
    return public.start_santa_command(game.id, 1);
  end if;
  if game.game_key = 'christmas_quiz' then return public.start_quiz_question(game.id, 1); end if;
  if game.game_key <> 'mystery_number' then raise exception 'This minigame is not ready yet'; end if;

  start_time := clock_timestamp() + interval '3 seconds';
  insert into public.game_round_secrets (round_id, secret_number)
    values (game.id, (floor(random() * (case when game.phase = 2 then 200 else 100 end)) + 1)::integer);
  update public.game_rounds set status = 'playing', starts_at = start_time,
      ends_at = start_time + (case when game.phase = 2 then 14 else 20 end) * interval '1 second'
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return game;
end;
$$;

create or replace function public.complete_game_round(p_round_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  secret integer;
  winner_id uuid;
  winner_guess integer;
  participant_count integer;
  answer_count integer;
  results jsonb;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id
    where g.id = p_round_id for update of r;
  if not found then raise exception 'Minigame not found'; end if;
  select * into game from public.game_rounds where id = p_round_id for update;
  if game.status <> 'playing' then return game; end if;

  select count(*) into participant_count from public.round_players(game.id);
  select count(*) into answer_count from public.game_round_entries where round_id = game.id;

  if answer_count < participant_count and clock_timestamp() < game.ends_at then
    return game;
  end if;

  select secret_number into secret from public.game_round_secrets where round_id = game.id;
  select entry.player_id, entry.guess into winner_id, winner_guess
    from public.game_round_entries entry where entry.round_id = game.id
    order by abs(entry.guess - secret), entry.submitted_at, entry.player_id limit 1;
  select coalesce(jsonb_agg(jsonb_build_object(
    'player_id', entry.player_id,
    'guess', entry.guess,
    'distance', abs(entry.guess - secret)
  ) order by abs(entry.guess - secret), entry.submitted_at, entry.player_id), '[]'::jsonb)
    into results from public.game_round_entries entry where entry.round_id = game.id;

  update public.game_rounds set status = 'completed', completed_at = clock_timestamp(),
    winner_player_id = winner_id,
    result = jsonb_build_object('secret_number', secret, 'winner_guess', winner_guess, 'entries', results)
    where id = game.id returning * into game;

  if winner_id is not null then
    perform public.award_gift_reward(target_room.code, winner_id, gen_random_uuid());
  end if;

  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return game;
end;
$$;

create or replace function public.submit_mystery_number(p_round_id uuid, p_guess integer)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  guest_id uuid;
  submitted timestamptz;
begin
  select r.* into target_room from public.rooms r
    join public.game_rounds g on g.room_id = r.id where g.id = p_round_id for update of r;
  if not found then raise exception 'Minigame not found'; end if;
  select * into game from public.game_rounds where id = p_round_id for update;

  select p.id into guest_id from public.players p
    join public.round_players(game.id) contestant on contestant.player_id = p.id
    where p.room_id = target_room.id and p.user_id = auth.uid();
  if not found then raise exception 'Only players can submit a guess'; end if;
  if exists (select 1 from public.game_round_entries where round_id = game.id and player_id = guest_id) then
    return game;
  end if;
  if game.game_key <> 'mystery_number' or game.status <> 'playing' then
    raise exception 'This game is not accepting guesses';
  end if;
  submitted := clock_timestamp();
  if submitted < game.starts_at then raise exception 'Wait for the countdown'; end if;
  if submitted >= game.ends_at then raise exception 'Time is up'; end if;
  if p_guess is null or p_guess not between 1 and (case when game.phase = 2 then 200 else 100 end) then raise exception 'Escolha um número inteiro dentro do intervalo'; end if;

  insert into public.game_round_entries (round_id, player_id, guess, submitted_at)
    values (game.id, guest_id, p_guess, submitted);
  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;

  return public.complete_game_round(game.id);
end;
$$;

create or replace function public.start_memory_level(p_round_id uuid, p_level integer)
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
  study_end := study_start + (p_level + 3) * (case when game.phase = 2 then 0.8 else 1 end) * interval '1 second';
  answer_end := study_end + (case when game.phase = 2 then 12 else 15 end) * interval '1 second';

  insert into public.memory_levels (round_id, level, pattern, study_starts_at, study_ends_at, answer_ends_at)
    values (p_round_id, p_level, sequence_pattern, study_start, study_end, answer_end);

  update public.game_rounds set status = 'playing', starts_at = study_start, ends_at = answer_end
    where id = p_round_id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;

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
    select game.id, player_id from public.round_players(game.id);

  update public.game_rounds set status = 'playing',
    starts_at = clock_timestamp() + interval '3 seconds',
    ends_at = null
    where id = game.id returning * into game;

  perform public.ensure_survival_gift_items(game.id);
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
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
    join public.round_players(game.id) contestant on contestant.player_id = player.id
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

create or replace function public.gift_catch_scores(p_round_id uuid)
returns table (player_id uuid, score integer, hits integer, positive_hits integer, last_hit_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select contestant.player_id,
    coalesce(sum(hit.points), 0)::integer,
    count(hit.item_number)::integer,
    (count(hit.item_number) filter (where hit.points > 0))::integer,
    max(hit.hit_at)
  from public.game_rounds game
  cross join lateral public.round_players(game.id) contestant
  left join public.gift_catch_hits hit on hit.round_id = game.id and hit.player_id = contestant.player_id
  where game.id = p_round_id
  group by contestant.player_id;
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
    next_spawn := previous_spawn + greatest(300, (case when game.phase = 2 then 540 else 700 end) - floor(previous_spawn / 1000.0)::integer * 6);
  end if;

  if next_spawn < elapsed - 4000 then next_spawn := elapsed + 250; end if;

  while next_spawn <= elapsed + 12000 loop
    spawn_gap := greatest(300, (case when game.phase = 2 then 540 else 700 end) - floor(next_spawn / 1000.0)::integer * 6);
    fall_duration := greatest(800, least((case when game.phase = 2 then 1800 else 2350 end) - floor(next_spawn / 1000.0)::integer * 14, 3 * spawn_gap - 50));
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

create or replace function public.start_bomb_round(p_round_id uuid)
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
    select game.id, player_id from public.round_players(game.id);

  select player_id into holder from public.bomb_contestants
    where round_id = game.id order by random() limit 1;
  ready := clock_timestamp() + interval '3 seconds';
  insert into public.bomb_rounds (round_id, holder_player_id, ready_at, explodes_at)
    values (game.id, holder, ready, ready + (case when game.phase = 2 then 5 + random() * 5 else 7 + random() * 8 end) * interval '1 second');

  update public.game_rounds set status = 'playing', starts_at = ready, ends_at = null
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;

create or replace function public.advance_bomb_round(p_round_id uuid)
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
      ready_at = ready, explodes_at = ready + (case when game.phase = 2 then 5 + random() * 5 else 7 + random() * 8 end) * interval '1 second'
      where round_id = game.id;
  end if;

  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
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
begin
  select * into game from public.game_rounds where id = p_round_id;
  if not found or game.game_key <> 'santa_says' then raise exception 'Santa Says round not found'; end if;

  command_start := clock_timestamp() + (case when p_number = 1 then 3 else 2 end) * interval '1 second';
  command_end := command_start + greatest(case when game.phase = 2 then 1.6 else 2 end, (case when game.phase = 2 then 4 else 5 end) - (p_number - 1) * 0.35) * interval '1 second';
  insert into public.santa_commands (round_id, command_number, symbol, obey, starts_at, ends_at)
    values (game.id, p_number, (array['tree','gift','bell','star'])[1 + floor(random()*4)::integer],
      p_number = 1 or random() < 0.65, command_start, command_end);

  update public.game_rounds set status = 'playing', starts_at = command_start, ends_at = command_end
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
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
begin
  select * into game from public.game_rounds where id = p_round_id;
  if not found or game.game_key <> 'christmas_quiz' then raise exception 'Quiz round not found'; end if;

  select bank.* into selected from public.quiz_question_bank bank
    where bank.difficulty = game.phase and bank.category = (array['natal','pop','australia','brasil'])[1 + (p_number - 1) / 2]
      and not exists (select 1 from public.quiz_questions q
      join public.game_rounds played on played.id = q.round_id
      where played.room_id = game.room_id and q.question_id = bank.id)
    order by random() limit 1;
  if not found then raise exception 'No quiz questions remaining'; end if;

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

create or replace function public.quiz_scores(p_round_id uuid)
returns table (player_id uuid, score integer, correct_seconds double precision)
language sql
stable
security definer
set search_path = ''
as $$
  select contestant.player_id,
    count(a.player_id) filter (where a.answer_option = q.correct_option)::integer,
    coalesce(sum(extract(epoch from a.submitted_at - q.starts_at))
      filter (where a.answer_option = q.correct_option), 0)::double precision
  from public.game_rounds game
  cross join lateral public.round_players(game.id) contestant
  left join public.quiz_questions q on q.round_id = game.id and q.reveal_ends_at is not null
  left join public.quiz_answers a on a.round_id = q.round_id and a.question_number = q.question_number
    and a.player_id = contestant.player_id
  where game.id = p_round_id group by contestant.player_id;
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

create or replace function public.submit_quiz_answer(p_round_id uuid, p_question_number integer, p_option integer)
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
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  perform public.advance_quiz(game.id);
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
      'winner_player_id', g.winner_player_id) order by g.round_number)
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

create or replace function public.set_room_stage(p_code text, p_stage text)
returns public.rooms
language plpgsql
security definer
set search_path = ''
as $$
declare
  updated_room public.rooms;
begin
  update public.rooms set stage = p_stage
    where code = upper(trim(p_code)) and host_id = auth.uid() and finale_status is null
    returning * into updated_room;
  if not found then
    raise exception 'Only the room host can change the stage';
  end if;
  return updated_room;
end;
$$;

create or replace function public.exchange_room_gifts(
  p_room_id uuid, p_first uuid, p_second uuid, p_winner uuid
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  first_gift public.room_gifts;
  second_gift public.room_gifts;
  first_name text;
  second_name text;
  blocked boolean;
begin
  if p_first is null or p_second is null or p_first = p_second then
    raise exception 'Select two different players';
  end if;
  select * into first_gift from public.room_gifts where room_id = p_room_id and owner_player_id = p_first;
  if not found then raise exception 'First player has no gift'; end if;
  select * into second_gift from public.room_gifts where room_id = p_room_id and owner_player_id = p_second;
  if not found then raise exception 'Second player has no gift'; end if;

  select name into first_name from public.players where id = p_first;
  select name into second_name from public.players where id = p_second;

  blocked := (first_gift.shielded and p_first <> p_winner) or (second_gift.shielded and p_second <> p_winner);
  if blocked then
    update public.room_gifts set shielded = false
      where id in (first_gift.id, second_gift.id) and owner_player_id <> p_winner;
    return 'Christmas Shield bloqueou a troca. Os dois jogadores mantêm seus presentes.';
  end if;

  update public.room_gifts
    set owner_player_id = case when id = first_gift.id then p_second else p_first end,
        shielded = false
    where id in (first_gift.id, second_gift.id);
  return first_name || ' e ' || second_name || ' trocaram os presentes nº ' || first_gift.number || ' e nº ' || second_gift.number || '.';
end;
$$;

create or replace function public.resolve_gift_reward(
  p_code text,
  p_reward_id uuid,
  p_action text,
  p_target_player_id uuid default null,
  p_second_target_player_id uuid default null
)
returns public.gift_rewards
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  mission public.gift_rewards;
  winner public.players;
  target_gift public.room_gifts;
  final_result text;
  final_status text := 'completed';
  rotation_count integer;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) for update;
  if not found then raise exception 'Room not found'; end if;
  select * into mission from public.gift_rewards where id = p_reward_id and room_id = target_room.id;
  if not found then raise exception 'Mission not found'; end if;
  select * into winner from public.players where id = mission.winner_player_id;
  if auth.uid() is null or (
    winner.user_id <> auth.uid()
    and not (target_room.host_id = auth.uid() and p_action = 'cancel')
  ) then
    raise exception 'Only the winner can make this choice';
  end if;
  if mission.status in ('completed', 'skipped') then return mission; end if;
  if p_action is null then raise exception 'A mission action is required'; end if;

  if p_action = 'cancel' and target_room.host_id = auth.uid() then
    final_result := 'O host cancelou a missão.';
    final_status := 'skipped';
  elsif p_action = 'keep' then
    final_result := winner.name || ' decidiu manter os presentes como estão.';
    final_status := case when mission.status = 'revealed' then 'completed' else 'skipped' end;
  elsif mission.reward_type = 'santas_peek' and mission.status = 'revealed' then
    if p_action = 'select' and p_target_player_id = mission.target_player_id then return mission; end if;
    if p_action <> 'finish' then raise exception 'Confirm when you finish peeking'; end if;
    final_result := winner.name || ' espiou em segredo o presente nº ' || mission.target_gift_number || '.';
  elsif mission.reward_type = 'steal_reveal' and mission.status = 'revealed' then
    if p_action = 'select' and p_target_player_id = mission.target_player_id then return mission; end if;
    if p_action <> 'swap' then raise exception 'Choose whether to swap or keep the present'; end if;
    final_result := public.exchange_room_gifts(target_room.id, winner.id, mission.target_player_id, winner.id);
  elsif mission.status <> 'pending' then
    raise exception 'Mission is already in progress';
  elsif mission.reward_type in ('gift_swap', 'santas_peek', 'steal_reveal', 'double_trouble') then
    if p_action <> 'select' or p_target_player_id is null or p_target_player_id = winner.id then
      raise exception 'Choose another player';
    end if;
    select * into target_gift from public.room_gifts
      where room_id = target_room.id and owner_player_id = p_target_player_id;
    if not found then raise exception 'That player does not have a gift'; end if;

    mission.target_player_id := p_target_player_id;
    mission.target_gift_number := target_gift.number;

    if mission.reward_type = 'gift_swap' then
      final_result := public.exchange_room_gifts(target_room.id, winner.id, p_target_player_id, winner.id);
    elsif mission.reward_type in ('santas_peek', 'steal_reveal') then
      update public.gift_rewards
        set status = 'revealed', target_player_id = p_target_player_id, target_gift_number = target_gift.number,
            result = winner.name || ' pode espiar em segredo o presente nº ' || target_gift.number || '.'
        where id = mission.id returning * into mission;
      update public.rooms set gift_revision = gift_revision + 1 where id = target_room.id;
      return mission;
    else
      if p_second_target_player_id is null or p_second_target_player_id = winner.id or p_second_target_player_id = p_target_player_id then
        raise exception 'Choose two different players other than yourself';
      end if;
      mission.second_target_player_id := p_second_target_player_id;
      final_result := public.exchange_room_gifts(target_room.id, p_target_player_id, p_second_target_player_id, winner.id);
    end if;
  elsif mission.reward_type = 'christmas_shield' and p_action = 'accept' then
    update public.room_gifts set shielded = true
      where room_id = target_room.id and owner_player_id = winner.id;
    final_result := winner.name || ' ativou um Christmas Shield.';
  elsif mission.reward_type = 'christmas_chaos' and p_action = 'accept' then
    -- Rotate the unprotected gifts using the order players joined.
    -- Protected gifts stay with their owners and their shields are consumed.
    select count(*) into rotation_count from public.room_gifts
      where room_id = target_room.id and owner_player_id is not null and not shielded;
    if rotation_count >= 2 then
      with rotation as (
        select g.id, coalesce(
          lead(p.id) over (order by p.joined_at, p.id),
          first_value(p.id) over (order by p.joined_at, p.id)
        ) as next_owner
        from public.room_gifts g join public.players p on p.id = g.owner_player_id
        where g.room_id = target_room.id and not g.shielded
      )
      update public.room_gifts g set owner_player_id = rotation.next_owner
        from rotation where g.id = rotation.id;
      final_result := 'Christmas Chaos! ' || rotation_count || ' jogadores passaram seus presentes para o próximo.';
    else
      final_result := 'Os Shields impediram o caos. Todos mantiveram seus presentes.';
    end if;
    update public.room_gifts set shielded = false where room_id = target_room.id and shielded;
  else
    raise exception 'Invalid mission action';
  end if;

  update public.gift_rewards set status = final_status,
    target_player_id = mission.target_player_id,
    second_target_player_id = mission.second_target_player_id,
    target_gift_number = mission.target_gift_number,
    result = final_result, resolved_at = now()
    where id = mission.id returning * into mission;
  update public.rooms set gift_revision = gift_revision + 1 where id = target_room.id;
  return mission;
end;
$$;

commit;
