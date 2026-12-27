-- Run after 019_curated_quiz.sql. Host-only contingency controls and admission safeguards.
begin;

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
  if player_count < 2 then raise exception 'At least two players are required'; end if;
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
    where code = upper(trim(p_code)) and host_id = auth.uid() and finale_status is null and (gifts_drawn_at is null or p_stage = 'lounge')
    returning * into updated_room;
  if not found then
    raise exception 'Only the room host can change the stage';
  end if;
  return updated_room;
end;
$$;

create or replace function public.complete_gift_catch_scored(p_round_id uuid, p_emergency boolean)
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
    if survivors > 1 and not p_emergency then return game; end if;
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
    result = jsonb_build_object('winner_score', winner_score, 'survival', survival, 'scores', results, 'emergency', p_emergency)
    where id = game.id returning * into game;

  if winner_id is not null then
    perform public.award_gift_reward(target_room.code, winner_id, gen_random_uuid());
  end if;
  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return game;
end;
$$;
revoke all on function public.complete_gift_catch_scored(uuid, boolean) from public, anon, authenticated;

create or replace function public.complete_gift_catch(p_round_id uuid)
returns public.game_rounds language sql security definer set search_path = ''
as $$ select public.complete_gift_catch_scored(p_round_id, false); $$;

create function public.finish_gift_catch_emergency(p_code text, p_round_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  target_room public.rooms;
  game public.game_rounds;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Somente o host pode encerrar esta coleta'; end if;
  select * into game from public.game_rounds where id = p_round_id and room_id = target_room.id for update;
  if not found or game.game_key <> 'gift_catch' then raise exception 'Gift Catch round not found'; end if;
  if game.status = 'completed' then return; end if;
  if game.status <> 'playing' or game.starts_at > clock_timestamp() or not exists (
    select 1 from public.gift_catch_contestants where round_id = game.id
  ) then raise exception 'A coleta ainda não está em andamento'; end if;
  perform public.complete_gift_catch_scored(game.id, true);
end;
$$;
revoke all on function public.finish_gift_catch_emergency(text, uuid) from public, anon;
grant execute on function public.finish_gift_catch_emergency(text, uuid) to authenticated;

-- The caller holds the room lock and has already verified the current pick.
create function public.assign_bonus_gift(p_room_id uuid, p_player_id uuid, p_number integer)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.room_bonus_gifts (room_id, gift_number, player_id) values (p_room_id, p_number, p_player_id);
  if not exists (select 1 from public.room_gifts g where g.room_id = p_room_id and g.owner_player_id is null
    and not exists (select 1 from public.room_bonus_gifts b where b.room_id = g.room_id and b.gift_number = g.number)) then
    update public.rooms set finale_status = 'completed' where id = p_room_id;
  end if;
  update public.rooms set gift_revision = gift_revision + 1, game_revision = game_revision + 1 where id = p_room_id;
end;
$$;
revoke all on function public.assign_bonus_gift(uuid, uuid, integer) from public, anon, authenticated;

create or replace function public.choose_bonus_gift(p_code text, p_number integer)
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
  perform public.assign_bonus_gift(target_room.id, guest_id, p_number);
end;
$$;

create function public.draw_bonus_gift_emergency(p_code text, p_player_id uuid, p_available_count integer)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  target_room public.rooms;
  choice jsonb;
  gift_number integer;
begin
  select * into target_room from public.rooms where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Somente o host pode sortear um extra de emergência'; end if;
  choice := public.get_bonus_choice(target_room.id);
  if choice is null or (choice->>'player_id')::uuid is distinct from p_player_id or
    jsonb_array_length(choice->'available') is distinct from p_available_count then
    raise exception 'A vez de escolha mudou. Confira os presentes disponíveis';
  end if;
  select value::integer into gift_number from jsonb_array_elements_text(choice->'available') as item(value) order by random() limit 1;
  if gift_number is null then raise exception 'Nenhum Gift disponível'; end if;
  perform public.assign_bonus_gift(target_room.id, p_player_id, gift_number);
end;
$$;
revoke all on function public.draw_bonus_gift_emergency(text, uuid, integer) from public, anon;
grant execute on function public.draw_bonus_gift_emergency(text, uuid, integer) to authenticated;

commit;
