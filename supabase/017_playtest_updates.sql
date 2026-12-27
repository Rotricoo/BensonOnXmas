-- Run after 016_game_refinements.sql. UI improvements, fair scoring, practice, history and player-selected extras.
begin;

create or replace function public.create_configured_room(
  p_name text, p_player_limit integer, p_gift_count integer, p_return_names text[], p_host_photo text
)
returns public.rooms language plpgsql security definer set search_path = ''
as $$
declare
  new_room public.rooms;
  return_count integer;
begin
  if auth.uid() is null then raise exception 'Sessão não encontrada'; end if;
  if p_host_photo is null or p_host_photo not like 'data:image/jpeg;base64,%' then
    raise exception 'Tire sua selfie antes de criar a sala';
  end if;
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

create or replace function public.draw_room_gifts(p_code text)
returns public.rooms
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  player_count integer;
begin
  select * into target_room from public.rooms
    where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Only the room host can draw the gifts'; end if;

  if target_room.gifts_drawn_at is not null then return target_room; end if;
  if target_room.stage <> 'lounge' then raise exception 'Open the Christmas Lounge first'; end if;

  select count(*) into player_count from public.players where room_id = target_room.id;
  if player_count = 0 then raise exception 'At least one player must join before the draw'; end if;
  if player_count > target_room.gift_count then raise exception 'There are not enough gifts'; end if;

  if (select count(*) from public.room_gift_returns where room_id = target_room.id) >= player_count then
    raise exception 'Deixe pelo menos um jogador elegível aos presentes';
  end if;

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

create or replace function public.set_gift_return(p_code text, p_player_id uuid, p_returns boolean)
returns void language plpgsql security definer set search_path = ''
as $$
declare target_room public.rooms;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Somente o host pode configurar a final'; end if;
  if target_room.gifts_drawn_at is not null then raise exception 'Configure as devoluções antes do sorteio'; end if;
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

create or replace function public.gift_catch_scores(p_round_id uuid)
returns table (player_id uuid, score integer, hits integer, positive_hits integer, last_hit_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select contestant.player_id,
    coalesce(sum(case when game.ends_at is null then greatest(hit.points, 0) else hit.points end), 0)::integer,
    count(hit.item_number)::integer,
    (count(hit.item_number) filter (where hit.points > 0))::integer,
    max(hit.hit_at) filter (where hit.points > 0)
  from public.game_rounds game
  cross join lateral public.round_players(game.id) contestant
  left join public.gift_catch_hits hit on hit.round_id = game.id and hit.player_id = contestant.player_id
  where game.id = p_round_id
  group by contestant.player_id;
$$;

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
    select scores.player_id, scores.score into winner_id, winner_score
      from public.gift_catch_scores(game.id) scores where scores.positive_hits > 0
      order by scores.score desc, scores.positive_hits desc, scores.last_hit_at nulls last, scores.player_id limit 1;
  else
    if clock_timestamp() < game.ends_at then return game; end if;
    select scores.player_id, scores.score into winner_id, winner_score
      from public.gift_catch_scores(game.id) scores where scores.hits > 0
      order by scores.score desc, scores.positive_hits desc, scores.last_hit_at, scores.player_id limit 1;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'player_id', scores.player_id, 'score', scores.score, 'hits', scores.hits,
    'positive_hits', scores.positive_hits, 'eliminated', contestant.eliminated_at is not null
  ) order by scores.score desc, scores.positive_hits desc,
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

create function public.start_santa_practice(p_code text, p_round_id uuid)
returns public.game_rounds language plpgsql security definer set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
  command_start timestamptz;
  command_end timestamptz;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Somente o host pode iniciar o treino'; end if;
  select * into game from public.game_rounds where id = p_round_id and room_id = target_room.id for update;
  if not found or game.game_key <> 'santa_says' or game.status <> 'roulette' or clock_timestamp() < game.reveal_at then
    raise exception 'Aguarde a seleção de Santa Says';
  end if;
  insert into public.santa_contestants (round_id, player_id)
    select game.id, player_id from public.round_players(game.id);
  command_start := clock_timestamp() + interval '3 seconds';
  command_end := command_start + interval '6 seconds';
  insert into public.santa_commands (round_id, command_number, symbol, obey, starts_at, ends_at)
    values (game.id, 0, (array['tree','gift','bell','star'])[1 + floor(random()*4)::integer], true, command_start, command_end);
  update public.game_rounds set status = 'playing', starts_at = command_start, ends_at = command_end
    where id = game.id returning * into game;
  update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
  return game;
end;
$$;
revoke all on function public.start_santa_practice(text, uuid) from public, anon;
grant execute on function public.start_santa_practice(text, uuid) to authenticated;

create or replace function public.complete_santa_command(p_round_id uuid)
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

  if command.command_number = 0 then
    delete from public.santa_commands where round_id = game.id and command_number = 0;
    delete from public.santa_contestants where round_id = game.id;
    update public.game_rounds set status = 'roulette', starts_at = null, ends_at = null
      where id = game.id returning * into game;
    update public.rooms set game_revision = game_revision + 1 where id = game.room_id;
    return game;
  end if;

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

create or replace function public.allocate_bonus_gifts(p_room_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare finalist_count integer;
begin
  select count(*) into finalist_count from public.room_bonus_finalists where room_id = p_room_id;
  if finalist_count = 0 then return; end if;
  if exists (select 1 from public.room_bonus_finalists where room_id = p_room_id and final_rank is not null) then return; end if;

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

  update public.rooms set gift_revision = gift_revision + 1, game_revision = game_revision + 1 where id = p_room_id;
end;
$$;

create function public.get_bonus_choice(p_room_id uuid)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('player_id', f.player_id, 'available', (
    select jsonb_agg(g.number order by g.number) from public.room_gifts g
    where g.room_id = r.id and g.owner_player_id is null
      and not exists (select 1 from public.room_bonus_gifts b where b.room_id = r.id and b.gift_number = g.number)))
  from public.rooms r
  join public.room_bonus_finalists f on f.room_id = r.id and f.final_rank = 1 + (
    (select count(*) from public.room_bonus_gifts b where b.room_id = r.id) %
    nullif((select count(*) from public.room_bonus_finalists x where x.room_id = r.id and x.final_rank is not null), 0))
  where r.id = p_room_id and r.finale_status = 'bonus';
$$;
revoke all on function public.get_bonus_choice(uuid) from public, anon, authenticated;

create function public.choose_bonus_gift(p_code text, p_number integer)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  target_room public.rooms;
  choice jsonb;
  guest_id uuid;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) for update;
  if not found then raise exception 'Sala não encontrada'; end if;
  select id into guest_id from public.players where room_id = target_room.id and user_id = auth.uid();
  if guest_id is null then raise exception 'Somente os jogadores podem escolher os extras'; end if;
  if exists (select 1 from public.room_bonus_gifts where room_id = target_room.id and gift_number = p_number and player_id = guest_id) then return; end if;
  choice := public.get_bonus_choice(target_room.id);
  if choice is null or (choice->>'player_id')::uuid is distinct from guest_id then raise exception 'Aguarde sua vez de escolher'; end if;
  if not exists (select 1 from public.room_gifts where room_id = target_room.id and number = p_number and owner_player_id is null)
    or exists (select 1 from public.room_bonus_gifts where room_id = target_room.id and gift_number = p_number) then
    raise exception 'Esse Gift já foi escolhido';
  end if;
  insert into public.room_bonus_gifts (room_id, gift_number, player_id) values (target_room.id, p_number, guest_id);
  if not exists (select 1 from public.room_gifts g where g.room_id = target_room.id and g.owner_player_id is null
    and not exists (select 1 from public.room_bonus_gifts b where b.room_id = g.room_id and b.gift_number = g.number)) then
    update public.rooms set finale_status = 'completed' where id = target_room.id;
  end if;
  update public.rooms set gift_revision = gift_revision + 1, game_revision = game_revision + 1 where id = target_room.id;
end;
$$;
revoke all on function public.choose_bonus_gift(text, integer) from public, anon;
grant execute on function public.choose_bonus_gift(text, integer) to authenticated;

alter table public.game_rounds add column gift_snapshot jsonb;
alter table public.gift_rewards add column gift_snapshot jsonb;

-- All clients already use the member-checked RPC; prevent bypassing its private shield projection.
revoke select on public.room_gifts, public.gift_rewards from authenticated;

create or replace function public.round_players(p_round_id uuid)
returns table (player_id uuid) language sql stable security definer set search_path = ''
as $$
  select gift.owner_player_id from public.game_rounds game
    join public.room_gifts gift on gift.room_id = game.room_id and gift.owner_player_id is not null
    where game.id = p_round_id and game.phase = 1 and game.gift_snapshot is null
  union all
  select (gift->>'owner_player_id')::uuid from public.game_rounds game
    cross join lateral jsonb_array_elements(game.gift_snapshot) gift
    where game.id = p_round_id and game.phase = 1 and gift->>'owner_player_id' is not null
  union all
  select finalist.player_id from public.game_rounds game
    join public.room_bonus_finalists finalist on finalist.room_id = game.room_id
    where game.id = p_round_id and game.phase = 2;
$$;

create function public.capture_gift_snapshot()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.status is distinct from old.status and new.status in ('completed', 'skipped') then
    select coalesce(jsonb_agg(to_jsonb(g) order by g.number), '[]'::jsonb) into new.gift_snapshot
      from public.room_gifts g where g.room_id = new.room_id;
  end if;
  return new;
end;
$$;
revoke all on function public.capture_gift_snapshot() from public, anon, authenticated;
create trigger round_gift_snapshot before update of status on public.game_rounds
  for each row execute function public.capture_gift_snapshot();
create trigger mission_gift_snapshot before update of status on public.gift_rewards
  for each row execute function public.capture_gift_snapshot();

create function public.game_performances(p_round_id uuid)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('player_id', p.player_id, 'detail', p.detail)), '[]'::jsonb)
  from (
    select contestant.player_id, coalesce('Palpite ' || e.guess || ' · distância ' || abs(e.guess - s.secret_number), 'Sem palpite') as detail
      from public.round_players(p_round_id) contestant join public.game_round_secrets s on s.round_id = p_round_id
      left join public.game_round_entries e on e.round_id = p_round_id and e.player_id = contestant.player_id
    union all
    select c.player_id, coalesce('Eliminado no nível ' || c.eliminated_level, 'Chegou ao último nível') || ' · ' ||
      coalesce((select max(e.correct_positions)::text from public.memory_entries e where e.round_id = c.round_id and e.player_id = c.player_id), '0') || ' símbolos corretos'
      from public.memory_contestants c where c.round_id = p_round_id
    union all
    select (entry->>'player_id')::uuid, (entry->>'score') || ' pontos · ' || (entry->>'positive_hits') || ' presentes' || case when (entry->>'eliminated')::boolean then ' · OUT' else '' end
      from public.game_rounds g cross join lateral jsonb_array_elements(g.result->'scores') entry
      where g.id = p_round_id and g.game_key = 'gift_catch'
    union all
    select c.player_id, case when c.eliminated_at is null then 'Sobreviveu' else 'Eliminado em ' ||
      (select count(*) from public.bomb_contestants b where b.round_id = c.round_id and b.eliminated_at <= c.eliminated_at) || 'º lugar na ordem de eliminação' end
      from public.bomb_contestants c where c.round_id = p_round_id
    union all
    select c.player_id, (select count(*) from public.santa_answers a join public.santa_commands s on s.round_id = a.round_id and s.command_number = a.command_number
      where a.round_id = c.round_id and a.player_id = c.player_id and s.obey and s.symbol = a.symbol) || ' toques corretos' || case when c.active then ' · Sobreviveu' else ' · OUT' end
      from public.santa_contestants c where c.round_id = p_round_id
    union all
    select s.player_id, s.score || ' acertos · ' || round(s.correct_seconds::numeric, 2) || 's nas respostas certas'
      from public.quiz_scores(p_round_id) s where exists (select 1 from public.game_rounds g where g.id = p_round_id and g.game_key = 'christmas_quiz')
  ) p;
$$;
revoke all on function public.game_performances(uuid) from public, anon, authenticated;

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
    final_result := winner.name || ' espiou em segredo o Gift ' || mission.target_gift_number || '.';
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
            result = winner.name || ' pode espiar em segredo o Gift ' || target_gift.number || '.'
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
    select count(*) into rotation_count from public.room_gifts
      where room_id = target_room.id and owner_player_id is not null and owner_player_id <> winner.id and not shielded;
    if rotation_count >= 2 then
      with shuffled as materialized (
        select id, owner_player_id, row_number() over (order by random()) as position
        from public.room_gifts where room_id = target_room.id and owner_player_id is not null
          and owner_player_id <> winner.id and not shielded
      ), rotation as (
        select id, coalesce(lead(owner_player_id) over (order by position), first_value(owner_player_id) over (order by position)) as next_owner from shuffled
      )
      update public.room_gifts g set owner_player_id = rotation.next_owner from rotation where g.id = rotation.id;
      final_result := 'Christmas Chaos! ' || rotation_count || ' jogadores trocaram seus Gifts entre si. ' || winner.name || ' manteve o seu.';
    else
      final_result := 'Não há dois outros jogadores desprotegidos para trocar os presentes.';
    end if;
    update public.room_gifts set shielded = false where room_id = target_room.id and shielded and owner_player_id <> winner.id;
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

  eligible_types := array['gift_swap', 'santas_peek', 'steal_reveal'];
  if player_count >= 3 then eligible_types := eligible_types || array['double_trouble', 'christmas_chaos']; end if;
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

    reveal_end := clock_timestamp() + interval '6 seconds';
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
      'quiz_report', case when r.host_id = auth.uid() and g.game_key = 'christmas_quiz' then (select jsonb_agg(jsonb_build_object('number', q.question_number, 'question', bank.question, 'answers', (select jsonb_agg(jsonb_build_object('player_id', a.player_id, 'correct', a.answer_option = q.correct_option, 'seconds', extract(epoch from a.submitted_at - q.starts_at))) from public.quiz_answers a where a.round_id = g.id and a.question_number = q.question_number)) order by q.question_number) from public.quiz_questions q join public.quiz_question_bank bank on bank.id = q.question_id where q.round_id = g.id) else null end) order by g.round_number)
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
        'player_id', a.player_id, 'option', a.answer_option, 'seconds', extract(epoch from a.submitted_at - current_quiz.starts_at)))
        from public.quiz_answers a where a.round_id = current_game.id and a.question_number = current_quiz.question_number), '[]'::jsonb) else '[]'::jsonb end,
      'own_seconds', case when current_quiz.reveal_ends_at is not null then (select extract(epoch from a.submitted_at - current_quiz.starts_at) from public.quiz_answers a join public.players p on p.id = a.player_id where a.round_id = current_game.id and a.question_number = current_quiz.question_number and p.user_id = auth.uid()) else null end,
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

create or replace function public.get_gift_state(p_room_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'gifts', coalesce((
      select jsonb_agg(to_jsonb(g) || jsonb_build_object('shielded', g.shielded and (r.host_id = auth.uid() or exists (
        select 1 from public.players p where p.id = g.owner_player_id and p.user_id = auth.uid()))) order by g.number)
      from public.room_gifts g where g.room_id = r.id
    ), '[]'::jsonb),
    'latest_reward', (
      select case when reward.reward_type = 'christmas_shield' and r.host_id <> auth.uid() and not exists (
        select 1 from public.players p where p.id = reward.winner_player_id and p.user_id = auth.uid())
        then to_jsonb(reward) || jsonb_build_object('reward_type', 'secret', 'result', case when reward.status in ('completed','skipped') then 'Missão secreta concluída.' else null end, 'gift_snapshot', null)
        else to_jsonb(reward) - 'gift_snapshot' end from public.gift_rewards reward
      where reward.room_id = r.id order by reward.created_at desc, reward.id desc limit 1
    ),
    'return_names', case when r.host_id = auth.uid() then coalesce((
      select jsonb_agg(config.player_name order by config.player_name) from public.room_return_names config where config.room_id = r.id), '[]'::jsonb) else null end,
    'mission_history', case when r.host_id = auth.uid() then coalesce((
      select jsonb_agg(to_jsonb(reward) order by reward.created_at)
        from public.gift_rewards reward where reward.room_id = r.id), '[]'::jsonb) else null end,
    'return_player_ids', case when r.host_id = auth.uid() then coalesce((
      select jsonb_agg(flag.player_id) from public.room_gift_returns flag where flag.room_id = r.id), '[]'::jsonb) else null end,
    'bonus_choice', public.get_bonus_choice(r.id),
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

-- Ten additional questions, maintaining the balance and difficulty of the two rounds.
insert into public.quiz_question_bank (category, question, options, correct_answer, difficulty, approved) values
 ('natal', 'Qual grupo lançou a canção Last Christmas?', array['ABBA','Wham!','Queen','Bee Gees'], 'Wham!', 1, true),
 ('natal', 'Qual é o sobrenome do protagonista de Um Conto de Natal, de Charles Dickens?', array['Cratchit','Scrooge','Marley','Copperfield'], 'Scrooge', 2, true),
 ('pop', 'Qual cantora lançou o álbum The Fame?', array['Katy Perry','Rihanna','Lady Gaga','Beyoncé'], 'Lady Gaga', 1, true),
 ('pop', 'Em O Diabo Veste Prada, como se chama a chefe de Andy?', array['Miranda Priestly','Emily Charlton','Vivian Kensington','Regina George'], 'Miranda Priestly', 1, true),
 ('pop', 'Qual artista lançou o álbum Future Nostalgia?', array['Ariana Grande','Dua Lipa','Miley Cyrus','Taylor Swift'], 'Dua Lipa', 2, true),
 ('pop', 'Qual atriz interpreta Elle Woods em Legalmente Loira?', array['Cameron Diaz','Anne Hathaway','Reese Witherspoon','Jennifer Aniston'], 'Reese Witherspoon', 2, true),
 ('australia', 'Em qual estado fica Brisbane?', array['Victoria','Queensland','Tasmania','New South Wales'], 'Queensland', 1, true),
 ('australia', 'Qual estreito separa a Tasmânia do continente australiano?', array['Torres','Bass','Cook','Malaca'], 'Bass', 2, true),
 ('brasil', 'Em qual cidade fica o estádio do Maracanã?', array['São Paulo','Salvador','Belo Horizonte','Rio de Janeiro'], 'Rio de Janeiro', 1, true),
 ('brasil', 'Qual é o nome do personagem criado por Monteiro Lobato que é uma boneca de pano?', array['Narizinho','Emília','Cuca','Tia Nastácia'], 'Emília', 2, true);

commit;
