-- Run after 021_sync_and_finale.sql. The solo demo uses the same room,
-- gift and minigame tables as a party, with a private, automated roster.
begin;

alter table public.rooms add column demo_mode boolean not null default false;
alter table public.players add column is_bot boolean not null default false;
alter table public.players add column illustrated_avatar boolean not null default false;
alter table public.players alter column user_id drop not null;
alter table public.players add constraint players_bot_identity
  check (is_bot = (user_id is null));
alter table public.players drop constraint players_photo_check;
alter table public.players add constraint players_photo_check check (
  (illustrated_avatar and photo = '') or
  (char_length(photo) <= 120000 and photo like 'data:image/jpeg;base64,%')
);

create function public.create_demo_room(p_bot_count integer default 2)
returns public.rooms
language plpgsql security definer set search_path = ''
as $$
declare
  demo public.rooms;
begin
  if auth.uid() is null then raise exception 'Sign-in required'; end if;
  if p_bot_count is null or p_bot_count not between 1 and 4 then
    raise exception 'Escolha de 1 a 4 bots';
  end if;

  -- Serialize replays from the same browser session. Only disposable demo
  -- rooms belonging to this user are replaced; party rooms are never touched.
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text, 22));
  delete from public.rooms where host_id = auth.uid() and demo_mode;

  insert into public.rooms (host_id, name, stage, player_limit, gift_count, round_count, demo_mode)
  values (auth.uid(), 'Benson ON Xmas · Demo', 'lounge', p_bot_count + 1, p_bot_count + 1, 1, true)
  returning * into demo;

  insert into public.players (room_id, user_id, name, character_id, victory_phrase, photo, illustrated_avatar)
  values (demo.id, auth.uid(), 'Você', 'santa', 'Christmas saved!', '', true);

  insert into public.players (room_id, user_id, name, character_id, victory_phrase, photo, is_bot, illustrated_avatar)
  select demo.id, null, bot.name, bot.character_id, bot.victory_phrase, '', true, true
  from (values
    (1, 'Jingle (bot)', 'elf', 'Jingle all the way!'),
    (2, 'Cookie (bot)', 'gingerbread', 'Sweet victory!'),
    (3, 'Holly (bot)', 'mrs-claus', 'Ho ho ho!'),
    (4, 'Noel (bot)', 'santa', 'Merry Christmas!')
  ) as bot(position, name, character_id, victory_phrase)
  where bot.position <= p_bot_count;

  return public.draw_room_gifts(demo.code);
end;
$$;

create function public.spin_demo_roulette(p_code text)
returns void language plpgsql security definer set search_path = ''
as $$
declare demo public.rooms;
begin
  select * into demo from public.rooms
    where code = upper(trim(p_code)) and demo_mode and host_id = auth.uid() for update;
  if not found then raise exception 'Room access required'; end if;
  if exists (select 1 from public.game_rounds where room_id = demo.id) then return; end if;
  if demo.gifts_drawn_at is null or demo.finale_status is not null then
    raise exception 'Draw the gifts first';
  end if;
  -- A curated first demo round. The full game retains its random roulette.
  insert into public.game_rounds (id, room_id, round_number, game_key, reveal_at, roulette_attempts, phase)
    values (gen_random_uuid(), demo.id, 1, 'mystery_number',
      clock_timestamp() + interval '4 seconds', array['mystery_number'], 1);
  update public.rooms set game_revision = game_revision + 1 where id = demo.id;
end;
$$;

-- Null bot identities must never authorize a public mission request.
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
    winner.user_id is distinct from auth.uid()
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

-- The quick demo always showcases a virtual Gift Swap.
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

  if target_room.demo_mode then eligible_types := array['gift_swap']; end if;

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

-- Runs only for the owner of a demo room. The server generates independent
-- guesses and uses the existing completion and gift-exchange rules.
create function public.tick_demo_room(p_room_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  demo public.rooms;
  game public.game_rounds;
  mission public.gift_rewards;
  bot public.players;
  target_gift public.room_gifts;
  result_text text;
  tick_at timestamptz := clock_timestamp();
  inserted integer;
begin
  select * into demo from public.rooms
    where id = p_room_id and demo_mode and host_id = auth.uid() for update;
  if not found then raise exception 'Room access required'; end if;
  if demo.finale_status is not null then return; end if;

  select * into game from public.game_rounds where room_id = demo.id and round_number = 1 for update;
  if not found or game.game_key <> 'mystery_number' then return; end if;

  if game.status = 'playing' then
    -- Stagger the bots' guesses by a few seconds. They have no access to the
    -- secret number, and their submitted times are comparable to human guesses.
    with bot_times as (
      select player.id, game.starts_at + (2 + row_number() over (order by player.id) * 2) * interval '1 second' as due
      from public.players player where player.room_id = demo.id and player.is_bot
    )
    insert into public.game_round_entries (round_id, player_id, guess, submitted_at)
      select game.id, bot_times.id, floor(random() * 100)::integer + 1, bot_times.due
      from bot_times where bot_times.due <= tick_at and bot_times.due < game.ends_at
      on conflict (round_id, player_id) do nothing;
    get diagnostics inserted = row_count;
    if inserted > 0 then
      update public.rooms set game_revision = game_revision + 1 where id = demo.id;
    end if;
    game := public.complete_game_round(game.id);
  end if;

  if game.status <> 'completed' then return; end if;
  select * into mission from public.gift_rewards
    where room_id = demo.id and status = 'pending';
  if not found or tick_at < game.completed_at + interval '4 seconds' then return; end if;
  select * into bot from public.players where id = mission.winner_player_id and is_bot;
  if not found or mission.reward_type <> 'gift_swap' then return; end if;

  select * into target_gift from public.room_gifts
    where room_id = demo.id and owner_player_id is not null and owner_player_id <> bot.id
    order by random() limit 1;

  if found and random() < 0.8 then
    result_text := public.exchange_room_gifts(demo.id, bot.id, target_gift.owner_player_id, bot.id);
    update public.gift_rewards set status = 'completed', target_player_id = target_gift.owner_player_id,
      target_gift_number = target_gift.number, result = result_text, resolved_at = tick_at
      where id = mission.id;
  else
    update public.gift_rewards set status = 'skipped',
      result = bot.name || ' decidiu manter os presentes como estão.', resolved_at = tick_at
      where id = mission.id;
  end if;
  update public.rooms set gift_revision = gift_revision + 1 where id = demo.id;
end;
$$;

revoke all on function public.create_demo_room(integer), public.spin_demo_roulette(text), public.tick_demo_room(uuid) from public, anon;
grant execute on function public.create_demo_room(integer), public.spin_demo_roulette(text), public.tick_demo_room(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
