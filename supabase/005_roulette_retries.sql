-- Run once after 004_christmas_memory.sql.
begin;

alter table public.game_rounds add column roulette_attempts text[];
update public.game_rounds set roulette_attempts = array[game_key];
alter table public.game_rounds alter column roulette_attempts set not null;
alter table public.game_rounds add constraint roulette_attempts_end_in_selected_game check (
  cardinality(roulette_attempts) > 0
  and array_position(roulette_attempts, null) is null
  and roulette_attempts[cardinality(roulette_attempts)] = game_key
);

create or replace function public.spin_game_roulette(p_code text, p_request_id uuid)
returns public.game_rounds
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  selected_round public.game_rounds;
  candidate text;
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

  -- Shuffle all enabled games once. Every played title becomes a visible
  -- rejected spin; the first unplayed title is the actual selected game.
  -- Sampling without replacement guarantees that the roulette terminates.
  for candidate in select catalog.key from public.game_catalog catalog where catalog.enabled order by random()
  loop
    attempts := array_append(attempts, candidate);
    if not exists (
      select 1 from public.game_rounds game where game.room_id = target_room.id and game.game_key = candidate
    ) then
      chosen_game := candidate;
      exit;
    end if;
  end loop;

  insert into public.game_rounds (id, room_id, round_number, game_key, reveal_at, roulette_attempts)
    values (p_request_id, target_room.id, rounds_played + 1, chosen_game,
      clock_timestamp() + cardinality(attempts) * interval '4 seconds', attempts)
    returning * into selected_round;

  update public.rooms set game_revision = game_revision + 1 where id = target_room.id;
  return selected_round;
end;
$$;

commit;
