-- Run once after 001_rooms.sql. Existing rooms and players are preserved.
begin;

alter table public.rooms
  add column gifts_drawn_at timestamptz,
  add column gift_revision integer not null default 0;

alter table public.players
  add constraint players_room_id_id_key unique (room_id, id);

create table public.room_gifts (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.rooms(id) on delete cascade,
  number integer not null check (number between 1 and 20),
  owner_player_id uuid,
  shielded boolean not null default false,
  unique (room_id, number),
  constraint one_gift_per_player unique (room_id, owner_player_id) deferrable initially deferred,
  constraint gift_owner_in_room foreign key (room_id, owner_player_id)
    references public.players(room_id, id) on delete set null (owner_player_id)
);

create table public.gift_rewards (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.rooms(id) on delete cascade,
  winner_player_id uuid not null,
  reward_type text not null check (
    reward_type in ('gift_swap', 'santas_peek', 'steal_reveal', 'double_trouble', 'christmas_shield', 'christmas_chaos')
  ),
  status text not null default 'pending' check (status in ('pending', 'revealed', 'completed', 'skipped')),
  target_player_id uuid,
  second_target_player_id uuid,
  target_gift_number integer,
  result text,
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  foreign key (room_id, winner_player_id) references public.players(room_id, id) on delete cascade,
  foreign key (room_id, target_player_id) references public.players(room_id, id) on delete set null (target_player_id),
  foreign key (room_id, second_target_player_id) references public.players(room_id, id) on delete set null (second_target_player_id)
);

create unique index one_active_gift_reward_per_room on public.gift_rewards(room_id)
  where status in ('pending', 'revealed');

alter table public.room_gifts enable row level security;
alter table public.gift_rewards enable row level security;

create policy "Room members can read gifts" on public.room_gifts
  for select to authenticated using (public.is_room_member(room_id));
create policy "Room members can read rewards" on public.gift_rewards
  for select to authenticated using (public.is_room_member(room_id));

revoke all on public.room_gifts, public.gift_rewards from anon, authenticated;
grant select on public.room_gifts, public.gift_rewards to authenticated;

-- Prevent admissions after the draw. Existing players may reconnect.
-- Both joining and drawing lock the same room row, so they cannot race.
create or replace function public.join_room(
  p_code text,
  p_name text,
  p_character_id text,
  p_victory_phrase text,
  p_photo text
)
returns public.players
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_room public.rooms;
  joined_player public.players;
begin
  if auth.uid() is null then raise exception 'Sign-in required'; end if;

  select * into target_room from public.rooms
    where code = upper(trim(p_code)) for update;
  if not found then raise exception 'Room not found'; end if;
  if target_room.host_id = auth.uid() then
    raise exception 'The host does not play as a guest';
  end if;

  select * into joined_player from public.players
    where room_id = target_room.id and user_id = auth.uid();
  if found then return joined_player; end if;

  if target_room.gifts_drawn_at is not null then
    raise exception 'The gift draw has already started. Ask the host for help.';
  end if;
  if target_room.stage <> 'lounge' then
    raise exception 'Wait for the host to open the Christmas Lounge';
  end if;
  if (select count(*) from public.players where room_id = target_room.id) >= target_room.player_limit then
    raise exception 'This room is full';
  end if;

  insert into public.players (room_id, user_id, name, character_id, victory_phrase, photo)
  values (target_room.id, auth.uid(), trim(p_name), p_character_id, trim(p_victory_phrase), p_photo)
  returning * into joined_player;
  return joined_player;
end;
$$;

-- The server shuffles numbered physical gifts and participants independently.
-- Any surplus numbers are kept in the unassigned gift pool for the finale.
create function public.draw_room_gifts(p_code text)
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

-- One SQL statement returns an internally consistent snapshot.
create function public.get_gift_state(p_room_id uuid)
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
    'drawn_at', r.gifts_drawn_at,
    'revision', r.gift_revision
  )
  from public.rooms r
  where r.id = p_room_id and public.is_room_member(r.id);
$$;

-- Draw a valid mission for the winner. Avoid repeats until every eligible
-- mission has appeared. A single open mission prevents conflicting exchanges.
create function public.award_gift_reward(p_code text, p_winner_player_id uuid, p_request_id uuid)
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
    where code = upper(trim(p_code)) and host_id = auth.uid() for update;
  if not found then raise exception 'Only the host can award a mission'; end if;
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

-- Internal operation: resolve a forced swap under the room lock.
-- A shield protects against one unwanted exchange. A player can voluntarily
-- trade their own protected gift, but cannot transfer the shield.
create function public.exchange_room_gifts(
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
    return 'Christmas Shield blocked the swap. Both players keep their gifts.';
  end if;

  update public.room_gifts
    set owner_player_id = case when id = first_gift.id then p_second else p_first end,
        shielded = false
    where id in (first_gift.id, second_gift.id);
  return first_name || ' and ' || second_name || ' exchanged gifts #' || first_gift.number || ' and #' || second_gift.number || '.';
end;
$$;
revoke all on function public.exchange_room_gifts(uuid, uuid, uuid, uuid) from public, anon, authenticated;

-- The winner alone makes choices; the host may cancel a stuck mission.
-- The result and all owner changes commit together.
create function public.resolve_gift_reward(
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
    final_result := 'The host cancelled the mission.';
    final_status := 'skipped';
  elsif p_action = 'keep' then
    final_result := winner.name || ' decided to keep the gifts as they are.';
    final_status := case when mission.status = 'revealed' then 'completed' else 'skipped' end;
  elsif mission.reward_type = 'santas_peek' and mission.status = 'revealed' then
    if p_action = 'select' and p_target_player_id = mission.target_player_id then return mission; end if;
    if p_action <> 'finish' then raise exception 'Confirm when you finish peeking'; end if;
    final_result := winner.name || ' peeked privately at gift #' || mission.target_gift_number || '.';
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
            result = winner.name || ' may privately inspect gift #' || target_gift.number || '.'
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
    final_result := winner.name || ' activated a Christmas Shield.';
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
      final_result := 'Christmas Chaos! ' || rotation_count || ' players passed their gifts to the next player.';
    else
      final_result := 'Christmas Shields stopped the chaos. Everyone kept their gifts.';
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

revoke all on function public.draw_room_gifts(text) from public, anon;
revoke all on function public.get_gift_state(uuid) from public, anon;
revoke all on function public.award_gift_reward(text, uuid, uuid) from public, anon;
revoke all on function public.resolve_gift_reward(text, uuid, text, uuid, uuid) from public, anon;
grant execute on function public.draw_room_gifts(text) to authenticated;
grant execute on function public.get_gift_state(uuid) to authenticated;
grant execute on function public.award_gift_reward(text, uuid, uuid) to authenticated;
grant execute on function public.resolve_gift_reward(text, uuid, text, uuid, uuid) to authenticated;

commit;
